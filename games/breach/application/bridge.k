// 20 seconds of controlled driving on a continuous physical road. No visual
// transforms are scripted. Both weather runs use the same initial state.
namespace bridge;

import std;
import vec;
import math;
import engine.domain.destruction;
import engine.domain.terrain;
import engine.application.physics3d;

let TICKS: i64 = 1200;
let END_Z: f32 = -20.0;
let DECK_HALF: f32 = 9.6;
let HALF_WIDTH: f32 = 4.3;

struct Row {
    tick: i64, throttle: f32, steering: f32, brake: bool,
    chassis: float3, eye: float3, direction: float3,
    probes: i64, on_deck: i64, drops: i64, wiped: i64,
}

root struct Trace {
    rows: Row[>..] = [],
    weather: i32 = 0,
    hz: i64 = 60,
    deck_id: i64 = -1,
    entered: i64 = 0,
    exited: i64 = 0,
    finished: i64 = 0,
    deck_samples: i64 = 0,
    worst_offset: f32 = 0.0,
    min_height: f32 = 100.0,
    min_up: f32 = 1.0,
}

fn setup(pw: physics3d::World3D&, ds: destruction::State&, tf: terrain::Field&,
         trace: Trace&, weather: i32, hz: i64) {
    assert(trace.rows.len == 0 && physics3d::valid_wheel_hz(hz));
    trace.weather = weather;
    trace.hz = hz;
    pw.wheel_hz = hz;
    physics3d::init(pw, 512, 1);
    terrain::init(tf);
    // The valley floor lies up to 3.2 metres below the bridge. The approach
    // consists of the heightfield alone, so wheel queries change support.
    for gz in terrain::GRID {
        let z = abs(terrain::grid_z_world(gz));
        for gx in terrain::GRID {
            tf.heights[terrain::cell_index(gx, gz)] = -3.2 * clamp((9.0 - z) / 2.5, 0.0, 1.0);
        }
    }
    physics3d::sync_terrain_collider(pw, tf);
    trace.deck_id = physics3d::spawn_block(pw, ds, float3 { 0.0, -0.20, 0.0 },
        float3 { HALF_WIDTH, 0.20, DECK_HALF }, destruction::MAT_CONCRETE, false);
    for side in 2 {
        let sign: f32 = if side == 0 { -1.0 } else { 1.0 };
        let x = sign * 4.12;
        for rail in 2 {
            let _ = physics3d::spawn_block(pw, ds, float3 { x, 0.51 + rail * 0.55, 0.0 },
                float3 { 0.075, 0.065, DECK_HALF }, destruction::MAT_STEEL, false, false, [230, 190, 129, 255]);
        }
        for post in 9 {
            let z: f32 = (post - 4) * 2.34;
            let _ = physics3d::spawn_block(pw, ds, float3 { x, 0.57, z },
                float3 { 0.11, 0.57, 0.11 }, destruction::MAT_STEEL, false);
        }
        for span in 3 {
            let z: f32 = (span - 1) * 8.95;
            let _ = physics3d::spawn_block(pw, ds, float3 { x, 2.18, z },
                float3 { 0.16, 2.18, 0.18 }, destruction::MAT_STEEL, false, false, [243, 114, 60, 255]);
            let _ = physics3d::spawn_block(pw, ds, float3 { x * 0.5, 4.31, z },
                float3 { 2.06, 0.15, 0.18 }, destruction::MAT_STEEL, false, false, [243, 114, 60, 255]);
            let _ = physics3d::spawn_block(pw, ds, float3 { x * 0.72, -1.80, z },
                float3 { 0.42, 1.40, 0.58 }, destruction::MAT_CONCRETE, false);
        }
        for gate in 2 {
            let _ = physics3d::spawn_block(pw, ds, float3 { sign * 3.7, 0.90, if gate == 0 { 20.0 } else { END_Z } },
                float3 { 0.25, 0.9, 0.25 }, destruction::MAT_CONCRETE, false, false, [255, 177, 64, 255]);
        }
    }
    physics3d::spawn_vehicle(pw, float3 { 0.0, 0.05, 25.0 });
}

fn control(pw: physics3d::World3D&) {
    let cp = pw.vehicle.chassis_tf;
    let heading = physics3d::rotate_quat(cp.q, float3 { 0.0, 0.0, -1.0 });
    let ramp: f32 = clamp(pw.ticks / 90.0, 0.0, 1.0);
    let brake = cp.p.z < END_Z - 2.0;
    let steer = clamp(-0.18 * cp.p.x - heading.x * 1.2, -0.25, 0.25);
    physics3d::drive_vehicle(pw, if brake { 0.0 } else { 0.19 * ramp }, steer, brake);
}

fn record(trace: Trace&, pw: const physics3d::World3D&, drops: i64, wiped: i64) {
    let v = pw.vehicle;
    let p = v.chassis_tf.p;
    let eye, dir = physics3d::cockpit_pose(v);
    let up = physics3d::rotate_quat(v.chassis_tf.q, float3 { 0.0, 1.0, 0.0 });
    var deck: i64 = 0;
    for w in pw.wheel_trace {
        if w.grounded && w.surface_id == trace.deck_id { deck += 1; }
    }
    trace.deck_samples += deck;
    trace.worst_offset = max(trace.worst_offset, abs(p.x));
    trace.min_height = min(trace.min_height, p.y);
    trace.min_up = min(trace.min_up, up.y);
    if trace.entered == 0 && p.z < DECK_HALF { trace.entered = pw.ticks; }
    if trace.exited == 0 && p.z < -DECK_HALF { trace.exited = pw.ticks; }
    if trace.finished == 0 && p.z <= END_Z { trace.finished = pw.ticks; }
    trace.rows.push(Row {
        tick: pw.ticks, throttle: v.throttle, steering: v.steer, brake: v.brake,
        chassis: p, eye: eye, direction: dir, probes: v.samples,
        on_deck: deck, drops: drops, wiped: wiped,
    });
}

fn passed(t: const Trace&) -> bool {
    return t.rows.len == TICKS && t.rows[TICKS - 1].tick == TICKS
        && t.rows[TICKS - 1].probes == 20 * t.hz
        && t.entered > 0 && t.exited > t.entered && t.finished > t.exited
        && t.rows[TICKS - 1].chassis.z <= END_Z && t.rows[TICKS - 1].brake
        && t.deck_samples > t.hz * 4 && t.worst_offset < 2.0
        && t.min_height > 0.7 && t.min_up > 0.92;
}

fn identical(a: float3, b: float3) -> bool {
    return a.x == b.x && a.y == b.y && a.z == b.z;
}

fn matching(a: const Trace&, b: const Trace&) -> bool {
    if a.rows.len != b.rows.len || a.hz != b.hz { return false; }
    for i in a.rows.len {
        let x = a.rows[i];
        let y = b.rows[i];
        if x.tick != i + 1 || x.tick != y.tick || x.throttle != y.throttle || x.steering != y.steering || x.brake != y.brake
           || !identical(x.chassis, y.chassis) || !identical(x.eye, y.eye)
           || !identical(x.direction, y.direction) || x.on_deck != y.on_deck || x.probes != y.probes { return false; }
    }
    return true;
}
