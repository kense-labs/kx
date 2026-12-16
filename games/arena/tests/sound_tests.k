// Exercise the real mixer without opening a device.
import games.arena.application.snapshot;
import audio;
import games.arena.domain.duel;
import games.arena.domain.advance;
import games.arena.presentation.sound;

fn render() -> f32 {
    var samples: f32[4800] = [0.0; 4800];
    assert(audio::render(samples));
    var peak: f32 = 0.0;
    for v in samples {
        if v > peak { peak = v; }
        if -v > peak { peak = -v; }
    }
    return peak;
}

fn action_sounds() {
    sound::music = false;
    var s: i64[match_state::PACKET] = [0; match_state::PACKET];
    let p1 = match_state::STATUS;
    let p2 = match_state::status(1);
    s[1] = 2; s[match_state::LEFT] = 160; s[match_state::RIGHT] = 800;
    s[p1] = 1; s[p2] = 2; s[match_state::LEFT + 3] = 60;
    sound::frame(s);
    let start = sound::played;
    for i in 20 {
        s[match_state::TICK] += 1; s[match_state::LEFT + 6] = duel::CHARGING; s[match_state::LEFT + 3] += 2;
        sound::frame(s);
        sound::frame(s);
        let level = render();
        assert(level < 1.0);
    }
    // Seven rising pulses, then a single full-meter chime.
    assert(sound::played == start + 8);
    for i in 8 { s[match_state::TICK] += 1; sound::frame(s); let _ = render(); }
    assert(sound::played == start + 8 && render() == 0.0);
    s[match_state::TICK] += 1; s[match_state::LEFT + 6] = duel::BURSTING; s[match_state::LEFT + 3] = 0; s[p1 + 1] = duel::BURST_TICKS;
    sound::frame(s);
    assert(sound::played == start + 9 && render() > 0.1);
    s[match_state::TICK] += 1; s[p1 + 1] -= 1; s[p2] = 1;
    sound::frame(s);
    assert(sound::played == start + 9);
    for i in 8 { let _ = render(); }
    s[match_state::TICK] += 1; s[match_state::RIGHT + 6] = 4;
    sound::frame(s);
    assert(sound::played == start + 10 && render() > 0.05);
    s[match_state::TICK] += 1; s[match_state::RIGHT + 6] = 5; s[p2 + 2] = duel::DOWN_TICKS;
    sound::frame(s);
    s[match_state::TICK] += 7; s[p2 + 2] = 11;
    sound::frame(s);
    assert(sound::played == start + 10);
    // A lost packet can skip directly from 11 to 9. Play the thud once.
    s[match_state::TICK] += 2; s[p2 + 2] = 9;
    sound::frame(s);
    assert(sound::played == start + 11 && render() > 0.1);
    s[match_state::TICK] += 1; s[p2 + 2] = 8;
    sound::frame(s);
    assert(sound::played == start + 11);
    sound::silence();
    // A knockout freezes the authoritative timer at 18. Its thud still
    // arrives 400 ms later, once, over the locally animated result screen.
    s[p2 + 2] = 0;
    sound::frame(s);
    s[1] = 3; s[match_state::TICK] += 1; s[p2 + 2] = duel::DOWN_TICKS;
    sound::frame(s);
    assert(sound::played == start + 13);
    for i in 8 { let _ = render(); sound::frame(s); }
    assert(sound::played == start + 13 && render() > 0.35);
    sound::silence();
}

fn movement(s: i64[:], tick: i64, left: i64, right: i64, expected: i64) {
    let before = sound::played;
    s[match_state::TICK] = tick;
    s[match_state::LEFT + 6] = left;
    s[match_state::RIGHT + 6] = right;
    sound::frame(s);
    sound::frame(s);
    assert(sound::played == before + expected);
}

fn running_sounds() {
    sound::music = false;
    let k = match_state::LEFT;
    for pending in [duel::DASH_PENDING, duel::SLIDE] {
        for delay in 3 {
            sound::silence();
            var s: i64[match_state::PACKET] = [0; match_state::PACKET];
            s[1] = 2; s[k] = 480;
            sound::frame(s);
            for tick in delay + 1 {
                let mode = if tick == delay { duel::running_pose(pending) } else { pending };
                s[k + 4] = if tick == delay { 3 } else { 6 - tick };
                movement(s, 1 + tick, mode, 0, if tick == 0 { 1 } else { 0 });
                if tick == 0 { assert(render() > 0.01); }
            }
            // A new command after three ticks must remain audible.
            movement(s, 4 + delay, 2, 0, 1);
        }
    }
    sound::silence();
}

