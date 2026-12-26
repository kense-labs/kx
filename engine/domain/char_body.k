// Pure-K Godot-faithful CharacterBody3D Kinematic Controller Solver (KRun-safe):
// Multi-iteration `move_and_slide` collision-plane projection, `floor_max_angle` slope
// classification (`is_on_floor`, `is_on_wall`, `is_on_ceiling`), downhill `floor_snap`,
// stair step-up helper, and coyote-time jumping.
namespace char_body;

import std;
import vec;
import math;

let MAX_SLIDES: i64 = 4;

struct Hit {
    hit:      bool   = false,
    fraction: f32    = 1.0, // 0..1 along motion vector
    normal:   float3 = float3 { 0.0, 1.0, 0.0 },
    point:    float3 = float3 { 0.0, 0.0, 0.0 },
}

struct Body {
    pos:               float3 = float3 { 0.0, 1.65, 0.0 },
    velocity:          float3 = float3 { 0.0, 0.0, 0.0 },
    up_dir:            float3 = float3 { 0.0, 1.0, 0.0 },
    radius:            f32    = 0.42,
    eye_height:        f32    = 1.65,
    floor_max_angle:   f32    = 0.785398, // 45 degrees (Godot default!)
    floor_snap_length:   f32    = 0.25,
    step_height:         f32    = 0.42,
    safe_margin:         f32    = 0.008,
    floor_stop_on_slope: bool   = true,
    platform_vel:        float3 = float3 { 0.0, 0.0, 0.0 },
    gravity:             f32    = 18.0,
    jump_speed:        f32    = 7.4,
    coyote_max:        f32    = 0.12,
    coyote_timer:      f32    = 0.0,
    on_floor:          bool   = false,
    on_wall:           bool   = false,
    on_ceiling:        bool   = false,
    floor_normal:      float3 = float3 { 0.0, 1.0, 0.0 },
    wall_normal:       float3 = float3 { 0.0, 0.0, 0.0 },
    slide_count:       i32    = 0,
}

// Formal slide-iteration & axis-index bounds (native K compiler + SMT verified).
fn clamp_slide_iters(n: i64) -> i64
    ensures result >= 1 && result <= MAX_SLIDES
{
    if n < 1 { return 1; }
    if n > MAX_SLIDES { return MAX_SLIDES; }
    return n;
}

fn checked_axis_idx(axis: i32) -> i32
    ensures result == -1 || (result >= 0 && result < 3)
{
    if axis < 0 || axis >= 3 { return -1; }
    return axis;
}

// Project vector `v` tangentially onto plane with unit normal `n` (Godot `Vector3::slide`).
fn slide_vec(v: float3, n: float3) -> float3 {
    let d = dot(v, n);
    return v - n * float3 { d, d, d };
}

fn is_floor_normal(b: const Body&, n: float3) -> bool {
    return dot(n, b.up_dir) >= cos(b.floor_max_angle) - 0.001;
}

fn is_ceiling_normal(b: const Body&, n: float3) -> bool {
    return dot(n, b.up_dir) <= -cos(b.floor_max_angle) + 0.001;
}

// Classify a contact normal into floor / ceiling / wall and update body state + slide velocity.
fn classify_and_slide(b: Body&, normal: float3, remaining: float3&) {
    let nl = length(normal);
    if nl < 0.0001 { return; }
    let n = normal * float3 { 1.0 / nl, 1.0 / nl, 1.0 / nl };
    if is_floor_normal(b, n) {
        b.on_floor = true;
        b.floor_normal = n;
        b.coyote_timer = b.coyote_max;
        if dot(b.velocity, n) < 0.0 { b.velocity = slide_vec(b.velocity, n); }
        remaining = slide_vec(remaining, n);
    } else if is_ceiling_normal(b, n) {
        b.on_ceiling = true;
        if dot(b.velocity, n) < 0.0 { b.velocity = slide_vec(b.velocity, n); }
        remaining = slide_vec(remaining, n);
    } else {
        b.on_wall = true;
        b.wall_normal = n;
        // Slide horizontally along wall without letting steep wall normal push character skyward
        let raw_h = float3 { n.x, 0.0, n.z };
        let hl = length(raw_h);
        if hl > 0.01 {
            let wall_h = raw_h * float3 { 1.0 / hl, 1.0 / hl, 1.0 / hl };
            if dot(b.velocity, wall_h) < 0.0 { b.velocity = slide_vec(b.velocity, wall_h); }
            remaining = slide_vec(remaining, wall_h);
        } else {
            remaining = slide_vec(remaining, n);
        }
    }
}

// Update coyote timer, apply jump (if grounded or within coyote window) & gravity.
fn apply_jump_and_gravity(b: Body&, wish_horiz_vel: float3, jump_requested: bool, dt: f32) -> bool {
    if dt <= 0.0 { return false; }
    let plat_x = if b.on_floor { b.platform_vel.x } else { 0.0 };
    let plat_z = if b.on_floor { b.platform_vel.z } else { 0.0 };
    b.velocity.x = wish_horiz_vel.x + plat_x;
    b.velocity.z = wish_horiz_vel.z + plat_z;
    var jumped = false;
    if jump_requested && (b.on_floor || b.coyote_timer > 0.0) {
        b.velocity.y = b.jump_speed + max(0.0, b.platform_vel.y);
        b.on_floor = false;
        b.coyote_timer = 0.0;
        jumped = true;
    } else {
        b.coyote_timer = max(0.0, b.coyote_timer - dt);
        b.velocity.y -= b.gravity * dt;
    }
    return jumped;
}

