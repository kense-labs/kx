namespace combat;

import engine.application.app;
import engine.domain.ecs;
import games.arena.domain.duel;

fn dispatch(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == 1 { duel::move_both(w); }
    else if key == 2 { duel::settle(w); }
}

fn install(a: app::App&) {
    a.fixed_ms = 50;
    app::add(a, app::FIXED_UPDATE, 1);
    app::add(a, app::FIXED_POST_UPDATE, 2);
}

// Optional deterministic sparring policy. Reads the same components as a
// player and produces normal buttons subject to recovery, costs and range.
fn policy(w: const ecs::World&, id: i64) -> i64 {
    let p = ecs::get(w, id, duel::POS);
    let q = ecs::get(w, 3 - id, duel::POS);
    let s = duel::skill(ecs::get(w, id, duel::HERO).x);
    let dx = duel::distance(p.x - q.x);
    // Spend a normal turn input before attacking after a cross-up.
    if p.x != q.x && ecs::get(w, id, duel::STANCE).x != (if q.x > p.x { 1 } else { 2 }) { return duel::TURN; }
    var keys: i64 = 0;
    if q.y > p.y + 5 { keys |= 8; }
    if q.y < p.y - 5 { keys |= 4; }
    if dx > 82 { keys |= if q.x > p.x { 2 } else { 1 }; }
    if duel::distance(p.y - q.y) > 38 { return keys; }
    let progress = ecs::get(w, id, duel::ROUTE).x;
    if dx < 93 && progress < 3 && ecs::get(w, id, duel::TIMER).y < 6 {
        let next = duel::expected(s, progress);
        if next == 1 { return 16; }
        if next == 2 { return 512; }
        if next == 3 { return if p.x < q.x { 18 } else { 17 }; }
        return 24;
    }
    if dx <= s.reach && ecs::get(w, id, duel::TIMER).y == 0 &&
       ecs::get(w, id, duel::VITAL).y >= s.cost && ecs::get(w, id, duel::DEBUFF).y == 0 {
        return keys | 64;
    }
    if dx <= 108 { return keys | 16; }
    return keys;
}

fn step(a: app::App&, w: ecs::World&, r: ecs::World&, left: i64, right: i64) {
    if ecs::get(w, 0, duel::END).x != 0 {
        duel::clear_supply(w);
        return;
    }
    let a1 = if (left & 256) != 0 { policy(w, 1) } else { left };
    let a2 = if (right & 256) != 0 { policy(w, 2) | (right & duel::PRACTICE) } else { right };
    ecs::put(w, 0, duel::INPUT, a1, a2);
    app::frame(a, w, r, 50, dispatch);
}
