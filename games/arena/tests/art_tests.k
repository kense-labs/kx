// Render the actual desktop view with fixed fixtures at gameplay resolution.
// This runs without spawning a match or opening a visible window.
import games.arena.application.snapshot;
import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.advance;
import games.arena.domain.projectile;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.interfaces.room;
import games.arena.interfaces.wire;
import gfx;
import ui;
import games.arena.domain.duel;
import games.arena.presentation.screen;
import games.arena.presentation.motion;

fn main() {
    assert(gfx::open_headless(1440, 1080, 0));
    defer gfx::close();
    screen::init();
    let c = screen::c;
    assert(ui::set_scale(c, 1.5));
    var s: i64[match_state::PACKET] = [0; match_state::PACKET];
    s[0] = 1; s[1] = 2; s[8] = 1; s[match_state::CONTROLLER] = 1; s[match_state::STATUS] = 1; s[match_state::status(1)] = 2;
    var tracks: motion::Track[2] = [motion::Track { .. }; 2];
    for frame in 4 + duel::STAGES + 3 + 40 + 6 + 28 + 3 {
        assert(gfx::frame());
        ui::input_begin(c); ui::input_end(c);
        assert(ui::begin(c, "arena", screen::bounds(-5, -5, 970, 730), ui::WINDOW_NO_SCROLLBAR));
        if frame < 4 {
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
            s[match_state::ITEMS] = if preview { frame % 3 + 1 } else { 0 }; s[match_state::ITEMS + 2] = 445; s[match_state::ITEMS + 3] = 464;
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
    print("ok rendered 40 finishers, 6 arenas, selection, room, controls, charge, burst, guard, recovery, six-hit replay, five spins, ranged attacks, quick steps, light string, signature form and running slides");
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
fn replay_battle(frame: i64) {
    let sliding = frame >= 87;
    let series = frame >= 82 && !sliding;
    let age = if sliding { [86, 91, 98][frame - 87] } else if series { [49, 198, 357, 498, 385][frame - 82] } else { [8, 47, 161, 266, 563, 853, 1026, 1340, 78, 94, 52, 107, 193, 207, 260][frame - 59] };
    let hero = if sliding { [10, 0, 23][frame - 87] } else if series { 10 } else { if frame > 68 { [16, 10, 12, 11, 17][frame - 69] } else { if frame == 67 { 22 } else { if frame == 68 { 30 } else { 10 } } } };
    let stage = if frame == 67 { 3 } else { if frame == 68 { 0 } else { 2 } };
    let opener = if sliding { duel::DASH | 2 | (if frame == 88 { 512 } else { 16 }) } else if frame > 68 { spin::BUTTON } else { if frame == 67 { technique::DRIVE } else { if frame == 68 { technique::REVERSE } else { technique::RISE } } };
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, hero, stage, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 2, stage, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, hero, stage, true, 0, 0) == 1);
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
        let tap = tick == 7 || (frame < 67 && tick > 7 && tick <= 12) || (series && tick >= 8 && tick <= (if frame == 86 { 9 } else { 10 }));
        let action = if series { if frame == 86 && tick == 9 { 512 } else { 16 } } else { if tick == 7 { opener } else { 16 } };
        let keys = if tap { action } else { if running { duel::DASH | 2 } else { 0 } };
        assert(competition::submit(m, 1, seq, if tap { 5 } else { 0 }, hero, stage, false, keys, moved) == 1);
        assert(competition::submit(m, 2, seq, 0, 2, stage, false, if running { duel::DASH | 1 } else { 0 }, moved) == 2);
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
    assert(s[a + 8] == hero && s[b + 2] < duel::MAX_HP);
    if frame <= 63 { assert(s[a + 7] > 0 && s[b + 7] > 0); }
    if frame >= 64 && frame <= 66 { assert(s[a + 14] == 6 && s[match_state::status(1) + 2] > 0); }
    if frame == 66 { assert(s[a + 7] == 0 && s[b + 7] == 0); }
    if sliding { assert(s[a + 6] == duel::RUSH && s[a + 14] == 1 && tracks[0].at == 2350); }
    if frame > 68 && !series && !sliding { assert(spin::active(s[a + 6])); }
    if series {
        assert(s[a + 14] == [1, 2, 3, 4, 3][frame - 82]);
        if frame == 86 { assert(s[a + 6] == duel::FORM); }
    }
    if frame == 67 { assert(s[a + 6] == technique::FIRST); }
    if frame == 68 { assert(s[a + 6] == technique::SLAM); }
    let now = 2350 + age;
    let t = age % 50;
    var xy = pos;
    for j in 4 { xy[j] = previous[j] + (pos[j] - previous[j]) * t / 50; }
    for side in 2 { xy[side * 2] += motion::offset(tracks[side], now); }
    screen::battle(s, tracks, xy, now, t, motion::shake(tracks, now), -1, 0, false);
}

// Captures 74..78 are travelling attacks. 79..81 cover E, E, J.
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
