import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.duel;
import games.arena.domain.footwork;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.application.combat;
import games.arena.application.competition;
import games.arena.application.snapshot;
import games.arena.interfaces.wire;

// Rebuild the guest world on every tick. No local animation or temporary
// ECS value can carry a follow-up across the host's snapshot boundary.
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

fn start(m: competition::Match&, hero: i64, side: i64, swapped: bool) {
    let rival = (hero + 17) % 40;
    let left = if side == 0 { hero } else { rival };
    let right = if side == 1 { hero } else { rival };
    assert(competition::submit(m, 1, 1, 1, left, 0, false, 0, 0) == 1);
    assert(competition::submit(m, 2, 1, 3, right, 0, true, 0, 0) == 2);
    assert(competition::submit(m, 1, 2, 0, left, 0, true, 0, 0) == 1);
    // Seat ownership does not change when the players cross paths.
    let west = if swapped { 1 } else { 0 };
    m.state[match_state::fighter(west)] = 420;
    m.state[match_state::fighter(1 - west)] = 540;
    m.state[match_state::extra(west)] = 1;
    m.state[match_state::extra(1 - west)] = 2;
    assert(competition::advance(m, 2000, simulate));
    assert(m.state[match_state::fighter(side) + 8] == hero);
}

fn queue(m: competition::Match&, side: i64, buttons: const i64[:]) {
    // All key-down packets arrive in order before the next host sample.
    for i in buttons.len {
        let slot = side + 1;
        assert(competition::submit(m, slot, i + 3, 5, 0, 0, false, buttons[i], 2001 + i) == slot);
    }
}

fn tick(m: competition::Match&, side: i64) -> i64 {
    // Long strings need the same idle packets as connected clients.
    let now = 2000 + m.room.tick * 50;
    for i in 2 {
        let channel = if i == 0 { m.room.left.controls } else { m.room.right.controls };
        if now - channel.received >= 4000 {
            assert(competition::submit(m, i + 1, channel.seq + 1, 0, 0, 0, false, 0, now) == i + 1);
        }
    }
    assert(competition::advance(m, now, simulate));
    let frame, ok = input::lookup(m.history, m.room.tick);
    assert(ok);
    return if side == 0 { frame.left } else { frame.right };
}

fn chain(hero: i64, side: i64, swapped: bool, buttons: const i64[:], poses: const i64[:]) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    queue(m, side, buttons);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let down = match_state::extra(1 - side) + 2;
    let airborne = buttons[0] == technique::RISE;
    var hits: i64 = 0;
    for i in (technique::PENG * buttons.len) {
        let hp = m.state[b + 2];
        let key = tick(m, side);
        if key != 0 {
            assert(key == buttons[hits] && m.state[a + 6] == poses[hits]);
            let damage = if poses[hits] == duel::AIR_STRIKE { 5 } else { technique::profile(hero, poses[hits]).damage };
            assert(hp - m.state[b + 2] == damage);
            assert(m.state[b + 6] == 5 && m.state[b + 9] > 0);
            hits += 1;
        } else {
            assert(m.state[b + 2] == hp);
        }
        assert(m.state[a + 14] == hits);
        if hits == buttons.len { break; }
        assert(m.state[down] == 0 && m.state[b + 9] > 0);
        if airborne {
            assert(m.state[a + 7] > 0 && m.state[b + 7] > 0);
        } else {
            assert(m.state[a + 7] == 0 && m.state[b + 7] == 0);
        }
    }
    assert(hits == buttons.len && m.state[down] == duel::DOWN_TICKS);
    assert(m.first.length == 0 && m.second.length == 0);
    let hp = m.state[b + 2];
    assert(tick(m, side) == 0 && m.state[b + 2] == hp && m.state[b + 7] == 0);
}

