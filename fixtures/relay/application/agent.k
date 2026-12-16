namespace agent;

import engine.application.app;
import engine.domain.ecs;
import fixtures.relay.domain.grid;

let DECIDE: i64 = 201;
let AUTO:   i64 = 5;

fn install(a: app::App&) {
    app::add(a, app::PRE_UPDATE, DECIDE);
}

fn parse(s: const u8[:]) -> i64 {
    if s == "wait" { return 0; }
    if s == "right" { return 1; }
    if s == "down" { return 2; }
    if s == "left" { return 3; }
    if s == "up" { return 4; }
    if s == "auto" { return AUTO; }
    return -1;
}

fn delta(action: i64) -> ecs::Value {
    if action == 1 { return ecs::Value { x: 1, .. }; }
    if action == 2 { return ecs::Value { y: 1, .. }; }
    if action == 3 { return ecs::Value { x: -1, .. }; }
    if action == 4 { return ecs::Value { y: -1, .. }; }
    return ecs::Value { .. };
}

// Breadth-first search propagates just the first action on each shortest path.
// Equal distances resolve in action order. Unreachable goals produce wait.
fn plan(w: const ecs::World&, id: i64) -> i64 {
    let size = ecs::get(w, 0, grid::SIZE);
    let origin = ecs::get(w, id, grid::POSITION);
    var seen:  i64[>..]        = [];
    var queue: ecs::Value[>..] = [];
    for i in size.x * size.y { seen.push(-1); }
    var item: i64 = 0;
    while true {
        item = ecs::query(w, item, ecs::bit(grid::POSITION));
        if item == 0 { break; }
        let pos = ecs::get(w, item, grid::POSITION);
        if !grid::inside(size, pos) { continue; }
        let cell = grid::index(size, pos);
        if ecs::has(w, item, grid::SOLID) { seen[cell] = -2; }
        if ecs::has(w, item, grid::GOAL) && seen[cell] != -2 { seen[cell] = -3; }
    }
    if !grid::inside(size, origin) { return 0; }
    let start = grid::index(size, origin);
    if seen[start] == -3 { return 0; }
    seen[start] = 0;
    queue.push(origin);
    var head: i64 = 0;
    while head < queue.len {
        let p = queue[head];
        head += 1;
        let first = seen[grid::index(size, p)];
        for i in 4 {
            let d = delta(i + 1);
            let next = ecs::Value { x: p.x + d.x, y: p.y + d.y };
            if !grid::inside(size, next) { continue; }
            let cell = grid::index(size, next);
            let action = if first == 0 { i + 1 } else { first };
            if seen[cell] == -3 { return action; }
            if seen[cell] == -1 {
                seen[cell] = action;
                queue.push(next);
            }
        }
    }
    return 0;
}

fn decide<Policy: fn(const ecs::World&, i64) -> i64>(w: ecs::World&) {
    let input = ecs::get(w, 0, grid::INPUT).x;
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(grid::AGENT) | ecs::bit(grid::POSITION));
        if id == 0 { break; }
        let action = if input == AUTO { Policy(w, id) } else { input };
        let v = delta(action);
        ecs::put(w, id, grid::AGENT, action);
        ecs::defer_put(w, id, grid::VELOCITY, v);
    }
}
