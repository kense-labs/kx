import games.arena.application.snapshot;
import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.duel;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.interfaces.wire;

fn configure(a: app::App&) {
    assert(app::plugin(a, 1, combat::install));
    assert(app::compile_schedule(a));
}

fn skills(hero: i64) {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, hero, 0);
    let s = duel::skill(hero);
    let health = duel::MAX_HP * 70 / 100;
    ecs::put(w, 1, duel::VITAL, health, 70);
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 64, 0);
    assert(ecs::get(w, 1, duel::TIMER).y == s.cooldown);
    assert(ecs::get(w, 1, duel::VITAL).y == 71 - s.cost);
    assert(ecs::get(w, 2, duel::VITAL).x == duel::MAX_HP - s.damage - (if s.style == 9 { 5 } else { 0 }));
    if s.faction == 0 { assert(ecs::get(w, 1, duel::BUFF).x == 9); }
    if s.faction == 1 { assert(ecs::get(w, 1, duel::VITAL).x == health + 7); }
    if s.faction == 2 { assert(ecs::get(w, 2, duel::VITAL).y == 43); }
    if s.faction == 3 { assert(ecs::get(w, 1, duel::BUFF).y == 40); }
    if s.style == 0 { assert(ecs::get(w, 2, duel::HERO).y == 9); }
    if s.style == 3 { assert(ecs::get(w, 2, duel::DEBUFF).x == 30); }
    if s.style == 5 { assert(ecs::get(w, 2, duel::DEBUFF).y == 35); }
    for i in s.cooldown { combat::step(a, w, r, 0, 0); }
    assert(ecs::get(w, 1, duel::TIMER).y == 0 && ecs::get(w, 1, duel::POSE).x == 0);
    assert(ecs::get(w, 1, duel::BUFF).y == 0 && ecs::get(w, 2, duel::DEBUFF).x == 0);
}

fn duel_checks() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, 2, 0);
    assert(duel::MAX_HP == 200);
    for id in [1, 2] { assert(ecs::get(w, id, duel::VITAL).x == duel::MAX_HP); }
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 64, 128);
    assert(ecs::get(w, 2, duel::VITAL).x == duel::MAX_HP - 22);
    ecs::reset(w);
    duel::init(w, 0, 2);
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 0, 128);
    combat::step(a, w, r, 64, 128);
    assert(ecs::get(w, 2, duel::VITAL).x == duel::MAX_HP - 4);
    ecs::reset(w);
    duel::init(w, 0, 0);
    ecs::put(w, 1, duel::POS, 600, 420);
    ecs::put(w, 1, duel::VITAL, 7, 0);
    ecs::put(w, 2, duel::VITAL, 7, 0);
    combat::step(a, w, r, 16, 16);
    assert(ecs::get(w, 0, duel::END).x == 3);
    combat::step(a, w, r, 16, 16);
    assert(w.tick == 1);
    ecs::reset(w);
    duel::init(w, 0, 0);
    w.tick = duel::LIMIT - 1;
    ecs::put(w, 2, duel::VITAL, 90, 0);
    combat::step(a, w, r, 0, 0);
    assert(ecs::get(w, 0, duel::END).x == 1);
}

fn simulation(state: const i64[:], frame: input::Frame, result: i64[>..]&) -> bool {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    match_state::restore(w, state);
    combat::step(a, w, r, frame.left, frame.right);
    var out: u8[>..] = [];
    wire::encode(w, out);
    return wire::numbers(out, result);
}

fn replay() {
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, 40, 0, true, 0, 0) == -1);
    assert(competition::submit(m, 1, 1, 1, 3, 0, true, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 15, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, 3, 0, true, 0, 0) == 1);
    assert(competition::submit(m, 1, 0, 2, 3, 0, false, 0, 1) == 1);
    let failed = competition::advance(m, 2000) { state, frame, result => false };
    assert(!failed && m.room.tick == 0 && m.history.last == 0);
    for i in 600 {
        let now = 2000 + i * 50;
        assert(competition::submit(m, 1, i + 3, 0, 3, 0, false, 256, now) == 1);
        assert(competition::submit(m, 2, i + 2, 0, 15, 0, false, 0, now) == 2);
        assert(competition::advance(m, now, simulation));
        if m.state[1] != 0 { break; }
    }
    assert(m.state[1] == 1);
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, 3, 15);
    for i in m.history.last {
        let f, ok = input::lookup(m.history, i + 1);
        assert(ok);
        combat::step(a, w, r, f.left, f.right);
    }
    var out:  u8[>..]  = [];
    var data: i64[>..] = [];
    wire::encode(w, out);
    assert(wire::numbers(out, data));
    for i in data.len { assert(data[i] == m.state[i]); }
}

