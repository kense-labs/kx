// Reproducible driving acceptance run. By default no GPU or audio device is required.
import std;
import vec;
import math;
import os;
import gfx;
import engine.domain.destruction;
import engine.domain.terrain;
import engine.domain.particles;
import engine.domain.materials;
import engine.domain.world_stream;
import engine.application.scenery;
import engine.application.physics3d;
import engine.application.audio_mix;
import engine.application.render3d;
import engine.interfaces.engine3d;
import games.breach.application.bridge;

fn export_trace(t: const bridge::Trace&, name: const u8[:]) {
    var csv: u8[>..] = [];
    csv.append("weather,wheel_hz,tick,time_s,goal_z_m,throttle,steer,brake,x_m,y_m,z_m,eye_x,eye_y,eye_z,dir_x,dir_y,dir_z,per_wheel_samples,deck_contacts,drops,wiped\n");
    for r in t.rows {
        format(csv, name, ",", t.hz, ",", r.tick, ",", r.tick / 60.0, ",", bridge::END_Z, ",",
               r.throttle, ",", r.steering, ",", r.brake, ",", r.chassis.x, ",", r.chassis.y, ",", r.chassis.z, ",",
               r.eye.x, ",", r.eye.y, ",", r.eye.z, ",", r.direction.x, ",", r.direction.y, ",", r.direction.z, ",",
               r.probes, ",", r.on_deck, ",", r.drops, ",", r.wiped, "\n");
    }
    assert(write_file_atomic(str("build/bridge-", name, ".csv"), csv));
}

fn weather_ok(t: const bridge::Trace&) -> bool {
    let end = t.rows[t.rows.len - 1];
    if t.weather == render3d::WEATHER_GOLDEN { return end.drops == 0 && end.wiped == 0; }
    return t.weather == render3d::WEATHER_STORM && end.drops > 0 && end.wiped > 0 && end.wiped <= end.drops;
}

fn summary(t: const bridge::Trace&, name: const u8[:], same: bool, out: u8[>..]&) {
    let end = t.rows[t.rows.len - 1];
    format(out, name, ",", t.hz, ",", end.tick, ",", bridge::END_Z, ",", end.chassis.z, ",",
           t.entered, ",", t.exited, ",", t.finished, ",", t.deck_samples, ",",
           t.worst_offset, ",", t.min_height, ",", t.min_up, ",", end.drops, ",", end.wiped, ",",
           weather_ok(t), ",", same, ",", bridge::passed(t) && weather_ok(t) && same, "\n");
}

// Breach paints grass on a flat field. Keep the forest but clear grass in
// the lowered valley and on both approaches when a new cell is streamed.
fn clear_lane(cache: scenery::Cache&) {
    var kept: i64 = 0;
    for i in cache.props.len {
        let p = cache.props[i];
        if p.kind == scenery::GRASS && (abs(p.draw.position.x) < 4.7 || abs(p.draw.position.z) < 9.6) { continue; }
        cache.props[kept] = p;
        kept += 1;
    }
    while cache.props.len > kept { cache.props.pop(); }
}

