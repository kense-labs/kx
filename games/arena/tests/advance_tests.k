import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.application.snapshot;
import games.arena.domain.duel;
import games.arena.domain.advance;
import games.arena.domain.agility;
import games.arena.domain.projectile;
import games.arena.domain.technique;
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
// survive world restoration with the original J/L route and no extra tap.
fn running_attack(side: i64, attack: i64, gap: i64, contact: i64, blocking: bool) {
    var m = competition::Match { .. };
    let hero = if attack == 512 { 6 } else { 2 };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    m.state[a] = m.state[b] - dir * gap;
    let rush = duel::DASH | attack | (if side == 0 { 2 } else { 1 });
    let lane = m.state[a + 1];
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
        // The attack advances before the perfect guard rebounds the
        // attacker. Verify both contacts instead of assuming a net advance.
        let rebound = blocking && i == contact;
        let net = (m.state[a] - x) * dir;
        let travel = net + (if rebound { duel::PARRY_PUSH } else { 0 });
        if rebound { assert(net == [60, 24, 16][i] - duel::PARRY_PUSH); }
        assert(travel >= 0 && (m.state[b] - m.state[a]) * dir >= 64);
        if i == 0 { assert(travel == 60); }
        else if travel > 0 { assert(!resting && travel < prior); }
        else { resting = true; }
        prior = travel;
        assert(m.state[a + 1] == lane);
        if i < 2 && i < contact { assert(m.state[a + 6] == (if attack == 16 { duel::DASH_PENDING } else { duel::SLIDE })); }
        if i == contact {
            assert(m.state[a + 6] == (if attack == 16 { duel::DASH_STRIKE } else { duel::RUSH }));
            if blocking { assert(m.state[b + 6] == duel::PARRY); }
            assert(m.state[a + 16] == (if blocking { 0 } else { 1 }));
            assert(m.state[a + 14] == (if blocking { 0 } else { 1 }));
        }
        let damage = if blocking { 0 } else { if attack == 512 { 14 } else { 10 } };
        assert(m.state[b + 2] == duel::MAX_HP - (if i >= contact { damage } else { 0 }));
        if !blocking && i <= 2 { assert(travel > 0); }
    }
    assert(resting && m.state[a + 6] == 0);
}

// Start with the opponent close behind, inside both attack and route
// tracking range. Reverse the held key while the attack is in flight.
fn running_away(side: i64, attack: i64, wall: bool) {
    var m = competition::Match { .. };
    start(m, 2);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { -1 } else { 1 };
    let origin = if wall { 480 + dir * 415 } else { 480 };
    let lane = m.state[a + 1];
    m.state[a] = origin;
    m.state[b] = origin - dir * 68;
    m.state[b + 1] = lane + 8;
    m.state[b + 9] = 3;
    // Check normal combo assistance in the open and a pursuit follow-up
    // at the wall, where every contact is still within striking distance.
    m.state[a + 6] = if wall { technique::FIRST } else { duel::THRUST };
    m.state[a + 14] = 1;
    m.state[a + 15] = 17;
    m.state[a + 16] = if wall { 0 } else { 1 };
    send(m, side, duel::DASH | attack | (side + 1));
    let recovery = if attack == 512 { 8 } else { 6 };
    for i in recovery {
        if i == 1 { send(m, side, 2 - side, 0); }
        tick(m);
        let travel = if wall { 10 } else { [60, 84, 100][min(i, 2)] };
        assert(m.state[a] == origin + dir * travel && m.state[a + 1] == lane);
        assert(m.state[match_state::extra(side)] == 2 - side);
        assert(m.state[b] == origin - dir * 68 && m.state[b + 2] == duel::MAX_HP);
        assert(m.state[a + 4] == recovery - i);
        if i < 2 { assert(m.state[a + 6] == (if attack == 16 { duel::DASH_PENDING } else { duel::SLIDE })); }
        if i == 2 { assert(m.state[a + 6] == (if attack == 16 { duel::DASH_STRIKE } else { duel::RUSH })); }
        if i >= 2 { assert(m.state[a + 14] == 0 && m.state[a + 16] == 0); }
    }
}

fn running_route(side: i64, attack: i64) {
    var m = competition::Match { .. };
    let hero = if attack == 512 { 6 } else { 2 };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -228 } else { 228 });
    send(m, side, duel::DASH | attack | (if side == 0 { 2 } else { 1 }));
    for i in 3 { send(m, side, 1024); }
    // Two slide ticks, the opener, and up to two 8-tick standing heavies.
    for i in 23 {
        // A late opener still lets the other player guard as soon as the
        // attacker misses a route window.
        if i > 2 { send(m, 1 - side, 128, 0); }
        tick(m);
        if m.state[a + 17] > 0 { break; }
    }
    assert(m.state[a + 14] == 4 && m.state[a + 17] > 0);
    assert(m.state[match_state::extra(1 - side) + 2] == duel::DOWN_TICKS);
}