fn routes(hero: i64) {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    let s = duel::skill(hero);
    for j in hero {
        let other = duel::skill(j);
        assert(s.route != other.route);
        assert(s.style != other.style || s.reach != other.reach || s.damage != other.damage);
    }
    for side in 2 {
        ecs::reset(w);
        duel::init(w, hero, hero);
        ecs::put(w, side + 1, duel::VITAL, 50, 60);
        ecs::put(w, 1, duel::POS, 621, 420);
        let id = side + 1;
        let buttons: i64[5] = [16, 512, if side == 0 { 18 } else { 17 }, 24, 64];
        for i in 4 {
            let key = buttons[duel::expected(s, i) - 1];
            combat::step(a, w, r, if side == 0 { key } else { 0 }, if side == 1 { key } else { 0 });
            let route = ecs::get(w, id, duel::ROUTE);
            if i == 3 {
                assert(route.x == 0 && route.y == 14);
                assert(ecs::get(w, id, duel::CHAIN).x == 4);
                let defender = 3 - id;
                if s.finish == 0 { assert(ecs::get(w, defender, duel::VITAL).x <= duel::MAX_HP - 21 - s.damage - s.power - 5); }
                if s.finish == 2 { assert(ecs::get(w, id, duel::VITAL).x >= 50 + s.power); }
                if s.finish == 1 { assert(ecs::get(w, defender, duel::HERO).y == s.power); }
                if s.finish == 3 { assert(ecs::get(w, id, duel::BUFF).x >= s.power); }
                if s.finish == 4 { assert(ecs::get(w, defender, duel::VITAL).y < 60); }
                if s.finish == 5 { assert(ecs::get(w, defender, duel::DEBUFF).x >= s.power * 2); }
                if s.finish == 6 { assert(duel::distance(ecs::get(w, id, duel::POS).x -
                    ecs::get(w, defender, duel::POS).x) >= s.power * 10); }
                if s.finish == 7 { assert(ecs::get(w, defender, duel::DEBUFF).y >= s.power * 2); }
            } else {
                assert(route.x == i + 1);
                while ecs::get(w, id, duel::TIMER).x > 1 { combat::step(a, w, r, 0, 0); }
            }
        }
    }
}

fn interruptions() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, 0, 1);
    ecs::put(w, 1, duel::POS, 621, 420);
    combat::step(a, w, r, 16, 0);
    assert(ecs::get(w, 1, duel::ROUTE).x == 1);
    for i in 17 { combat::step(a, w, r, 0, 0); }
    assert(ecs::get(w, 1, duel::ROUTE).x == 0);
    for keys in [16, 512, 16, 16] {
        let blocking = if w.tick > 42 { 128 } else { 0 };
        combat::step(a, w, r, keys, blocking);
        if keys == 512 || blocking == 128 { assert(ecs::get(w, 1, duel::ROUTE).x == 0); }
        if blocking == 128 { assert(ecs::get(w, 1, duel::CHAIN).x == 0); }
        for i in 8 { combat::step(a, w, r, 0, 0); }
    }
    // Repeating the opener instead of advancing the route gives a guard
    // window on the third hit even at the earliest possible timing.
    ecs::reset(w);
    duel::init(w, 12, 1);
    ecs::put(w, 1, duel::POS, 585, 420);
    for i in 3 {
        combat::step(a, w, r, 16, if i == 0 { 0 } else { 128 });
        assert(ecs::get(w, 1, duel::CHAIN).x == (if i == 2 { 0 } else { i + 1 }));
        for j in duel::interval(12, i, 2, 1, true) - 1 { combat::step(a, w, r, 0, 128); }
    }
}

fn practice() {
    var m = competition::Match { .. };
    assert(competition::submit(m, 8, 1, 1, 10, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 9, 1, 4, 10, 0, false, 0, 0) == 0);
    assert(m.room.right.client == 0);
    assert(competition::submit(m, 8, 2, 4, 10, 0, false, 0, 0) == 1);
    assert(m.room.right.choice == 20 && m.room.right.ready);
    assert(competition::submit(m, 8, 3, 0, 10, 0, true, 0, 20) == 1);
    assert(m.room.epoch == 1);
    assert(competition::advance(m, 2020, simulation));
    assert(competition::submit(m, 8, 4, 0, 10, 0, false, 0, 2030) == 1);
    assert(competition::advance(m, 2070, simulation));
    let frame, ok = input::lookup(m.history, 2);
    assert(ok && frame.right == duel::PRACTICE);
    for i in 38 {
        assert(competition::advance(m, 2120 + i * 50, simulation));
    }
    let strike, active = input::lookup(m.history, 25);
    let pause, paused = input::lookup(m.history, 40);
    assert(active && paused && strike.right == (duel::PRACTICE | 256) && pause.right == duel::PRACTICE);
    for value in m.state[match_state::SUPPLY..] { assert(value == 0); }
    assert(competition::submit(m, 8, 5, 2, 10, 0, false, 0, 4000) == 0);
    assert(m.room.right.client == 0);
    print("ok practice admission, AI input and exit");
}