// Ground normals keep their own timing and counter windows. Once the
// launcher connects both players stay aloft until hit six or an early L.
fn juggle(hero: i64, side: i64, swapped: bool, buttons: const i64[:], launch: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    queue(m, side, buttons);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let down = match_state::extra(1 - side) + 2;
    let rise = technique::profile(hero, technique::LAUNCH);
    var hp = duel::MAX_HP;
    for i in buttons.len {
        let key = tick(m, side);
        assert(key == buttons[i] && m.state[a + 14] == i + 1);
        let pose = if i < launch { 2 } else { if i == launch { technique::LAUNCH } else { duel::AIR_STRIKE } };
        assert(m.state[a + 6] == pose && m.state[b + 6] == 5 && m.state[b + 9] > 0);
        hp -= if i < launch { 7 + i } else if i == launch { rise.damage } else { if key == 512 { 13 } else { 5 } };
        assert(m.state[b + 2] == hp);
        if i + 1 == buttons.len {
            assert(i + 1 == technique::AIR_LIMIT || key == 512);
            assert(m.state[down] == duel::DOWN_TICKS);
            break;
        }
        let gap = if i < launch { footwork::interval(hero, i, false, true) } else if i == launch { rise.recovery } else { 3 };
        for j in gap {
            if j > 0 { assert(tick(m, side) == 0); }
            assert(m.state[a + 4] == gap - j && m.state[a + 14] == i + 1);
            assert(m.state[b + 2] == hp && m.state[down] == 0);
            if i < launch {
                assert(m.state[a + 7] == 0 && m.state[b + 7] == 0);
            } else {
                assert(m.state[a + 7] > 0 && m.state[b + 7] > 0);
                assert(m.state[b + 6] == 5 && m.state[b + 9] > 0);
            }
        }
    }
    assert(m.first.length == 0 && m.second.length == 0);
    for i in 10 {
        assert(tick(m, side) == 0 && m.state[b + 2] == hp);
        assert(m.state[b + 7] == 0 && m.state[down] == duel::DOWN_TICKS - i - 1);
    }
    assert(m.state[a + 7] == 0);
}

// Queue the entire string, then count actual contacts across restored
// snapshots. Only a grounded heavy after two confirmed hits can use FORM.
fn ground_chain(hero: i64, side: i64, swapped: bool, buttons: const i64[:], sealed: bool) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let down = match_state::extra(1 - side) + 2;
    let skill = duel::skill(hero);
    m.state[b] = m.state[a] + (if m.state[a] < m.state[b] { 100 } else { -100 });
    if sealed { m.state[a + 13] = 22; }
    queue(m, side, buttons);
    var hits: i64 = 0;
    for i in 22 {
        let hp = m.state[b + 2];
        let step = m.state[a + 16];
        let third_heavy = hits == 2 && buttons[hits] == 512;
        if third_heavy && m.state[a + 4] == 1 {
            // Strip the two openers' spirit gains on the final recovery
            // tick. Different phrases can end on either tick parity.
            m.state[a + 3] = 0;
        }
        let key = tick(m, side);
        if key == 0 {
            assert(m.state[b + 2] == hp && m.state[a + 14] == hits);
            continue;
        }
        assert(key == buttons[hits] && m.state[a + 7] == 0 && m.state[b + 7] == 0);
        if key == 512 {
            let form = third_heavy && !sealed;
            assert(m.state[a + 6] == (if form { duel::FORM } else { 6 }));
            let bonus = if form { 2 + spin::style(hero).damage / 3 } else { 0 };
            assert(hp - m.state[b + 2] == 11 + bonus);
            if third_heavy { assert(m.state[a + 3] == 9 + m.room.tick % 2); }
            // The new pose must still advance or restart a heavy route.
            let next = if duel::expected(skill, step) == 2 { step + 1 } else { if duel::expected(skill, 0) == 2 { 1 } else { 0 } };
            assert(m.state[a + 16] == next);
        } else {
            assert(m.state[a + 6] == 2 && hp - m.state[b + 2] == 7 + hits % 3);
        }
        hits += 1;
        assert(m.state[a + 14] == hits);
        assert(m.state[down] == (if hits == 4 { duel::DOWN_TICKS } else { 0 }));
        if hits == buttons.len { break; }
    }
    assert(hits == buttons.len && m.first.length == 0 && m.second.length == 0);
}