fn bell_sounds() {
    sound::music = false;
    let k = match_state::LEFT;
    let other = match_state::RIGHT;
    var s: i64[match_state::PACKET] = [0; match_state::PACKET];
    s[1] = 2;
    s[k] = 480;
    s[k + 8] = 22;
    sound::frame(s);
    // No footstep or music on tick 1. Measure just the quiet bell and its tail.
    movement(s, 1, 1, 0, 1);
    let peak = render();
    assert(peak > 0.015 && peak < 0.08);
    for i in 2..5 {
        movement(s, i, 1, 0, 0);
        assert(render() < peak);
    }
    assert(render() == 0.0);
    movement(s, 5, 1, 0, 1);
    movement(s, 10, 1, 0, 1);
    movement(s, 11, 1, 0, 1); // Second walking cycle, 500 ms later.
    movement(s, 12, duel::RUN, 0, 2); // Dash and footstep only during cooldown.
    movement(s, 18, duel::RUN, 0, 1);
    movement(s, 19, duel::RUN, 0, 1); // Second running cycle, 350 ms later.
    movement(s, 20, advance::STEP, 0, 1);
    movement(s, 23, advance::REPEAT, 0, 2);
    // A pending running attack that finds its target keeps the same swing.
    s[k + 4] = 6;
    movement(s, 27, duel::SLIDE, 0, 2);
    s[k + 4] = 5;
    movement(s, 28, duel::SLIDE, 0, 0);
    s[k + 4] = 4;
    movement(s, 29, duel::RUSH, 0, 0);
    s[k + 4] = 2;
    movement(s, 31, duel::RUSH, 0, 0);
    s[k + 4] = 0;
    s[k + 7] = 14;
    movement(s, 32, 1, 0, 1); // Airborne movement only plays the jump.
    s[k + 7] = 0;
    movement(s, 33, 0, 0, 1);
    s[k + 4] = 6;
    movement(s, 34, duel::DASH_PENDING, 0, 2);
    s[k + 4] = 3;
    movement(s, 35, duel::DASH_STRIKE, 0, 0);
    sound::silence();

    // A new round clears both cooldowns. Mirror matches keep one per seat.
    s[k + 7] = 0;
    s[other + 8] = 22;
    movement(s, 0, 0, 0, 0);
    movement(s, 1, advance::STEP, advance::STEP, 4);
    movement(s, 4, advance::REPEAT, advance::REPEAT, 2);
    sound::silence();
    s[other + 8] = 0;
    for n in 40 {
        if n == 22 { continue; }
        s[k + 8] = n;
        movement(s, 0, 0, 0, 0);
        movement(s, 1, 1, 0, 0);
        movement(s, 7, duel::RUN, 0, 1);
        movement(s, 11, advance::STEP, 0, 1);
        sound::silence();
    }
}