fn drive(t: bridge::Trace&, name: const u8[:], weather: i32, hz: i64, live: bool, capture: bool) -> bool {
    var pw = physics3d::World3D { .. };
    var ds = destruction::State { .. };
    var tf = terrain::Field { .. };
    var vfx = particles::Pool { .. };
    var mix = audio_mix::Mixer { .. };
    var renderer = render3d::Renderer3D { .. };
    var cfg = engine3d::Config {
        weather: weather, taa_enabled: !capture, cockpit: true, battlefield_props: false, ..
    };
    var boxes: render3d::BoxInstance[>..] = [];
    var stream = world_stream::Streamer { .. };
    var cache = scenery::Cache { .. };
    bridge::setup(pw, ds, tf, t, weather, hz);
    defer engine3d::shutdown(pw, renderer, mix);
    if live || capture {
        var materials_table = materials::Library { .. };
        materials::init_defaults(materials_table);
        render3d::init(renderer);
        render3d::upload_materials(renderer, materials_table);
    }
    if live { let _ = audio_mix::init(mix, false); }
    let start = clock_ns();
    while pw.ticks < bridge::TICKS {
        // Render live at the display rate. Drive and record exactly once per
        // 60 Hz simulation tick, regardless of the number of frames drawn.
        var target = pw.ticks + 1;
        if live {
            if !gfx::frame() || gfx::key_pressed("Escape") { return false; }
            target = min(bridge::TICKS, 1 + (clock_ns() - start) * 60 / 1000000000);
        }
        let before = pw.ticks;
        while pw.ticks < target {
            bridge::control(pw);
            let ear, _ = physics3d::cockpit_pose(pw.vehicle);
            let right = physics3d::rotate_quat(pw.vehicle.chassis_tf.q, float3 { 1.0, 0.0, 0.0 });
            engine3d::step(cfg, ds, tf, pw, vfx, renderer, mix, physics3d::TICK_DT, ear, right);
            bridge::record(t, pw, vfx.glass.hits, vfx.glass.wiped);
        }
        let snap = capture && (pw.ticks == 120 || pw.ticks == 540 || pw.ticks == 1080);
        if live || snap {
            if snap { assert(gfx::frame()); }
            let eye, direction = physics3d::cockpit_pose(pw.vehicle);
            scenery::update(cache, stream, eye);
            if stream.to_load.len > 0 { clear_lane(cache); }
            engine3d::render(cfg, ds, tf, pw, vfx, renderer, boxes, eye, eye + direction,
                             (pw.ticks - before) * physics3d::TICK_DT, cache);
            if snap { assert(gfx::screenshot(str("build/bridge-", name, "-", pw.ticks, ".png"))); }
        }
    }
    export_trace(t, name);
    return true;
}

fn main() {
    var capture = false;
    var live = false;
    var hz: i64 = 60;
    let argv = args();
    var i: i64 = 1;
    while i < argv.len {
        if argv[i] == "--capture" { capture = true; }
        else if argv[i] == "--gpu" { live = true; }
        else if argv[i] == "--wheel-hz" && i + 1 < argv.len {
            let requested, ok = parse_int(argv[i + 1]);
            assert(ok && physics3d::valid_wheel_hz(requested));
            hz = requested;
            i += 1;
        } else {
            write_stderr("usage: crossing [--capture | --gpu] [--wheel-hz 60|120|240|480]\n");
            return;
        }
        i += 1;
    }
    assert(!live || !capture);
    let _ = make_dir("build");
    if live { assert(gfx::open("KX Bridge - golden / storm", 1280, 720, gfx::WINDOW_RESIZABLE)); }
    if capture { assert(gfx::open_headless(1280, 720, 0)); }
    defer { if live || capture { gfx::close(); } }
    var dry = bridge::Trace { .. };
    var wet = bridge::Trace { .. };
    if !drive(dry, "golden", render3d::WEATHER_GOLDEN, hz, live, capture) { return; }
    if !drive(wet, "storm", render3d::WEATHER_STORM, hz, live, capture) { return; }
    var report: u8[>..] = [];
    let same = bridge::matching(dry, wet);
    report.append("weather,wheel_hz,ticks,goal_z_m,final_z_m,entered_tick,exited_tick,goal_tick,deck_contacts,max_offset_m,min_y_m,min_up,drops,wiped,weather_ok,trajectory_match,passed\n");
    summary(dry, "golden", same, report);
    summary(wet, "storm", same, report);
    assert(write_file_atomic("build/bridge-summary.csv", report));
    print(report);
    assert(bridge::passed(dry) && bridge::passed(wet));
    assert(weather_ok(dry) && weather_ok(wet) && same);
    print("ok 20 seconds per weather, all ", bridge::TICKS, " control, chassis and camera samples match");
}
