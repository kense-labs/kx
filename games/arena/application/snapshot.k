namespace match_state;

import engine.domain.ecs;
import games.arena.domain.duel;
import games.arena.domain.projectile;

// Guest snapshot: tick, result, two contiguous fighters, two status blocks,
// two projectile blocks, then four reserved legacy slots. Each block keeps the
// origin and flight of the projectile belonging to the same fighter.
let FIRST:         i64 = 2;
let FIELDS:        i64 = duel::ROUTE + 1;
let WIDTH:         i64 = 2 * FIELDS;
let EXTRA:         i64 = FIRST + 2 * WIDTH;
let STATUS_WIDTH:  i64 = 4;
let MISSILES:      i64 = EXTRA + 2 * STATUS_WIDTH;
let MISSILE_WIDTH: i64 = 4;
let SUPPLY:        i64 = MISSILES + 2 * MISSILE_WIDTH;
let STATE_SIZE:    i64 = SUPPLY + 4;

fn fighter(side: i64) -> i64 { return FIRST + side * WIDTH; }
fn extra(side: i64) -> i64 { return EXTRA + side * STATUS_WIDTH; }
fn missile(side: i64) -> i64 { return MISSILES + side * MISSILE_WIDTH; }

// Native packets wrap the snapshot in room metadata and a controller flag.
// A lobby packet omits the entire guest snapshot.
let HEADER:     i64 = 11;
let LOBBY:      i64 = HEADER + 1;
let TICK:       i64 = HEADER;
let RESULT:     i64 = HEADER + 1;
let LEFT:       i64 = HEADER + FIRST;
let RIGHT:      i64 = LEFT + WIDTH;
let STATUS:     i64 = HEADER + EXTRA;
let ITEMS:      i64 = HEADER + SUPPLY;
let CONTROLLER: i64 = HEADER + STATE_SIZE;
let PACKET:     i64 = CONTROLLER + 1;

fn actor(side: i64) -> i64 { return HEADER + fighter(side); }
fn status(side: i64) -> i64 { return HEADER + extra(side); }
fn shot(side: i64) -> i64 { return HEADER + missile(side); }

fn capture(w: const ecs::World&, data: i64[>..]&) {
    data.clear();
    data.push(w.tick);
    data.push(ecs::get(w, 0, duel::END).x);
    for side in 2 {
        for kind in FIELDS {
            let value = ecs::get(w, side + 1, kind);
            data.push(value.x);
            data.push(value.y);
        }
    }
    for side in 2 {
        for kind in [duel::STANCE, duel::RECOVERY] {
            let value = ecs::get(w, side + 1, kind);
            data.push(value.x);
            data.push(value.y);
        }
    }
    for side in 2 {
        for kind in [projectile::ORIGIN, projectile::FLIGHT] {
            let value = ecs::get(w, side + 1, kind);
            data.push(value.x);
            data.push(value.y);
        }
    }
    for kind in [duel::SUPPLY, duel::DROP_POS] {
        let value = ecs::get(w, 0, kind);
        data.push(value.x);
        data.push(value.y);
    }
    assert(data.len == STATE_SIZE);
}

fn restore(w: ecs::World&, data: const i64[:]) {
    assert(data.len == STATE_SIZE);
    ecs::put(w, 0, duel::SUPPLY, data[SUPPLY], data[SUPPLY + 1]);
    ecs::put(w, 0, duel::DROP_POS, data[SUPPLY + 2], data[SUPPLY + 3]);
    w.tick = data[0];
    ecs::put(w, 0, duel::END, data[1]);
    for side in 2 {
        let id = ecs::spawn(w);
        for kind in FIELDS {
            let index = fighter(side) + kind * 2;
            ecs::put(w, id, kind, data[index], data[index + 1]);
        }
        let start = extra(side);
        ecs::put(w, id, duel::STANCE, data[start], data[start + 1]);
        ecs::put(w, id, duel::RECOVERY, data[start + 2], data[start + 3]);
        let origin = missile(side);
        ecs::put(w, id, projectile::ORIGIN, data[origin], data[origin + 1]);
        ecs::put(w, id, projectile::FLIGHT, data[origin + 2], data[origin + 3]);
    }
}
