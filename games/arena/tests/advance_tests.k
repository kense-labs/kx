import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.application.snapshot;
import games.arena.domain.duel;
import games.arena.domain.advance;
import games.arena.interfaces.wire;

fn simulate(state: const i64[:], frame: input::Frame, result: i64[>..]&) -> bool {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(app::plugin(a, 1, combat::install) && app::compile_schedule(a));
    match_state::restore(w, state);
    combat::step(a, w, r, frame.left, frame.right);
    var out: u8[>..] = [];
    wire::encode(w, out);
    return wire::numbers(out, result);
}

fn start(m: competition::Match&, hero: i64) {
    assert(competition::submit(m, 1, 1, 1, hero, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, hero, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, hero, 0, true, 0, 0) == 1);
    assert(competition::advance(m, 2000, simulate));
}

fn send(m: competition::Match&, side: i64, mask: i64, op: i64 = 5) {
    let seq = if side == 0 { m.room.left.controls.seq + 1 } else { m.room.right.controls.seq + 1 };
    assert(competition::submit(m, side + 1, seq, op, 0, 0, false, mask, 2000 + m.room.tick * 50) == side + 1);
}

fn tick(m: competition::Match&) {
    let expected = m.room.tick + 1;
    assert(competition::advance(m, 2000 + m.room.tick * 50, simulate));
    assert(m.room.tick == expected && m.state[0] == expected);
}

// The two-step attack reaches from the normal spawn positions. Observe
// all six movement ticks and the exact recorded inputs on both seats.
fn rush(hero: i64, side: i64, attack: i64, blocking: bool) {
    var m = competition::Match { .. };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    let toward = advance::BUTTON | (if side == 0 { 2 } else { 1 });
    for key in [advance::BUTTON, toward, attack] { send(m, side, key); }
    var last: i64 = 0;
    for i in 7 {
        if blocking { send(m, 1 - side, 128, 0); }
        let before = m.state[a];
        tick(m);
        let frame, ok = input::lookup(m.history, m.room.tick);
        let mask = if side == 0 { frame.left } else { frame.right };
        assert(ok);
        if i < 6 {
            if i % 3 == 0 { assert(mask == (if i == 0 { advance::BUTTON } else { toward })); }
            assert(m.state[a + 6] == (if i < 3 { advance::STEP } else { advance::REPEAT }));
            let travel = (m.state[a] - before) * dir;
            assert(travel > 0 && (i % 3 == 0 || travel < last));
            last = travel;
            assert(m.state[b + 2] == duel::MAX_HP && m.state[a + 14] == 0);
        } else {
            assert(mask == attack && m.state[a + 6] == duel::RUSH);
            let damage = if blocking { 1 } else { if attack == 512 { 14 } else { 10 } };
            assert(m.state[b + 2] == duel::MAX_HP - damage);
            assert(m.state[a + 14] == (if blocking { 0 } else { 1 }));
            let token = if attack == 512 { 2 } else { 3 };
            let confirmed = !blocking && duel::expected(duel::skill(hero), 0) == token;
            assert(m.state[a + 16] == (if confirmed { 1 } else { 0 }));
        }
        assert((m.state[b] - m.state[a]) * dir >= 64);
    }
}

// Release all buttons after the first frame. The pending contact must
// survive world restoration with the original J/U route and no extra tap.
fn running_attack(side: i64, attack: i64, gap: i64, contact: i64, blocking: bool) {
    var m = competition::Match { .. };
    let hero = if attack == 16 { 2 } else { 6 };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    m.state[a] = m.state[b] - dir * gap;
    let rush = duel::DASH | attack | (if side == 0 { 2 } else { 1 });
    send(m, side, rush);
    var prior = gap;
    var resting = false;
    for i in 10 {
        if i == 1 { send(m, side, 0, 0); }
        // Drop guard immediately after contact. A second hit would now
        // deal full damage even if the first was correctly blocked.
        if blocking { send(m, 1 - side, if i == contact { 128 } else { 0 }, 0); }
        let x = m.state[a];
        tick(m);
        let frame, ok = input::lookup(m.history, m.room.tick);
        assert(ok && (if side == 0 { frame.left } else { frame.right }) == (if i == 0 { rush } else { 0 }));
        let travel = (m.state[a] - x) * dir;
        assert(travel >= 0 && (m.state[b] - m.state[a]) * dir >= 64);
        if i == 0 { assert(travel == 60); }
        else if travel > 0 { assert(!resting && travel < prior); }
        else { resting = true; }
        prior = travel;
        if i < 2 && i < contact { assert(m.state[a + 6] == duel::SLIDE); }
        if i == contact {
            assert(m.state[a + 6] == duel::RUSH);
            assert(m.state[a + 16] == (if blocking { 0 } else { 1 }));
            assert(m.state[a + 14] == (if blocking { 0 } else { 1 }));
        }
        let damage = if blocking { 1 } else { if attack == 16 { 10 } else { 14 } };
        assert(m.state[b + 2] == duel::MAX_HP - (if i >= contact { damage } else { 0 }));
        if !blocking && i <= 2 { assert(travel > 0); }
    }
    assert(resting && m.state[a + 6] == 0);
}

fn slide_route(side: i64, attack: i64) {
    var m = competition::Match { .. };
    let hero = if attack == 16 { 2 } else { 6 };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -228 } else { 228 });
    send(m, side, duel::DASH | attack | (if side == 0 { 2 } else { 1 }));
    for i in 3 { send(m, side, 1024); }
    for i in 19 {
        // A late opener still lets the other player guard as soon as the
        // attacker misses a route window.
        if i > 2 { send(m, 1 - side, 128, 0); }
        tick(m);
        if m.state[a + 17] > 0 { break; }
    }
    assert(m.state[a + 14] == 4 && m.state[a + 17] > 0);
    assert(m.state[match_state::extra(1 - side) + 2] == duel::DOWN_TICKS);
}

