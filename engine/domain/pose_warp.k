// Pure-K UE5 Pose Warping (Stride, Orientation, Slope Warping) & Anti-Slide Foot Locking (Wave 11 V2).
// Eliminates foot sliding during variable-speed locomotion, smooths strafing spine twist,
// aligns feet to sloped terrain, and pins planted feet with reach-bounded hysteresis release!
namespace pose_warp;

import std;
import vec;
import math;

let MAX_FEET: i64        = 4;
let MIN_STRIDE_PCT: i64  = 25;
let MAX_STRIDE_PCT: i64  = 200;
let MAX_ORIENT_DEG: i64  = 65;
let MAX_SLOPE_DEG: i64   = 45;
let MAX_REACH_MM: i64    = 2500;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_foot_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_FEET
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn clamp_stride_scale_pct(pct: i64) -> i64
    ensures result >= MIN_STRIDE_PCT && result <= MAX_STRIDE_PCT
{
    if pct < MIN_STRIDE_PCT { return MIN_STRIDE_PCT; }
    if pct > MAX_STRIDE_PCT { return MAX_STRIDE_PCT; }
    return pct;
}

fn clamp_orient_deg(deg: i64) -> i64
    ensures result >= -MAX_ORIENT_DEG && result <= MAX_ORIENT_DEG
{
    if deg < -MAX_ORIENT_DEG { return -MAX_ORIENT_DEG; }
    if deg > MAX_ORIENT_DEG { return MAX_ORIENT_DEG; }
    return deg;
}

fn foot_within_reach_mm(dist_mm: i64, max_reach_mm: i64) -> bool
    requires dist_mm >= 0 && max_reach_mm >= 100 && max_reach_mm <= MAX_REACH_MM
    ensures result == (dist_mm <= max_reach_mm)
{
    return dist_mm <= max_reach_mm;
}

fn clamp_slope_deg(deg: i64) -> i64
    ensures result >= -MAX_SLOPE_DEG && result <= MAX_SLOPE_DEG
{
    if deg < -MAX_SLOPE_DEG { return -MAX_SLOPE_DEG; }
    if deg > MAX_SLOPE_DEG { return MAX_SLOPE_DEG; }
    return deg;
}

fn valid_lock_blend_pct(pct: i64) -> bool
    ensures result == (pct >= 0 && pct <= 100)
{
    return pct >= 0 && pct <= 100;
}

// Foot-lock hysteresis release check (prevents over-stretching planted feet on rapid stops).
fn foot_lock_release_mm(err_mm: i64, thresh_mm: i64) -> bool
    requires err_mm >= 0 && thresh_mm >= 50 && thresh_mm <= MAX_REACH_MM
    ensures result == (err_mm > thresh_mm)
{
    return err_mm > thresh_mm;
}

struct FootLockState {
    locked:     bool   = false,
    pinned_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    blend:      f32    = 0.0, // 0 = animated FK foot, 1 = fully pinned world foot
}

struct PoseWarpResult {
    stride_scale:      f32    = 1.0,
    pelvis_yaw_deg:    f32    = 0.0,
    lower_spine_deg:   f32    = 0.0,
    upper_spine_deg:   f32    = 0.0,
    slope_pitch_deg:   f32    = 0.0,
    pelvis_drop_m:     f32    = 0.0,
    resolved_foot_pos: float3 = float3 { 0.0, 0.0, 0.0 },
}

// Compute UE5 Stride Warping scale from actual ground speed vs animation authored speed.
fn eval_stride_warp(actual_speed: f32, anim_speed: f32) -> f32 {
    let denom = max(0.15, anim_speed);
    let raw_pct = round((max(0.0, actual_speed) / denom) * 100.0) as i64;
    let clamped: f32 = clamp_stride_scale_pct(raw_pct);
    return clamped * 0.01;
}

// Compute UE5 Orientation Warping (distributes strafe heading angle across pelvis + 2 spine joints).
fn eval_orientation_warp(facing_yaw_deg: f32, move_yaw_deg: f32) -> f32, f32, f32 {
    var diff = move_yaw_deg - facing_yaw_deg;
    while diff > 180.0 { diff -= 360.0; }
    while diff < -180.0 { diff += 360.0; }
    let c_deg: f32 = clamp_orient_deg(round(diff) as i64);
    return c_deg * 0.30, c_deg * 0.35, c_deg * 0.35;
}

// Compute UE5 Slope Warping (ankle pitch alignment + pelvis height drop to keep legs reachable on inclines).
fn eval_slope_warp(ground_normal: float3, forward_dir: float3, leg_len: f32 = 0.92) -> f32, f32 {
    let n = normalize(ground_normal);
    let f = normalize(forward_dir);
    let sin_p = clamp(dot(f, n), -0.9, 0.9);
    let deg_raw = round(asin(sin_p) * 57.29578) as i64;
    let deg_f: f32 = clamp_slope_deg(deg_raw);
    let slope_rad = abs(deg_f) * 0.0174532925;
    let pelvis_drop = clamp(sin(slope_rad) * max(0.3, leg_len) * 0.45, 0.0, 0.35);
    return deg_f, pelvis_drop;
}

// Update World-Space Foot Lock with strict max-reach safety release (never over-stretches leg IK!).
fn step_foot_lock(st: FootLockState&, hip_world: float3, anim_foot_world: float3,
                  plant_weight: f32, max_reach_m: f32, dt: f32) -> float3 {
    let reach_mm = clamp(round(max_reach_m * 1000.0) as i64, 100, MAX_REACH_MM);
    let want_lock = plant_weight >= 0.72;
    let want_release = plant_weight <= 0.35;

    if !st.locked && want_lock {
        let dist_mm = max(0, round(length(anim_foot_world - hip_world) * 1000.0) as i64);
        if foot_within_reach_mm(dist_mm, reach_mm) {
            st.locked = true;
            st.pinned_pos = anim_foot_world;
        }
    } else if st.locked {
        let cur_dist_mm = max(0, round(length(st.pinned_pos - hip_world) * 1000.0) as i64);
        if want_release || !foot_within_reach_mm(cur_dist_mm, reach_mm) {
            st.locked = false;
        }
    }

    let rate = clamp(dt * 12.0, 0.0, 1.0);
    let target_b: f32 = if st.locked { 1.0 } else { 0.0 };
    st.blend = clamp(st.blend + (target_b - st.blend) * rate, 0.0, 1.0);
    let b = st.blend;
    return anim_foot_world * float3 { 1.0 - b, 1.0 - b, 1.0 - b } + st.pinned_pos * float3 { b, b, b };
}
