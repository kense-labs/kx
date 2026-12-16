// Render the actual desktop view with fixed fixtures at gameplay resolution.
// This runs without spawning a match or opening a visible window.
import games.arena.application.snapshot;
import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.footwork;
import games.arena.domain.advance;
import games.arena.domain.agility;
import games.arena.domain.projectile;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.interfaces.room;
import games.arena.interfaces.wire;
import gfx;
import ui;
import games.arena.domain.duel;
import games.arena.presentation.screen;
import games.arena.presentation.stride;
import games.arena.presentation.signature;
import games.arena.presentation.gait;
import games.arena.presentation.walking;
import games.arena.presentation.catalog;
import games.arena.presentation.regalia;
import games.arena.presentation.motion;

fn main() {
    assert(gfx::open_headless(1440, 1080, 0));
    defer gfx::close();
    screen::init();
    mirror_checks();
    gait_checks();
    let c = screen::c;
    assert(ui::set_scale(c, 1.5));
    var s: i64[match_state::PACKET] = [0; match_state::PACKET];
    s[0] = 1; s[1] = 2; s[8] = 1; s[match_state::CONTROLLER] = 1; s[match_state::STATUS] = 1; s[match_state::status(1)] = 2;
    var tracks: motion::Track[2] = [motion::Track { .. }; 2];
    for frame in 4 + duel::STAGES + 3 + 40 + 6 + 28 + 3 + 4 + 3 + 24 + 10 + 7 + 2 + 4 + 3 + 4 + 3 {
        assert(gfx::frame());
        ui::input_begin(c); ui::input_end(c);
        assert(ui::begin(c, "arena", screen::bounds(-5, -5, 970, 730), ui::WINDOW_NO_SCROLLBAR));
        if frame >= 151 { replay_battle(67, [130, 1080, 1630][frame - 151]); } else if frame >= 147 { replay_battle(frame); } else if frame == 146 { strides(); }
        else if frame == 145 { contacts(); }
        else if frame == 144 { replay_battle(frame); }
        else if frame >= 140 { defense(frame - 140); }
        else if frame >= 138 { comparison(frame - 138); }
        else if frame >= 131 {
            let hero = [6, 7, 15, 25, 22, 5, 10][frame - 131];
            let xy: i64[4] = [322, 560, 538, 560];
            for i in s.len { s[i] = 0; }
            s[0] = 1; s[1] = 2; s[8] = 1; s[4] = 1180; s[3] = 0; s[match_state::status(0)] = 1; s[match_state::status(1)] = 2;
            for i in 2 {
                let k = match_state::actor(i);
                s[k] = xy[i * 2]; s[k + 1] = 420; s[k + 2] = duel::MAX_HP;
                s[k + 8] = if i == 0 { hero } else { 17 };
                s[k + 6] = if i == 0 { 3 } else { 5 };
                let _ = motion::sample(tracks[i], s[k..k + match_state::WIDTH], 1000, true, if i == 0 { 1 } else { -1 });
            }
            assert(tracks[0].effect.kind == frame - 131);
            screen::battle(s, tracks, xy, 1390, 50, 0, hero, 0, false);
        } else if frame == 96 { screen::select(s, 30, 0, false, 1100); }
        else if frame < 4 {
            s[9] = (frame * 10 + 13) % 40;
            screen::select(s, frame * 10 + 2, frame, false, 1000);
        } else if frame == 10 {
            screen::wait_room("192.168.1.100");
        } else if frame == 11 {
            screen::start(0, "", false, false);
            screen::guide(12, 1);
        } else if frame >= 82 {
            replay_battle(frame);
        } else if frame >= 74 {
            approach(frame);
        } else if frame >= 59 {
            replay_battle(frame);
        } else if frame >= 53 {
            // Walk through charge, activation, impact, landing and recovery.
            // No supplies may be rendered in this two-seat fixture.
            for i in s.len { s[i] = 0; }
            s[0] = 1; s[1] = 2; s[3] = 3; s[8] = 1; s[match_state::TICK] = 120;
            s[match_state::STATUS] = 1; s[match_state::status(1)] = 2;
            s[match_state::ITEMS] = 1; s[match_state::ITEMS + 2] = 480; s[match_state::ITEMS + 3] = 425;
            let xy: i64[4] = [349, 555, 560, 558];
            let attacking = frame == 55;
            s[match_state::LEFT] = xy[0]; s[match_state::LEFT + 1] = 416; s[match_state::LEFT + 2] = duel::MAX_HP * 94 / 100; s[match_state::LEFT + 3] = if frame == 53 { 89 } else { 12 };
            s[match_state::LEFT + 8] = 25; s[match_state::LEFT + 6] = if frame == 53 { duel::CHARGING } else { if frame == 54 { duel::BURSTING } else { if attacking { 3 } else { 0 } } };
            if frame == 54 { s[match_state::STATUS + 1] = 98; }
            if attacking { s[match_state::LEFT + 14] = 4; s[match_state::LEFT + 15] = 17; s[match_state::LEFT + 17] = 14; }
            s[match_state::RIGHT] = xy[2]; s[match_state::RIGHT + 1] = 419; s[match_state::RIGHT + 2] = duel::MAX_HP * (if frame < 55 { 92 } else { 48 }) / 100; s[match_state::RIGHT + 3] = 43;
            s[match_state::RIGHT + 8] = 10; s[match_state::RIGHT + 6] = if frame < 55 { 4 } else { if frame == 58 { 0 } else { 5 } };
            if frame >= 55 && frame <= 57 { s[match_state::status(1) + 2] = [16, 6, 2][frame - 55]; }
            if frame == 58 { s[match_state::status(1) + 3] = 5; }
            for i in 2 {
                let k = match_state::actor(i);
                let _ = motion::sample(tracks[i], s[k..k + match_state::WIDTH], 1000, true, if i == 0 { 1 } else { -1 });
            }
            screen::battle(s, tracks, xy, 1140, 39, 0, if attacking { 25 } else { -1 }, 0, attacking);
        } else {
            let preview = frame < 10;
            s[3] = if preview { frame - 4 } else { frame % duel::STAGES };
            s[1] = if frame == 9 { 1 } else { 2 }; s[4] = 1350;
            s[match_state::TICK] = if frame == 8 { 1003 } else { 28 };

            let n = if frame == 12 { 10 } else { if preview { frame * 3 } else { frame - 13 } };
            let rival = if frame == 12 { 12 } else { (n + 17) % 40 };
            let x = if preview { 251 } else { 370 };
            let xy: i64[4] = [x, 553, if preview { 699 } else { 545 }, 566];
            for side in 2 {
                let k = match_state::actor(side);
                s[k] = xy[side * 2]; s[k + 1] = 420;
                s[k + 2] = if side == 1 { duel::MAX_HP * 68 / 100 } else { duel::MAX_HP };
                s[k + 3] = 56; s[k + 8] = if side == 0 { n } else { rival };
                s[k + 6] = if preview || frame == 12 { 0 } else { if side == 0 { 3 } else { 5 } };
                s[k + 14] = if s[k + 6] == 3 { 4 } else { 0 };
                s[k + 15] = s[k + 14] * 3; s[k + 17] = s[k + 15];
                let _ = motion::sample(tracks[side], s[k..k + match_state::WIDTH], 1000, true, if side == 0 { 1 } else { -1 });
            }
            screen::battle(s, tracks, xy, 1120, 50, 0, if frame > 12 { n } else { -1 }, 0, frame > 12);
        }
        ui::end(c);
        gfx::begin_screen(float4 { 0.0, 0.0, 0.0, 1.0 }); gfx::end_pass();
        ui::render(c); ui::clear(c);
        assert(gfx::screenshot(str("../../build/view-", frame, ".png")));
    }
    print("ok rendered 40 finishers, 6 arenas, selection, room, controls, charge, burst, guard, recovery, six-hit replay, five spins, ranged attacks, quick steps, light string, signature form, running strikes and slides, perfect guard, three scholars, burst wave, knockback 24 martial poses, evasions, rolls, leaps, seven elements, stance comparisons, crouch, weapon guards, signature contacts and eight gait phases");
}

