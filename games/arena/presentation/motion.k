namespace motion;
import games.arena.presentation.zhao;
import games.arena.domain.agility;
import games.arena.presentation.affinity;
import games.arena.presentation.sequence;
import games.arena.presentation.choreography;
import engine.domain.timing;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import games.arena.domain.duel;
import games.arena.presentation.catalog;
import games.arena.presentation.aura;

// Extra pixels in local facing coordinates. The caller still applies jump
// height, impact recoil and each cel's grip/foot alignment separately.
struct Flow {
    forward: i64 = 0,
    lift:    i64 = 0,
    trail:   i64 = 0,
}

// The host only sends ticks. Poses advance on the render clock, without
// delaying input, adding damage, or pausing the other seat in a LAN match.
struct Track {
    at:           i64              = -1000,
    face:         i64              = 1,
    turn:         i64              = -1000,
    effect:       affinity::Effect = affinity::Effect { .. },
    burst:        i64              = -1000,
    origin:       i64              = 0,
    floor:        i64              = 0,
    cast:         aura::Cast       = aura::Cast { .. },
    move:         i64              = 0,
    travel:       i64              = 0,
    delta:        i64              = 0,
    lane:         i64              = 0,
    reaction:     i64              = 0,
    reaction_at:  i64              = 0,
    pursuit_time: i64              = 167,
    launch_time:  i64              = 224,
    cast_time:    i64              = 650,
    linked:       bool             = false,
    bridge:       i64              = 0,
    form:         i64              = 0,
    series:       i64              = 0,
    parry:        i64              = -1000,
    hit:          i64              = -1000,
    from:         i64              = 0,
    step:         i64              = 0,
    last:         i64              = 0,
    lock:         i64              = 0,
    hp:           i64              = duel::MAX_HP,
    hold:         timing::Hold     = timing::Hold { .. },
    prior:        i64              = 0,
    impact:       i64              = -1000,
    guardFace:    i64              = 0,
    guardX:       i64              = 0,
    guardY:       i64              = 0,
    impactX:      i64              = 0,
    impactY:      i64              = 0,
    loss:         i64              = 0,
    sweep:        i64              = -1000,
    side:         i64              = 1,
    weight:       i64              = 0,
    streak:       i64              = 0,
    dropHeight:   i64              = 0,
    coast:        i64              = 0,
    armor:        i64              = 0,
    stun:         i64              = 0,
    air:          i64              = 0,
    height:       i64              = 0,
    knock:        i64              = 0,
    x:            i64              = 0,
    landed:       i64              = -1000,
    changed:      i64              = -1000,
    carry:        Flow             = Flow { .. },
}

fn burst(a: Track&, x: i64, ground: i64, now: i64) {
    a.burst = now;
    a.origin = x;
    a.floor = ground;
}

// Wide sheets have a dedicated, fully extended slide. A link out of
// the slide must also start from this cel instead of the crouching one.
fn running_cel(mode: i64, base: i64) -> i64 {
    return if mode == duel::RUSH && base == 3 { 24 } else { 12 + base };
}