fn guarded_openers(hero: i64, side: i64, swapped: bool) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    queue(m, side, [16, 16, 512]);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let rival = 2 - side;
    var blocked: i64 = 0;
    let gap = footwork::interval(hero, 0, false, false);
    for i in 2 * gap + 1 {
        let held = if blocked < 2 { 128 } else { 0 };
        let now = 2000 + 50 * m.room.tick;
        // The initial string did not connect. Only a fresh press can
        // follow each guard, and neither block earns the third-hit form.
        if m.state[a + 4] == 1 {
            assert(m.first.length == 0 && m.second.length == 0);
            let key = if blocked == 1 { 16 } else { 512 };
            assert(competition::submit(m, side + 1, 8 + i, 5, hero, 0, false, key, now) == side + 1);
        }
        assert(competition::submit(m, rival, 3 + i, 0, 0, 0, false, held, now) == rival);
        let key = tick(m, side);
        if key == 16 { blocked += 1; }
        if key == 512 {
            assert(blocked == 2 && m.state[a + 6] == 6 && m.state[a + 14] == 1);
            assert(m.state[b + 2] == duel::MAX_HP - 1 - 11);
            return;
        }
        if key == 16 { assert(m.state[b + 6] == (if blocked == 1 { duel::PARRY } else { 4 })); }
        assert(m.state[a + 14] == 0 && m.state[b + 2] == duel::MAX_HP - (if blocked == 2 { 1 } else { 0 }));
    }
    assert(false);
}

fn reverse(hero: i64, side: i64, swapped: bool, spirit: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let down = match_state::extra(1 - side) + 2;
    // Tick two has no passive spirit regeneration.
    m.state[a + 3] = spirit;
    queue(m, side, [technique::REVERSE]);
    assert(tick(m, side) == technique::REVERSE);
    if spirit < 20 {
        assert(m.state[a + 3] == spirit && m.state[a + 6] == 0);
        assert(m.state[b + 2] == duel::MAX_HP && m.state[down] == 0);
    } else {
        assert(m.state[a + 3] == spirit - 20 && m.state[a + 6] == technique::SLAM);
        assert(m.state[b + 2] == duel::MAX_HP - technique::profile(hero, technique::SLAM).damage);
        assert(m.state[down] == duel::DOWN_TICKS);
    }
}

fn unconfirmed(hero: i64, side: i64, swapped: bool, blocking: bool) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    if blocking {
        let slot = 2 - side;
        assert(competition::submit(m, slot, 3, 0, 0, 0, false, 128, 2001) == slot);
    } else {
        // A different lane at the same horizontal range.
        m.state[b + 1] = 480;
    }
    queue(m, side, [technique::RISE]);
    assert(tick(m, side) == technique::RISE && m.state[a + 6] == technique::LAUNCH);
    assert(m.state[b + 2] == duel::MAX_HP);
    if blocking { assert(m.state[b + 6] == duel::PARRY); }
    for i in 5 {
        assert(m.state[a + 7] == 0 && m.state[b + 7] == 0);
        assert(m.state[a + 14] == 0 && m.state[b + 9] == 0);
        assert(m.state[match_state::extra(1 - side) + 2] == 0);
        assert(tick(m, side) == 0);
    }
}

fn two_contacts(hero: i64, side: i64, swapped: bool, scenario: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, swapped);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let turn = spin::style(hero);
    m.state[b] = m.state[a] + (if m.state[a] < m.state[b] { 100 } else { -100 });
    m.state[a + 3] = if scenario == 3 { 9 } else { 10 };
    if scenario == 1 { m.state[a + 7] = 9; m.state[b + 7] = 9; }
    queue(m, side, [spin::BUTTON]);
    assert(tick(m, side) == spin::BUTTON);
    if scenario == 3 {
        assert(m.state[a + 3] == 9 && m.state[b + 2] == duel::MAX_HP);
        return;
    }
    assert(m.state[a + 3] == 0 && m.state[a + 6] == spin::WIND);
    assert(m.state[b + 2] == duel::MAX_HP - 3);
    // The second contact reads the new snapshot, even after interruption.
    if scenario == 2 { m.state[b + 1] = 490; }
    if scenario == 4 { m.state[a + 9] = 2; }
    for i in 2 {
        assert(tick(m, side) == 0 && m.state[b + 2] == duel::MAX_HP - 3);
    }
    assert(tick(m, side) == 0);
    if scenario != 4 { assert(m.state[a + 6] == spin::RELEASE); }
    if scenario == 1 { assert(m.state[a + 7] > 0 && m.state[b + 7] > 0); }
    assert(m.state[b + 2] == duel::MAX_HP - 3 - (if scenario == 2 || scenario == 4 { 0 } else { turn.damage }));
    let health = m.state[b + 2];
    for i in 5 { assert(tick(m, side) == 0 && m.state[b + 2] == health); }
}