fn simulate(state: const i64[:], frame: input::Frame, result: i64[>..]&) -> bool {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(app::plugin(a, 1, combat::install) && app::compile_schedule(a));
    match_state::restore(w, state);
    combat::step(a, w, r, frame.left, frame.right);
    match_state::capture(w, result);
    return true;
}

// Frames 59–66 follow Zhao Yun from launch through the sixth hit and landing.
// Frames 67 and 68 capture Gan Ning's drive and Lü Bu's slam.
fn replay_battle(frame: i64, crane: i64 = -1) {
    let dash = frame == 144;
    let sliding = frame >= 87 && frame <= 89 || dash;
    let parry = frame == 90;
    let court = frame >= 91 && frame <= 93;
    let wave = frame == 94;
    let shove = frame == 95;
    let agility_test = frame >= 121 && frame < 131;
    let release = frame >= 147;
    let combo = frame >= 97 && frame <= 120 || release;
    let member = if release { [10, 12, 30, 25][frame - 147] } else if combo { [30, 17, 10, 12, 16, 14][(frame - 97) / 4] } else { 30 };
    let beat = if release { 3 } else if combo { (frame - 97) % 4 } else { 0 };
    var strike: i64 = 0;
    for step in beat { strike += footwork::interval(member, step, false, true); }
    let series = frame >= 82 && frame < 87;
    let age = if crane >= 0 { crane } else if agility_test { [52, 123, 213, 43, 106, 171, 253, 312, 140, 270][frame - 121] } else if combo { strike * 50 + (if release { 159 } else { 62 }) } else if wave || shove { 156 } else if parry { 97 } else if court { 66 } else if dash { 86 } else if sliding { [86, 91, 98][frame - 87] } else if series { [49, 248, 457, 648, 485][frame - 82] } else { [8, 147, 840, 2016, 2613, 3053, 3226, 3540, 78, 94, 52, 107, 193, 207, 260][frame - 59] };
    let hero = if crane >= 0 { 10 } else if agility_test { if frame < 124 { 12 } else if frame >= 129 { 10 } else { 30 } } else if dash { 10 } else if frame >= 94 { member } else if parry { 10 } else if court { [5, 15, 35][frame - 91] } else if sliding { [10, 0, 23][frame - 87] } else if series { 10 } else { if frame > 68 { [16, 10, 12, 11, 17][frame - 69] } else { if frame == 67 { 22 } else { if frame == 68 { 30 } else { 10 } } } };
    let stage = if frame == 67 { 3 } else { if frame == 68 { 0 } else { 2 } };
    let opener = if agility_test { agility::BUTTON | (if frame < 124 { 0 } else if frame >= 129 { 4 } else { 1 }) } else if wave { duel::BURST } else if shove { 512 } else if combo { 16 } else if parry || court { 16 } else if sliding { duel::DASH | 2 | (if dash { 16 } else if frame == 88 { 512 } else { 8 | 16 }) } else if frame > 68 { spin::BUTTON } else { if frame == 67 { technique::DRIVE } else { if frame == 68 { technique::REVERSE } else { technique::RISE } } };
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, hero, stage, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 2, stage, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, hero, stage, true, 0, 0) == 1);
    if crane >= 0 { m.state[match_state::extra(0) + 1] = duel::BURST_TICKS; }
    if wave { m.state[match_state::fighter(0) + 3] = 100; }
    var tracks: motion::Track[2] = [motion::Track { .. }; 2];
    var pos:    i64[4]           = [0; 4];
    var previous = pos;
    var s:      i64[>..] = [];
    var packet: u8[>..]  = [];
    // Both fighters run in from their normal spawn points. Key-down events
    // enter the real host queue, one per tick, starting at 2350 ms.
    for tick in 8 + age / 50 {
        let moved = 2000 + tick * 50;
        let seq = 10 + tick * 2;
        let running = tick > 0 && tick < 7;
        let tap = tick == 7 || (combo && tick > 7 && tick <= 7 + beat) || (frame < 67 && tick >= 7 + technique::PENG && tick <= 11 + technique::PENG) || (series && tick >= 8 && tick <= (if frame == 86 { 9 } else { 10 }));
        let action = if series { if frame == 86 && tick == 9 { 512 } else { 16 } } else { if tick == 7 { opener } else { 16 } };
        let keys = if tap { action } else { if running { duel::DASH | 2 } else { 0 } };
        assert(competition::submit(m, 1, seq, if tap { 5 } else { 0 }, hero, stage, false, keys, moved) == 1);
        assert(competition::submit(m, 2, seq, 0, 2, stage, false, if running { duel::DASH | 1 } else { if parry { 128 } else { 0 } }, moved) == 2);
        assert(competition::advance(m, moved, simulate));
        packet.clear();
        s.clear();
        assert(room::sync(m, str("1,", seq + 1, ",0,", hero, ",", stage, ",0,0"), moved, packet, true));
        assert(wire::numbers(packet, s) && s.len == match_state::PACKET && s[match_state::TICK] == tick + 1);
        previous = pos;
        for side in 2 {
            let k = match_state::actor(side);
            let i = side * 2;
            pos[i] = s[k]; pos[i + 1] = s[k + 1] * 4 / 3;
            if tick == 0 || s[k + 6] == 5 || duel::distance(pos[i] - previous[i]) > 60 {
                previous[i] = pos[i]; previous[i + 1] = pos[i + 1];
            }
            let face = if s[match_state::status(side)] == 1 { 1 } else { -1 };
            let _ = motion::sample(tracks[side], s[k..k + match_state::WIDTH], moved, tick == 0, face);
        }
        if tick > 0 { motion::synchronize(tracks, moved); }
    }
    let a = match_state::LEFT;
    let b = match_state::RIGHT;
    assert(s[a + 8] == hero);
    if agility_test {
        assert(s[b + 2] == duel::MAX_HP && s[a + 6] == agility::action(opener));
    } else if wave {
        assert(s[b + 2] == duel::MAX_HP && tracks[0].burst == 2350 && tracks[1].knock == -duel::BURST_PUSH);
    } else if parry { assert(s[b + 2] == duel::MAX_HP && tracks[1].parry > 2350); }
    else if crane >= 0 && crane < technique::RELEASE * 50 { assert(s[b + 2] == duel::MAX_HP); }
    else { assert(s[b + 2] < duel::MAX_HP); }
    if combo { assert(s[a + 14] == beat + 1 && tracks[0].at == 2350 + strike * 50); }
    if release { assert(motion::closing(tracks[0]) && tracks[0].effect.power == 2); }
    if shove { assert(tracks[1].knock == -20); }
    if frame <= 63 { assert(s[a + 7] > 0 && s[b + 7] > 0); }
    if frame >= 64 && frame <= 66 { assert(s[a + 14] == 6 && s[match_state::status(1) + 2] > 0); }
    if frame == 66 { assert(s[a + 7] == 0 && s[b + 7] == 0); }
    if sliding { assert(s[a + 6] == (if dash { duel::DASH_STRIKE } else { duel::RUSH }) && s[a + 14] == 1 && tracks[0].at == 2350); }
    if frame > 68 && frame < 74 { assert(spin::active(s[a + 6])); }
    if series {
        assert(s[a + 14] == [1, 2, 3, 4, 3][frame - 82]);
        if frame == 86 { assert(s[a + 6] == duel::FORM); }
    }
    if crane >= 0 {
        assert(motion::span(tracks[0]) == 2200 && s[a + 4] == 44 - crane / 50);
        let landed = crane >= technique::RELEASE * 50;
        assert(s[a + 14] == (if landed { 1 } else { 0 }) && (s[b + 9] > 0) == landed);
    }
    if frame >= 59 && frame <= 62 { assert(motion::span(tracks[0]) == 2400 && s[a + 4] == 48 - age / 50); }
    if frame == 67 { assert(s[a + 6] == technique::FIRST); }
    if frame == 68 { assert(s[a + 6] == technique::SLAM); }
    let now = 2350 + age;
    let t = age % 50;
    var xy = pos;
    for j in 4 { xy[j] = previous[j] + (pos[j] - previous[j]) * t / 50; }
    for side in 2 { xy[side * 2] += motion::offset(tracks[side], now); }
    screen::battle(s, tracks, xy, now, t, motion::shake(tracks, now), -1, 0, false);
}

