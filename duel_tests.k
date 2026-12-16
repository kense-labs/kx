import src.application.app;
import src.domain.ecs;
import src.domain.input;
import examples.arena.domain.duel;
import examples.arena.application.combat;
import examples.arena.application.competition;
import examples.arena.interfaces.wire;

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
    ecs::put(w, 1, duel::VITAL, 70, 70);
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 64, 0);
    assert(ecs::get(w, 1, duel::TIMER).y == s.cooldown);
    assert(ecs::get(w, 1, duel::VITAL).y == 71 - s.cost);
    assert(ecs::get(w, 2, duel::VITAL).x == 100 - s.damage - (if s.style == 9 { 5 } else { 0 }));
    if s.faction == 0 { assert(ecs::get(w, 1, duel::BUFF).x == 9); }
    if s.faction == 1 { assert(ecs::get(w, 1, duel::VITAL).x == 77); }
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
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 64, 128);
    assert(ecs::get(w, 2, duel::VITAL).x == 78);
    ecs::reset(w);
    duel::init(w, 0, 2);
    ecs::put(w, 1, duel::POS, 600, 420);
    combat::step(a, w, r, 64, 128);
    assert(ecs::get(w, 2, duel::VITAL).x == 96);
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
    wire::restore(w, state);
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
    var out: u8[>..] = [];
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
                if s.finish == 0 { assert(ecs::get(w, defender, duel::VITAL).x <= 100 - 21 - s.damage - s.power - 5); }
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
        for i in 8 { combat::step(a, w, r, 0, 0); }
    }
}

fn main() {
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
