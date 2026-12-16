import games.arena.application.snapshot;
import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.duel;
import games.arena.domain.footwork;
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
        tick(m, 64);
        assert(m.first.length == 0);
        for i in 2 { tick(m); }
        tick(m, 64);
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

fn wave(side: i64, dir: i64, rival: i64) {
    var m = competition::Match { .. };
    start(m);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let initial = 480 + dir * 90;
    m.state[a] = 480;
    m.state[b] = initial;
    m.state[match_state::extra(side)] = if dir == 1 { 1 } else { 2 };
    m.state[a + 3] = 100;
    m.state[b + 3] = 100;
    m.state[b + 10] = 7;
    m.state[match_state::extra(1 - side)] = if dir == 1 { 2 } else { 1 };
    let both = rival == duel::BURST;
    tick(m, if side == 0 { duel::BURST } else { rival }, if side == 1 { duel::BURST } else { rival });
    assert(m.state[a] == 480 - (if both { dir * duel::BURST_PUSH } else { 0 }));
    assert(m.state[b] == initial + dir * duel::BURST_PUSH);
    assert(m.state[a + 6] == (if both { 5 } else { duel::BURSTING }));
    assert(m.state[a + 4] == 4 && m.state[match_state::extra(side) + 1] == duel::BURST_TICKS);
    assert(m.state[b + 6] == 5 && m.state[b + 9] == duel::BURST_STUN);
    assert(m.state[b + 10] == 7 && m.state[match_state::extra(1 - side) + 2] == 0);
    for i in [a, b] {
        assert(m.state[i + 2] == duel::MAX_HP && m.state[i + 14] == 0 && m.state[i + 16] == 0);
    }
    // Re-enter the radius while BURSTING is still visible. The next
    // restored tick may only decay the stun, never emit a second pulse.
    m.state[b] = initial;
    tick(m);
    assert(m.state[b] == initial && m.state[b + 9] == duel::BURST_STUN - 1);
}

fn wave_limits() {
    for scenario in 7 {
        var m = competition::Match { .. };
        start(m);
        let wall = scenario == 6;
        m.state[left + 3] = 100;
        if !wall {
            m.state[left] = 420;
            m.state[right] = 420 + duel::BURST_RANGE + (if scenario == 1 { 1 } else { 0 });
            m.state[right + 1] = 420 + duel::BURST_DEPTH + (if scenario == 2 { 1 } else { 0 });
        }
        if scenario == 3 { m.state[other + 2] = 2; }
        if scenario == 4 { m.state[other + 3] = 2; }
        if scenario == 5 { m.state[right + 7] = 8; }
        let x = m.state[right];
        tick(m, duel::BURST);
        assert(m.state[left + 6] == duel::BURSTING && m.state[right + 2] == duel::MAX_HP);
        assert(m.state[right] == x + (if scenario == 0 { duel::BURST_PUSH } else { 0 }));
        assert(m.state[right + 9] == (if scenario == 0 || wall { duel::BURST_STUN } else { 0 }));
    }
}

fn wave_link(late: bool) {
    var m = competition::Match { .. };
    start(m);
    m.state[left] = 420;
    m.state[right] = 540;
    m.state[left + 3] = 100;
    tick(m, duel::BURST);
    assert(m.state[right] == 540 + duel::BURST_PUSH);
    for i in duel::BURST_STUN {
        tick(m, if i == duel::BURST_STUN - 1 && !late { duel::SUPER } else { 0 });
    }
    if late { tick(m, duel::SUPER); }
    assert(m.state[left + 6] == 3);
    assert(m.state[left] == 420 + (if late { 0 } else { duel::BURST_PUSH }));
    assert((m.state[right + 2] < duel::MAX_HP) == !late);
}

