// Pure-K UE5.5 Control Rig Procedural Constraint VM (KRun-safe).
// Evaluates declarative RigOp bytecode graphs (Aim Constraint, Parent Space Switch,
// Foot Ground Clamp, Twist Distribution, Position Envelope Clamp) deterministically over bone poses.
namespace control_rig;

import std;
import vec;

let MAX_RIG_BONES: i64 = 64;
let MAX_RIG_OPS:   i64 = 64;

let RIG_OP_AIM:          i64 = 0;
let RIG_OP_SPACE_SWITCH: i64 = 1;
let RIG_OP_GROUND_CLAMP: i64 = 2;
let RIG_OP_TWIST_DIST:   i64 = 3;
let RIG_OP_CLAMP_POS:    i64 = 4;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_rig_bone(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_RIG_BONES
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_rig_op(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_RIG_OPS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_op_kind(k: i64) -> bool
    ensures result == (k >= RIG_OP_AIM && k <= RIG_OP_CLAMP_POS)
{
    return k >= RIG_OP_AIM && k <= RIG_OP_CLAMP_POS;
}

fn clamp_weight_milli(w: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if w < 0 { return 0; }
    if w > 1000 { return 1000; }
    return w;
}

fn rig_eval_step_monotone(pc: i64, cnt: i64) -> i64
    requires pc >= 0 && cnt >= 0 && cnt <= MAX_RIG_OPS && pc < cnt
    ensures result == pc + 1 && result <= cnt
{
    return pc + 1;
}

fn twist_share_bounded(total_milli: i64, share_milli: i64) -> i64
    requires total_milli >= 0 && total_milli <= 360000 && share_milli >= 0 && share_milli <= 360000
    ensures result >= 0 && result <= total_milli
{
    if share_milli > total_milli { return total_milli; }
    return share_milli;
}

// Per-frame Control Rig procedural constraint instruction budget.
fn rig_op_budget(op_count: i64, max_ops: i64) -> i64
    ensures result >= 0 && result <= MAX_RIG_OPS
{
    if op_count <= 0 || max_ops <= 0 { return 0; }
    let o = if op_count > MAX_RIG_OPS { MAX_RIG_OPS } else { op_count };
    let m = if max_ops > MAX_RIG_OPS { MAX_RIG_OPS } else { max_ops };
    if o <= m { return o; }
    return m;
}

// Scalar/vec-only struct (ClassDB / MCP reflection-ready!).
struct RigOp {
    op_kind:     i64    = RIG_OP_AIM,
    target_bone: i64    = 0,
    ref_bone:    i64    = 0,
    aux_bone:    i64    = 0,
    weight:      f32    = 1.0,
    param0:      f32    = 0.0,
    vec_arg:     float3 = float3 { 0.0, 0.0, 0.0 },
}

struct RigBone {
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
    fwd:       float3 = float3 { 0.0, 0.0, 1.0 },
    twist_rad: f32    = 0.0,
}

struct ControlRigVm {
    bones:       RigBone[64] = [RigBone { .. }; 64],
    bone_count:  i64         = 0,
    ops:         RigOp[64]   = [RigOp { .. }; 64],
    op_count:    i64         = 0,
    eval_count:  i64         = 0,
}

fn add_bone(vm: ControlRigVm&, pos: float3, fwd: float3, twist_rad: f32 = 0.0) -> i64 {
    if vm.bone_count >= MAX_RIG_BONES { return -1; }
    let idx = vm.bone_count;
    let nf = if length(fwd) > 1.0e-5 { normalize(fwd) } else { float3 { 0.0, 0.0, 1.0 } };
    vm.bones[idx] = RigBone { pos: pos, fwd: nf, twist_rad: twist_rad };
    vm.bone_count += 1;
    return idx;
}

fn add_op(vm: ControlRigVm&, op: RigOp) -> i64 {
    let bc = min(vm.bone_count, MAX_RIG_BONES);
    if vm.op_count >= MAX_RIG_OPS || !valid_op_kind(op.op_kind) || !valid_rig_bone(op.target_bone, bc) { return -1; }
    let idx = vm.op_count;
    vm.ops[idx] = op;
    vm.op_count += 1;
    return idx;
}

// Execute all Control Rig constraint instructions in deterministic bytecode order.
fn evaluate_rig(vm: ControlRigVm&) -> i64 {
    let bc = min(vm.bone_count, MAX_RIG_BONES);
    let oc = min(vm.op_count, MAX_RIG_OPS);
    var pc: i64 = 0;
    while pc < oc {
        if !valid_rig_op(pc, oc) { break; }
        let op = vm.ops[pc];
        let wm_f: f32 = clamp_weight_milli(round(op.weight * 1000.0) as i64);
        let w: f32 = wm_f * 0.001;
        if valid_rig_bone(op.target_bone, bc) {
            let tb = op.target_bone;
            if op.op_kind == RIG_OP_AIM {
                let to_t = op.vec_arg - vm.bones[tb].pos;
                if length(to_t) > 1.0e-5 {
                    let aim_d = normalize(to_t);
                    let blended = vm.bones[tb].fwd * (1.0 - w) + aim_d * w;
                    if length(blended) > 1.0e-5 { vm.bones[tb].fwd = normalize(blended); }
                }
            } else if op.op_kind == RIG_OP_SPACE_SWITCH {
                if valid_rig_bone(op.ref_bone, bc) && valid_rig_bone(op.aux_bone, bc) {
                    let p0 = vm.bones[op.ref_bone].pos;
                    let p1 = vm.bones[op.aux_bone].pos;
                    vm.bones[tb].pos = p0 * (1.0 - w) + p1 * w + op.vec_arg;
                }
            } else if op.op_kind == RIG_OP_GROUND_CLAMP {
                if vm.bones[tb].pos.y < op.param0 {
                    vm.bones[tb].pos.y = vm.bones[tb].pos.y * (1.0 - w) + op.param0 * w;
                }
            } else if op.op_kind == RIG_OP_TWIST_DIST {
                if valid_rig_bone(op.ref_bone, bc) {
                    let src_t = vm.bones[op.ref_bone].twist_rad;
                    let sgn: f32 = if src_t < 0.0 { -1.0 } else { 1.0 };
                    let tot_m = clamp(round(abs(src_t) * 1000.0) as i64, 0, 360000);
                    let sh_m = clamp(round(abs(src_t) * w * 1000.0) as i64, 0, 360000);
                    let clamped_f: f32 = twist_share_bounded(tot_m, sh_m);
                    vm.bones[tb].twist_rad = sgn * clamped_f * 0.001;
                }
            } else if op.op_kind == RIG_OP_CLAMP_POS {
                let rad = max(0.01, op.param0);
                let d = vm.bones[tb].pos - op.vec_arg;
                let dl = length(d);
                if dl > rad {
                    vm.bones[tb].pos = op.vec_arg + (d / dl) * rad;
                }
            }
        }
        pc = rig_eval_step_monotone(pc, oc);
    }
    vm.eval_count += 1;
    return pc;
}