fn sample(a: Track&, d: const i64[:], now: i64, reset: bool, face: i64 = 1) -> bool {
    let mode = sequence::visual_mode(d[6]);
    if reset { a = Track { .. }; }
    if !reset && a.face != face { a.turn = now; }
    a.face = face;
    if mode == duel::BURSTING && a.last != mode {
        burst(a, d[0], d[1] * 4 / 3, now);
    }
    let strike = sequence::attack(mode) && (a.last != mode || d[4] > a.lock);
    // Preserve momentum across queued attacks, interrupted strides and
    // takeoff. Sample before replacing the previous pose's clock.
    let stride = a.last == 1 || a.last == duel::RUN || advance::active(a.last);
    let cancel = mode == duel::CROUCH || agility::active(mode) || advance::active(mode) || mode == 4 || mode == 5 || mode == duel::CHARGING || mode == duel::BURSTING;
    let interrupt = cancel && mode != a.last;
    if !reset && (strike || interrupt || (stride && (a.last != mode || d[7] > a.air))) {
        let prior = body(a, d[8], local(a, now));
        a.carry = prior;
        a.changed = now;
    }
    if a.air > 0 && d[7] == 0 { a.landed = now; }
    let perfect = d[6] == duel::PARRY;
    if perfect { a.parry = now; }
    if !reset && (perfect || d[9] > a.stun || d[2] < a.hp || d[10] < a.armor) {
        a.loss = max(0, a.hp - d[2]);
        a.prior = pose(a, d[8], local(a, now));
        a.weight = if mode == 4 { 0 } else { max(1, a.hp - d[2] + a.armor - d[10]) };
        a.hit = now;
        a.impact = now;
        a.impactX = d[0];
        a.impactY = d[1] * 4 / 3 - a.height;
        a.guardFace = if mode == 4 { face } else { 0 };
        a.guardX = d[0];
        a.guardY = d[1] * 4 / 3;
        a.dropHeight = a.height;
        a.hold = timing::Hold { .. };
        a.knock = if mode != 5 { 0 } else { a.x - d[0] };
    }
    a.travel = if mode == 1 && a.last == 1 { a.travel + a.delta } else { 0 };
    a.delta = if mode == 1 && !reset { max(duel::distance(a.x - d[0]), duel::distance(a.lane - d[1]) * 4 / 3) } else { 0 };
    a.lane = d[1];
    a.x = d[0];
    a.reaction = 0;
    if cancel { a.move = 0; a.linked = false; }
    if strike {
        if mode == spin::WIND || mode == spin::RELEASE && a.last != spin::WIND {
            a.sweep = now - (if mode == spin::RELEASE { 150 } else { 0 });
        }
        if mode == technique::FIRST { a.pursuit_time = technique::profile(d[8], mode).recovery * 50; }
        if mode == technique::LAUNCH { a.launch_time = technique::profile(d[8], mode).recovery * 50; }
        if mode == 3 { aura::begin(a.cast, d, face, now); a.cast_time = duel::clamp(d[4], 13, 17) * 50; }
        let continuing = sequence::basic(a.move) && now - a.at < 570;
        let priorTime = local(a, now);
        let chain = continuing || technique::active(a.move) || a.move == duel::AIR_STRIKE || duel::running_attack(a.move);
        a.linked = chain && now - a.at < span(a) + 85 && now != a.turn && a.move != 0;
        if a.linked {
            a.bridge = pose(a, d[8], priorTime);
            if hero(d[8]) && duel::running_attack(a.move) && priorTime - a.at < span(a) {
                a.bridge = running_cel(a.move, a.bridge);
            }
            if hero(d[8]) && sequence::basic(a.move) && priorTime - a.at < span(a) {
                let age = priorTime - a.at;
                let base = choreography::pose(d[8], a.move, a.series, age, contact(a.move), true);
                a.bridge = choreography::link(d[8], a.move, a.streak, age - contact(a.move), true, base);
            }
        }
        a.series = if d[14] > 0 { (d[14] - 1) % 4 } else { if continuing { (a.series + 1) % 4 } else { 0 } };
        a.form = sequence::variant(d[8], mode, a.series);
        a.streak = d[14];
        a.move = mode;
        let fx = affinity::cast(d[8], if closing(a) { duel::FORM } else { mode }, now + contact(mode), d[0], d[1] * 4 / 3, face);
        if d[8] == 10 && mode == technique::FIRST { a.effect = affinity::Effect { .. }; }
        else if fx.power > 0 { a.effect = fx; }
        a.at = now;
        a.coast = 0;
        a.hold = timing::Hold { .. };
    }
    if mode != a.last || (agility::active(mode) && d[4] > a.lock) || (a.air > 0 && d[7] == 0) { a.step = now; }
    if reset && mode == 0 { a.step = now - 440; }
    a.from = a.height;
    // Repeated lifts retain velocity through the apex. Each new contact
    // blends from the previous height, never teleporting to a new arc.
    a.height = d[7] * (14 - d[7]) * 5 / 2;
    // On a confirmed launcher the victim rides higher than the attacker.
    // Each relay retains the previous height before easing to a new apex.
    if mode == 5 && d[7] > 0 { a.height += d[7] * (14 - d[7]) / 2; }
    if reset { a.from = a.height; }
    a.air = d[7]; a.last = mode; a.lock = d[4];
    a.hp = d[2]; a.armor = d[10]; a.stun = d[9];
    return strike;
}

fn hero(n: i64) -> bool { return n == 30 || n == 10 || n == 12 || n == 14 || n == 16 || n == 17; }

fn closing(a: const Track&) -> bool {
    return a.streak == 4 && (a.move == 2 || a.move == 6 || a.move == duel::THRUST);
}
fn span(a: const Track&) -> i64 { if a.move == technique::FIRST { return a.pursuit_time; } if a.move == technique::LAUNCH { return a.launch_time; } if closing(a) { return 372; } return if a.move == 3 { a.cast_time } else { duration(a.move) }; }

