namespace projectile;

import engine.domain.ecs;
import games.arena.domain.roster;

let BUTTON: i64 = 4194304;
let CAST:   i64 = 23;
let COST:   i64 = 15;
// Per-entity component keys, separate from world resources.
let ORIGIN: i64 = 9;
let FLIGHT: i64 = 10;

fn clear(w: ecs::World&, id: i64) {
    ecs::put(w, id, ORIGIN, 0, 0);
    ecs::put(w, id, FLIGHT, 0, 0);
}

fn start(w: ecs::World&, id: i64, origin: ecs::Value, face: i64) {
    ecs::put(w, id, ORIGIN, origin.x, origin.y);
    ecs::put(w, id, FLIGHT, face, 0);
}

fn speed(hero: i64) -> i64 { return 30 + roster::skill(hero).style * 2; }
fn damage(hero: i64) -> i64 { return 7 + roster::skill(hero).damage / 5; }
fn lifetime(hero: i64) -> i64 { return 3 + (470 + roster::skill(hero).reach) / speed(hero); }

// Age 1 is the wind-up tick. Only the fixed-step guest can confirm a hit.
// Both renderers interpolate the same trajectory in between snapshots.
fn distance(hero: i64, ms: i64) -> i64 {
    if ms <= 50 { return 48; }
    return 48 + speed(hero) * (ms - 50) / 50;
}

fn step(w: ecs::World&, id: i64, hero: i64, target: ecs::Value, vulnerable: bool) -> i64 {
    let flight = ecs::get(w, id, FLIGHT);
    if flight.x == 0 { return 0; }
    let age = flight.y + 1;
    let origin = ecs::get(w, id, ORIGIN);
    let dir = if flight.x == 1 { 1 } else { -1 };
    let along = dir * (target.x - origin.x);
    let depth = target.y - origin.y;
    let end = distance(hero, age * 50);
    let begin = if age <= 2 { 0 } else { end - speed(hero) };
    if age > 1 && vulnerable && depth >= -30 && depth <= 30 &&
        along > 0 && along >= begin - 18 && along <= end + 18 {
        clear(w, id);
        return dir;
    }
    let x = origin.x + end * dir;
    if age >= lifetime(hero) || x < 0 || x > 960 { clear(w, id); }
    else { ecs::put(w, id, FLIGHT, flight.x, age); }
    return 0;
}