// Exercise all three admissions on every map, including the first retired
// spawn tick. Simulate legacy snapshots with each item under either player.
fn no_items(stage: i64, bot: bool, dummy: bool) {
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, 10, stage, false, 0, 0) == 1);
    if bot {
        assert(competition::submit(m, 1, 2, 4, 10, stage, false, 0, 0) == 1);
        if dummy { assert(competition::submit(m, 1, 3, 6, 10, stage, false, 0, 0) == 1); }
    } else {
        assert(competition::submit(m, 2, 1, 3, 20, stage, true, 0, 0) == 2);
    }
    assert(competition::submit(m, 1, 4, 0, 10, stage, true, 0, 0) == 1);
    assert(m.room.arena == stage && m.dummy == dummy);
    let reserved = match_state::SUPPLY;
    for value in m.state[reserved..] { assert(value == 0); }
    for side in 2 {
        let index = match_state::fighter(side);
        m.state[index] = if side == 0 { 480 } else { 905 };
        m.state[index + 1] = 480;
        m.state[index + 2] = 70;
    }
    for i in 41 {
        if i < 6 {
            let index = match_state::fighter(i / 3);
            m.state[reserved] = i % 3 + 1;
            m.state[reserved + 2] = m.state[index];
            m.state[reserved + 3] = m.state[index + 1];
        }
        assert(competition::advance(m, 2000 + i * 50, simulation));
        assert(m.state[0] == i + 1);
        for value in m.state[reserved..] { assert(value == 0); }
        for side in 2 {
            let index = match_state::fighter(side);
            assert(m.state[index + 2] == 70 && m.state[index + 3] == 61 + i / 2);
            assert(m.state[index + 10] == 0);
        }
    }
    let frame, found = input::lookup(m.history, 25);
    let expected = if !bot { 0 } else { if dummy { duel::PRACTICE } else { duel::PRACTICE | 256 } };
    assert(found && frame.right == expected);
}

fn no_supplies() {
    for stage in duel::STAGES {
        no_items(stage, false, false);
        no_items(stage, true, false);
        no_items(stage, true, true);
    }
    print("ok no drops or pickups in LAN, solo and dummy matches on all six stages");
}

fn pk_supplies() {
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, 10, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 0, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, 10, 0, true, 0, 0) == 1);
    assert(competition::submit(m, 2, 2, 0, 0, 0, false, duel::PRACTICE, 0) == -1);
    let first = match_state::FIRST;
    let last = match_state::SUPPLY;
    for round in 2 {
        let start = 2000 + round * 4100;
        // Stand directly on the first practice spawn. Spirit, health and
        // armor must not change when a legacy drop is present either.
        m.state[first] = 480;
        m.state[first + 1] = 480;
        m.state[first + 2] = 70;
        for i in 40 {
            if i < 3 {
                m.state[last] = i + 1;
                m.state[last + 2] = 480;
                m.state[last + 3] = 480;
            }
            assert(competition::advance(m, start + i * 50, simulation));
            assert(m.state.len == match_state::STATE_SIZE && m.state[first + 2] == 70 && m.state[first + 10] == 0);
            assert(m.state[first + 3] == 61 + i / 2);
            for value in m.state[last..] { assert(value == 0); }
        }
        if round == 0 {
            // Finish a stale match, then ready both clients for a rematch.
            m.state[first + 2] = 0;
            m.state[last] = 3;
            m.state[last + 1] = 2;
            assert(competition::advance(m, 4000, simulation) && m.state[1] == 2);
            for value in m.state[last..] { assert(value == 0); }
            assert(competition::submit(m, 1, 3, 0, 10, 0, true, 0, 4100) == 1);
            assert(competition::submit(m, 2, 3, 0, 0, 0, true, 0, 4100) == 2);
            assert(m.room.epoch == 2 && m.state[0] == 0);
        }
    }
    // Every replay mask ignores the full retired drop schedule.
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, 0, 1);
    for keys in [0, 256, duel::PRACTICE, duel::PRACTICE | 256] {
        for start in [39, 279, 519, 759, 999] {
            w.tick = start;
            combat::step(a, w, r, 256, keys);
            assert(ecs::get(w, 0, duel::SUPPLY).x == 0 && ecs::get(w, 0, duel::SUPPLY).y == 0);
            assert(ecs::get(w, 0, duel::DROP_POS).x == 0 && ecs::get(w, 0, duel::DROP_POS).y == 0);
        }
    }
    print("ok no PK supplies, even with old drops, rematches and AI controls");
}