fn run_interrupted(attack: i64) {
    var m = competition::Match { .. };
    start(m, 0);
    let a = match_state::fighter(0);
    let b = match_state::fighter(1);
    m.state[a] = m.state[b] - 220;
    send(m, 0, duel::DASH | 2 | attack);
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
    assert(m.state[a + 6] == (if blocking { duel::PARRY } else { 5 }));
    if blocking { assert(m.state[a] == x); }
    else { assert(m.state[a] > x && m.state[b] - m.state[a] >= 64); }
    assert(m.state[a + 2] == duel::MAX_HP - (if blocking { 0 } else { 7 }));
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
    let evade = agility::BUTTON;
    assert(competition::submit(m, 1, 3, 0, 6, 0, false, evade, 2001) == -1);
    for bits in [3, 5, 6, 8, 16, 32, 128, duel::DASH, e, projectile::BUTTON] {
        assert(competition::submit(m, 1, 3, 5, 6, 0, false, evade | bits, 2001) == -1);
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

fn movement(hero: i64, side: i64, direction: i64) {
    var m = competition::Match { .. };
    start(m, hero);
    let a = match_state::fighter(side);
    let sign = if side == 0 { 1 } else { -1 };
    let status = match_state::extra(side);
    let start_x = m.state[a];
    let mask = agility::BUTTON | direction;
    let mode = if direction == 0 { agility::DODGE } else if direction == 4 { agility::POUNCE } else { agility::ROLL };
    let duration = agility::ticks(mode);
    let airborne = mode == agility::POUNCE;
    let face = if direction == 1 { 2 } else { 1 };
    // Start turned away. A dodge or pounce must face the rival, whereas
    // a roll must obey the chosen direction until the last recovery tick.
    m.state[status] = 2 - side;
    for i in 3 { send(m, side, mask); }
    assert(m.first.length + m.second.length == 1);
    for i in duration {
        if i > 0 { send(m, side, mask); }
        tick(m);
        let frame, ok = input::lookup(m.history, m.room.tick);
        assert(ok && (if side == 0 { frame.left } else { frame.right }) == (if i == 0 { mask } else { 0 }));
        assert(m.state[a + 6] == mode && m.state[a + 1] == 420);
        assert(m.state[a + 7] == (if airborne { 12 - i } else { 0 }));
        assert(m.state[a + 4] == (if airborne { max(0, 4 - i) } else { duration - i }));
        assert(m.state[status] == (if mode == agility::ROLL && i < duration - 1 { face } else { side + 1 }));
        assert(m.state[status + 2] == 0 && m.state[status + 3] == 0);
    }
    let travel = if direction == 0 { -36 * sign } else if airborne { 130 * sign } else if direction == 1 { -142 } else { 142 };
    assert(m.state[a] == start_x + travel);
    tick(m);
    assert(m.state[a + 6] == 0 && m.state[a + 7] == 0 && m.state[a] == start_x + travel);
}

fn leap_strike(hero: i64, side: i64, attack: i64) {
    var m = competition::Match { .. };
    start(m, hero);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -250 } else { 250 });
    send(m, side, agility::BUTTON | 4);
    send(m, side, attack);
    for i in agility::STARTUP {
        tick(m);
        assert(m.state[a + 6] == agility::POUNCE && m.state[b + 2] == duel::MAX_HP);
    }
    tick(m);
    assert(m.state[a + 6] == duel::AIR_STRIKE && m.state[a + 7] == 8 && m.state[a + 14] == 1);
    let hp = duel::MAX_HP - (if attack == 16 { 9 } else { 13 });
    assert(m.state[b + 2] == hp && m.first.length + m.second.length == 0);
    for i in 8 { tick(m); assert(m.state[b + 2] == hp); }
    assert(m.state[a + 7] == 0);
}

fn evade_window(side: i64, direction: i64, moment: i64, safe: bool) {
    var m = competition::Match { .. };
    start(m, 10);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -78 } else { 78 });
    send(m, side, agility::BUTTON | direction);
    for i in moment { tick(m); }
    send(m, 1 - side, 16);
    tick(m);
    assert(m.state[a + 2] == duel::MAX_HP - (if safe { 0 } else { 7 }));
    assert((m.state[a + 6] == 5) == !safe);
    assert(m.state[b + 14] == (if safe { 0 } else { 1 }));
}

fn corners_and_flight(side: i64) {
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let toward = 2 - side;
    let corner = if side == 0 { 55 } else { 905 };
    for direction in [0, side + 1] {
        var m = competition::Match { .. };
        start(m, 12);
        m.state[a] = corner;
        send(m, side, agility::BUTTON | direction);
        for i in 9 { tick(m); assert(m.state[a] == corner); }
    }
    // At a fixed gap a travelling attack normally connects on tick two.
    // Rolling into a stationary rival cannot clip through their body.
    for roll in 2 {
        var m = competition::Match { .. };
        start(m, 10);
        m.state[a] = m.state[b] + (if side == 0 { -72 } else { 72 });
        if roll == 1 { send(m, side, agility::BUTTON | toward); }
        send(m, 1 - side, projectile::BUTTON);
        for i in 9 {
            tick(m);
            assert(duel::distance(m.state[b] - m.state[a]) >= 72);
        }
        assert(m.state[a + 2] == duel::MAX_HP - (if roll == 1 { 0 } else { projectile::damage(10) }));
    }
}