fn slide_interrupted() {
    var m = competition::Match { .. };
    start(m, 0);
    let a = match_state::fighter(0);
    let b = match_state::fighter(1);
    m.state[a] = m.state[b] - 220;
    send(m, 0, duel::DASH | 18);
    send(m, 1, 64);
    tick(m);
    assert(m.state[a + 6] == 5 && m.state[b + 2] == duel::MAX_HP);
    let x = m.state[a];
    send(m, 0, 0, 0);
    for i in 6 {
        tick(m);
        assert(m.state[a] == x && m.state[b + 2] == duel::MAX_HP);
    }
}

fn steering(side: i64) {
    var m = competition::Match { .. };
    start(m, 10);
    let a = match_state::fighter(side);
    let dir = if side == 0 { 1 } else { -1 };
    let origin = m.state[a];
    send(m, side, advance::BUTTON | (if side == 0 { 1 } else { 2 }));
    tick(m);
    // Key release cannot turn the rest of this retreat into a forward step.
    send(m, side, 0, 0);
    for i in 2 { tick(m); }
    assert((origin - m.state[a]) * dir > 100);
    tick(m);
    assert(m.state[a + 6] == advance::STEP && m.state[a + 4] == 0);
    send(m, side, advance::BUTTON);
    for i in 3 { tick(m); }
    assert(m.state[a + 6] == advance::REPEAT && m.state[a] == origin);
    tick(m);
    tick(m);
    assert(m.state[a + 6] == 0);
    send(m, side, 16);
    tick(m);
    assert(m.state[a + 6] == 2);
}

fn single(side: i64, attack: i64) {
    var m = competition::Match { .. };
    start(m, 8);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -240 } else { 240 });
    send(m, side, advance::BUTTON);
    // Attack only after seeing the end of the step, without an early tap.
    for i in 4 { tick(m); }
    assert(m.state[a + 6] == advance::STEP && m.state[a + 4] == 0);
    send(m, side, attack);
    tick(m);
    assert(m.state[a + 6] == duel::RUSH && m.state[b + 2] < duel::MAX_HP);
}

fn interrupt(blocking: bool) {
    var m = competition::Match { .. };
    start(m, 12);
    let a = match_state::fighter(0);
    let b = match_state::fighter(1);
    m.state[a] = m.state[b] - 150;
    for key in [advance::BUTTON, advance::BUTTON, 16] { send(m, 0, key); }
    tick(m);
    let x = m.state[a];
    if blocking { send(m, 0, 128, 0); }
    send(m, 1, 16);
    tick(m);
    assert(m.state[a + 6] == (if blocking { 4 } else { 5 }));
    if blocking { assert(m.state[a] == x - 6); }
    else { assert(m.state[a] > x && m.state[b] - m.state[a] >= 64); }
    assert(m.state[a + 2] == duel::MAX_HP - (if blocking { 1 } else { 7 }));
    send(m, 0, 0, 0);
    for i in 6 { tick(m); }
    assert(m.first.length == 0 && m.state[a + 6] == 0 && m.state[b + 2] == duel::MAX_HP);
    send(m, 0, advance::BUTTON);
    tick(m);
    assert(m.state[a + 6] == advance::STEP);
}

fn limits() {
    var m = competition::Match { .. };
    start(m, 6);
    let e = advance::BUTTON;
    assert(competition::submit(m, 1, 3, 0, 6, 0, false, e, 2001) == -1);
    for bits in [3, 4, 8, 16, 128, duel::DASH, duel::SUPER] {
        assert(competition::submit(m, 1, 3, 5, 6, 0, false, e | bits, 2001) == -1);
    }
    let a = match_state::fighter(0);
    let b = match_state::fighter(1);
    for side in 2 {
        for i in 6 { send(m, side, e); }
    }
    assert(m.first.length == 2 && m.second.length == 2);
    for i in 10 {
        if i > 0 && i <= 6 {
            send(m, 0, e);
            send(m, 1, e);
        }
        tick(m);
        assert(m.state[b] - m.state[a] >= 64);
        assert(m.state[b + 2] == duel::MAX_HP && m.state[a + 2] == duel::MAX_HP);
        if i >= 7 { assert(m.state[a + 6] == 0 && m.state[b + 6] == 0); }
    }
    send(m, 0, 32);
    tick(m);
    send(m, 0, e);
    tick(m);
    assert(m.state[a + 7] > 0 && !advance::active(m.state[a + 6]));
}

fn main() {
    for hero in 40 {
        for side in 2 {
            for key in [16, 512] {
                rush(hero, side, key, false);
                rush(hero, side, key, true);
            }
        }
    }
    for side in 2 {
        steering(side);
        for key in [16, 512] {
            single(side, key);
            slide_route(side, key);
            for moment in 3 {
                let gap = [194, 210, 228][moment];
                running_attack(side, key, gap, moment, false);
                running_attack(side, key, gap, moment, true);
            }
            running_attack(side, key, 246, 10, false);
        }
    }
    slide_interrupted();
    interrupt(true);
    interrupt(false);
    limits();
    print("ok 40 officers, two buffered steps into light or heavy rush, running slide, delayed contact, defense, interruption and spacing");
}