// Captures 74..78 are travelling attacks. 79..81 cover two quick steps and a rush.
fn approach(frame: i64) {
    let n = if frame < 79 { frame - 74 + 10 } else { 17 };
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, n, 3, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 2, 3, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, n, 3, true, 0, 0) == 1);
    var tracks: motion::Track[2] = [motion::Track { .. }; 2];
    var pos:    i64[4]           = [0; 4];
    var prev = pos;
    var s:      i64[>..] = [];
    var packet: u8[>..]  = [];
    let count = if frame < 79 { 6 } else { [2, 5, 8][frame - 79] };
    for tick in count + 1 {
        let now = 2000 + tick * 50;
        if tick == 1 {
            if frame < 79 { competition::enqueue(m.first, projectile::BUTTON, tick); }
            else { for key in [advance::BUTTON, advance::BUTTON, 16] { competition::enqueue(m.first, key, tick); } }
        }
        assert(competition::advance(m, now, simulate));
        s.clear(); packet.clear();
        assert(room::sync(m, str("1,", 10 + tick, ",0,", n, ",3,0,0"), now, packet, true));
        assert(wire::numbers(packet, s));
        prev = pos;
        for i in 2 {
            let k = match_state::actor(i);
            pos[i * 2] = s[k]; pos[i * 2 + 1] = s[k + 1] * 4 / 3;
            if s[k + 6] == 5 { prev[2 * i] = pos[2 * i]; }
            let _ = motion::sample(tracks[i], s[k..k + match_state::WIDTH], now, tick == 0, if i == 0 { 1 } else { -1 });
        }
        if tick > 0 { motion::synchronize(tracks, now); }
    }
    if frame < 79 { assert(s[match_state::shot(0) + 2] == 1); }
    else { assert(s[match_state::LEFT + 6] == [advance::STEP, advance::REPEAT, duel::RUSH][frame - 79]); }
    let now = 2000 + count * 50 + 25;
    var xy = pos;
    for i in 4 { xy[i] = (prev[i] + pos[i]) / 2; }
    for i in 2 { xy[2 * i] += motion::offset(tracks[i], now); }
    screen::battle(s, tracks, xy, now, 25, motion::shake(tracks, now), -1, 0, false);
}