// Pure-K deterministic Godot `move_and_slide` against a list of static AABBs (`mins`/`maxs`) + analytical floor height.
// Used directly in KRun tests AND as the core slide solver in headless worlds!
fn sweep_sphere_aabb(center: float3, radius: f32, delta: float3, bmin: float3, bmax: float3) -> Hit {
    // Expand AABB by capsule radius (Minkowski sum approximation -> exact ray-slab test!)
    let mn = bmin - float3 { radius, radius, radius };
    let mx = bmax + float3 { radius, radius, radius };
    var tmin: f32 = 0.0;
    var tmax: f32 = 1.0;
    var hit_axis: i32 = -1;
    var hit_sign: f32 = 1.0;
    let c_arr: f32[3]  = [center.x, center.y, center.z];
    let d_arr: f32[3]  = [delta.x,  delta.y,  delta.z];
    let mn_arr: f32[3] = [mn.x, mn.y, mn.z];
    let mx_arr: f32[3] = [mx.x, mx.y, mx.z];
    for ax in 3 {
        if abs(d_arr[ax]) < 1e-6 {
            if c_arr[ax] < mn_arr[ax] || c_arr[ax] > mx_arr[ax] { return Hit { .. }; }
        } else {
            let inv = 1.0 / d_arr[ax];
            var t0 = (mn_arr[ax] - c_arr[ax]) * inv;
            var t1 = (mx_arr[ax] - c_arr[ax]) * inv;
            var sgn: f32 = -1.0;
            if t0 > t1 { let tmp = t0; t0 = t1; t1 = tmp; sgn = 1.0; }
            if t0 > tmin {
                tmin = t0;
                hit_axis = ax as i32;
                hit_sign = sgn;
            }
            tmax = min(tmax, t1);
            if tmax < tmin { return Hit { .. }; }
        }
    }
    if hit_axis < 0 || tmin < 0.0 || tmin > 1.0 { return Hit { .. }; }
    var nrm = float3 { 0.0, 0.0, 0.0 };
    if hit_axis == 0 { nrm.x = hit_sign; }
    else if hit_axis == 1 { nrm.y = hit_sign; }
    else { nrm.z = hit_sign; }
    return Hit {
        hit: true,
        fraction: tmin,
        normal: nrm,
        point: center + delta * float3 { tmin, tmin, tmin },
    };
}

fn move_and_slide_aabbs(b: Body&, dt: f32, floor_y: f32,
                        box_mins: const float3[:], box_maxs: const float3[:]) {
    if dt <= 0.0 { return; }
    let was_on_floor = b.on_floor;
    b.on_floor = false;
    b.on_wall = false;
    b.on_ceiling = false;
    b.wall_normal = float3 { 0.0, 0.0, 0.0 };
    b.slide_count = 0;

    var rem = b.velocity * float3 { dt, dt, dt };
    let n_boxes = min(box_mins.len, box_maxs.len);
    for _sl in MAX_SLIDES {
        if length(rem) < 0.0001 { break; }
        var best = Hit { hit: false, fraction: 1.0, .. };
        let foot_c = float3 { b.pos.x, b.pos.y - b.eye_height * 0.5, b.pos.z };
        for i in n_boxes {
            let h = sweep_sphere_aabb(foot_c, b.radius, rem, box_mins[i], box_maxs[i]);
            if h.hit && h.fraction < best.fraction { best = h; }
        }
        if !best.hit {
            b.pos = b.pos + rem;
            break;
        }
        // Step up onto low curbs/stairs automatically when hitting a vertical wall!
        let is_wall = !is_floor_normal(b, best.normal) && !is_ceiling_normal(b, best.normal);
        if is_wall && b.step_height > 0.02 && (was_on_floor || b.on_floor) {
            let lifted = foot_c + float3 { 0.0, b.step_height, 0.0 };
            var blocked_hi = false;
            for i in n_boxes {
                let hh = sweep_sphere_aabb(lifted, b.radius, rem, box_mins[i], box_maxs[i]);
                if hh.hit { blocked_hi = true; break; }
            }
            if !blocked_hi {
                b.pos = b.pos + rem + float3 { 0.0, b.step_height, 0.0 };
                b.on_floor = true;
                b.coyote_timer = b.coyote_max;
                break;
            }
        }
        let safe = max(0.0, best.fraction - 0.004);
        b.pos = b.pos + rem * float3 { safe, safe, safe };
        rem = rem * float3 { 1.0 - safe, 1.0 - safe, 1.0 - safe };
        classify_and_slide(b, best.normal, rem);
        b.slide_count += 1;
    }

    // Ground plane + downhill floor snap (Godot `apply_floor_snap()`)
    let target_y = floor_y + b.eye_height;
    if b.pos.y <= target_y + 0.002 {
        b.pos.y = target_y;
        if b.velocity.y < 0.0 { b.velocity.y = 0.0; }
        b.on_floor = true;
        b.floor_normal = b.up_dir;
        b.coyote_timer = b.coyote_max;
    } else if was_on_floor && b.velocity.y <= 0.0 && (b.pos.y - target_y) <= b.floor_snap_length {
        b.pos.y = target_y;
        b.velocity.y = 0.0;
        b.on_floor = true;
        b.floor_normal = b.up_dir;
        b.coyote_timer = b.coyote_max;
    }
}
