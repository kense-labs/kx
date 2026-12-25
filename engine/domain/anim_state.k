// Pure-K, KRun-safe Skeletal Animation State Machine, 1D/2D Blend Spaces,
// Layered Bone Mask Blending, and Wrap-Safe Root Motion Extraction (UE5 AnimGraph / Godot AnimationTree).
namespace anim_state;

import std;
import vec;
import math;

let MAX_STATES:      i64 = 32;
let MAX_TRANSITIONS: i64 = 64;
let MAX_PARAMS:      i64 = 32;
let MAX_BLEND_PTS:   i64 = 16;
let MAX_MASK_BONES:  i64 = 64;

let COND_GT:      i32 = 0;
let COND_LT:      i32 = 1;
let COND_BOOL_T:  i32 = 2;
let COND_BOOL_F:  i32 = 3;
let COND_TRIGGER: i32 = 4;

// Bounds-checked animation state index validator (native K formal verification target).
fn valid_state_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Bounds-checked animation parameter index validator (native K formal verification target).
fn valid_param_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < 32)
{
    return idx >= 0 && idx < 32;
}

// Bounds-checked transition target validator (native K formal verification target).
fn valid_transition_endpoints(from_s: i64, to_s: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == ((from_s == -1 || (from_s >= 0 && from_s < count)) && to_s >= 0 && to_s < count)
{
    return (from_s == -1 || (from_s >= 0 && from_s < count)) && to_s >= 0 && to_s < count;
}

struct AnimState {
    clip_id:   i32  = 0,
    duration:  f32  = 1.0,
    speed:     f32  = 1.0,
    looping:   bool = true,
    exit_time: f32  = 0.9, // normalized [0..1] for has_exit_time transitions
}

struct Transition {
    from_state:    i32  = -1, // -1 = AnyState
    to_state:      i32  = 0,
    param_idx:     i32  = 0,
    op:            i32  = COND_GT,
    threshold:     f32  = 0.5,
    blend_dur:     f32  = 0.2,
    atomic:        bool = false,
    has_exit_time: bool = false,
}

struct StateMachine {
    states:            AnimState[32]  = [AnimState { .. }; 32],
    state_count:       i64            = 0,
    transitions:       Transition[64] = [Transition { .. }; 64],
    trans_count:       i64            = 0,
    float_params:      f32[32]        = [0.0; 32],
    bool_params:       bool[32]       = [false; 32],
    triggers:          bool[32]       = [false; 32],
    active_state:      i64            = 0,
    target_state:      i64            = -1,
    state_time:        f32            = 0.0,
    target_time:       f32            = 0.0,
    blend_elapsed:     f32            = 0.0,
    blend_duration:    f32            = 0.2,
    in_transition:     bool           = false,
    transition_atomic: bool           = false,
}

fn add_state(sm: StateMachine&, st: AnimState) -> i32 {
    if sm.state_count >= MAX_STATES { return -1; }
    let idx = sm.state_count;
    sm.states[idx] = st;
    sm.state_count += 1;
    return idx as i32;
}

fn add_transition(sm: StateMachine&, tr: Transition) -> bool {
    if sm.trans_count >= MAX_TRANSITIONS { return false; }
    if !valid_transition_endpoints(tr.from_state, tr.to_state, sm.state_count) { return false; }
    if !valid_param_idx(tr.param_idx) { return false; }
    sm.transitions[sm.trans_count] = tr;
    sm.trans_count += 1;
    return true;
}

fn set_float(sm: StateMachine&, p: i64, v: f32) {
    if valid_param_idx(p) { sm.float_params[p] = v; }
}

fn set_bool(sm: StateMachine&, p: i64, v: bool) {
    if valid_param_idx(p) { sm.bool_params[p] = v; }
}

fn fire_trigger(sm: StateMachine&, p: i64) {
    if valid_param_idx(p) { sm.triggers[p] = true; }
}

fn cond_satisfied(sm: const StateMachine&, tr: Transition) -> bool {
    let p = tr.param_idx as i64;
    if !valid_param_idx(p) { return false; }
    if tr.op == COND_GT      { return sm.float_params[p] > tr.threshold; }
    if tr.op == COND_LT      { return sm.float_params[p] < tr.threshold; }
    if tr.op == COND_BOOL_T  { return sm.bool_params[p]; }
    if tr.op == COND_BOOL_F  { return !sm.bool_params[p]; }
    if tr.op == COND_TRIGGER { return sm.triggers[p]; }
    return false;
}

fn advance_time(t: f32, dt: f32, speed: f32, dur: f32, looping: bool) -> f32 {
    let d = max(0.001, dur);
    var nt = t + dt * speed;
    if looping {
        while nt >= d { nt -= d; }
        while nt < 0.0 { nt += d; }
        return nt;
    }
    return clamp(nt, 0.0, d);
}

// Step animation state machine; returns (primary_clip, secondary_clip, blend_weight [0..1]).
fn step(sm: StateMachine&, dt: f32) -> i32, i32, f32 {
    if sm.state_count <= 0 || !valid_state_idx(sm.active_state, sm.state_count) {
        return 0, 0, 0.0;
    }
    let st = sm.states[sm.active_state];
    sm.state_time = advance_time(sm.state_time, dt, st.speed, st.duration, st.looping);
    let norm_t = sm.state_time / max(0.001, st.duration);

    if sm.in_transition && valid_state_idx(sm.target_state, sm.state_count) {
        let tgt = sm.states[sm.target_state];
        sm.target_time = advance_time(sm.target_time, dt, tgt.speed, tgt.duration, tgt.looping);
        sm.blend_elapsed += max(0.0, dt);
        if sm.blend_elapsed >= max(0.001, sm.blend_duration) {
            sm.active_state = sm.target_state;
            sm.state_time = sm.target_time;
            sm.target_state = -1;
            sm.in_transition = false;
            sm.transition_atomic = false;
            sm.blend_elapsed = 0.0;
        }
    }

    // Evaluate transitions if not locked in an atomic transition
    if !sm.in_transition || !sm.transition_atomic {
        for i in sm.trans_count {
            let tr = sm.transitions[i];
            if tr.from_state != -1 && tr.from_state != sm.active_state { continue; }
            if tr.to_state == sm.active_state { continue; }
            if sm.in_transition && tr.to_state == sm.target_state { continue; }
            if tr.has_exit_time && norm_t < st.exit_time { continue; }
            if !cond_satisfied(sm, tr) { continue; }
            if tr.op == COND_TRIGGER && valid_param_idx(tr.param_idx) {
                sm.triggers[tr.param_idx] = false;
            }
            if tr.blend_dur <= 0.001 {
                sm.active_state = tr.to_state;
                sm.state_time = 0.0;
                sm.target_state = -1;
                sm.in_transition = false;
                sm.transition_atomic = false;
            } else {
                sm.target_state = tr.to_state;
                sm.target_time = 0.0;
                sm.blend_elapsed = 0.0;
                sm.blend_duration = tr.blend_dur;
                sm.in_transition = true;
                sm.transition_atomic = tr.atomic;
            }
            break;
        }
    }

    let c0 = sm.states[sm.active_state].clip_id;
    if sm.in_transition && valid_state_idx(sm.target_state, sm.state_count) {
        let w = clamp(sm.blend_elapsed / max(0.001, sm.blend_duration), 0.0, 1.0);
        return c0, sm.states[sm.target_state].clip_id, w;
    }
    return c0, c0, 0.0;
}

// =========================================================================
// 1D & 2D Blend Spaces (Locomotion Speed / Strafe Blending)
// =========================================================================

struct BlendPoint1D {
    pos:     f32 = 0.0,
    clip_id: i32 = 0,
}

struct BlendSpace1D {
    pts:   BlendPoint1D[16] = [BlendPoint1D { .. }; 16],
    count: i64              = 0,
}

fn eval_blend_1d(bs: const BlendSpace1D&, x: f32) -> i32, i32, f32 {
    if bs.count <= 0 { return 0, 0, 0.0; }
    if bs.count == 1 || x <= bs.pts[0].pos { return bs.pts[0].clip_id, bs.pts[0].clip_id, 0.0; }
    let last = bs.count - 1;
    if x >= bs.pts[last].pos { return bs.pts[last].clip_id, bs.pts[last].clip_id, 0.0; }
    for i in 0..last {
        let a = bs.pts[i];
        let b = bs.pts[i + 1];
        if x >= a.pos && x <= b.pos {
            let span = max(0.0001, b.pos - a.pos);
            let w = clamp((x - a.pos) / span, 0.0, 1.0);
            return a.clip_id, b.clip_id, w;
        }
    }
    return bs.pts[last].clip_id, bs.pts[last].clip_id, 0.0;
}

struct BlendPoint2D {
    x:       f32 = 0.0,
    y:       f32 = 0.0,
    clip_id: i32 = 0,
}

struct BlendSpace2D {
    pts:   BlendPoint2D[16] = [BlendPoint2D { .. }; 16],
    count: i64              = 0,
}

// Inverse-distance-squared normalized 2D Cartesian blend weights (always sums to 1.0!).
fn eval_blend_2d(bs: const BlendSpace2D&, px: f32, py: f32, out_weights: f32[16]&) -> i64 {
    for i in 16 { out_weights[i] = 0.0; }
    if bs.count <= 0 { return 0; }
    let n = if bs.count < 16 { bs.count } else { 16 };
    for i in n {
        let dx = px - bs.pts[i].x;
        let dy = py - bs.pts[i].y;
        let d2 = dx * dx + dy * dy;
        if d2 < 0.00001 {
            out_weights[i] = 1.0;
            return n;
        }
    }
    var sum: f32 = 0.0;
    for i in n {
        let dx = px - bs.pts[i].x;
        let dy = py - bs.pts[i].y;
        let w = 1.0 / max(0.00001, dx * dx + dy * dy);
        out_weights[i] = w;
        sum += w;
    }
    let inv = 1.0 / max(0.00001, sum);
    for i in n { out_weights[i] *= inv; }
    return n;
}

// =========================================================================
// Per-Bone Mask Layered Blending & Wrap-Safe Root Motion Extraction
// =========================================================================

struct BoneTransform {
    pos: float3 = float3 { 0.0, 0.0, 0.0 },
    rot: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

struct BoneMask {
    weights: f32[64] = [1.0; 64],
}

fn qnlerp(a: float4, b: float4, t: f32) -> float4 {
    let dot_ab = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
    let s: f32 = if dot_ab < 0.0 { -1.0 } else { 1.0 };
    let r = float4 {
        a.x + (b.x * s - a.x) * t,
        a.y + (b.y * s - a.y) * t,
        a.z + (b.z * s - a.z) * t,
        a.w + (b.w * s - a.w) * t,
    };
    let l = sqrt(r.x * r.x + r.y * r.y + r.z * r.z + r.w * r.w);
    if l < 0.00001 { return float4 { 0.0, 0.0, 0.0, 1.0 }; }
    let inv = 1.0 / l;
    return float4 { r.x * inv, r.y * inv, r.z * inv, r.w * inv };
}

fn blend_poses_masked(base: const BoneTransform[:], overlay: const BoneTransform[:],
                      mask: const BoneMask&, layer_weight: f32,
                      out: BoneTransform[:]) {
    let n = min(min(base.len, overlay.len), min(out.len, MAX_MASK_BONES));
    let lw = clamp(layer_weight, 0.0, 1.0);
    for i in n {
        let w = clamp(mask.weights[i] * lw, 0.0, 1.0);
        out[i] = BoneTransform {
            pos: base[i].pos + (overlay[i].pos - base[i].pos) * float3 { w, w, w },
            rot: qnlerp(base[i].rot, overlay[i].rot, w),
        };
    }
}

// Wrap-safe root motion extraction: handles clip looping cleanly without backward teleport spike!
fn extract_root_motion_delta(prev_pos: float3, curr_pos: float3,
                             clip_start_pos: float3, clip_end_pos: float3,
                             wrapped: bool) -> float3 {
    if !wrapped {
        return curr_pos - prev_pos;
    }
    return (clip_end_pos - prev_pos) + (curr_pos - clip_start_pos);
}