fn duration(mode: i64) -> i64 {
    if mode == duel::FORM { return 350; }
    if mode == projectile::CAST { return 292; }
    if mode == spin::WIND { return 170; }
    if mode == spin::RELEASE { return 250; }
    if mode == technique::SLAM { return 392; }
    if mode == technique::LAUNCH { return 224; }
    if technique::active(mode) { return 167; }
    if mode == 3 { return 650; }
    if mode == 6 { return 334; }
    if mode == 2 { return 269; }
    if mode == duel::THRUST { return 219; }
    if mode == duel::AIR_STRIKE { return 216; }
    if duel::running_attack(mode) { return 220; }
    if mode == 0 { return 0; }
    return 167;
}

// Cubic ease with zero velocity at either end. Rise and fall need not
// take the same number of display frames, especially on a fast strike.
fn ease(age: i64, span: i64) -> i64 {
    return timing::ease(age, span);
}
fn pulse(age: i64, peak: i64, end: i64) -> i64 {
    if age <= 0 || age >= end { return 0; }
    if age < peak { return ease(age, peak); }
    return ease(end - age, end - peak);
}

fn body(a: const Track&, n: i64, now: i64) -> Flow {
    let role = catalog::role[n];
    let stride = if role == "rider" { 9 } else { if role == "titan" { 5 } else { 7 } };
    var f = Flow { .. };
    let age = now - a.at;
    let m = a.move;
    let end = span(a);
    if age >= 0 && age < end {
        if technique::extended(n, m) {
            let phase = zhao::phase(m, age);
            f = Flow { phase.forward, phase.lift, phase.trail };
        } else if sequence::basic(m) || (m >= technique::FIRST && m <= technique::THIRD) {
            let shift = choreography::flow(n, m, a.series, age, contact(m), end, a.linked);
            f = Flow { shift.forward, shift.lift, shift.trail };
            if closing(a) {
                let style = spin::style(n);
                let drive = pulse(age, 128, end);
                f.forward = drive * (10 + style.advance / 2) / 100;
                f.lift = pulse(age, 139, end - 39) * (if style.path == 0 { -8 } else { style.lift }) / 100;
                f.trail = drive;
            } else if a.streak == 2 || a.streak == 3 {
                let turn = pulse(age - 46, 73, end - 46);
                let accent = choreography::accent(n, m, a.series);
                f.lift += turn * [4, -9, 9, 13, 21, -6, 8, 2][accent] / 100;
                f.forward += turn * [3, 0, 5, -8, 4, -9, -5, 8][accent] / 100;
            }
        } else if spin::active(m) {
            let style = spin::style(n);
            let arc = pulse(age, 66, end);
            f.forward = arc * (5 + style.advance / 4) / 100;
            f.trail = arc * 3 / 4;
        } else if technique::active(m) {
            let form = sequence::variant(n, m, a.series);
            let lunge = pulse(age, [58, 62, 54, 73, 51][form], end);
            f.forward = lunge * (if m == technique::LAUNCH { 6 } else { [10, 7, 12, 10, 14][form] }) / 100;
            f.lift = if m == technique::SLAM { pulse(age, 87, 202) * 20 / 100 } else { lunge * (if m == technique::LAUNCH { 6 } else { [-3, 12, 3, 17, 8][form] }) / 100 };
            f.trail = lunge * 4 / 5;
        } else if m == 3 {
            // First contact drives forward. The second impulse rises into
            // the flourish, then settles before returning to neutral.
            let turn = 140 + duel::skill(n).damage * 2;
            let push = pulse(age, 60, turn + 26);
            let turnAge = age - turn;
            let release = pulse(turnAge, 128, end - turn);
            let apex = if flourish[n][2] == 6 { 31 } else { stride * 2 };
            f.forward = (push * 10 + release * 13) / 100;
            f.lift = (push * 5 + pulse(turnAge + 23, 99, end - turn + 23) * apex) / 100;
            f.trail = max(push, release);
        } else if m == duel::SWEEP {
            let slide = pulse(age, 68, end);
            f.forward = slide * 11 / 100;
            f.lift = -slide * 3 / 100;
            f.trail = slide / 2;
        } else if m == duel::AIR_STRIKE {
            let shift = choreography::flow(n, m, a.streak, age, contact(m), end, a.linked);
            f = Flow { shift.forward, shift.lift, shift.trail };
        } else if duel::running_attack(m) {
            let high = m == duel::DASH_STRIKE;
            let drive = pulse(age, if high { 94 } else { 81 }, end);
            f.forward = drive * (if high { 25 } else { 20 }) / 100;
            f.lift = if high { (pulse(age, 83, 182) * 17 - pulse(age - 130, 44, 90) * 4) / 100 }
                else { -pulse(age, 72, end) * 9 / 100 };
            f.trail = drive;
        } else if m == projectile::CAST {
            let drive = pulse(age, 65, end);
            f.forward = drive * 5 / 100;
            f.trail = drive / 4;
        }
    } else if a.last == duel::CROUCH {
        f.forward = -pulse(now - a.step, 57, 160) * 3 / 100;
    } else if a.last == 4 {
        let brace = pulse(now - a.step, 58, 180);
        let recoil = if a.guardFace != 0 { pulse(now - a.impact, 34, 148) } else { 0 };
        f.forward = (brace * 4 - recoil * 7) / 100;
    } else if agility::active(a.last) {
        let t = now - a.step;
        if a.last == agility::DODGE {
            let dodge = pulse(t, 76, 284);
            f.forward = -dodge * 5 / 100;
            f.lift = dodge * 7 / 100;
            f.trail = dodge;
        } else if a.last == agility::POUNCE {
            let leap = pulse(t, 92, 388);
            f.forward = leap * 13 / 100; f.trail = leap;
        }
    } else if advance::active(a.last) {
        let elapsed = now - a.step;
        let drive = pulse(elapsed, 55, 151);
        f.lift = drive * (if a.last == advance::REPEAT { 15 } else { 9 }) / 100;
        f.forward = drive * 9 / 100;
        f.trail = drive;
    } else if a.air == 0 && (a.last == 1 || a.last == duel::RUN) {
        let running = a.last == duel::RUN;
        let period = if running { 166 } else { 248 };
        let elapsed = now - a.step;
        let step = pulse(elapsed % period, period / 2, period);
        f.lift = if running { step * stride / 100 } else { 0 };
        if running {
            f.forward = step * 4 / 100;
            f.trail = (32 + step / 4) * ease(elapsed, 56) / 100;
        }
    }
    // A damped step after contact moves the whole character by a few
    // pixels. The sprite remains rigid, including the line through both hands.
    if age >= 0 && age < end && a.hold.duration > 0 && sequence::basic(m) {
        let t = age - contact(m);
        f.forward += (-pulse(t, 19, 49) * 3 + pulse(t - 47, 27, 84) * 2) / 100;
    }
    let left = 100 - ease(now - a.changed, 64);
    f.forward = duel::clamp(f.forward + a.carry.forward * left / 100, -10, 26);
    f.lift = duel::clamp(f.lift + a.carry.lift * left / 100, -10, 46);
    f.trail = duel::clamp(f.trail + a.carry.trail * left / 100, 0, 100);
    return f;
}