fn ranged(hero: i64, side: i64, scenario: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let missile = match_state::missile(side);
    let sign = if side == 0 { 1 } else { -1 };
    m.state[a] = if side == 0 { 270 } else { 690 };
    m.state[b] = m.state[a] + sign * 340;
    m.state[a + 3] = if scenario == 4 { 14 } else { 15 };
    queue(m, side, [projectile::BUTTON]);
    assert(tick(m, side) == projectile::BUTTON);
    assert(m.state[b + 2] == duel::MAX_HP);
    if scenario == 4 {
        assert(m.state[a + 3] == 14 && m.state[missile + 2] == 0);
        return;
    }
    assert(m.state[a + 3] == 0 && m.state[a + 6] == projectile::CAST);
    assert(m.state[missile] == m.state[a] && m.state[missile + 2] == side + 1);
    // Continue after the shooter walks off the original line. The path
    // is fixed when cast and the reported damage must only occur once.
    let player = 2 - side;
    for i in 29 {
        let key = if scenario == 1 { 128 } else { if scenario == 2 { 8 } else { if scenario == 3 && i == 2 { 32 } else { 0 } } };
        let now = 2000 + 50 * m.room.tick;
        assert(competition::submit(m, player, 5 + i, if key == 32 { 5 } else { 0 }, 0, 0, false, key, now) == player);
        assert(competition::submit(m, side + 1, 5 + i, 0, hero, 0, false, 4, now) == side + 1);
        let _ = tick(m, side);
        if i < 4 { assert(m.state[b + 2] == duel::MAX_HP); }
        if m.state[missile + 2] != 0 { assert(m.state[missile + 1] == 420); }
    }
    let loss = if scenario == 0 { projectile::damage(hero) } else { if scenario == 1 { 1 } else { 0 } };
    assert(m.state[b + 2] == duel::MAX_HP - loss && m.state[missile + 2] == 0);
}

fn manual_drive(hero: i64, side: i64, delay: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    if m.state[a + 8] == 10 { m.state[match_state::extra(side) + 1] = duel::BURST_TICKS; }
    queue(m, side, [technique::DRIVE]);
    assert(tick(m, side) == technique::DRIVE && m.state[a + 6] == technique::FIRST);
    for i in 2 {
        let wait = delay - 1 + (if i == 0 && hero == 10 { technique::CRANE - 3 } else { 0 });
        for j in wait { assert(tick(m, side) == 0); }
        let now = 2000 + 50 * m.room.tick;
        assert(competition::submit(m, side + 1, 4 + i, 5, hero, 0, false, 16, now) == side + 1);
        assert(tick(m, side) == 16);
        if delay > 5 || hero == 10 && i == 1 {
            assert(m.state[a + 6] == 2);
            return;
        }
        assert(m.state[a + 6] == technique::SECOND + i && m.state[a + 14] == i + 2);
    }
}

// Compare actual recorded button ticks, including an off-route string.
// Four heavy hits must finish before the host discards the input queue.
fn cadence(hero: i64, side: i64, key: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[b] = m.state[a] + (if side == 0 { 90 } else { -90 });
    queue(m, side, [key, key, key, key, key, key]);
    for step in 4 {
        let gap = footwork::interval(hero, step, key == 512, true);
        if key == 16 { assert(gap >= 4 && gap <= 6); }
        else { assert(gap >= 5 && gap <= 8); }
        if hero == 10 { assert(gap == (if key == 16 { 4 } else { 5 })); }
        assert(tick(m, side) == key && m.state[a + 4] == gap);
        assert(m.state[a + 14] == 1 + step);
        if step == 3 { break; }
        for i in gap - 1 {
            assert(tick(m, side) == 0 && m.state[a + 4] == gap - i - 1);
            assert(m.state[a + 14] == 1 + step);
        }
    }
    assert(m.state[match_state::extra(1 - side) + 2] == duel::DOWN_TICKS);
    assert(m.first.length == 0 && m.second.length == 0);
}

