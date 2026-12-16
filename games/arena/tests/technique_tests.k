import engine.application.app;
import engine.domain.ecs;
import engine.domain.input;
import games.arena.domain.duel;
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
    assert(competition::advance(m, 2000 + m.room.tick * 50, simulate));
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
    for i in 24 {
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
            // tick. The next tick has no passive spirit regeneration.
            assert(m.room.tick % 2 == 1);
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
            if third_heavy { assert(m.state[a + 3] == 9); }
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
    for i in 16 {
        let held = if blocked < 2 { 128 } else { 0 };
        assert(competition::submit(m, rival, 3 + i, 0, 0, 0, false, held, 2000 + 50 * m.room.tick) == rival);
        let key = tick(m, side);
        if key == 16 { blocked += 1; }
        if key == 512 {
            assert(blocked == 2 && m.state[a + 6] == 6 && m.state[a + 14] == 1);
            assert(m.state[b + 2] == duel::MAX_HP - 2 - 11);
            return;
        }
        assert(m.state[a + 14] == 0 && m.state[b + 2] == duel::MAX_HP - blocked);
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
    assert(m.state[b + 2] == duel::MAX_HP - (if blocking { 1 } else { 0 }));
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

fn main() {
    let z = technique::RISE;
    let j: i64 = 16;
    let air = duel::AIR_STRIKE;
    let rise = technique::LAUNCH;
    for hero in 40 {
        for side in 2 {
            for scenario in 5 { ranged(hero, side, scenario); }
            for position in 2 {
                let swapped = position == 1;
                guarded_openers(hero, side, swapped);
                ground_chain(hero, side, swapped, [j, 512], false);
                ground_chain(hero, side, swapped, [j, j, 512], false);
                ground_chain(hero, side, swapped, [j, j, 512], true);
                ground_chain(hero, side, swapped, [j, j, j, j], false);
                chain(hero, side, swapped, [z, j, j, j, j, j], [rise, air, air, air, air, air]);
                chain(hero, side, swapped, [z, z, z, z], [rise, rise, rise, rise]);
                chain(hero, side, swapped, [technique::DRIVE, j, j, z], [technique::FIRST, technique::SECOND, technique::THIRD, rise]);
                for spirit in [19, 20, 61] { reverse(hero, side, swapped, spirit); }
                unconfirmed(hero, side, swapped, true);
                unconfirmed(hero, side, swapped, false);
                for scenario in 5 { two_contacts(hero, side, swapped, scenario); }
            }
        }
    }
    print("ok 40 officers in both seats and directions, zero-spirit forms, sealed heavies, fourth-hit knockdown, six airborne hits, four launches, drive chain, slam cost, guard, miss, ground and airborne spins, interrupted release, projectile travel, jump and sidestep");
}