fn flow(a: const Track&, n: i64, now: i64) -> Flow {
    var f = body(a, n, now);
    // Landing is independent of buffered attacks. The previous jump height
    // is interpolated for 50 ms after touchdown, then the knees settle.
    if a.air == 0 { f.lift = max(-10, f.lift - pulse(now - a.landed - 26, 42, 129) * 4 / 100); }
    return f;
}

// Anticipation, first contact, transition, release and recovery.
// The order is cosmetic. Only the domain can confirm a hit or finisher.
let flourish: i64[5][40] = [
    [8, 2, 9, 11, 3], [4, 2, 9, 2, 5], [1, 11, 9, 2, 3], [8, 2, 3, 11, 5], [8, 11, 1, 2, 3],
    [1, 2, 9, 8, 5], [8, 2, 1, 3, 8], [4, 3, 9, 11, 3], [1, 3, 9, 2, 8], [8, 2, 9, 11, 8],
    [4, 2, 9, 11, 3], [8, 11, 6, 10, 3], [1, 2, 9, 11, 3], [3, 2, 9, 3, 5], [5, 2, 1, 2, 3],
    [8, 2, 9, 1, 8], [1, 2, 8, 3, 5], [4, 2, 3, 2, 8], [1, 3, 9, 11, 5], [8, 11, 9, 2, 3],
    [8, 2, 1, 11, 3], [1, 3, 9, 2, 5], [3, 2, 9, 11, 5], [5, 11, 1, 2, 8], [8, 3, 1, 2, 5],
    [1, 2, 9, 3, 8], [8, 2, 3, 11, 8], [4, 2, 9, 3, 8], [8, 2, 9, 3, 5], [1, 11, 6, 10, 8],
    [4, 2, 9, 11, 8], [8, 2, 1, 3, 5], [8, 2, 3, 2, 5], [3, 11, 9, 2, 5], [5, 2, 9, 3, 8],
    [8, 2, 9, 1, 3], [8, 11, 1, 3, 8], [4, 2, 5, 2, 3], [4, 11, 9, 2, 8], [1, 11, 9, 3, 8],
];