fn opposing_moves() {
    for first in [2, 4] {
        for second in [1, 4] {
            var m = competition::Match { .. };
            start(m, 10);
            let a = match_state::fighter(0);
            let b = match_state::fighter(1);
            m.state[a] = m.state[b] - 164;
            send(m, 0, agility::BUTTON | first);
            send(m, 1, agility::BUTTON | second);
            for i in 13 { tick(m); assert(m.state[b] - m.state[a] >= 64); }
        }
    }
}

fn crouch(hero: i64, side: i64) {
    var m = competition::Match { .. };
    start(m, hero);
    let a = match_state::fighter(side);
    let origin = m.state[a];
    for i in 9 {
        send(m, side, duel::CROUCH_KEYS, 0);
        tick(m);
        assert(m.state[a + 6] == duel::CROUCH && m.state[a + 4] == 0 && m.state[a + 7] == 0);
        assert(m.state[a] == origin && m.state[a + 1] == 420);
        assert(m.state[match_state::extra(side)] == side + 1);
    }
    send(m, side, 0, 0);
    tick(m);
    assert(m.state[a + 6] == 0 && m.state[a + 1] == 420);
    for i in 2 {
        send(m, side, 9 + i, 0);
        tick(m);
        assert(m.state[a + 6] == 1 && m.state[a + 1] == 426 + 6 * i);
        assert(m.state[a] == origin - 12 + 12 * i);
        send(m, side, duel::CROUCH_KEYS, 0);
        tick(m);
        assert(m.state[a + 6] == duel::CROUCH && m.state[a + 1] == 426 + 6 * i);
    }
    send(m, side, 8, 0);
    tick(m);
    assert(m.state[a + 6] == 1 && m.state[a + 1] == 438 && m.state[a] == origin);
    let spirit = m.state[a + 3];
    send(m, side, duel::CHARGE, 0);
    tick(m);
    assert(m.state[a + 6] == duel::CHARGING && m.state[a + 3] == spirit + 2);
    send(m, side, duel::CROUCH_KEYS, 0);
    tick(m);
    send(m, side, 128, 0);
    tick(m);
    assert(m.state[a + 6] == 4);
    send(m, side, duel::CROUCH_KEYS, 0);
    tick(m);
    send(m, side, 24);
    tick(m);
    assert(m.state[a + 6] == duel::SWEEP && m.state[a + 1] == 438);
}

fn down_in_air(side: i64) {
    var m = competition::Match { .. };
    start(m, 10);
    let a = match_state::fighter(side);
    send(m, side, 32);
    tick(m);
    for i in 5 {
        send(m, side, 8, 0);
        tick(m);
        assert(m.state[a + 7] > 0 && m.state[a + 6] != duel::CROUCH);
        assert(m.state[a + 1] == 426 + i * 6);
    }
}

fn follow_depth(side: i64) {
    var m = competition::Match { .. };
    start(m, 10);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[a] = m.state[b] + (if side == 0 { -76 } else { 76 });
    m.state[a + 1] = 380;
    m.state[b + 1] = 464;
    for i in 10 {
        send(m, side, 256, 0);
        tick(m);
        assert(m.state[a + 6] != duel::CROUCH);
    }
    assert(m.state[a + 1] >= 426 && m.state[b + 2] < duel::MAX_HP);
}

fn main() {
    for hero in 40 {
        for side in 2 {
            crouch(hero, side);
            for direction in [0, 1, 2, 4] { movement(hero, side, direction); }
            for key in [16, 512] {
                leap_strike(hero, side, key);
                rush(hero, side, key, false);
                rush(hero, side, key, true);
            }
        }
    }
    for side in 2 {
        down_in_air(side);
        follow_depth(side);
        corners_and_flight(side);
        for moment in 6 { evade_window(side, 0, moment, moment < 2); }
        for moment in 8 { evade_window(side, 2 - side, moment, moment < 3); }
        for moment in 12 { evade_window(side, 4, moment, moment >= 1 && moment <= 8); }
        steering(side);
        for key in [16, 512] { single(side, key); }
        for key in [16, 24, 512] {
            running_away(side, key, false);
            running_away(side, key, true);
            running_route(side, key);
            for moment in 3 {
                let gap = [194, 210, 228][moment];
                running_attack(side, key, gap, moment, false);
                running_attack(side, key, gap, moment, true);
            }
            running_attack(side, key, 246, 10, false);
        }
    }
    opposing_moves();
    print("ok grounded crouch, release, downward diagonals, sweep, charge, guard, jump and sparring pursuit");
    print("ok 40 officers, dodge and roll windows, wall stops, projectile evasion, pounce, airborne J/L and landing");
    for key in [16, 24, 512] { run_interrupted(key); }
    interrupt(true);
    interrupt(false);
    limits();
    print("ok 40 officers, two buffered steps, running J strike, S+J and L slides, delayed contact, defense, interruption, rear misses and wall stops");
}
