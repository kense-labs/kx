// Pure-K UE5 Chaos XPBD Articulated Mechanical Joint Solver (Distance, Spring, Hinge Limit + Breakable, Wave 12 X3).
// Deterministic Extended Position-Based Dynamics with compliance stiffness and overload break_impulse!
namespace xpbd_joints;

import std;
import vec;
import math;

let MAX_XPBD_BODIES: i64 = 64;
let MAX_XPBD_JOINTS: i64 = 64;
let MAX_XPBD_ITERS:  i64 = 16;

let JOINT_DISTANCE:    i64 = 0;
let JOINT_SPRING:      i64 = 1;
let JOINT_HINGE_LIMIT: i64 = 2;
let JOINT_KIND_MAX:    i64 = 2;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_xpbd_body(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_XPBD_BODIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_xpbd_joint(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_XPBD_JOINTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_joint_kind(kind: i64) -> bool
    ensures result == (kind >= JOINT_DISTANCE && kind <= JOINT_KIND_MAX)
{
    return kind >= JOINT_DISTANCE && kind <= JOINT_KIND_MAX;
}

fn xpbd_joint_active(broken: bool, idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_XPBD_JOINTS
    ensures result == (!broken && idx >= 0 && idx < count)
{
    return !broken && idx >= 0 && idx < count;
}

fn clamp_xpbd_iters(n: i64) -> i64
    ensures result >= 1 && result <= MAX_XPBD_ITERS
{
    if n < 1 { return 1; }
    if n > MAX_XPBD_ITERS { return MAX_XPBD_ITERS; }
    return n;
}

fn clamp_hinge_limit_deg(deg: i64) -> i64
    ensures result >= 5 && result <= 175
{
    if deg < 5 { return 5; }
    if deg > 175 { return 175; }
    return deg;
}

// Distance-adaptive XPBD constraint solver iteration budget.
fn lod_xpbd_iters(dist_m: i64, base_iters: i64) -> i64
    requires base_iters >= 1 && base_iters <= MAX_XPBD_ITERS
    ensures result >= 1 && result <= base_iters
{
    if dist_m < 20 { return base_iters; }
    if dist_m < 50 {
        let half = base_iters / 2;
        if half < 1 { return 1; }
        return half;
    }
    return 1;
}

struct XpbdBody {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    prev_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    vel:      float3 = float3 { 0.0, 0.0, 0.0 },
    inv_mass: f32    = 1.0, // 0.0 = static anchor
}

struct XpbdJoint {
    kind:          i64    = JOINT_DISTANCE,
    body_a:        i64    = 0,
    body_b:        i64    = 1,
    rest_len:      f32    = 1.0,
    compliance:    f32    = 0.0, // 0 = rigid rod, >0 = elastic spring compliance (1/k)
    break_impulse: f32    = 0.0, // 0 = unbreakable; >0 breaks when |lambda|/dt exceeds threshold
    limit_deg:     f32    = 90.0,
    ref_dir:       float3 = float3 { 0.0, -1.0, 0.0 },
    lambda_acc:    f32    = 0.0,
    broken:        bool   = false,
}

struct JointSolver {
    bodies:       XpbdBody[64]  = [XpbdBody { .. }; 64],
    body_count:   i64           = 0,
    joints:       XpbdJoint[64] = [XpbdJoint { .. }; 64],
    joint_count:  i64           = 0,
    gravity:      float3        = float3 { 0.0, -9.81, 0.0 },
    damping:      f32           = 0.995,
    broken_count: i64           = 0,
}

fn add_body(s: JointSolver&, pos: float3, mass: f32 = 1.0, pinned: bool = false) -> i64 {
    if s.body_count >= MAX_XPBD_BODIES { return -1; }
    let idx = s.body_count;
    s.bodies[idx] = XpbdBody {
        pos: pos, prev_pos: pos, vel: float3 { 0.0, 0.0, 0.0 },
        inv_mass: if pinned || mass <= 0.0 { 0.0 } else { 1.0 / mass },
    };
    s.body_count += 1;
    return idx;
}

fn add_joint(s: JointSolver&, kind: i64, a: i64, b: i64, compliance: f32 = 0.0,
             break_impulse: f32 = 0.0, limit_deg: f32 = 90.0) -> i64 {
    let bc = min(s.body_count, MAX_XPBD_BODIES);
    if s.joint_count >= MAX_XPBD_JOINTS || !valid_joint_kind(kind) { return -1; }
    if !valid_xpbd_body(a, bc) || !valid_xpbd_body(b, bc) || a == b { return -1; }
    let d = s.bodies[b].pos - s.bodies[a].pos;
    let rl = max(0.01, length(d));
    let lim_i = clamp_hinge_limit_deg(round(limit_deg) as i64);
    let lim_f: f32 = lim_i;
    let idx = s.joint_count;
    s.joints[idx] = XpbdJoint {
        kind: kind, body_a: a, body_b: b, rest_len: rl,
        compliance: max(0.0, compliance), break_impulse: max(0.0, break_impulse),
        limit_deg: lim_f, ref_dir: d / float3 { rl, rl, rl }, lambda_acc: 0.0, broken: false,
    };
    s.joint_count += 1;
    return idx;
}

// Step XPBD mechanical constraint solver with overload break_impulse check!
fn step_solver(s: JointSolver&, dt_in: f32, substeps: i64 = 6) -> i64 {
    let iters = clamp_xpbd_iters(substeps);
    let iters_f: f32 = iters;
    let dt = clamp(dt_in, 0.001, 0.05) / iters_f;
    let bc = min(s.body_count, MAX_XPBD_BODIES);
    let jc = min(s.joint_count, MAX_XPBD_JOINTS);
    var newly_broken: i64 = 0;

    for _ in iters {
        // 1. Semi-implicit Euler prediction
        for bi in bc {
            if s.bodies[bi].inv_mass <= 0.0 { continue; }
            s.bodies[bi].prev_pos = s.bodies[bi].pos;
            s.bodies[bi].vel = s.bodies[bi].vel * float3 { s.damping, s.damping, s.damping }
                             + s.gravity * float3 { dt, dt, dt };
            s.bodies[bi].pos = s.bodies[bi].pos + s.bodies[bi].vel * float3 { dt, dt, dt };
        }

        // 2. XPBD Joint Projection + Break Impulse Evaluation
        for ji in jc {
            if !xpbd_joint_active(s.joints[ji].broken, ji, jc) { continue; }
            let j = s.joints[ji];
            let wa = s.bodies[j.body_a].inv_mass;
            let wb = s.bodies[j.body_b].inv_mass;
            let wsum = wa + wb;
            if wsum <= 0.0 { continue; }

            let delta = s.bodies[j.body_b].pos - s.bodies[j.body_a].pos;
            let dist = length(delta);
            if dist < 1.0e-5 { continue; }
            let n = delta / float3 { dist, dist, dist };

            let c_err = dist - j.rest_len;
            let alpha = j.compliance / max(1.0e-6, dt * dt);
            let dl = -c_err / (wsum + alpha);
            let force_est = abs(dl) / max(1.0e-4, dt);

            if j.break_impulse > 0.0 && force_est > j.break_impulse {
                s.joints[ji].broken = true;
                s.broken_count += 1;
                newly_broken += 1;
                continue;
            }
            s.joints[ji].lambda_acc = dl;

            let corr_a = n * float3 { -wa * dl, -wa * dl, -wa * dl };
            let corr_b = n * float3 {  wb * dl,  wb * dl,  wb * dl };
            s.bodies[j.body_a].pos = s.bodies[j.body_a].pos + corr_a;
            s.bodies[j.body_b].pos = s.bodies[j.body_b].pos + corr_b;

            // Optional cone/hinge angle limit clamp around `ref_dir`
            if j.kind == JOINT_HINGE_LIMIT && wb > 0.0 {
                let nd = normalize(s.bodies[j.body_b].pos - s.bodies[j.body_a].pos);
                let min_cos = cos(j.limit_deg * 0.0174532925);
                if dot(nd, j.ref_dir) < min_cos {
                    let clamped_dir = normalize(j.ref_dir * float3 { 0.65, 0.65, 0.65 } + nd * float3 { 0.35, 0.35, 0.35 });
                    s.bodies[j.body_b].pos = s.bodies[j.body_a].pos + clamped_dir * float3 { j.rest_len, j.rest_len, j.rest_len };
                }
            }
        }

        // 3. Velocity derivation from XPBD corrected positions
        let inv_dt = 1.0 / dt;
        for bi in bc {
            if s.bodies[bi].inv_mass <= 0.0 { continue; }
            s.bodies[bi].vel = (s.bodies[bi].pos - s.bodies[bi].prev_pos) * float3 { inv_dt, inv_dt, inv_dt };
        }
    }
    return newly_broken;
}