fn pose(a: const Track&, n: i64, now: i64) -> i64 {
    let age = now - a.at;
    let m = a.move;
    if a.last == 5 { return 7; }
    if a.last == duel::CROUCH { return 3; }
    if a.last == 4 || a.last == duel::CHARGING { return 8; }
    if a.last == duel::BURSTING { return 1; }
    if age < span(a) {
        if m == projectile::CAST {
            if age < 50 { return 1; }
            if age < 154 { return 2; }
            return 8;
        }
        if spin::active(m) { return if age < 32 { 9 } else { 2 }; }
        if m == technique::LAUNCH {
            if age < 28 { return 3; }
            if age < 102 { return 11; }
            return if age < 164 { 10 } else { 6 };
        }
        if m == technique::SLAM {
            if age < 36 { return 1; }
            if age < 117 { return 10; }
            if age < 205 { return 3; }
            return 8;
        }
        if technique::active(m) {
            return choreography::pose(n, m, a.series, age, contact(m), false);
        }
        if m == 3 {
            let frames = flourish[n];
            let hold = duel::skill(n).damage * 2;
            if age < 32 { return frames[0]; }
            // Cel 9 faces away. Pass through it for two 60 Hz frames
            // between strikes, never park there on a recovery.
            let trim = if frames[2] == 9 { 22 } else { 0 };
            if age < 141 + hold + trim { return frames[1]; }
            if age < 218 + hold - trim { return frames[2]; }
            if age < 360 + hold + (a.cast_time - 650) / 3 { return frames[3]; }
            if age < 495 + hold + (a.cast_time - 650) * 2 / 3 { return frames[4]; }
            return 8;
        }
        if m == duel::SWEEP { return if age < 31 { 2 } else { 3 }; }
        if m == duel::AIR_STRIKE { return choreography::pose(n, m, a.streak, age, contact(m), false); }
        if sequence::basic(m) {
            let base = choreography::pose(n, m, a.series, age, contact(m), false);
            return choreography::link(n, m, a.streak, age - contact(m), false, base);
        }
        if duel::running_attack(m) {
            let high = m == duel::DASH_STRIKE;
            if age < contact(m) { return if high { 5 } else { 4 }; }
            // Remain extended across all three contact checks. The next
            // queued attack can bridge from this pose or its recovery.
            if age < 150 { return if high { 2 } else { 3 }; }
            if age < 186 { return if high { 6 } else { 4 }; }
            return 0;
        }
        return 0;
    }
    let walk = now - a.step;
    if a.last == agility::DODGE { return if walk < 40 { 8 } else if walk < 93 { 9 } else if walk < 187 { 5 } else if walk < 245 { 3 } else { 8 }; }
    if a.last == agility::ROLL { return if walk < 360 { 3 } else { 8 }; }
    if a.last == agility::POUNCE { return if walk < 50 { 3 } else if walk < 128 { 4 } else if walk < 300 { 6 } else if walk < 464 { 10 } else { 5 }; }
    if a.air > 0 { return 6; }
    if advance::active(a.last) {
        let elapsed = now - a.step;
        if elapsed < 33 { return 3; }
        if elapsed < 96 { return if a.last == advance::REPEAT { 6 } else { 4 }; }
        return 5;
    }
    if now - a.turn < 46 { return 9; }
    if a.last == 1 || a.last == duel::RUN {
        let interval = if a.last == 1 { 124 } else { 83 };
        return 4 + (now - a.step) / interval % 2;
    }
    return 0;
}

fn local(a: const Track&, now: i64) -> i64 { return timing::local(a.hold, now); }

fn contact(mode: i64) -> i64 {
    if mode == duel::FORM || mode == 6 || mode == technique::SLAM { return 36; }
    if mode == 3 || spin::active(mode) { return 32; }
    if mode == duel::SWEEP { return 31; }
    if mode == duel::AIR_STRIKE || mode == technique::LAUNCH { return 28; }
    return 22;
}

