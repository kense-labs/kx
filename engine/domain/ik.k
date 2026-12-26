// Pure-K, KRun-safe Deterministic Inverse Kinematics Suite:
// Analytic 2-Bone IK (Foot/Hand placement), FABRIK Multi-Bone Chain IK, and Look-At Aim Solver.
namespace ik;

import std;
import vec;
import math;

let MAX_IK_JOINTS: i64 = 16;
let MAX_IK_ITERS:  i64 = 32;

// Formal chain length bounds check (native K verification target).
fn valid_chain_len(n: i64) -> bool
    ensures result == (n >= 2 && n <= 16)
{
    return n >= 2 && n <= 16;
}

// Formal iteration cap clamp (native K verification target).
fn clamp_ik_iters(iters: i64) -> i64
    ensures result >= 1 && result <= 32
{
    if iters < 1 { return 1; }
    if iters > 32 { return 32; }
    return iters;
}

// Formal joint index guard for FABRIK chains up to 16 joints (native K verification target).
fn valid_ik_joint_idx(idx: i64, count: i64) -> bool
    requires count >= 2 && count <= 16
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal spine/neck/head aim chain length guard (1..8 joints) (native K verification target).
fn valid_aim_joints(n: i64) -> bool
    ensures result == (n >= 1 && n <= 8)
{
    return n >= 1 && n <= 8;
}

// Formal look-at angle clamp in degrees [-85..85] to prevent neck/spine inversion (native K verification target).
fn clamp_look_at_deg(deg: i64) -> i64
    ensures result >= -85 && result <= 85
{
    if deg < -85 { return -85; }
    if deg > 85 { return 85; }
    return deg;
}

fn safe_norm(v: float3, fallback: float3) -> float3 {
    let l = length(v);
    if l < 0.00001 { return fallback; }
    let inv = 1.0 / l;
    return float3 { v.x * inv, v.y * inv, v.z * inv };
}

struct TwoBoneResult {
    mid:     float3 = float3 { 0.0, 0.0, 0.0 },
    tip:     float3 = float3 { 0.0, 0.0, 0.0 },
    reached: bool   = false,
}

// Analytic Law-of-Cosines 2-Bone IK solver (zero-NaN, triangle-inequality clamped).
// Ideal for character foot placement on deformed terrain and weapon/ledge hand grips.
fn solve_two_bone_ik(root: float3, mid: float3, tip: float3,
                     target: float3, pole: float3) -> TwoBoneResult {
    let l1 = max(0.001, length(mid - root));
    let l2 = max(0.001, length(tip - mid));
    let to_tgt = target - root;
    let raw_d = length(to_tgt);
    let min_d = abs(l1 - l2) + 0.001;
    let max_d = (l1 + l2) - 0.001;
    let reached = raw_d >= min_d && raw_d <= max_d;
    let d = clamp(raw_d, min_d, max_d);

    let dir = safe_norm(to_tgt, safe_norm(tip - root, float3 { 0.0, 0.0, 1.0 }));
    let to_pole = pole - root;
    let proj = dir * float3 { dot(to_pole, dir), dot(to_pole, dir), dot(to_pole, dir) };
    var bend_n = to_pole - proj;
    if length(bend_n) < 0.0001 {
        let up = if abs(dir.y) > 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
        bend_n = cross(cross(dir, up), dir);
    }
    let bend_dir = safe_norm(bend_n, float3 { 0.0, 1.0, 0.0 });

    // Law of cosines: x along dir, h along bend_dir
    let cos_a = clamp((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0);
    let sin_a = sqrt(max(0.0, 1.0 - cos_a * cos_a));
    let out_mid = root
        + dir * float3 { l1 * cos_a, l1 * cos_a, l1 * cos_a }
        + bend_dir * float3 { l1 * sin_a, l1 * sin_a, l1 * sin_a };
    let out_tip = root + dir * float3 { d, d, d };
    return TwoBoneResult { mid: out_mid, tip: out_tip, reached: reached };
}

// Deterministic FABRIK (Forward And Backward Reaching Inverse Kinematics) for 2..16 joint chains.
// Preserves exact link lengths and converges smoothly to `tolerance` within bounded iterations.
fn solve_fabrik(joints: float3[16]&, count: i64, target: float3,
                max_iters: i64 = 12, tolerance: f32 = 0.002) -> bool {
    if !valid_chain_len(count) { return false; }
    let root_origin = joints[0];
    var lens: f32[16] = [0.0; 16];
    var total_len: f32 = 0.0;
    for i in 0..(count - 1) {
        let l = max(0.0005, length(joints[i + 1] - joints[i]));
        lens[i] = l;
        total_len += l;
    }

    let dist_root = length(target - root_origin);
    if dist_root >= total_len {
        let dir = safe_norm(target - root_origin, float3 { 0.0, 1.0, 0.0 });
        var acc = root_origin;
        for i in 0..(count - 1) {
            acc = acc + dir * float3 { lens[i], lens[i], lens[i] };
            joints[i + 1] = acc;
        }
        return false;
    }

    let iters = clamp_ik_iters(max_iters);
    let tol = max(0.0001, tolerance);
    for _it in iters {
        if length(joints[count - 1] - target) <= tol { return true; }
        // Backward reaching: pin end-effector to target
        joints[count - 1] = target;
        var i = count - 2;
        while i >= 0 {
            let d = safe_norm(joints[i] - joints[i + 1], float3 { 0.0, -1.0, 0.0 });
            joints[i] = joints[i + 1] + d * float3 { lens[i], lens[i], lens[i] };
            i -= 1;
        }
        // Forward reaching: re-pin root to origin
        joints[0] = root_origin;
        for j in 0..(count - 1) {
            let d = safe_norm(joints[j + 1] - joints[j], float3 { 0.0, 1.0, 0.0 });
            joints[j + 1] = joints[j] + d * float3 { lens[j], lens[j], lens[j] };
        }
    }
    return length(joints[count - 1] - target) <= tol * 2.0;
}

// Distribute look-at yaw/pitch angles smoothly across spine/neck/head joints with hard limits.
fn solve_aim_chain(forward_dir: float3, target_dir: float3,
                   weights: const f32[:], max_yaw_rad: f32, max_pitch_rad: f32,
                   out_yaw: f32[8]&, out_pitch: f32[8]&) -> i64 {
    let n = min(weights.len, 8);
    for i in 8 { out_yaw[i] = 0.0; out_pitch[i] = 0.0; }
    if n <= 0 { return 0; }
    let f = safe_norm(forward_dir, float3 { 0.0, 0.0, 1.0 });
    let t = safe_norm(target_dir, f);
    let f_yaw = atan2(f.x, f.z);
    let t_yaw = atan2(t.x, t.z);
    var dyaw = t_yaw - f_yaw;
    while dyaw > 3.14159265 { dyaw -= 6.2831853; }
    while dyaw < -3.14159265 { dyaw += 6.2831853; }
    dyaw = clamp(dyaw, -abs(max_yaw_rad), abs(max_yaw_rad));

    let f_pitch = asin(clamp(f.y, -1.0, 1.0));
    let t_pitch = asin(clamp(t.y, -1.0, 1.0));
    let dpitch = clamp(t_pitch - f_pitch, -abs(max_pitch_rad), abs(max_pitch_rad));

    var wsum: f32 = 0.0;
    for i in n { wsum += max(0.0, weights[i]); }
    let inv = 1.0 / max(0.0001, wsum);
    for i in n {
        let w = max(0.0, weights[i]) * inv;
        out_yaw[i] = dyaw * w;
        out_pitch[i] = dpitch * w;
    }
    return n;
}
