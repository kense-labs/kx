import engine.domain.timing;
import engine.interfaces.engine;
import engine.application.plugins;
import engine.domain.session;
import engine.application.sprite;
import engine.domain.snapshot;
import engine.domain.ecs;
import engine.application.app;
import engine.domain.input;
import engine.domain.animation;
import engine.domain.spatial;

fn systems(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == spatial::INTEGRATE { spatial::integrate(w); }
    else if key == spatial::PROPAGATE { spatial::propagate(w); }
    else if key == animation::ADVANCE { animation::advance(w); }
    else { ecs::emit(w, key, 0, ecs::Value { .. }); }
}

fn storage() {
    var w = ecs::World { .. };
    let id = ecs::spawn(w);
    for k in 32 { ecs::put(w, id, k, k); }
    let checkpoint = w.revision;
    for k in 16 { ecs::remove(w, id, k * 2); }
    ecs::flush(w);
    for k in 16 { ecs::put(w, id, k * 2, k * 2); }
    for k in 32 {
        assert(ecs::get(w, id, k).x == k);
        assert(ecs::changed(w, id, k, checkpoint) == (k % 2 == 0));
    }
    for i in 500 {
        let temp = ecs::spawn(w);
        ecs::put(w, temp, 0, 1);
        ecs::despawn(w, temp);
        ecs::flush(w);
    }
    assert(w.cells.len == 33);
    ecs::reset(w);
    assert(w.cells.len == 0 && w.free == -1);
    print("ok sparse storage and change tracking");
}

fn timing() {
    var schedule = app::App { max_steps: 2, .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    app::add(schedule, app::UPDATE, 3, 1);
    app::depends(schedule, 3, 2);
    app::add(schedule, app::UPDATE, 2);
    app::add(schedule, app::UPDATE, 1);
    app::add(schedule, app::UPDATE, 4, 0, 1);
    assert(app::compile_schedule(schedule));
    app::frame(schedule, w, r, 80, systems);
    assert(w.tick == 2 && schedule.elapsed == 48);
    assert(w.messages.len == 3 && w.messages[0].topic == 2 && w.messages[2].topic == 3);
    schedule.state = 1;
    app::frame(schedule, w, r, 0, systems);
    assert(w.tick == 4 && w.messages.len == 4);
    app::frame(schedule, w, r, 0, systems);
    assert(w.tick == 5 && schedule.elapsed == 0);
    print("ok graph, state and catch-up");
}

fn space() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(app::plugin(a, 1, plugins::spatial_plugin));
    assert(app::plugin(a, 2, plugins::animation_plugin));
    assert(app::compile_schedule(a));
    let id = ecs::spawn(w);
    ecs::put(w, id, spatial::LOCAL, 0, 0);
    ecs::put(w, id, spatial::BODY, 4, 4);
    ecs::put(w, id, spatial::VELOCITY, 100, 5);
    let child = ecs::spawn(w);
    ecs::put(w, child, spatial::LOCAL, 3, 2);
    assert(spatial::attach(w, child, id));
    assert(!spatial::attach(w, id, child));
    for i in 2 {
        let wall = ecs::spawn(w);
        ecs::put(w, wall, spatial::LOCAL, 80 - 50 * i, 0);
        ecs::put(w, wall, spatial::BODY, 1, 40);
        ecs::put(w, wall, spatial::STATIC, 1);
    }
    animation::play(w, id, 10, 3, 2, false);
    animation::play(w, child, 20, 2, 1, true);
    app::frame(a, w, r, 16, systems);
    assert(ecs::get(w, id, spatial::LOCAL).x == 25);
    assert(ecs::get(w, child, spatial::GLOBAL).x == 28);
    assert(ecs::get(w, child, spatial::GLOBAL).y == 7);
    assert(w.messages.len == 1 && w.messages[0].data.x == 4);
    assert(ecs::get(w, child, animation::FRAME).x == 21);
    app::frame(a, w, r, 80, systems);
    assert(ecs::get(w, child, animation::FRAME).x == 20);
    assert(ecs::get(w, id, animation::FRAME).x == 12);
    assert(w.messages.len == 1 && w.messages[0].topic == animation::FINISHED);
    ecs::despawn(w, id);
    ecs::flush(w);
    app::frame(a, w, r, 16, systems);
    assert(w.messages.len == 0 && !ecs::has(w, child, spatial::PARENT));
    print("ok swept collisions, hierarchy and animation");
}

fn packets() {
    var c = input::Channel { .. };
    assert(input::submit(c, 1, 16, 10));
    assert(!input::submit(c, 1, 32, 11));
    assert(input::submit(c, 3, 0, 12));
    assert(!input::submit(c, 2, 32, 13));
    assert(input::sample(c, 50, 200) == 16);
    assert(input::sample(c, 100, 200) == 0);
    assert(input::submit(c, 4, 1, 150));
    assert(input::sample(c, 350, 200) == 0);
    var history = input::History { capacity: 3, .. };
    for i in 5 { assert(input::record(history, input::Frame { tick: i + 1, left: i, right: 0 })); }
    let _, stale = input::lookup(history, 2);
    let f, ok = input::lookup(history, 4);
    assert(!stale && ok && f.left == 3);
    assert(!input::record(history, f));
    print("ok input ordering, expiry and replay ring");
}

