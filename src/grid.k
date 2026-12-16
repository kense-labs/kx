namespace grid;

import src.ecs;
import src.app;

// Component keys. Entity zero uses a separate resource key space.
let POSITION: i64 = 0;
let SPRITE: i64 = 1;
let SOLID: i64 = 2;
let AGENT: i64 = 3;
let GOAL: i64 = 4;
let VELOCITY: i64 = 5;

let SIZE: i64 = 0;
let INPUT: i64 = 1;
let RESULT: i64 = 2;
let MOVED: i64 = 1;
let BLOCKED: i64 = 2;
let MOTION: i64 = 101;

fn install(a: app::App&) {
    app::add(a, app::FIXED_UPDATE, MOTION);
}

fn tile(w: ecs::World&, x: i64, y: i64, glyph: u8, tag: i64) -> i64 {
    let id = ecs::spawn(w);
    ecs::put(w, id, POSITION, x, y);
    ecs::put(w, id, SPRITE, glyph);
    ecs::put(w, id, tag, 1);
    return id;
}

fn inside(size: ecs::Value, p: ecs::Value) -> bool {
    return p.x >= 0 && p.y >= 0 && p.x < size.x && p.y < size.y;
}

fn index(size: ecs::Value, p: ecs::Value) -> i64 {
    return p.y * size.x + p.x;
}

fn occupied(w: const ecs::World&, p: ecs::Value, tag: i64) -> bool {
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(POSITION) | ecs::bit(tag));
        if id == 0 { return false; }
        let pos = ecs::get(w, id, POSITION);
        if pos.x == p.x && pos.y == p.y { return true; }
    }
    return false;
}

fn motion(w: ecs::World&) {
    let size = ecs::get(w, 0, SIZE);
    var id: i64 = 0;
    while true {
        id = ecs::query(w, id, ecs::bit(POSITION) | ecs::bit(VELOCITY));
        if id == 0 { break; }
        let p = ecs::get(w, id, POSITION);
        let v = ecs::get(w, id, VELOCITY);
        let next = ecs::Value { x: p.x + v.x, y: p.y + v.y };
        if !inside(size, next) || occupied(w, next, SOLID) {
            ecs::emit(w, BLOCKED, id, p);
        } else {
            ecs::put(w, id, POSITION, next.x, next.y);
            ecs::emit(w, MOVED, id, next);
        }
    }
}
