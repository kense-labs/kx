// Pure-K 3D Viewport Editor Gizmo: Ray Picking, Translate/Rotate/Scale Axis Drag & Grid/Angle Snapping.
namespace gizmo;

import std;
import vec;
import math;

let MODE_TRANSLATE: i32 = 0;
let MODE_ROTATE:    i32 = 1;
let MODE_SCALE:     i32 = 2;

let AXIS_NONE: i32 = -1;
let AXIS_X:    i32 = 0;
let AXIS_Y:    i32 = 1;
let AXIS_Z:    i32 = 2;

// Formal gizmo mode validator (native K SMT target).
fn valid_mode(m: i32) -> bool
    ensures result == (m >= 0 && m <= 2)
{
    return m >= 0 && m <= 2;
}

// Formal active axis validator (native K SMT target).
fn valid_axis(a: i32) -> bool
    ensures result == (a >= -1 && a <= 2)
{
    return a >= -1 && a <= 2;
}

struct State {
    mode:         i32    = MODE_TRANSLATE,
    active_axis:  i32    = AXIS_NONE,
    dragging:     bool   = false,
    snap_grid:    f32    = 0.25, // <=0 disables grid snapping
    snap_deg:     f32    = 15.0,
    start_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    start_scale:  float3 = float3 { 1.0, 1.0, 1.0 },
    start_param:  f32    = 0.0,
}

fn axis_dir(axis: i32) -> float3 {
    if axis == AXIS_X { return float3 { 1.0, 0.0, 0.0 }; }
    if axis == AXIS_Y { return float3 { 0.0, 1.0, 0.0 }; }
    return float3 { 0.0, 0.0, 1.0 };
}

// Closest parameter `s` along line `(origin + s * axis)` to camera ray `(ray_o + t * ray_d)` + distance squared.
fn ray_axis_closest(ray_o: float3, ray_d_in: float3, origin: float3, axis: float3) -> f32, f32 {
    let rd = normalize(ray_d_in);
    let w0 = origin - ray_o;
    let b = dot(axis, rd);
    let d = dot(axis, w0);
    let e = dot(rd, w0);
    let denom = 1.0 - b * b;
    var s: f32 = 0.0;
    var t: f32 = 0.0;
    if denom > 0.0001 {
        s = (b * e - d) / denom;
        t = (e - b * d) / denom;
    }
    if t < 0.0 { t = 0.0; }
    let pa = origin + axis * float3 { s, s, s };
    let pr = ray_o + rd * float3 { t, t, t };
    let diff = pa - pr;
    return s, dot(diff, diff);
}

// Test camera ray against the 3 world-space Gizmo handles [0..handle_len] around `pivot`.
fn pick_axis(ray_o: float3, ray_d: float3, pivot: float3, handle_len: f32 = 1.5, pick_rad: f32 = 0.22) -> i32 {
    var best_axis: i32 = AXIS_NONE;
    var best_d2: f32 = pick_rad * pick_rad;
    for a in 3 {
        let dir = axis_dir(a as i32);
        let s, d2 = ray_axis_closest(ray_o, ray_d, pivot, dir);
        if s >= 0.05 && s <= handle_len && d2 < best_d2 {
            best_d2 = d2;
            best_axis = a as i32;
        }
    }
    return best_axis;
}

fn begin_drag(st: State&, ray_o: float3, ray_d: float3, pivot: float3, cur_scale: float3) -> bool {
    let ax = pick_axis(ray_o, ray_d, pivot);
    if ax == AXIS_NONE { return false; }
    let s, _ = ray_axis_closest(ray_o, ray_d, pivot, axis_dir(ax));
    st.active_axis = ax;
    st.dragging = true;
    st.start_pos = pivot;
    st.start_scale = cur_scale;
    st.start_param = s;
    return true;
}

// Update active Gizmo drag -> returns (new_pos, new_scale, delta_angle_rad).
fn update_drag(st: const State&, ray_o: float3, ray_d: float3) -> float3, float3, f32 {
    if !st.dragging || st.active_axis < 0 || st.active_axis > 2 {
        return st.start_pos, st.start_scale, 0.0;
    }
    let dir = axis_dir(st.active_axis);
    let s, _ = ray_axis_closest(ray_o, ray_d, st.start_pos, dir);
    var delta = s - st.start_param;
    if st.mode == MODE_TRANSLATE {
        if st.snap_grid > 0.001 {
            delta = floor(delta / st.snap_grid + 0.5) * st.snap_grid;
        }
        return st.start_pos + dir * float3 { delta, delta, delta }, st.start_scale, 0.0;
    }
    if st.mode == MODE_SCALE {
        let f = clamp(1.0 + delta * 0.5, 0.1, 16.0);
        var ns = st.start_scale;
        if st.active_axis == AXIS_X { ns.x = st.start_scale.x * f; }
        else if st.active_axis == AXIS_Y { ns.y = st.start_scale.y * f; }
        else { ns.z = st.start_scale.z * f; }
        return st.start_pos, ns, 0.0;
    }
    var deg = delta * 45.0;
    if st.snap_deg > 0.1 {
        deg = floor(deg / st.snap_deg + 0.5) * st.snap_deg;
    }
    return st.start_pos, st.start_scale, deg * 0.0174532925;
}

fn end_drag(st: State&) {
    st.dragging = false;
    st.active_axis = AXIS_NONE;
}