fn whiff_cadence(hero: i64, side: i64, key: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[b + 1] = 490;
    let gap = footwork::interval(hero, 0, key == 512, false);
    let hit = footwork::interval(hero, 0, key == 512, true);
    assert(gap == hit + (if key == 16 { 2 } else { 4 }));
    queue(m, side, [key, key, key, key, key, key]);
    assert(tick(m, side) == key && m.state[a + 4] == gap);
    for i in 22 {
        assert(tick(m, side) == 0 && m.state[a + 4] == max(0, gap - i - 1));
        assert(m.state[a + 14] == 0 && m.state[b + 2] == duel::MAX_HP);
    }
    assert(m.first.length == 0 && m.second.length == 0);
    // Cover the last two recovery ticks with guard. Attack as early as
    // possible after releasing. Guard must not advance the firing tick.
    let player = side + 1;
    for i in gap + 1 {
        let guarding = i == gap - 2;
        let press = i == 0 || i == gap - 1;
        let mask = if guarding { 128 } else { if press { key } else { 0 } };
        assert(competition::submit(m, player, 12 + i, if press { 5 } else { 0 }, hero, 0, false,
            mask, 2000 + 50 * m.room.tick) == player);
        let actual = tick(m, side);
        if guarding { assert(m.state[a + 6] == 4); }
        assert(actual == (if i == 0 || i == gap { key } else { mask & 128 }));
        assert(m.state[a + 4] == (if i == gap { gap } else { gap - i }));
    }
}

fn parry_variants(side: i64) {
    for action in [spin::BUTTON, projectile::BUTTON] {
        var m = competition::Match { .. };
        start(m, 10, side, false);
        let a = match_state::fighter(side);
        let b = match_state::fighter(1 - side);
        let origin = m.state[a];
        m.state[b] = m.state[a] + (if side == 0 { 92 } else { -92 });
        queue(m, side, [action]);
        // A projectile fired at this distance arrives on its second tick.
        if action == projectile::BUTTON { assert(tick(m, side) == action); }
        let slot = 2 - side;
        assert(competition::submit(m, slot, 4, 0, 0, 0, false, 128, 2000 + 50 * m.room.tick) == slot);
        let _ = tick(m, side);
        assert(m.state[b + 6] == duel::PARRY && m.state[b + 2] == duel::MAX_HP);
        let recoil = if action == spin::BUTTON { duel::PARRY_PUSH } else { 0 };
        assert(m.state[a] == origin + (if side == 0 { -recoil } else { recoil }));
        assert(competition::submit(m, slot, 5, 0, 0, 0, false, 0, 2000 + 50 * m.room.tick) == slot);
        for i in 7 {
            let _ = tick(m, side);
            assert(m.state[b + 2] == duel::MAX_HP && m.state[a + 6] != spin::RELEASE);
        }
    }
}

// The same grounded step controls both contact distance and lane width.
// Sample one pixel past the edge as well as a hit on the exact boundary.
fn strike_edge(hero: i64, side: i64, heavy: bool, off: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    let step = footwork::advance(hero, 0, heavy);
    let origin = m.state[a];
    let target = origin + dir * (134 + step);
    m.state[b] = target;
    m.state[b + 1] = m.state[a + 1] + footwork::width(hero, 0, heavy) + off;
    let key = if heavy { 512 } else { 16 };
    queue(m, side, [key]);
    assert(tick(m, side) == key && m.state[a] == origin + dir * step);
    let push = if heavy { 20 } else { 5 };
    assert(m.state[b] == target + (if off == 0 { dir * push } else { 0 }));
    assert(m.state[a + 14] == (if off == 0 { 1 } else { 0 }));
}

