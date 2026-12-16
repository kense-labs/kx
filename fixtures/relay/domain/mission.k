namespace mission;

import engine.domain.ecs;
import fixtures.relay.domain.grid;
import fixtures.relay.domain.scene;

let LIMIT: i64 = 64;

fn setup(w: ecs::World&) {
    var map: u8[>..] = [];
    map.append("#############");
    map.append("#@..#.......#");
    map.append("#.#.#.#####.#");
    map.append("#.#...#...#.#");
    map.append("#.#####.#.#.#");
    map.append("#.......#..G#");
    map.append("#############");
    var assets = scene::Assets { .. };
    let handle = scene::load(assets, map, 13);
    assert(scene::instantiate(assets, handle, w));
    ecs::put(w, 0, grid::RESULT, 0, 0);
}

fn score(w: ecs::World&) {
    for msg in w.messages {
        if !ecs::has(w, msg.entity, grid::AGENT) { continue; }
        if msg.topic == grid::MOVED && grid::occupied(w, msg.data, grid::GOAL) {
            ecs::put(w, 0, grid::RESULT, 100, 1);
        } else {
            let reward = if msg.topic == grid::BLOCKED { -5 } else { -1 };
            let status = if w.tick >= LIMIT { 2 } else { 0 };
            ecs::put(w, 0, grid::RESULT, reward, status);
        }
    }
}