// Verify the composited pixels at both scales, including the reflected
// cells. This also catches a missing right-facing sheet during upload.
fn mirror_checks() {
    var pixels: u8[>..] = [];
    pixels.resize(4096 * 416 * 4, 0);
    for id in 6 {
        for row in 4 {
            let slot = stride::accentRows[id];
            let sheet = if row < 3 { stride::sheets[id] } else { stride::accents[slot / 2] };
            let unit = if row < 3 { stride::scaleUnits[id] } else { stride::accentUnits[id] };
            let top = if row < 3 { row } else { slot % 2 };
            let region = gfx::Region { x: 0, y: (top * 416) as i32, w: 4096, h: 416, d: 1 };
            assert(gfx::read_texture(sheet, region, pixels));
            for col in 4 {
                let a = regalia::placement(id, row * 4 + col, unit);
                var visible: i64 = 0;
                for step in 1..20 {
                    let x = col * 512 + ((a.x + a.dx * a.extent * step / 20) as! i64);
                    let y = (a.y + a.dy * a.extent * step / 20) as! i64;
                    let p = (4096 * y + x) * 4;
                    let q = (4096 * y + 4095 - x) * 4;
                    for ch in 4 { assert(pixels[p + ch] == pixels[q + ch]); }
                    if pixels[p + 3] > 128 { visible += 1; }
                }
                assert(visible >= 15);
            }
        }
    }
}

