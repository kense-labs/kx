// Pure-K Skeletal Animation, Forward Kinematics, 2-Bone Analytical IK & GPU Skinning Palette.
// Zero native dependencies — deterministic in KRun and uploaded directly to GPU bone storage buffer.
namespace skeleton;

import std;
import vec;
import math;

let MAX_BONES: i64 = 32;

// Column-major 4x4 matrix matching GLSL std430 `mat4` layout (64 bytes = 4 x float4).
struct Mat4 {
    c0: float4 = float4 { 1.0, 0.0, 0.0, 0.0 },
    c1: float4 = float4 { 0.0, 1.0, 0.0, 0.0 },
    c2: float4 = float4 { 0.0, 0.0, 1.0, 0.0 },
    c3: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

struct PoseTransform {
    pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    rot:   float4 = float4 { 0.0, 0.0, 0.0, 1.0 }, // xyzw unit quaternion
    scale: float3 = float3 { 1.0, 1.0, 1.0 },
}

struct Bone {
    parent:    i64           = -1,
    rest:      PoseTransform = PoseTransform { .. },
    inv_bind:  Mat4          = Mat4 { .. },
}

root struct Rig {
    bones:       Bone[>..]          = [],
    local_pose:  PoseTransform[>..] = [],
    world_mats:  Mat4[>..]          = [],
    skin_mats:   Mat4[>..]          = [],
}

fn mat4_identity() -> Mat4 {
    return Mat4 { .. };
}

fn quat_identity() -> float4 {
    return float4 { 0.0, 0.0, 0.0, 1.0 };
}

fn quat_norm(q: float4) -> float4 {
    let l = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if l < 0.00001 { return quat_identity(); }
    let inv = 1.0 / l;
    return float4 { q.x * inv, q.y * inv, q.z * inv, q.w * inv };
}

// Formal bone-slot & acyclic parent-index guards (native K compiler + SMT verified).
fn checked_bone_slot(count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < MAX_BONES)
{
    if count >= MAX_BONES { return -1; }
    return count;
}

fn checked_parent_bone(parent: i64, child_idx: i64) -> i64
    requires child_idx >= 0
    ensures result == -1 || (result >= 0 && result < child_idx)
{
    if parent < 0 || parent >= child_idx { return -1; }
    return parent;
}

fn quat_axis_angle(axis: float3, rad: f32) -> float4 {
    let al = length(axis);
    if !is_finite(al) || al < 0.00001 { return quat_identity(); }
    let a = axis * float3 { 1.0 / al, 1.0 / al, 1.0 / al };
    let h = rad * 0.5;
    let s = sin(h);
    return quat_norm(float4 { a.x * s, a.y * s, a.z * s, cos(h) });
}

fn quat_mul(a: float4, b: float4) -> float4 {
    return float4 {
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

fn quat_slerp(a: float4, b_in: float4, t: f32) -> float4 {
    let u = clamp(t, 0.0, 1.0);
    var b = b_in;
    var dot_v = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    if dot_v < 0.0 {
        b = float4 { -b.x, -b.y, -b.z, -b.w };
        dot_v = -dot_v;
    }
    if dot_v > 0.9995 {
        return quat_norm(float4 {
            a.x + (b.x - a.x) * u,
            a.y + (b.y - a.y) * u,
            a.z + (b.z - a.z) * u,
            a.w + (b.w - a.w) * u,
        });
    }
    let theta = acos(clamp(dot_v, -1.0, 1.0));
    let s = sin(theta);
    let wa = sin((1.0 - u) * theta) / max(s, 0.0001);
    let wb = sin(u * theta) / max(s, 0.0001);
    return quat_norm(float4 {
        a.x * wa + b.x * wb,
        a.y * wa + b.y * wb,
        a.z * wa + b.z * wb,
        a.w * wa + b.w * wb,
    });
}

fn quat_from_to(from_v: float3, to_v: float3) -> float4 {
    let fl = length(from_v);
    let tl = length(to_v);
    if !is_finite(fl) || !is_finite(tl) || fl < 0.00001 || tl < 0.00001 { return quat_identity(); }
    let f = from_v * float3 { 1.0 / fl, 1.0 / fl, 1.0 / fl };
    let t = to_v * float3 { 1.0 / tl, 1.0 / tl, 1.0 / tl };
    let d = clamp(dot(f, t), -1.0, 1.0);
    if d > 0.9999 { return quat_identity(); }
    if d < -0.9999 {
        let ortho = if abs(f.x) < 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
        return quat_axis_angle(cross(f, ortho), 3.14159265);
    }
    let c = cross(f, t);
    return quat_norm(float4 { c.x, c.y, c.z, 1.0 + d });
}

fn mat4_from_trs(p: float3, q_in: float4, s: float3) -> Mat4 {
    let q = quat_norm(q_in);
    let xx = q.x * q.x; let yy = q.y * q.y; let zz = q.z * q.z;
    let xy = q.x * q.y; let xz = q.x * q.z; let yz = q.y * q.z;
    let wx = q.w * q.x; let wy = q.w * q.y; let wz = q.w * q.z;
    return Mat4 {
        c0: float4 { (1.0 - 2.0 * (yy + zz)) * s.x, (2.0 * (xy + wz)) * s.x,        (2.0 * (xz - wy)) * s.x,        0.0 },
        c1: float4 { (2.0 * (xy - wz)) * s.y,        (1.0 - 2.0 * (xx + zz)) * s.y, (2.0 * (yz + wx)) * s.y,        0.0 },
        c2: float4 { (2.0 * (xz + wy)) * s.z,        (2.0 * (yz - wx)) * s.z,        (1.0 - 2.0 * (xx + yy)) * s.z, 0.0 },
        c3: float4 { p.x, p.y, p.z, 1.0 },
    };
}

fn mat4_mul_vec4(m: Mat4, v: float4) -> float4 {
    return float4 {
        m.c0.x * v.x + m.c1.x * v.y + m.c2.x * v.z + m.c3.x * v.w,
        m.c0.y * v.x + m.c1.y * v.y + m.c2.y * v.z + m.c3.y * v.w,
        m.c0.z * v.x + m.c1.z * v.y + m.c2.z * v.z + m.c3.z * v.w,
        m.c0.w * v.x + m.c1.w * v.y + m.c2.w * v.z + m.c3.w * v.w,
    };
}

fn mat4_mul(a: Mat4, b: Mat4) -> Mat4 {
    return Mat4 {
        c0: mat4_mul_vec4(a, b.c0),
        c1: mat4_mul_vec4(a, b.c1),
        c2: mat4_mul_vec4(a, b.c2),
        c3: mat4_mul_vec4(a, b.c3),
    };
}

// Rigid inverse for orthonormal TRS bone bind matrices.
fn mat4_inverse_rigid(m: Mat4) -> Mat4 {
    let tx = m.c3.x; let ty = m.c3.y; let tz = m.c3.z;
    let ix = -(m.c0.x * tx + m.c0.y * ty + m.c0.z * tz);
    let iy = -(m.c1.x * tx + m.c1.y * ty + m.c1.z * tz);
    let iz = -(m.c2.x * tx + m.c2.y * ty + m.c2.z * tz);
    return Mat4 {
        c0: float4 { m.c0.x, m.c1.x, m.c2.x, 0.0 },
        c1: float4 { m.c0.y, m.c1.y, m.c2.y, 0.0 },
        c2: float4 { m.c0.z, m.c1.z, m.c2.z, 0.0 },
        c3: float4 { ix,     iy,     iz,     1.0 },
    };
}

fn add_bone(rig: Rig&, parent: i64, rest_pos: float3, rest_rot: float4 = float4 { 0.0, 0.0, 0.0, 1.0 }) -> i64 {
    let idx = checked_bone_slot(rig.bones.len);
    if idx < 0 { return -1; }
    let pt = PoseTransform { pos: rest_pos, rot: quat_norm(rest_rot), scale: float3 { 1.0, 1.0, 1.0 } };
    let lm = mat4_from_trs(pt.pos, pt.rot, pt.scale);
    let p = checked_parent_bone(parent, rig.world_mats.len);
    let wm = if p >= 0 { mat4_mul(rig.world_mats[p], lm) } else { lm };
    rig.bones.push(Bone { parent: parent, rest: pt, inv_bind: mat4_inverse_rigid(wm) });
    rig.local_pose.push(pt);
    rig.world_mats.push(wm);
    rig.skin_mats.push(mat4_identity());
    return idx;
}

fn eval_pose(rig: Rig&, root_world: Mat4) {
    for i in rig.bones.len {
        let pt = rig.local_pose[i];
        let lm = mat4_from_trs(pt.pos, pt.rot, pt.scale);
        let p = checked_parent_bone(rig.bones[i].parent, i);
        let wm = if p >= 0 { mat4_mul(rig.world_mats[p], lm) } else { mat4_mul(root_world, lm) };
        rig.world_mats[i] = wm;
        rig.skin_mats[i] = mat4_mul(wm, rig.bones[i].inv_bind);
    }
}

// Analytical 2-bone Inverse Kinematics solver (Shoulder -> Elbow -> Wrist/Hand).
// Given shoulder pos, upper/lower segment lengths, target hand pos, and elbow pole hint,
// returns exact elbow world position and clamped reachable wrist world position.
fn solve_two_bone_ik(shoulder: float3, target: float3, pole: float3,
                     len_upper: f32, len_lower: f32) -> float3, float3 {
    let to_t = target - shoulder;
    let raw_d = length(to_t);
    let min_d = max(0.02, abs(len_upper - len_lower) + 0.01);
    let max_d = max(min_d + 0.01, (len_upper + len_lower) * 0.998);
    let d = clamp(raw_d, min_d, max_d);
    let dir = if raw_d > 0.0001 { to_t * float3 { 1.0 / raw_d, 1.0 / raw_d, 1.0 / raw_d } }
              else { float3 { 0.0, 0.0, 1.0 } };

    // Law of cosines for shoulder angle alpha
    let cos_a = clamp((len_upper * len_upper + d * d - len_lower * len_lower) / (2.0 * len_upper * d), -1.0, 1.0);
    let sin_a = sqrt(max(0.0, 1.0 - cos_a * cos_a));

    // Orthogonal bend axis toward pole hint
    let to_pole = pole - shoulder;
    var bend = to_pole - dir * float3 { dot(to_pole, dir), dot(to_pole, dir), dot(to_pole, dir) };
    let bl = length(bend);
    if bl < 0.0001 {
        bend = float3 { 0.0, -1.0, 0.0 };
    } else {
        bend = bend * float3 { 1.0 / bl, 1.0 / bl, 1.0 / bl };
    }
    let elbow = shoulder
              + dir  * float3 { len_upper * cos_a, len_upper * cos_a, len_upper * cos_a }
              + bend * float3 { len_upper * sin_a, len_upper * sin_a, len_upper * sin_a };
    let wrist = shoulder + dir * float3 { d, d, d };
    return elbow, wrist;
}

// Compute a 3-joint limb bone palette (0=upper arm, 1=forearm, 2=hand) from world IK positions.
// Assumes bind pose has each bone oriented along +Z from origin with unit length.
fn build_limb_bone(origin: float3, end_pt: float3, up_hint: float3) -> Mat4 {
    let delta = end_pt - origin;
    let seg_len = max(0.01, length(delta));
    let z_ax = delta * float3 { 1.0 / seg_len, 1.0 / seg_len, 1.0 / seg_len };
    var x_ax = cross(up_hint, z_ax);
    if length(x_ax) < 0.001 { x_ax = cross(float3 { 1.0, 0.0, 0.0 }, z_ax); }
    x_ax = normalize(x_ax);
    let y_ax = cross(z_ax, x_ax);
    return Mat4 {
        c0: float4 { x_ax.x, x_ax.y, x_ax.z, 0.0 },
        c1: float4 { y_ax.x, y_ax.y, y_ax.z, 0.0 },
        c2: float4 { z_ax.x * seg_len, z_ax.y * seg_len, z_ax.z * seg_len, 0.0 },
        c3: float4 { origin.x, origin.y, origin.z, 1.0 },
    };
}
