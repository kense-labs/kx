namespace relay;

import engine.application.app;
import engine.domain.ecs;
import fixtures.relay.application.agent;
import fixtures.relay.application.render;
import fixtures.relay.domain.grid;
import fixtures.relay.domain.mission;

let SCENE: i64 = 401;
let SCORE: i64 = 402;

fn install(a: app::App&) {
    app::add(a, app::STARTUP, SCENE);
    app::add(a, app::FIXED_UPDATE, grid::MOTION);
    app::add(a, app::POST_UPDATE, SCORE);
}

fn dispatch(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == SCENE { mission::setup(w); }
    else if key == agent::DECIDE { agent::decide(w, agent::plan); }
    else if key == grid::MOTION { grid::motion(w); }
    else if key == SCORE { mission::score(w); }
    else if key == render::COPY { render::extract(w, r); }
    else if key == render::RASTER { render::raster(r); }
    else { assert(false); }
}

fn configure(a: app::App&, graphics: bool = true) {
    assert(app::plugin(a, 1, install));
    assert(app::plugin(a, 3, agent::install));
    if graphics { assert(app::plugin(a, 4, render::install)); }
    assert(app::compile_schedule(a));
}

fn reset(a: app::App&, w: ecs::World&, r: ecs::World&) {
    ecs::reset(w);
    a.started = false;
    a.elapsed = 0;
    ecs::put(w, 0, grid::INPUT, 0);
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