// Four distinct key-down packets between two simulation samples. Start at
// the edge of light reach so the first hit pushes the target out of range.
fn rapid(hero: i64, side: i64, assist: bool) {
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, hero, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, hero, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, hero, 0, true, 0, 0) == 1);
    m.state[match_state::FIRST] = 551;
    assert(competition::advance(m, 2000, simulation));
    let keys: i64[5] = [16, 512, if side == 0 { 18 } else { 17 }, 24, 64];
    for i in 4 {
        let token = duel::expected(duel::skill(hero), i);
        let mask = if assist { 1024 } else { keys[token - 1] };
        assert(competition::submit(m, side + 1, 3 + i, 5, hero, 0, false, mask, 2002 + i) == side + 1);
    }
    let base = match_state::fighter(side);
    // Three heavy beats can take up to 8 ticks each.
    for i in 25 {
        let now = 2050 + i * 50;
        let rival = 2 - side;
        if i > 0 { assert(competition::submit(m, rival, 3 + i, 0, hero, 0, false, 128, now) == rival); }
        assert(competition::advance(m, now, simulation));
        if m.state[base + 17] > 0 { break; }
    }
    assert(m.state[base + 14] == 4 && m.state[base + 17] > 0);
}

fn footwork() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    configure(a);
    duel::init(w, 2, 2);
    combat::step(a, w, r, duel::DASH | 2, duel::DASH | 1);
    assert(ecs::get(w, 1, duel::POSE).x == duel::RUN && ecs::get(w, 1, duel::POS).x == 299);
    assert(ecs::get(w, 2, duel::POSE).x == duel::RUN && ecs::get(w, 2, duel::POS).x == 661);
    combat::step(a, w, r, duel::DASH | 3, 2);
    assert(ecs::get(w, 1, duel::POS).x == 299 && ecs::get(w, 2, duel::POS).x == 673);

    // From just beyond standing reach, only a forward step connects.
    for key in [16, 18, 24] {
        ecs::reset(w);
        duel::init(w, 2, 2);
        ecs::put(w, 1, duel::POS, 535, 420);
        combat::step(a, w, r, key, 0);
        let pose = ecs::get(w, 1, duel::POSE).x;
        assert(pose == (if key == 18 { duel::THRUST } else { if key == 24 { duel::SWEEP } else { 2 } }));
        assert((ecs::get(w, 2, duel::VITAL).x < duel::MAX_HP) == (key == 18));
    }
    // Sweep catches a sidestep without erasing an existing seal.
    ecs::reset(w);
    duel::init(w, 5, 2);
    ecs::put(w, 1, duel::POS, 580, 474);
    ecs::put(w, 2, duel::DEBUFF, 0, 12);
    combat::step(a, w, r, 24, 0);
    assert(ecs::get(w, 2, duel::DEBUFF).x == 10 && ecs::get(w, 2, duel::DEBUFF).y == 11);
    for i in 2 { combat::step(a, w, r, 0, 0); }
    combat::step(a, w, r, 24, 0);
    assert(ecs::get(w, 1, duel::POS).y == 462 && ecs::get(w, 1, duel::ROUTE).x == 2);

    // Standing attacks pass underneath. Jump attacks meet airborne targets.
    for key in [16, 24, 48, 544] {
        ecs::reset(w);
        duel::init(w, 2, 2);
        ecs::put(w, 1, duel::POS, 590, 420);
        ecs::put(w, 2, duel::POSE, 0, 8);
        combat::step(a, w, r, key, 0);
        let airborne = (key & 32) != 0;
        assert((ecs::get(w, 1, duel::POSE).x == duel::AIR_STRIKE) == airborne);
        assert((ecs::get(w, 2, duel::VITAL).x < duel::MAX_HP) == airborne);
        if airborne {
            combat::step(a, w, r, 2, 0);
            assert(ecs::get(w, 1, duel::POS).x == 596);
        }
    }
    print("ok dash, forward thrust, low sweep, air strikes and airborne steering");
}

