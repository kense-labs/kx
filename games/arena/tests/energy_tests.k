import games.arena.application.snapshot;
import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.duel;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.interfaces.wire;

// Round-trip every frame through the same wire format as the KRun guest.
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

let left:   i64 = match_state::FIRST;
let right:  i64 = match_state::FIRST + match_state::WIDTH;
let stance: i64 = match_state::EXTRA;
let other:  i64 = match_state::EXTRA + match_state::STATUS_WIDTH;

fn start(m: competition::Match&) {
    assert(competition::submit(m, 1, 1, 1, 12, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, 0, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, 12, 0, true, 0, 0) == 1);
    // Keep knockback in reach so misses are caused only by recovery.
    m.state[left] = 824;
    m.state[right] = 905;
    assert(competition::advance(m, 2000, simulate));
}

fn tick(m: competition::Match&, p1: i64 = 0, p2: i64 = 0) {
    let now = 2000 + m.room.tick * 50;
    for i in 2 {
        let key = if i == 0 { p1 } else { p2 };
        let tap = (key & 624) != 0 || key == duel::TURN || key == duel::BURST || key == duel::SUPER;
        assert(competition::submit(m, i + 1, 3 + m.room.tick, if tap { 5 } else { 0 }, 0, 0, false, key, now) == i + 1);
    }
    assert(competition::advance(m, now, simulate));
}

fn charge_and_release(burst: bool) {
    var m = competition::Match { .. };
    start(m);
    tick(m, duel::SUPER);
    tick(m, duel::BURST);
    assert(m.state[right + 2] == duel::MAX_HP && m.state[stance + 1] == 0);
    for i in 20 { tick(m, duel::CHARGE | 2); }
    assert(m.state[left] == 824 && m.state[left + 3] == 100 && m.state[left + 6] == duel::CHARGING);
    if burst {
        tick(m, duel::BURST);
        assert(m.state[left + 3] == 0 && m.state[left + 6] == duel::BURSTING);
        assert(m.state[stance + 1] == duel::BURST_TICKS);
        // An early special waits for the burst start-up to finish.
        tick(m, 64);
        for i in 3 { tick(m); }
    } else {
        tick(m, duel::SUPER);
        assert(m.state[left + 3] == 0);
    }
    let skill = duel::skill(12);
    assert(m.state[stance + 1] == 0 && m.state[left + 6] == 3 && m.state[left + 17] > 0);
    assert(m.state[right + 2] == duel::MAX_HP - skill.damage - 10 - skill.power);
    assert(m.state[other + 2] == duel::DOWN_TICKS);
}

fn burst_timeout() {
    var m = competition::Match { .. };
    start(m);
    for i in 20 { tick(m, 0, duel::CHARGE); }
    tick(m, 0, duel::BURST);
    for i in duel::BURST_TICKS - 1 { tick(m); }
    assert(m.state[other + 1] == 1);
    tick(m);
    assert(m.state[other + 1] == 0);
    tick(m, 0, 64);
    assert(m.state[right + 6] == 3 && m.state[right + 17] == 0 && m.state[stance + 2] == 0);
}

fn facing_and_interrupts() {
    for buttons in [128, 129] {
        var m = competition::Match { .. };
        start(m);
        tick(m, 0, duel::TURN);
        assert(m.state[other] == 1 && m.state[right] == 905);
        tick(m, 16, buttons);
        // Turning back toward the attacker while guarding reduces damage.
        assert(m.state[right + 2] == duel::MAX_HP - (if buttons == 129 { 1 } else { 7 }));
        assert(m.state[other] == (if buttons == 129 { 2 } else { 1 }));
    }
    var m = competition::Match { .. };
    start(m);
    tick(m, duel::CHARGE);
    tick(m, duel::CHARGE, 16);
    assert(m.state[left + 2] == duel::MAX_HP - 7 && m.state[left + 6] == 5);
    tick(m, duel::CHARGE);
    assert(m.state[left + 6] == 5);
    // A counterattack breaks both the visible count and the route.
    tick(m);
    tick(m);
    tick(m, 16);
    assert(m.state[left + 14] == 1 && m.state[left + 16] == 1);
    for i in 3 { tick(m); }
    tick(m, 0, 16);
    assert(m.state[left + 14] == 0 && m.state[left + 16] == 0);
}

fn recovery(cancel: bool) {
    var m = competition::Match { .. };
    start(m);
    for i in 4 {
        tick(m, 16);
        assert(m.state[left + 14] == i + 1);
        if i < 3 {
            assert(m.state[other + 2] == 0);
            for j in 2 { tick(m); }
        }
    }
    assert(m.state[other + 2] == duel::DOWN_TICKS);
    let hp = m.state[right + 2];
    for i in duel::DOWN_TICKS {
        tick(m, if i == 6 { 16 } else { 0 }, if i == 3 { 512 } else { 0 });
        assert(m.state[right + 2] == hp && m.state[left + 2] == duel::MAX_HP);
    }
    assert(m.state[other + 2] == 0 && m.state[other + 3] == duel::RISE_TICKS);
    tick(m, 16, if cancel { duel::CHARGE } else { 0 });
    if cancel {
        assert(m.state[other + 3] == 0 && m.state[right + 2] < hp);
    } else {
        assert(m.state[right + 2] == hp);
        for i in duel::RISE_TICKS - 2 { tick(m); }
        assert(m.state[other + 3] == 1);
        tick(m, 16);
        assert(m.state[other + 3] == 0 && m.state[right + 2] < hp);
    }
}

fn main() {
    charge_and_release(false);
    charge_and_release(true);
    burst_timeout();
    facing_and_interrupts();
    recovery(false);
    recovery(true);
    print("ok energy, burst, super, turns, rear hits, interrupts, knockdown and wake-up protection");
}
