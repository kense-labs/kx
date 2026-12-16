namespace relay;

import src.ecs;
import src.scene;
import src.app;
import src.grid;
import src.agent;
import src.render;

let SCENE: i64 = 401;
let SCORE: i64 = 402;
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

fn install(a: app::App&) {
    app::add(a, app::STARTUP, SCENE);
    app::add(a, app::POST_UPDATE, SCORE);
}

fn dispatch(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == SCENE { setup(w); }
    else if key == agent::DECIDE { agent::decide(w, agent::plan); }
    else if key == grid::MOTION { grid::motion(w); }
    else if key == SCORE { score(w); }
    else if key == render::COPY { render::extract(w, r); }
    else if key == render::RASTER { render::raster(r); }
    else if key == render::PRESENT {
        if ecs::has(w, 0, render::SHOW) { render::present(r); }
    } else { assert(false); }
}

fn configure(a: app::App&, graphics: bool = true) {
    assert(app::plugin(a, 1, install));
    assert(app::plugin(a, 2, grid::install));
    assert(app::plugin(a, 3, agent::install));
    if graphics { assert(app::plugin(a, 4, render::install)); }
    assert(app::compile_schedule(a));
}

fn reset(a: app::App&, w: ecs::World&, r: ecs::World&, show: bool) {
    w.entities.clear();
    w.cells.clear();
    w.pending.clear();
    w.tick = 0;
    a.started = false;
    a.elapsed = 0;
    ecs::put(w, 0, grid::INPUT, 0);
    if show { ecs::put(w, 0, render::SHOW, 1); }
    app::frame(a, w, r, 0, dispatch);
}

fn done(w: const ecs::World&) -> bool {
    return ecs::get(w, 0, grid::RESULT).y != 0;
}

fn step(a: app::App&, w: ecs::World&, r: ecs::World&, action: i64) -> bool {
    if action < 0 || action > agent::AUTO || done(w) { return false; }
    ecs::put(w, 0, grid::INPUT, action);
    let dt = a.fixed_ms;
    app::frame(a, w, r, dt, dispatch);
    return true;
}

fn observe(w: const ecs::World&, r: const ecs::World&, out: u8[>..]&) {
    let id = ecs::query(w, 0, ecs::bit(grid::AGENT));
    let p = ecs::get(w, id, grid::POSITION);
    let result = ecs::get(w, 0, grid::RESULT);
    let size = ecs::get(r, 0, grid::SIZE);
    format(out, "{\"v\":1,\"tick\":", w.tick, ",\"agent\":", id, ",\"x\":", p.x, ",\"y\":", p.y);
    format(out, ",\"action\":", ecs::get(w, id, grid::AGENT).x, ",\"reward\":", result.x);
    format(out, ",\"status\":", result.y, ",\"done\":", done(w), ",\"map\":[");
    for y in size.y {
        if y > 0 { out.push(','); }
        out.push('"');
        render::row(r, y, out);
        out.push('"');
    }
    out.append("]}");
}
