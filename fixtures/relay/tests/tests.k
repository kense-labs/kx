import engine.application.app;
import engine.domain.ecs;
import engine.domain.learning;
import fixtures.relay.application.agent;
import fixtures.relay.application.relay;
import fixtures.relay.application.render;
import fixtures.relay.domain.grid;
import fixtures.relay.domain.mission;
import fixtures.relay.domain.scene;
import fixtures.relay.interfaces.observation;

struct Health {
    current: i64,
    maximum: i64,
    immune:  bool,
}

fn world_test() {
    var w = ecs::World { .. };
    let a = ecs::spawn(w);
    let b = ecs::spawn(w);
    ecs::put(w, 0, 7, 42);
    ecs::put(w, a, 7, 1);
    ecs::put(w, b, 7, 2);
    ecs::put(w, b, 31, 3);
    assert(ecs::query(w, 0, ecs::bit(7)) == a);
    assert(ecs::query(w, a, ecs::bit(7), ecs::bit(31)) == 0);
    assert(ecs::query(w, 0, ecs::bit(7) | ecs::bit(31)) == b);
    ecs::remove(w, a, 7);
    ecs::despawn(w, b);
    ecs::defer_put(w, b, 7, ecs::Value { x: 9, .. });
    assert(ecs::has(w, a, 7) && ecs::live(w, b));
    ecs::flush(w);
    assert(!ecs::has(w, a, 7) && !ecs::live(w, b));
    assert(ecs::spawn(w) > b);
    assert(ecs::get(w, 0, 7).x == 42);
    var health = ecs::Column<Health> { kind: 10, .. };
    ecs::insert(w, health, a, Health { current: 5, maximum: 10, immune: false });
    ecs::insert(w, health, a, Health { current: 8, maximum: 10, immune: true });
    assert(health.items.len == 1);
    assert(ecs::query(w, 0, ecs::bit(10)) == a);
    assert(ecs::read_component(w, health, a).immune);
    ecs::remove(w, a, 10);
    ecs::flush(w);
    assert(ecs::query(w, 0, ecs::bit(10)) == 0);
    print("ok ecs");
}

fn install(a: app::App&) {
    app::add(a, app::STARTUP, 1);
    app::add(a, app::UPDATE, 4, 3);
    app::add(a, app::UPDATE, 3);
    app::add(a, app::FIXED_UPDATE, 2);
    app::add(a, app::EXTRACT, 5);
}

fn dispatch(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == 1 { ecs::put(w, 0, 0, 0); }
    let prev = ecs::get(w, 0, 0).x;
    ecs::put(w, 0, 0, prev * 10 + key);
    if key == 2 { ecs::emit(w, 1, 0, ecs::Value { .. }); }
    if key == 3 { ecs::defer_put(w, 0, 1, ecs::Value { x: w.tick, .. }); }
    if key == 5 { ecs::put(r, 0, 0, ecs::get(w, 0, 1).x); }
}

fn schedule_test() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(app::plugin(a, 1, install));
    assert(!app::plugin(a, 1, install));
    assert(app::compile_schedule(a));
    assert(!app::plugin(a, 2, install));
    app::frame(a, w, r, 33, dispatch);
    assert(ecs::get(w, 0, 0).x == 122345 && w.messages.len == 2);
    assert(ecs::get(r, 0, 0).x == 2 && a.elapsed == 1);
    app::frame(a, w, r, 14, dispatch);
    assert(ecs::get(w, 0, 0).x == 122345345 && w.messages.len == 0);
    app::frame(a, w, r, 1, dispatch);
    assert(w.tick == 3 && a.elapsed == 0);
    var cycle = app::App { .. };
    app::add(cycle, 1, 1, 2);
    app::add(cycle, 1, 2, 1);
    assert(!app::compile_schedule(cycle));
    var invalid = app::App { .. };
    app::add(invalid, 1, 1, 2);
    assert(!app::compile_schedule(invalid));
    app::add(invalid, 1, 2);
    assert(app::compile_schedule(invalid));
    var dup = app::App { .. };
    app::add(dup, 1, 1);
    app::add(dup, 2, 1);
    assert(!app::compile_schedule(dup));
    print("ok schedule");
}

fn scene_test() {
    var assets = scene::Assets { .. };
    assert(scene::load(assets, "@.G", 2) == 0);
    assert(scene::load(assets, "@?G", 3) == 0);
    assert(scene::load(assets, "...", 3) == 0);
    assert(assets.bytes.len == 0);
    assert(scene::load(assets, "@G", 2) == 1);
    let handle = scene::load(assets, "@#G", 3);
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(!scene::instantiate(assets, 0, w));
    assert(scene::instantiate(assets, handle, w));
    assert(!scene::instantiate(assets, handle, w));
    assert(agent::plan(w, 1) == 0);
    render::extract(w, r);
    ecs::put(w, 1, grid::POSITION, 2, 0);
    render::raster(r);
    var line: u8[>..] = [];
    render::row(r, 0, line);
    assert(line == "@#G");
    render::extract(w, r);
    render::raster(r);
    line.clear();
    render::row(r, 0, line);
    assert(line == ".#@");
    print("ok scene, planning and render isolation");
}

fn episode_test() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    relay::configure(a);
    relay::reset(a, w, r);
    assert(!relay::step(a, w, r, agent::parse("teleport")));
    assert(!relay::step(a, w, r, 6) && w.tick == 0);
    assert(relay::step(a, w, r, agent::parse("up")));
    assert(ecs::get(w, 0, grid::RESULT).x == -5);
    var trace:   u8[>..]  = [];
    var replay:  u8[>..]  = [];
    var actions: i64[>..] = [];
    relay::reset(a, w, r);
    let id = ecs::query(w, 0, ecs::bit(grid::AGENT));
    while !relay::done(w) {
        assert(relay::step(a, w, r, agent::AUTO));
        actions.push(ecs::get(w, id, grid::AGENT).x);
        observation::observe(w, r, trace);
    }
    assert(w.tick == 18 && ecs::get(w, 0, grid::RESULT).x == 100);
    assert(!relay::step(a, w, r, 1) && w.tick == 18);
    relay::reset(a, w, r);
    for action in actions {
        assert(relay::step(a, w, r, action));
        observation::observe(w, r, replay);
    }
    assert(trace == replay);
    relay::reset(a, w, r);
    for i in mission::LIMIT { assert(relay::step(a, w, r, 0)); }
    assert(ecs::get(w, 0, grid::RESULT).y == 2);
    print("ok episode, invalid actions and deterministic replay");
}

fn main() {
    world_test();
    schedule_test();
    scene_test();
    episode_test();
    var q = learning::Table { .. };
    learning::init(q, 2, 2);
    learning::learn(q, 1, 1, 10, 0, true);
    learning::learn(q, 0, 2, -1, 1, false);
    assert(learning::best(q, 0) == 2 && q.values[1] == 9);
    print("ok learning");
}
