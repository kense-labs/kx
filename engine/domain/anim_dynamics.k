// Pure-K UE5.5 AnimDynamics / Chaos RBAN Secondary Bone Chain Solver (KRun-safe).
// Local-space deterministic Verlet/PBD chain for capes, ponytails, antennae & gear straps with
// distance constraints, parent angular cone limits, and sphere/capsule anti-penetration.
namespace anim_dynamics;

import std;
import vec;
import math;

let MAX_DYN_BONES:     i64 = 32;
let MAX_DYN_COLLIDERS: i64 = 8;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_bone_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_DYN_BONES
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn clamp_substeps(steps: i64) -> i64
    ensures result >= 1 && result <= 8
{
    if steps < 1 { return 1; }
    if steps > 8 { return 8; }
    return steps;
}

fn clamp_damping_milli(d: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if d < 0 { return 0; }
    if d > 1000 { return 1000; }
    return d;
}

fn clamp_cone_deg(deg: i64) -> i64
    ensures result >= 5 && result <= 175
{
    if deg < 5 { return 5; }
    if deg > 175 { return 175; }
    return deg;
}

fn valid_collider_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_DYN_COLLIDERS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn chain_energy_damped(v_sq_milli: i64, drag_milli: i64) -> i64
    requires v_sq_milli >= 0 && v_sq_milli <= 1000000 && drag_milli >= 0 && drag_milli <= v_sq_milli
    ensures result >= 0 && result <= v_sq_milli
{
    return v_sq_milli - drag_milli;
}

// Distance-based AnimDynamics secondary bone chain substep LOD (sleeps at >= 45m).
fn dynamics_lod_substeps(dist_m: i64, base_steps: i64) -> i64
    requires base_steps >= 1 && base_steps <= 8
    ensures result >= 0 && result <= base_steps
{
    if dist_m >= 45 { return 0; }
    if dist_m >= 20 {
        let half = base_steps / 2;
        if half < 1 { return 1; }
        return half;
    }
    return base_steps;
}

// Scalar/vec-only struct (ClassDB / MCP reflection-ready!).
struct ChainBone {
    pos:          float3 = float3 { 0.0, 0.0, 0.0 },
    prev_pos:     float3 = float3 { 0.0, 0.0, 0.0 },
    rest_len:     f32    = 0.25,
    cone_cos_min: f32    = 0.5,
    damping:      f32    = 0.92,
    radius:       f32    = 0.05,
}

struct SphereCollider {
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    radius: f32    = 0.35,
}

struct DynamicsChain {
    bones:          ChainBone[32]      = [ChainBone { .. }; 32],
    bone_count:     i64                = 0,
    colliders:      SphereCollider[8]  = [SphereCollider { .. }; 8],
    collider_count: i64                = 0,
    gravity:        float3             = float3 { 0.0, -9.81, 0.0 },
    cone_clamps:    i64                = 0,
    col_pushes:     i64                = 0,
}

fn build_chain(ch: DynamicsChain&, root_pos: float3, init_dir: float3, count: i64,
               seg_len: f32, cone_deg: i64, damp_milli: i64) -> i64 {
    ch = DynamicsChain { .. };
    let n = clamp(count, 2, MAX_DYN_BONES);
    let d = normalize(init_dir);
    let sl = max(0.02, seg_len);
    let deg_f: f32 = clamp_cone_deg(cone_deg);
    let cos_lim = cos(deg_f * 0.017453292);
    let dm: f32 = clamp_damping_milli(damp_milli) * 0.001;
    for i in n {
        let fi: f32 = i;
        let p = root_pos + d * (sl * fi);
        ch.bones[i] = ChainBone {
            pos: p, prev_pos: p, rest_len: sl, cone_cos_min: cos_lim, damping: dm, radius: 0.05,
        };
    }
    ch.bone_count = n;
    return n;
}

fn add_sphere_collider(ch: DynamicsChain&, center: float3, radius: f32) -> i64 {
    if ch.collider_count >= MAX_DYN_COLLIDERS { return -1; }
    let idx = ch.collider_count;
    ch.colliders[idx] = SphereCollider { center: center, radius: max(0.02, radius) };
    ch.collider_count += 1;
    return idx;
}

// Step secondary bone chain with Verlet integration, distance constraints, angular cone limits & collider push-out.
fn step_chain(ch: DynamicsChain&, root_pos: float3, root_dir_in: float3,
              dt_in: f32, wind: float3, substeps_in: i64 = 2) -> float3 {
    let n = min(ch.bone_count, MAX_DYN_BONES);
    if n < 2 { return root_pos; }
    let steps = clamp_substeps(substeps_in);
    let sf: f32 = steps;
    let dt = clamp(dt_in, 0.0005, 0.05) / sf;
    let dt2 = dt * dt;
    let root_dir = normalize(root_dir_in);

    for _ in steps {
        ch.bones[0].pos = root_pos;
        ch.bones[0].prev_pos = root_pos;
        for i in 1..n {
            if !valid_bone_idx(i, n) { break; }
            let cur = ch.bones[i].pos;
            let vel = (cur - ch.bones[i].prev_pos) * ch.bones[i].damping;
            ch.bones[i].prev_pos = cur;
            ch.bones[i].pos = cur + vel + (ch.gravity + wind) * dt2;
        }
        // PBD constraint projection: distance + angular cone limit + sphere collision push-out
        for i in 1..n {
            let par = ch.bones[i - 1].pos;
            let ref_dir = if i == 1 { root_dir } else {
                let dv = par - ch.bones[i - 2].pos;
                if length(dv) > 1.0e-5 { normalize(dv) } else { root_dir }
            };
            let delta = ch.bones[i].pos - par;
            let dlen = length(delta);
            var dir = if dlen > 1.0e-5 { delta / dlen } else { ref_dir };
            let c_min = ch.bones[i].cone_cos_min;
            let d_dot = dot(dir, ref_dir);
            if d_dot < c_min {
                let perp = dir - ref_dir * d_dot;
                let plen = length(perp);
                let perp_n = if plen > 1.0e-5 { perp / plen } else { float3 { 1.0, 0.0, 0.0 } };
                let s_lim = sqrt(max(0.0, 1.0 - c_min * c_min));
                dir = normalize(ref_dir * c_min + perp_n * s_lim);
                ch.cone_clamps += 1;
            }
            var p_new = par + dir * ch.bones[i].rest_len;
            let nc = min(ch.collider_count, MAX_DYN_COLLIDERS);
            for ci in nc {
                if !valid_collider_idx(ci, nc) { break; }
                let col = ch.colliders[ci];
                let to_b = p_new - col.center;
                let dist = length(to_b);
                let min_d = col.radius + ch.bones[i].radius;
                if dist < min_d {
                    let push_n = if dist > 1.0e-5 { to_b / dist } else { float3 { 0.0, 1.0, 0.0 } };
                    p_new = col.center + push_n * min_d;
                    // Re-enforce rest length after collider push-out
                    let rd = p_new - par;
                    let rl = length(rd);
                    if rl > 1.0e-5 { p_new = par + (rd / rl) * ch.bones[i].rest_len; }
                    ch.col_pushes += 1;
                }
            }
            ch.bones[i].pos = p_new;
        }
    }
    return ch.bones[n - 1].pos;
}
