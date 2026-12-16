namespace sound;
import games.arena.domain.agility;
import games.arena.presentation.sequence;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import games.arena.application.snapshot;
import audio;
import games.arena.presentation.score;
import games.arena.domain.duel;

var enabled = true;
var opened = false;
var fx:     audio::Sound[score::count]  = [audio::Sound { 0 }; score::count];
var tracks: audio::Sound[score::stages] = [audio::Sound { 0 }; score::stages];
var music = true;
var track = audio::Voice { 0 };
var scene:        i64                      = -1;
var previous:     i64[match_state::PACKET] = [0; match_state::PACKET];
var played:       i64                      = 0;
var stride_start: i64[2]                   = [0, 0];
var bell_ready:   i64[2]                   = [0, 0];

fn init(offline: bool = false) {
    opened = if offline { audio::open_offline() } else { audio::open() };
    if !opened { print(audio::error()); return; }
    for i in fx.len { fx[i] = score::effect(i); }
    for i in tracks.len { tracks[i] = score::battle(i); }
}

fn cue(i: i64, x: i64, gain: f32, pitch: f32, offset: f64 = 0.0) {
    if !enabled || !opened { return; }
    let pan: f32 = (x - 480) / 1100.0;
    let v = audio::play(fx[i], gain, pan, pitch);
    if v.id == 0 { print(audio::error()); return; }
    if offset > 0.0 { let _ = audio::seek(v, offset); }
    played += 1;
}

fn play(i: i64) { cue(i, 480, 0.49, 1.0); }

fn silence() {
    if opened { audio::stop_all(); }
    scene = -1;
    previous[1] = 0;
}

fn close() {
    if opened { silence(); audio::close(); opened = false; }
}

fn soundtrack(next: i64) {
    if next == scene { return; }
    audio::stop(track);
    scene = next;
    if scene >= 0 { track = audio::play(tracks[scene], 0.19, 0.0, 1.0, true); }
}

fn gan_ning(s: const i64[:], side: i64, mode: i64, first: bool) {
    let k = match_state::actor(side);
    if s[1] != 2 || s[k + 7] > 0 || s[match_state::status(side) + 2] > 0 { return; }
    let tick = s[match_state::TICK];
    let running = mode == duel::RUN;
    let moving = running || mode == 1;
    if moving {
        // The gait begins on entry or landing, as in motion::sample. Ring
        // on every other stride, rounding to the nearest 50 ms snapshot.
        let period = if running { 332 } else { 496 };
        if first || previous[k + 7] > 0 { stride_start[side] = tick; }
        let origin = stride_start[side];
        let beat = ((tick - origin) * 50 + 25) / period;
        let prior = ((previous[match_state::TICK] - origin) * 50 + 25) / period;
        if tick != origin && beat == prior { return; }
        if tick < bell_ready[side] { return; }
        cue(score::bell, s[k], if running { 0.093 } else { 0.076 }, if beat % 2 == 0 { 0.98 } else { 1.025 });
    } else {
        let dash = advance::active(mode) || duel::running_attack(mode) || mode == duel::THRUST || mode == technique::FIRST;
        if !dash || !first || tick < bell_ready[side] { return; }
        cue(score::bell, s[k], 0.115, 1.08);
    }
    // Short feints and consecutive dash inputs share a per-seat cooldown.
    bell_ready[side] = tick + 4;
}