// Pair both samples only after receiving a complete authoritative tick.
// A hit has a fixed position, even after the defender travels away.
fn synchronize(pair: Track[:], now: i64) {
    for i in 2 {
        let m = pair[i].last;
        let launch = m == technique::LAUNCH && pair[i].launch_time == technique::PENG * 50;
        let drive = m == technique::FIRST && pair[i].pursuit_time == technique::CRANE * 50;
        let target = 1 - i;
        if (!launch && !drive) || pair[i].lock <= 0 || pair[target].last != 5 || pair[target].stun <= 0 { continue; }
        if drive && (pair[i].lock > technique::CRANE - technique::RELEASE || pair[target].stun != pair[i].lock + 2) { continue; }
        if launch && pair[i].streak == 0 { continue; }
        let elapsed = span(pair[i]) - pair[i].lock * 50;
        pair[target].reaction = m;
        pair[target].reaction_at = now - elapsed;
        if launch && pair[i].air > 0 && pair[target].air > 0 {
            pair[i].height = zhao::height(elapsed, false);
            pair[target].height = zhao::height(elapsed, true);
        }
    }
    for i in 2 {
        if pair[i].hit != now { continue; }
        let other = 1 - i;
        let mode = pair[other].move;
        let point = pair[i].x + pair[i].knock;
        let sign = if point < pair[other].x { -1 } else { 1 };
        if mode == technique::FIRST && pair[other].pursuit_time == technique::CRANE * 50 && pair[other].lock == technique::CRANE - technique::RELEASE && pair[i].last == 5 {
            pair[other].effect = affinity::cast(10, mode, now, pair[other].x, pair[i].impactY, pair[other].face);
            pair[other].effect.x = point;
        }
        let delay = if pair[other].at == now { contact(mode) } else { 0 };
        if pair[other].at == now && pair[other].effect.at == now + delay {
            pair[other].effect.x = point;
            pair[other].effect.ground = pair[i].impactY + pair[i].dropHeight;
            if pair[i].parry == now { pair[other].effect.power = 0; }
        }
        let follow = pair[other].linked && mode != 3;
        let hold = if pair[i].weight == 0 { 15 } else { if pair[i].weight >= 12 { if follow { 28 } else { 48 } } else { if follow { 13 } else { 21 } } };
        let stop = timing::Hold { at: now + delay, duration: hold };
        pair[i].impact = stop.at;
        if pair[i].parry == now { pair[i].parry = stop.at; }
        // Keep the flash on the receiving torso as the runner closes in.
        pair[i].impactX = if duel::running_attack(mode) { point + sign * 8 } else { point - sign * 21 };
        let low = mode == duel::RUSH || mode == duel::SWEEP || (sequence::basic(mode) && pair[other].form == 0);
        pair[i].impactY -= if mode == duel::RUSH { 23 } else if low { 46 } else { 91 };
        pair[i].side = sign;

        if pair[other].burst == now && pair[i].loss == 0 && pair[i].last == 5 {
            pair[i].weight = 13;
        }
        pair[i].hold = stop;
        if pair[other].at == now || (duel::running_attack(mode) && now - pair[other].at <= 100) {
            pair[other].hold = stop;
            pair[other].coast = duel::clamp(duel::distance(point - pair[other].x) - 119, 0, 26);
        }
    }
}

fn offset(a: const Track&, now: i64) -> i64 {
    if a.last != 5 { return 0; }
    let age = now - a.impact - a.hold.duration;
    let span = if duel::distance(a.knock) > 24 { 142 } else { 72 };
    let left = 100 - ease(age, span);
    return a.knock * left / 100;
}

fn fall(a: const Track&, ms: i64) -> i64 {
    return timing::resume(ms, a.impact - a.hit + a.hold.duration, 400);
}

fn shake(pair: const Track[:], now: i64) -> i64 {
    var shift: i64 = 0;
    for a in pair {
        let age = now - a.impact;
        let span = if a.weight > 10 { 107 } else { 56 };
        if age >= 0 && age < span && a.weight > 0 {
            let size = if a.weight > 10 { 6 } else { 3 };
            shift += a.side * (1 - 2 * (age / 17 % 2)) * size * (span - age) / span;
        }
    }
    return duel::clamp(shift, -6, 6);
}