fn main() {
    sound::init(true);
    assert(sound::opened);
    defer sound::close();
    var s: i64[match_state::PACKET] = [0; match_state::PACKET];
    s[1] = 2;
    s[match_state::LEFT] = 180; s[match_state::LEFT + 2] = duel::MAX_HP; s[match_state::LEFT + 8] = 12;
    s[match_state::RIGHT] = 310; s[match_state::RIGHT + 2] = duel::MAX_HP; s[match_state::RIGHT + 8] = 10;
    for stage in duel::STAGES {
        s[3] = stage;
        sound::frame(s);
        assert(audio::playing(sound::track));
        assert(render() > 0.01);
    }
    sound::music = false;
    sound::frame(s);
    assert(render() == 0.0);

    // A light swing panned left, then a blocked attack and an armored hit.
    s[match_state::TICK] = 1; s[match_state::LEFT + 6] = 2; s[match_state::LEFT + 4] = 5;
    sound::frame(s);
    assert(sound::played == 1 && render() > 0.01);
    sound::frame(s);
    assert(sound::played == 1);
    s[match_state::TICK] = 6; s[match_state::RIGHT + 6] = 4; s[match_state::RIGHT + 2] = duel::MAX_HP - 1; s[match_state::RIGHT + 10] = 12; s[match_state::LEFT + 4] = 0; s[match_state::LEFT + 6] = 0;
    sound::frame(s);
    assert(sound::played == 2 && render() > 0.01);
    s[match_state::TICK] = 7; s[match_state::RIGHT + 6] = 5; s[match_state::RIGHT + 10] = 5;
    sound::frame(s);
    assert(sound::played == 3 && render() > 0.01);

    // Running, a rushing strike, a jump attack and touchdown.
    let movementStart = sound::played;
    s[match_state::TICK] = 8; s[match_state::LEFT + 6] = 7;
    sound::frame(s);
    s[match_state::TICK] = 9; s[match_state::LEFT + 6] = 8; s[match_state::LEFT + 4] = 8;
    sound::frame(s);
    s[match_state::TICK] = 17; s[match_state::LEFT + 6] = 9; s[match_state::LEFT + 7] = 14;
    sound::frame(s);
    s[match_state::TICK] = 31; s[match_state::LEFT + 6] = 0; s[match_state::LEFT + 7] = 0;
    sound::frame(s);
    assert(sound::played == movementStart + 5);
    for i in 8 { let _ = render(); }

    s[match_state::TICK] = 32; s[match_state::LEFT + 6] = 6; s[match_state::LEFT + 4] = 4; s[match_state::LEFT + 14] = 2; s[match_state::RIGHT + 2] = duel::MAX_HP - 11;
    sound::frame(s);
    assert(render() > 0.01);
    s[match_state::TICK] = 36; s[match_state::RIGHT + 2] = duel::MAX_HP - 22;
    sound::frame(s);
    assert(render() > 0.01);
    for i in 24 { let _ = render(); }

    // Specials, finisher layers and music mix simultaneously.
    sound::music = true;
    for n in 40 {
        s[match_state::TICK] += 10; s[match_state::LEFT + 8] = n; s[match_state::LEFT + 6] = 3; s[match_state::LEFT + 4] = 10; s[match_state::LEFT + 17] = 14; s[match_state::LEFT + 14] = 4;
        s[match_state::RIGHT + 9] = 4;
        let before = sound::played;
        sound::frame(s);
        assert(sound::played == before + 3);
        var peak: f32 = 0.0;
        var advanced = false;
        for i in 10 {
            let p = render();
            if p > peak { peak = p; }
            if audio::voice_position(sound::track) > 0.05 { advanced = true; }
        }
        assert(peak > 0.08 && peak < 1.0);
        assert(advanced);
        s[match_state::TICK] += 1; s[match_state::LEFT + 6] = 0; s[match_state::LEFT + 4] = 0; s[match_state::RIGHT + 9] = 0;
        sound::frame(s);
    }
    let count = sound::played;
    s[match_state::TICK] += 1; s[match_state::ITEMS] = 1; s[match_state::ITEMS + 1] = 1;
    sound::frame(s);
    assert(sound::played == count);
    s[match_state::TICK] += 1; s[match_state::ITEMS + 1] = 0; s[match_state::CONTROLLER] = 1;
    sound::frame(s);
    s[match_state::TICK] += 1; s[match_state::ITEMS + 1] = 1; s[match_state::ITEMS + 2] = 480;
    sound::frame(s);
    assert(sound::played == count);
    s[1] = 3;
    sound::frame(s);
    assert(sound::played == count + 1 && !audio::playing(sound::track));
    sound::silence();
    assert(render() == 0.0);
    action_sounds();
    running_sounds();
    bell_sounds();
    sound::silence();
    var defense: i64[match_state::PACKET] = [0; match_state::PACKET];
    defense[1] = 2;
    sound::frame(defense);
    movement(defense, 1, duel::PARRY, 0, 1);
    movement(defense, 2, 4, 0, 0);
    movement(defense, 3, 4, 0, 0);
    sound::silence();
    print("ok offline effects, guard, charge, burst, knockdown, Gan Ning bells, slide, 40 finishers, all stage loops, mute");
}
