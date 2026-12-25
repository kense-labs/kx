// Pure-K, KRun-safe Generic Multi-Mode Camera Rig (FPS, Third-Person Orbit, Free-Fly, Top-Down/Isometric).
namespace camera_rig;

import std;
import vec;
import math;

let MODE_FREE:         i32 = 0;
let MODE_FIRST_PERSON: i32 = 1;
let MODE_ORBIT:        i32 = 2;
let MODE_TOPDOWN:      i32 = 3;

struct Rig {
    mode:         i32    = MODE_TOPDOWN,
    focus:        float3 = float3 { 0.0, 0.0, 0.0 },
    eye:          float3 = float3 { 0.0, 18.0, 18.0 },
    yaw:          f32    = 0.0,
    pitch:        f32    = 0.85,
    zoom_dist:    f32    = 24.0,
    min_zoom:     f32    = 4.0,
    max_zoom:     f32    = 140.0,
    pan_speed:    f32    = 26.0,
    bounds_min:   float2 = float2 { -512.0, -512.0 },
    bounds_max:   float2 = float2 { 512.0, 512.0 },
    fov_deg:      f32    = 52.0,
}

fn basis_xz(yaw: f32) -> float3, float3 {
    let fwd = float3 { sin(yaw), 0.0, -cos(yaw) };
    let right = float3 { cos(yaw), 0.0, sin(yaw) };
    return fwd, right;
}

// Step camera rig with normalized pan/zoom/orbit inputs and optional ground height at focus.
fn step(rig: Rig&, pan_x: f32, pan_z: f32, zoom_delta: f32, yaw_delta: f32, pitch_delta: f32,
        ground_y: f32, dt: f32) {
    let step_dt = clamp(dt, 0.0, 0.1);
    rig.yaw += yaw_delta;
    rig.zoom_dist = clamp(rig.zoom_dist - zoom_delta * max(1.5, rig.zoom_dist * 0.14), rig.min_zoom, rig.max_zoom);

    if rig.mode == MODE_TOPDOWN {
        let fwd, right = basis_xz(rig.yaw);
        let spd = rig.pan_speed * clamp(rig.zoom_dist / 24.0, 0.4, 4.5) * step_dt;
        rig.focus.x = clamp(rig.focus.x + (right.x * pan_x + fwd.x * pan_z) * spd, rig.bounds_min.x, rig.bounds_max.x);
        rig.focus.z = clamp(rig.focus.z + (right.z * pan_x + fwd.z * pan_z) * spd, rig.bounds_min.y, rig.bounds_max.y);
        rig.focus.y = rig.focus.y + (ground_y - rig.focus.y) * clamp(step_dt * 10.0, 0.0, 1.0);
        // Smooth pitch curve: shallower when zoomed in, steeper overhead when zoomed out.
        let zt = clamp((rig.zoom_dist - rig.min_zoom) / max(1.0, rig.max_zoom - rig.min_zoom), 0.0, 1.0);
        let auto_pitch = 0.58 + zt * 0.58;
        rig.pitch = clamp(auto_pitch + pitch_delta, 0.35, 1.38);
        let horiz = cos(rig.pitch) * rig.zoom_dist;
        let vert = sin(rig.pitch) * rig.zoom_dist;
        rig.eye = float3 {
            rig.focus.x - fwd.x * horiz,
            max(ground_y + 1.2, rig.focus.y + vert),
            rig.focus.z - fwd.z * horiz,
        };
    } else if rig.mode == MODE_ORBIT {
        rig.pitch = clamp(rig.pitch + pitch_delta, -1.35, 1.35);
        let cp = cos(rig.pitch);
        let offset = float3 {
            sin(rig.yaw) * cp * rig.zoom_dist,
            sin(rig.pitch) * rig.zoom_dist,
            cos(rig.yaw) * cp * rig.zoom_dist,
        };
        rig.eye = float3 {
            rig.focus.x + offset.x,
            max(ground_y + 0.5, rig.focus.y + offset.y),
            rig.focus.z + offset.z,
        };
    } else {
        // MODE_FREE or MODE_FIRST_PERSON
        rig.pitch = clamp(rig.pitch + pitch_delta, -1.48, 1.48);
        let cp = cos(rig.pitch);
        let dir = float3 { sin(rig.yaw) * cp, sin(rig.pitch), -cos(rig.yaw) * cp };
        let right = float3 { cos(rig.yaw), 0.0, sin(rig.yaw) };
        let spd = rig.pan_speed * step_dt;
        rig.eye = rig.eye + (right * float3 { pan_x * spd, pan_x * spd, pan_x * spd })
                          + (dir * float3 { pan_z * spd, pan_z * spd, pan_z * spd });
        if rig.mode == MODE_FIRST_PERSON {
            rig.eye.y = ground_y + 1.72;
        }
        rig.focus = rig.eye + dir;
    }
}