// Both columns have identical camera depth, height and facing.
fn comparison(page: i64) {
    screen::box(0, 0, 960, 720, ui::rgb(24, 28, 40));
    screen::label(260, 16, "准备", screen::gold, 1);
    screen::label(711, 16, "出招", screen::gold, 1);
    for row in 3 {
        let i = 3 * page + row;
        let n = [10, 12, 30, 16, 14, 17][i];
        let foot = 224 + row * 235;
        screen::box(32, foot + 2, 896, 1, ui::rgb(89, 84, 74));
        screen::label(46, foot - 106, catalog::name[n], screen::white);
        let dir = if page == 0 { 1 } else { -1 };
        let white = ui::rgb(255, 255, 255);
        for side in 2 {
            let pose = if side == 0 { 12 } else { [14, 25, 27, 23, 25, 25][i] };
            screen::figure(n, 260 + 451 * side - dir * 46, foot, 139, dir, pose, white);
        }
    }
}

// Use the same queue, simulation and exposure as regular play.
fn defense(page: i64) {
    let a = [10, 30, 12, 17][page];
    let b = [12, 10, 30, 16][page];
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, a, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, b, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, a, 0, true, 0, 0) == 1);
    var pair:  motion::Track[2] = [motion::Track { .. }; 2];
    var state: i64[>..]         = [];
    var pkt:   u8[>..]          = [];
    var xy:    i64[4]           = [0; 4];
    let strike = page >= 2;
    for tick in 8 {
        let run = strike && tick > 0 && tick < 7;
        let fire = strike && tick == 7;
        let now = 2000 + 50 * tick;
        let seq = 10 + tick * 2;
        let first = if run { duel::DASH | 2 } else if fire { 16 } else if page == 0 { duel::CROUCH_KEYS } else { 128 };
        let second = if run { duel::DASH | 1 } else if page == 1 { duel::CROUCH_KEYS } else { 128 };
        assert(competition::submit(m, 1, seq, if fire { 5 } else { 0 }, a, 0, false, first, now) == 1);
        assert(competition::submit(m, 2, seq, 0, b, 0, false, second, now) == 2);
        assert(competition::advance(m, now, simulate));
        pkt.clear(); state.clear();
        assert(room::sync(m, str("1,", seq + 1, ",0,", a, ",0,0,0"), now, pkt, true));
        assert(wire::numbers(pkt, state));
        for i in 2 {
            let k = match_state::actor(i);
            let _ = motion::sample(pair[i], state[k..k + match_state::WIDTH], now, tick == 0, if i == 0 { 1 } else { -1 });
            xy[i * 2] = state[k]; xy[i * 2 + 1] = state[k + 1] * 4 / 3;
        }
        if tick > 0 { motion::synchronize(pair, now); }
    }
    if strike { assert(pair[1].guardFace == -1 && pair[1].parry > 2350); }
    else { assert(pair[page].last == duel::CROUCH && pair[1 - page].last == 4); }
    screen::battle(state, pair, xy, if strike { 2411 } else { 2390 }, 50, 0, -1, 0, false);
}