fn knockback(side: i64, key: i64) {
    var m = competition::Match { .. };
    start(m, 0, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    let target = m.state[a] + dir * 88;
    m.state[b] = target;
    m.state[a + 3] = 100;
    if key != duel::SUPER {
        m.state[a + 14] = 3;
        m.state[a + 15] = 15;
    }
    queue(m, side, [key]);
    assert(tick(m, side) == key);
    let push = if key == duel::SUPER { 124 } else { if key == 512 { 102 } else { 78 } };
    assert(m.state[b] == target + dir * push);
    assert(m.state[match_state::extra(1 - side) + 2] == duel::DOWN_TICKS);
}

// The normal skill, a full-meter super and a skill during burst share
// the same cooldown. Only the latter two add two ticks of casting time.
fn cast_window(hero: i64, side: i64, variant: i64) {
    var m = competition::Match { .. };
    start(m, hero, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    m.state[b] = m.state[a] + (if side == 0 { 90 } else { -90 });
    if variant == 1 { m.state[a + 3] = 100; }
    if variant == 2 { m.state[match_state::extra(side) + 1] = 80; }
    let key = if variant == 1 { duel::SUPER } else { 64 };
    let gap = (if variant == 0 { 13 } else { 15 }) + footwork::weight[hero];
    assert(gap == duel::cast_ticks(hero, variant != 0));
    queue(m, side, [key]);
    assert(tick(m, side) == key && m.state[a + 6] == 3);
    let hp = m.state[b + 2];
    assert(hp < duel::MAX_HP && m.state[a + 4] == gap);
    for i in 1..gap {
        if i == gap - 2 {
            let player = side + 1;
            assert(competition::submit(m, player, 4, 5, hero, 0, false, 16, 2000 + m.room.tick * 50) == player);
        }
        assert(tick(m, side) == 0 && m.state[a + 4] == gap - i);
        assert(m.state[a + 5] == duel::skill(hero).cooldown - i && m.state[b + 2] == hp);
    }
    assert(tick(m, side) == 0 && m.state[a + 6] == 0);
    assert(competition::submit(m, side + 1, 5, 5, hero, 0, false, 16, 2000 + m.room.tick * 50) == side + 1);
    assert(tick(m, side) == 16 && m.state[a + 6] == 2);
}

fn facing_lock(hero: i64, side: i64) {
    for key in [16, 512, 24, 64, duel::SUPER, duel::BURST, technique::RISE, technique::DRIVE, technique::REVERSE, spin::BUTTON, projectile::BUTTON] {
        var m = competition::Match { .. };
        start(m, hero, side, false);
        let a = match_state::fighter(side);
        let b = match_state::fighter(1 - side);
        let face = match_state::extra(side);
        m.state[a + 3] = 100;
        m.state[face] = 2 - side;
        if hero == 10 && key == technique::DRIVE { m.state[face + 1] = duel::BURST_TICKS; }
        let x = m.state[b];
        queue(m, side, [key]);
        assert(tick(m, side) == key);
        let mode = m.state[a + 6];
        let origin = m.state[a];
        let gap = m.state[a + 4];
        assert(competition::submit(m, side + 1, 4, 0, hero, 0, false, 0, 2000 + m.room.tick * 50) == side + 1);
        for i in 1..gap {
            if duel::committed(mode, gap) {
                let now = 2000 + m.room.tick * 50;
                assert(competition::submit(m, side + 1, 4 + i * 2, 5, hero, 0, false, 16, now) == side + 1);
                assert(competition::submit(m, side + 1, 5 + i * 2, 0, hero, 0, false, 128 | (2 - side), now) == side + 1);
                assert(m.first.length == 0 && m.second.length == 0);
            }
            assert(tick(m, side) == 0);
            if technique::active(mode) { assert(m.state[a + 6] == mode); }
            assert(m.state[face] == 2 - side && m.state[a] == origin);
            assert(m.state[b] == x && m.state[b + 2] == duel::MAX_HP && m.state[b + 9] == 0);
        }
    }
}

fn shadow(side: i64, scenario: i64) {
    var m = competition::Match { .. };
    start(m, 10, side, false);
    let a = match_state::fighter(side);
    let b = match_state::fighter(1 - side);
    let dir = if side == 0 { 1 } else { -1 };
    m.state[b] = m.state[a] + dir * (if scenario == 1 { 285 } else { 244 });
    let origin = m.state[a];
    let target = m.state[b];
    if m.state[a + 8] == 10 { m.state[match_state::extra(side) + 1] = duel::BURST_TICKS; }
    queue(m, side, [technique::DRIVE]);
    for i in technique::CRANE {
        if i == technique::RELEASE && scenario == 2 { m.state[b + 1] += 60; }
        if i == technique::RELEASE && scenario == 3 { m.state[b] = origin - dir * 90; }
        if i == technique::RELEASE && scenario == 4 {
            assert(competition::submit(m, 2 - side, 99, 0, 0, 0, false, 128, 2000 + m.room.tick * 50) == 2 - side);
        }
        let _ = tick(m, side);
        let landed = scenario == 0 && i >= technique::RELEASE;
        assert(m.state[a] == origin - (if scenario == 4 && i >= technique::RELEASE { dir * duel::PARRY_PUSH } else { 0 }) && m.state[a + 14] == (if landed { 1 } else { 0 }));
        assert(m.state[b + 2] == duel::MAX_HP - (if landed { technique::profile(10, technique::FIRST).damage } else { 0 }));
        if i < technique::RELEASE { assert(m.state[b] == target && m.state[b + 9] == 0); }
    }
}

fn main() {
    for side in 2 { for scenario in 5 { shadow(side, scenario); } }
    let z = technique::RISE;
    let j: i64 = 16;
    let air = duel::AIR_STRIKE;
    let rise = technique::LAUNCH;
    for side in 2 {
        for hero in 40 { facing_lock(hero, side); }
        parry_variants(side);
        for key in [16, 512, duel::SUPER] { knockback(side, key); }
    }
    for hero in 40 {
        for side in 2 {
            for variant in 3 { cast_window(hero, side, variant); }
            for off in 2 {
                strike_edge(hero, side, false, off);
                strike_edge(hero, side, true, off);
            }
            for delay in [3, 4, 5, 6] { manual_drive(hero, side, delay); }
            for key in [16, 512] {
                cadence(hero, side, key);
                whiff_cadence(hero, side, key);
            }
            for scenario in 5 { ranged(hero, side, scenario); }
            for position in 2 {
                let swapped = position == 1;
                guarded_openers(hero, side, swapped);
                ground_chain(hero, side, swapped, [j, 512], false);
                ground_chain(hero, side, swapped, [j, j, 512], false);
                ground_chain(hero, side, swapped, [j, j, 512], true);
                ground_chain(hero, side, swapped, [j, j, j, j], false);
                juggle(hero, side, swapped, [j, j, z, j, j, j], 2);
                juggle(hero, side, swapped, [z, j, 512], 0);
                chain(hero, side, swapped, [z, j, j, j, j, j], [rise, air, air, air, air, air]);
                chain(hero, side, swapped, [z, z, z, z], [rise, rise, rise, rise]);
                if hero == 10 {
                    for command in [technique::DOWN_FORWARD, technique::DRIVE] { for boost in [0, 1] {
                        var m = competition::Match { .. };
                        start(m, hero, side, swapped);
                        m.state[match_state::extra(side) + 1] = boost;
                        queue(m, side, [command]);
                        assert(tick(m, side) == command);
                        assert(m.state[match_state::fighter(side) + 6] == (if boost == 1 { technique::FIRST } else { 0 }));
                    } }
                } else { chain(hero, side, swapped, [technique::DRIVE, j, j, z], [technique::FIRST, technique::SECOND, technique::THIRD, rise]); }
                for spirit in [19, 20, 61] { reverse(hero, side, swapped, spirit); }
                unconfirmed(hero, side, swapped, true);
                unconfirmed(hero, side, swapped, false);
                for scenario in 5 { two_contacts(hero, side, swapped, scenario); }
            }
        }
    }
    print("ok 40 officers in both seats and directions, J J S W J J J J ground-to-air, S W J J L early knockdown, J/L cadence, drive window, parried spins and missiles, zero-spirit forms, sealed heavies, fourth-hit knockdown, six airborne hits, four launches, drive chain, slam cost, guard, miss, ground and airborne spins, interrupted release, projectile travel, jump and sidestep");
}