fn combat(s: const i64[:], side: i64) {
    let k = match_state::actor(side);
    let opponent = match_state::actor(1 - side);
    let status = match_state::status(side);
    let x = s[k];
    let mode = sequence::visual_mode(s[k + 6]);
    let air = s[k + 7];
    let lock = s[k + 4];
    let spirit = s[k + 3];
    let down = s[status + 2];
    let entered = mode != sequence::visual_mode(previous[k + 6]);
    let first = entered || lock > previous[k + 4];
    if s[k + 8] == 22 { gan_ning(s, side, mode, first); }
    // Pitch and cadence follow the actual charge, including interrupted holds.
    if spirit == 100 && previous[k + 3] < 100 {
        cue(score::full, x, 0.31, 1.0);
    } else if mode == duel::CHARGING && spirit < 100 && (entered || spirit / 6 > previous[k + 3] / 6) {
        let pitch: f32 = 0.78 + spirit * 0.007;
        cue(score::charge, x, 0.19, pitch);
    }
    if s[status + 1] > previous[status + 1] { cue(score::burst, x, 0.60, 1.0); }
    // First ground contact is 400 ms after launch. Account for skipped ticks.
    let contact = score::contact_ticks;
    if previous[status + 2] > contact && down <= contact {
        cue(score::fall, x, 0.58, 1.0, (duel::DOWN_TICKS - contact) / 20.0);
    } else if s[1] == 3 && down > contact {
        cue(score::fall, x, 0.58, 1.0, (duel::DOWN_TICKS - down) / 20.0);
    }
    if air > 0 && previous[k + 7] == 0 && mode != 5 { cue(score::jump, x, 0.29, 1.0); }
    if down == 0 && air == 0 && previous[k + 7] > 0 { cue(score::step, x, 0.37, 0.94); }
    if agility::active(mode) && (entered || lock > previous[k + 4]) { cue(score::dash, x, 0.39, if mode == agility::ROLL { 0.71 } else { 1.18 }); }
    if advance::active(mode) && entered { cue(score::dash, x, 0.36, if mode == advance::STEP { 1.08 } else { 1.41 }); }
    if mode == duel::RUN && entered { cue(score::dash, x, 0.30, 1.14); }
    if air == 0 && (mode == 1 || mode == duel::RUN) && s[match_state::TICK] % (if mode == duel::RUN { 3 } else { 5 }) == 0 {
        cue(score::step, x, 0.17, if s[match_state::TICK] % 2 == 0 { 1.31 } else { 1.53 });
    }
    if technique::extended(s[k + 8], mode) && !first && lock > 0 {
        let duration = technique::profile(s[k + 8], mode).recovery;
        let elapsed = (duration - lock) * 50;
        let prior = (duration - previous[k + 4]) * 50;
        let accents = if mode == technique::LAUNCH { [380, 1290, 1850] } else { [435, 855, 1260] };
        for t in accents {
            if prior < t && elapsed >= t { cue(if t == 1290 { 7 } else { 6 }, x, 0.23, if t > 1500 { 0.91 } else { 1.19 }); }
        }
    }
    if sequence::attack(mode) && first {
        if mode == projectile::CAST {
            cue(score::skill + duel::skill(s[k + 8]).style, x, 0.29, 1.36);
        } else if mode == 3 {
            let n = s[k + 8];
            let style = if n == 25 { 4 } else { duel::skill(n).style };
            cue(score::skill + style, x, 0.34, (0.88 + 0.03 * (n % 9)) as! f32);
            if s[k + 17] > 0 { cue(score::finish, x, 0.48, 1.0); }
        } else if duel::running_attack(mode) {
            // One rising rush or a lower, longer scrape on entry only.
            if mode == duel::DASH_STRIKE { cue(6, x, 0.37, 1.41); }
            else { cue(score::dash, x, 0.40, 0.74); }
        } else {
            let strong = mode == duel::FORM || mode == spin::RELEASE || mode == technique::SLAM || mode == 6 || (mode == duel::AIR_STRIKE && (lock == 4 || lock >= 7));
            let pitch: f32 = if mode == duel::SWEEP { 0.80 } else { if mode == duel::THRUST { 1.27 } else { 1.0 } };
            cue(if strong { 7 } else { 6 }, x, 0.32, pitch);
        }
    }

    // Include hits absorbed entirely by armor. Repeated snapshots must not
    // retrigger the same contact or turn a guard sound into a successful hit.
    if s[k + 6] == duel::PARRY && previous[k + 6] != duel::PARRY {
        cue(score::perfect, x, 0.66, 1.0);
        return;
    }
    let loss = previous[k + 2] - s[k + 2] + previous[k + 10] - s[k + 10];
    if s[k + 2] < previous[k + 2] || s[k + 10] < previous[k + 10] || s[k + 9] > previous[k + 9] {
        let count = s[opponent + 14];
        let pitch = (1.0 + 0.065 * duel::clamp(count - 1, 0, 4)) as! f32;
        let id = if mode == 4 { score::parry } else { if loss > 10 { score::heavy } else { score::light } };
        cue(id, x, if s[opponent + 6] == 3 { 0.38 } else { 0.59 }, pitch);
    } else if mode == 4 && entered { cue(score::brace, x, 0.27, 1.0); }
}

fn frame(s: const i64[:]) {
    if !opened { return; }
    let active = s.len == match_state::PACKET && s[1] >= 1 && s[1] <= 3;
    soundtrack(if enabled && music && active && s[1] != 3 && s[3] >= 0 && s[3] < tracks.len { s[3] } else { -1 });
    if !active { previous[1] = 0; return; }
    if previous[1] == s[1] && previous[match_state::TICK] == s[match_state::TICK] { return; }
    if previous[1] > 0 && previous[1] != 3 && s[match_state::TICK] >= previous[match_state::TICK] {
        for side in 2 { combat(s, side); }
        if s[1] == 3 { cue(score::result, 480, 0.32, 1.0); }
    } else {
        stride_start = [s[match_state::TICK]; 2];
        bell_ready = [0, 0];
    }
    for i in previous.len { previous[i] = s[i]; }
}