fn contacts() {
    screen::box(0, 0, 960, 720, ui::rgb(24, 28, 40));
    for i in 9 {
        let n = [0, 3, 11, 20, 24, 25, 28, 32, 35][i];
        let x = i % 3 * 320 + 160;
        let y = i / 3 * 240 + 195;
        let dir = if i % 3 == 2 { -1 } else { 1 };
        signature::draw(screen::c, n, x - dir * 19, y, 164, dir, screen::white);
        screen::label(x, y + 7, catalog::name[n], screen::gold);
    }
}
fn strides() {
    screen::box(0, 0, 960, 720, ui::rgb(24, 28, 40));
    for n in [10, 20] {
        let run = n == 10;
        let dir = if run { 1 } else { -1 };
        for i in 8 {
            let x = 120 + (i % 4) * 240;
            let y = 167 + (i / 4) * 177 + (if run { 0 } else { 360 });
            let age = i * (if run { 332 } else { 496 }) / 8 + 1;
            screen::box(x - 112, y + 2, 224, 1, ui::rgb(89, 84, 74));
            gait::draw(screen::c, n, x - dir * 14, y, 113, dir, run, age, screen::white);
        }
    }
}

// Read back the contact band at both footfalls. Compare both sides of
// the hips independently so a fixed rear boot cannot pass this check.
fn gait_checks() {
    for i in 4 {
        let planted = walking::step(i, 38);
        let free = walking::step(i + 4, 38);
        assert(planted.ankle == 38 - i * 19 && planted.lift == 0 && free.lift > 0);
        assert((planted.ankle > free.ankle) == (i < 2));
    }
    for n in 40 {
        let wide = stride::slot(n) >= 0;
        assert(signature::has(n) != wide);
        let w = if wide { 512 } else { 344 };
        let h = if wide { 416 } else { 264 };
        let pitch = w * 8;
        for run in 2 {
            let tx = gait::bake(n, run == 1);
            let leg = gait::roots[n][3 * run];
            var first:  u8[>..] = [];
            var second: u8[>..] = [];
            first.resize(pitch * 46 * 4, 0);
            second.resize(pitch * 46 * 4, 0);
            let r = gfx::Region { x: 0, y: (h - 46) as i32, w: pitch as i32, h: 46, d: 1 };
            var other = r; other.y += (h * (if run == 0 { walking::samples } else { 1 })) as i32;
            assert(gfx::read_texture(tx, r, first) && gfx::read_texture(tx, other, second));
            if run == 0 {
                var band = r;
                let bottom = gait::roots[n][2] - h + 46;
                for row in 2 * walking::samples {
                    band.y = (h * (row + 1) - 46) as i32;
                    var pixels: u8[>..] = [];
                    pixels.resize(first.len, 0);
                    assert(gfx::read_texture(tx, band, pixels));
                    for col in 4 {
                        let support = walking::phase((row * 4 + col) % (4 * walking::samples), walking::reach(n, wide));
                        for depth in 0..min(36, walking::marks[n][2]) {
                            let joint = support.ankle + (support.knee - support.ankle) * depth / walking::marks[n][2];
                            let center = (bottom - depth) * pitch + col * w + leg + joint;
                            var coverage: i64 = 0;
                            for dx in -16..24 { if pixels[(center + dx) * 4 + 3] > 100 { coverage += 1; } }
                            if coverage < 3 { print("gait gap ", n, " ", row, " ", col, " ", depth); }
                            assert(coverage >= 3);
                        }
                    }
                }
            }
            gfx::release(tx);
            var changed: i64[2] = [0, 0];
            for y in 46 {
                for x in w {
                    let a = (pitch * y + x) * 4; let b = (pitch * (y + 1) - 1 - x) * 4;
                    for ch in 4 {
                        assert(first[a + ch] == first[b + ch] && second[a + ch] == second[b + ch]);
                    }
                    // The feet exchange depth at the same two locations.
                    // The near boot is illuminated, the far boot shaded.
                    if first[a + 3] != second[a + 3] || run == 0 && first[a] != second[a] { changed[if x < leg { 0 } else { 1 }] += 1; }
                }
            }
            if changed[0] < 12 || changed[1] < 12 {
                print("footfall ", n, " run ", run, " changes ", changed[0], " ", changed[1]);
            }
            assert(changed[0] >= 12 && changed[1] >= 12);
        }
    }
    print("ok 40 officers, mirrored walk and run cycles with alternating footfalls");
}
