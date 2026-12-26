namespace spatial;

import engine.domain.ecs;

// Integer world units. Movable bodies use root transforms. Children inherit
// translation and may carry local offsets (sockets, effects and labels).
let LOCAL:     i64 = 16;
let GLOBAL:    i64 = 17;
let PARENT:    i64 = 18;
let BODY:      i64 = 19; // positive half extents
let VELOCITY:  i64 = 20; // displacement per fixed tick
let STATIC:    i64 = 21;
let CONTACT:   i64 = 501;
let INTEGRATE: i64 = 502;
let PROPAGATE: i64 = 503;

fn attach(w: ecs::World&, child: i64, parent: i64) -> bool {
    if child <= 0 || parent <= 0 || !ecs::has(w, child, LOCAL) { return false; }
    var node = parent;
    for i in w.entities.len {
        if node == child || !ecs::has(w, node, LOCAL) { return false; }
        if !ecs::has(w, node, PARENT) {
            ecs::put(w, child, PARENT, parent);
            return true;
        }
        node = ecs::get(w, node, PARENT).x;
    }
    return false;
}

fn propagate(w: ecs::World&) {
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(LOCAL));
        if id == 0 { break; }
        var p = ecs::get(w, id, LOCAL);
        var node = id;
        var depth: i64 = 0;
        while ecs::has(w, node, PARENT) {
            let parent = ecs::get(w, node, PARENT).x;
            if !ecs::has(w, parent, LOCAL) || depth >= w.entities.len {
                ecs::remove(w, node, PARENT);
                break;
            }
            let offset = ecs::get(w, parent, LOCAL);
            p.x += offset.x;
            p.y += offset.y;
            node = parent;
            depth += 1;
        }
        ecs::put(w, id, GLOBAL, p.x, p.y);
    }
}

// Formal non-negative magnitude & sweep-stop bounds (native K compiler + SMT verified).
fn abs_clamped(n: i64) -> i64
    requires n >= -1000000000 && n <= 1000000000
    ensures result >= 0 && result <= 1000000000
{
    if n < 0 { return -n; }
    return n;
}

fn clamp_travel_pos(gap: i64, radius: i64, travel: i64) -> i64
    requires travel > 0 && radius >= 0 && gap >= radius && gap - radius <= travel
    ensures result >= 0 && result <= travel
{
    return gap - radius;
}

fn abs(n: i64) -> i64 {
    if n >= -1000000000 && n <= 1000000000 { return abs_clamped(n); }
    if n < 0 { return -n; }
    return n;
}

fn overlaps(a: ecs::Value, half_a: ecs::Value, b: ecs::Value, half_b: ecs::Value) -> bool {
    return abs(a.x - b.x) < half_a.x + half_b.x && abs(a.y - b.y) < half_a.y + half_b.y;
}

// Sweep one axis, stopping at the nearest surface even on a large displacement.
fn sweep(w: const ecs::World&, p: ecs::Value, half: ecs::Value, delta: i64, vertical: bool) -> i64, i64 {
    var travel = delta;
    var hit: i64 = 0;
    var id:  i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(STATIC) | ecs::bit(BODY) | ecs::bit(LOCAL), ecs::bit(PARENT));
        if id == 0 { break; }
        let q = ecs::get(w, id, LOCAL);
        let box = ecs::get(w, id, BODY);
        var gap = q.x - p.x;
        var radius = box.x + half.x;
        if vertical {
            if abs(gap) >= radius { continue; }
            gap = q.y - p.y;
            radius = box.y + half.y;
        } else if abs(q.y - p.y) >= box.y + half.y { continue; }
        if travel > 0 && gap >= radius && radius >= 0 && gap - radius <= travel {
            travel = clamp_travel_pos(gap, radius, travel);
            hit = id;
        } else if travel < 0 && gap <= -radius && gap + radius >= travel {
            travel = gap + radius;
            hit = id;
        }
    }
    return travel, hit;
}

fn integrate(w: ecs::World&) {
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(LOCAL) | ecs::bit(BODY) | ecs::bit(VELOCITY),
            ecs::bit(STATIC) | ecs::bit(PARENT));
        if id == 0 { break; }
        var p = ecs::get(w, id, LOCAL);
        let half = ecs::get(w, id, BODY);
        let v = ecs::get(w, id, VELOCITY);
        let dx, xhit = sweep(w, p, half, v.x, false);
        p.x += dx;
        let dy, yhit = sweep(w, p, half, v.y, true);
        ecs::put(w, id, LOCAL, p.x, p.y + dy);
        if xhit != 0 || yhit != 0 {
            ecs::emit(w, CONTACT, id, ecs::Value { x: xhit, y: yhit });
            ecs::put(w, id, VELOCITY, if xhit != 0 { 0 } else { v.x }, if yhit != 0 { 0 } else { v.y });
        }
    }
}