fn graphics() {
    var w = ecs::World { .. };
    var r = sprite::Renderer { .. };
    assert(sprite::resize(r, 3, 2));
    let red:    i64    = 4278190335;
    let blue:   i64    = 65535;
    let pixels: i64[4] = [0, 0, red, blue];
    let handle = sprite::upload(r, 2, 1, pixels[..]);
    assert(handle == 1);
    let id = ecs::spawn(w);
    ecs::put(w, 0, sprite::CAMERA, 5, 4);
    ecs::put(w, id, spatial::GLOBAL, 4, 4);
    ecs::put(w, id, sprite::IMAGE, handle, 3);
    ecs::put(w, id, sprite::SCALE, -2, 1);
    ecs::put(w, id, animation::FRAME, 1);
    sprite::extract(w, r);
    ecs::put(w, id, spatial::GLOBAL, 300, 400);
    sprite::draw(r, 0);
    assert(r.pixels[0] == blue && r.pixels[1] == red && r.pixels[2] == red);
    assert(r.pixels[3] == 0);
    sprite::extract(w, r);
    sprite::draw(r, 0);
    assert(r.pixels[0] == 0);
    assert(sprite::over(4278190208, blue) == 2147516415);
    print("ok sprite atlas, mirroring, clipping, alpha and camera");
}

fn rollback() {
    var w = ecs::World { .. };
    var s = snapshot::State { .. };
    let a = ecs::spawn(w);
    let b = ecs::spawn(w);
    ecs::put(w, a, 1, 9, -5);
    ecs::put(w, 0, 4, 30);
    ecs::despawn(w, b);
    assert(!snapshot::capture(w, s));
    ecs::flush(w);
    w.tick = 88;
    assert(snapshot::capture(w, s));
    ecs::put(w, a, 1, 0);
    let _ = ecs::spawn(w);
    snapshot::restore(s, w);
    assert(!ecs::live(w, b) && w.tick == 88);
    assert(ecs::get(w, a, 1).y == -5 && ecs::get(w, 0, 4).x == 30);
    assert(!ecs::changed(w, a, 1, s.revision));
    assert(ecs::spawn(w) == b + 1);
    print("ok snapshot restore");
}

fn sessions() {
    var r = session::Room { .. };
    assert(session::join(r, 20, 0) == 0);
    assert(session::create(r, 10, 0) == 1);
    assert(session::create(r, 20, 0) == 0);
    assert(session::update(r, 10, 0, 0, 0, 3, 0, true));
    assert(!r.left.ready);
    assert(session::join(r, 20, 0) == 2);
    assert(session::join(r, 30, 0) == 0);
    assert(!session::update(r, 30, 1, 0, 0, 1, 0, true));
    assert(session::update(r, 10, 1, 0, 0, 1, 3, true));
    assert(session::update(r, 20, 1, 0, 0, 2, 1, true));
    assert(r.phase == session::COUNTDOWN && r.arena == 3);
    let _, early = session::poll(r, 1999);
    assert(!early);
    let f, ok = session::poll(r, 2000);
    assert(ok && f.tick == 1);
    assert(session::update(r, 10, 2, 2010, 8, 7, 1, false));
    assert(!session::update(r, 10, 1, 2020, 2, 1, 2, true));
    let next, advanced = session::poll(r, 2050);
    assert(advanced && next.left == 8 && r.left.choice == 1);
    session::finish(r);
    assert(session::update(r, 10, 3, 2100, 8, 6, 0, true));
    assert(session::update(r, 20, 2, 2100, 0, 4, 1, true));
    assert(r.epoch == 2 && r.tick == 0 && r.phase == session::COUNTDOWN);
    let _, expired = session::poll(r, 7100);
    assert(!expired && r.left.client == 0 && r.right.client == 0);
    assert(session::create(r, 40, 7200) == 1);
    assert(session::join(r, 50, 7200) == 2);
    assert(session::update(r, 40, 1, 7500, 0, 2, 3, true));
    let _, idle = session::poll(r, 12200);
    assert(!idle && r.left.client == 40 && !r.left.ready && r.right.client == 0);
    assert(session::join(r, 60, 12201) == 2);
    session::leave(r, 40);
    assert(r.right.client == 0 && r.arena == 0);
    print("ok session admission, countdown, rematch and dropout");
}

fn player(key: i64, w: ecs::World&, view: ecs::World&) {
    assert(key == 9001);
    let id = ecs::spawn(w);
    ecs::put(w, id, spatial::LOCAL, 0, 0);
    ecs::put(w, id, spatial::VELOCITY, 1, 0);
    ecs::put(w, id, spatial::BODY, 1, 1);
    ecs::put(w, id, sprite::IMAGE, 1, 0);
    animation::play(w, id, 0, 2, 1, true);
}

fn engine_pipeline() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var view = ecs::World { .. };
    var r = sprite::Renderer { .. };
    assert(engine::install_2d(a));
    app::add(a, app::STARTUP, 9001);
    assert(app::compile_schedule(a));
    let colors: i64[2] = [255, 65535];
    assert(sprite::upload(r, 1, 1, colors[..]) == 1);
    assert(sprite::resize(r, 4, 1));
    engine::update(a, w, view, r, 16, 0, player);
    assert(r.pixels[1] == 65535 && r.pixels[0] == 0);
    engine::update(a, w, view, r, 16, 0, player);
    assert(r.pixels[2] == 255 && r.pixels[1] == 0);
    print("ok independent engine pipeline");
}

fn main() {
    let pause = timing::Hold { at: 105, duration: 35 };
    assert(timing::local(pause, 100) == 100 && timing::local(pause, 121) == 105);
    assert(timing::local(pause, 140) == 105 && timing::local(pause, 141) == 106);
    assert(timing::resume(40, 80, 400) == 0 && timing::resume(240, 80, 400) == 200);
    assert(timing::resume(400, 80, 400) == 400 && timing::ease(75, 150) == 50);
    engine_pipeline();
    sessions();
    graphics();
    rollback();
    storage();
    timing();
    space();
    packets();
}