fn facing_and_interrupts() {
    for buttons in [128, 129] {
        var m = competition::Match { .. };
        start(m);
        tick(m, 0, duel::TURN);
        assert(m.state[other] == 1 && m.state[right] == 905);
        tick(m, 16, buttons);
        // Turning toward the attacker enables the first-frame parry.
        assert(m.state[right + 2] == duel::MAX_HP - (if buttons == 129 { 0 } else { 7 }));
        assert(m.state[other] == (if buttons == 129 { 2 } else { 1 }));
        assert(m.state[right + 6] == (if buttons == 129 { duel::PARRY } else { 5 }));
    }
    var m = competition::Match { .. };
    start(m);
    tick(m, duel::CHARGE);
    tick(m, duel::CHARGE, 16);
    assert(m.state[left + 2] == duel::MAX_HP - 7 && m.state[left + 6] == 5);
    tick(m, duel::CHARGE);
    assert(m.state[left + 6] == 5);
    // A counterattack breaks both the visible count and the route.
    for i in footwork::interval(0, 0, false, true) - 1 { tick(m); }
    tick(m, 16);
    assert(m.state[left + 14] == 1 && m.state[left + 16] == 1);
    for i in footwork::interval(12, 0, false, true) { tick(m); }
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
            for j in footwork::interval(12, i, false, true) - 1 { tick(m); }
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

fn parry_and_counter() {
    var m = competition::Match { .. };
    start(m);
    let spirit = m.state[right + 3];
    // A complete press and release between samples is still one guard tick.
    assert(competition::submit(m, 2, 2, 0, 0, 0, false, 128, 2002) == 2);
    assert(competition::submit(m, 2, 3, 0, 0, 0, false, 0, 2004) == 2);
    tick(m, 16);
    assert(m.state[right + 6] == duel::PARRY && m.state[right + 2] == duel::MAX_HP);
    assert(m.state[left] == 824 - duel::PARRY_PUSH && m.state[right] == 905);
    assert(m.state[right + 3] == spirit + 12 && m.state[left + 4] >= 5);
    assert(m.state[left + 14] == 0 && m.state[left + 16] == 0);
    tick(m, 0, 16);
    assert(m.state[left + 2] == duel::MAX_HP - 7 && m.state[right + 14] == 1);
}

fn guard_chords(side: i64, key: i64) {
    var m = competition::Match { .. };
    start(m);
    let slot = side + 1;
    let base = match_state::fighter(side);
    let enemy = match_state::fighter(1 - side);
    m.state[base + 3] = if key == duel::CHARGE { 60 } else { 100 };
    // A prior buffered swing is cancelled by I. Before this same host
    // step ends, the client either completes a chord or keeps guarding.
    assert(competition::submit(m, slot, 3, 5, 0, 0, false, 16, 2002) == slot);
    assert(competition::submit(m, slot, 4, 0, 0, 0, false, 128, 2008) == slot);
    let op = if key == duel::BURST { 5 } else { 0 };
    assert(competition::submit(m, slot, 5, op, 0, 0, false, key, 2032) == slot);
    // An older energy packet cannot replace a more recent guard.
    assert(competition::submit(m, slot, 4, 5, 0, 0, false, duel::BURST, 2038) == slot);
    assert(competition::advance(m, 2050, simulate));
    let frame, ok = input::lookup(m.history, 2);
    assert(ok && (if side == 0 { frame.left } else { frame.right }) == key);
    assert(m.first.length == 0 && m.second.length == 0 && m.state[enemy + 2] == duel::MAX_HP);
    if key == duel::BURST {
        assert(m.state[base + 6] == duel::BURSTING && m.state[base + 3] == 0);
        assert(m.state[match_state::extra(side) + 1] == duel::BURST_TICKS);
    } else if key == duel::CHARGE {
        assert(m.state[base + 6] == duel::CHARGING && m.state[base + 3] == 62);
    } else {
        assert(m.state[base + 6] == 4 && m.state[base + 3] == 100);
    }
}

fn rearm() {
    for delay in [1, 2, 5, 6] {
        var m = competition::Match { .. };
        start(m);
        tick(m, 0, 128);
        assert(m.state[right + 6] == 4);
        for i in delay - 1 { tick(m); }
        tick(m, 16, 128);
        let perfect = delay >= duel::PARRY_GAP;
        assert(m.state[right + 6] == (if perfect { duel::PARRY } else { 4 }));
        assert(m.state[right + 2] == duel::MAX_HP - (if perfect { 0 } else { 1 }));
    }
    var m = competition::Match { .. };
    start(m);
    tick(m, 16, 128);
    for i in 9 { tick(m, 0, 128); }
    tick(m, 16, 128);
    assert(m.state[right + 2] == duel::MAX_HP - 1 && m.state[right + 6] == 4);
}

fn cancel_guard() {
    var m = competition::Match { .. };
    start(m);
    tick(m, 16);
    tick(m, 512);
    for i in footwork::interval(12, 0, false, true) - 3 { tick(m); }
    assert(m.first.length == 1);
    tick(m, 128);
    assert(m.state[left + 6] == 4 && m.state[left + 4] == 1 && m.first.length == 0);
    assert(m.state[left + 14] == 0 && m.state[left + 16] == 0);
    tick(m);
    assert(m.state[left + 6] == 0);
    // A missed heavy still commits the attacker before the cancel window.
    m.state[left + 1] = 480;
    tick(m, 512);
    let gap = footwork::interval(12, 0, true, false);
    assert(m.state[left + 4] == gap);
    tick(m, 128);
    assert(m.state[left + 4] == gap - 1 && m.state[left + 6] == 6);
    for i in gap - 4 { tick(m); }
    tick(m, 128);
    assert(m.state[left + 4] == 2 && m.state[left + 6] == 4);
    tick(m, 16);
    assert(m.state[left + 4] == 1 && m.first.length == 1);
    tick(m);
    assert(m.state[left + 6] == 2 && m.first.length == 0);
}

fn early_release() {
    for key in [duel::BURST, duel::SUPER] {
        var m = competition::Match { .. };
        start(m);
        m.state[left + 3] = 92;
        tick(m, duel::CHARGE);
        assert(m.state[left + 3] == 94);
        tick(m, key);
        assert(m.first.length == 1 && m.state[left + 3] == 96);
        tick(m);
        assert(m.state[left + 3] == 98);
        tick(m);
        assert(m.state[left + 3] == 100);
        tick(m);
        assert(m.first.length == 0 && m.state[left + 3] == 0);
        assert(m.state[left + 6] == (if key == duel::BURST { duel::BURSTING } else { 3 }));
    }
    var m = competition::Match { .. };
    start(m);
    m.state[left + 3] = 92;
    tick(m, duel::CHARGE);
    tick(m, duel::SUPER, 16);
    assert(m.first.length == 0 && m.state[left + 6] == 5);
    for i in footwork::interval(0, 0, false, true) - 2 { tick(m); }
    assert(m.state[left + 9] == 2);
    tick(m, 512);
    assert(m.first.length == 1);
    tick(m);
    tick(m);
    assert(m.state[left + 6] == 6 && m.first.length == 0);
}

fn main() {
    for side in 2 {
        for key in [duel::BURST, duel::CHARGE, 128] { guard_chords(side, key); }
        for dir in [-1, 1] {
            for rival in [0, 128, 16, duel::BURST] { wave(side, dir, rival); }
        }
    }
    wave_limits();
    wave_link(false);
    wave_link(true);
    print("ok single zero-damage burst, both seats, both directions, simultaneous bursts, guard, corners, range and immunity");
    parry_and_counter();
    rearm();
    cancel_guard();
    early_release();
    charge_and_release(false);
    charge_and_release(true);
    burst_timeout();
    facing_and_interrupts();
    recovery(false);
    recovery(true);
    print("ok charge buffer, burst, super, guard cancels, perfect guard, rear hits, interrupts, knockdown and wake-up");
}