fn dash_route(side: i64) {
    var m = competition::Match { .. };
    assert(competition::submit(m, 1, 1, 1, 2, duel::STAGES, false, 0, 0) == -1);
    assert(competition::submit(m, 1, 1, 1, 2, 4, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 2, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, 2, 4, true, 0, 0) == 1);
    m.state[match_state::FIRST] = 491;
    assert(competition::advance(m, 2000, simulation) && m.room.arena == 4);
    let id = side + 1;
    let rush = duel::DASH | (if side == 0 { 18 } else { 17 });
    for invalid in [1024 | duel::DASH, 4096] {
        assert(competition::submit(m, id, 3, 5, 2, 4, false, invalid, 2001) == -1);
    }
    for i in 4 {
        assert(competition::submit(m, id, 3 + i, 5, 2, 4, false, if i == 0 { rush } else { 1024 }, 2002 + i) == id);
    }
    // Both keys released before the next sample. The opponent holds guard
    // after the opener, so any gap between confirmed steps breaks the route.
    assert(competition::submit(m, id, 7, 0, 2, 4, false, 0, 2010) == id);
    assert(competition::advance(m, 2050, simulation));
    let base = match_state::fighter(side);
    assert(m.state[base + 6] == duel::DASH_STRIKE && m.state[base + 16] == 1);
    let first, ok = input::lookup(m.history, 2);
    assert(ok && (if side == 0 { first.left } else { first.right }) == rush);
    // Zhang Liao follows a running strike with a heavy and a light.
    let gap = duel::interval(2, 0, duel::DASH_STRIKE, 3, true) + duel::interval(2, 1, 6, 2, true) + duel::interval(2, 2, 2, 1, true);
    for i in gap {
        let now = 2100 + i * 50;
        assert(competition::submit(m, 3 - id, 8 + i, 0, 2, 4, false, 128, now) == 3 - id);
        assert(competition::advance(m, now, simulation));
    }
    assert(m.state[base + 14] == 4 && m.state[base + 17] == 14);
}

fn buffer() {
    var q = competition::Commands { .. };
    var state: i64[match_state::STATE_SIZE] = [0; match_state::STATE_SIZE];
    competition::enqueue(q, 64, 0);
    for i in 4 {
        state[match_state::FIRST + 5] = 4 - i;
        assert(competition::consume(q, state, 0, i + 1, 0) == (if i == 3 { 64 } else { 0 }));
    }
    assert(q.length == 0);
    state[match_state::FIRST + 9] = 3;
    competition::enqueue(q, 16, 4);
    assert(competition::consume(q, state, 0, 5, 0) == 0 && q.length == 0);
    state[match_state::FIRST + 9] = 2;
    competition::enqueue(q, 512, 5);
    assert(competition::consume(q, state, 0, 6, 0) == 0 && q.length == 1);
    state[match_state::FIRST + 9] = 1;
    assert(competition::consume(q, state, 0, 7, 0) == 0 && q.length == 1);
    state[match_state::FIRST + 9] = 0;
    assert(competition::consume(q, state, 0, 8, 0) == 512 && q.length == 0);
    // A newer L must not refresh an older J. Expiring just the old
    // command keeps FIFO order among the remaining live commands.
    competition::enqueue(q, 16, 8);
    competition::enqueue(q, 512, 10);
    competition::enqueue(q, 24, 11);
    state[match_state::FIRST + 4] = 2;
    assert(competition::consume(q, state, 0, 12, 0) == 0 && q.length == 3);
    state[match_state::FIRST + 4] = 1;
    assert(competition::consume(q, state, 0, 13, 0) == 512 && q.length == 1);
    assert(competition::consume(q, state, 0, 14, 0) == 24 && q.length == 0);
    print("ok independent tap expiry, cooldown and recovery buffer, both dash routes and fifth stage");
}

fn main() {
    footwork();
    for side in 2 { dash_route(side); }
    buffer();
    for i in 40 {
        for j in 2 { rapid(i, j, false); rapid(i, j, true); }
    }
    print("ok 160 rapid manual and assisted routes at max range");
    no_supplies();
    pk_supplies();
    practice();
    for i in 40 { routes(i); }
    interruptions();
    print("ok 40 unique routes on both sides and interruptions");
    for i in 40 { skills(i); }
    print("ok 40 skills and cooldowns");
    duel_checks();
    print("ok guard, draw, timer and terminal freeze");
    replay();
    print("ok match port, input replay and AI control");
}
