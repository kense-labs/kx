// Pure-K, KRun-safe Utility AI Response-Curve Scorer (game-agnostic AI Native core).
// Composes normalized response curves with compensation factor, hysteresis, and cooldowns.
namespace ai_utility;

import std;
import math;

let CURVE_LINEAR:   i32 = 0;
let CURVE_QUAD:     i32 = 1;
let CURVE_INVERSE:  i32 = 2;
let CURVE_LOGISTIC: i32 = 3;
let CURVE_STEP:     i32 = 4;

let MAX_ACTIONS:        i64 = 32;
let MAX_CONSIDERATIONS: i64 = 8;

// Bounds-checked action selection validator (native K prover target).
fn valid_action_index(idx: i64, action_count: i64) -> bool
    requires action_count >= 0 && action_count <= 32
    ensures result == (idx >= 0 && idx < action_count)
{
    return idx >= 0 && idx < action_count;
}

struct Consideration {
    input_idx: i32 = 0,
    curve:     i32 = CURVE_LINEAR,
    slope:     f32 = 1.0,
    offset:    f32 = 0.0,
    exponent:  f32 = 2.0,
    invert:    bool = false,
}

struct ActionDef {
    action_id:      i32              = 0,
    base_weight:    f32              = 1.0,
    hysteresis:     f32              = 0.12, // stickiness bonus when already active
    cooldown_sec:   f32              = 0.0,
    considerations: Consideration[8] = [Consideration { .. }; 8],
    cons_count:     i32              = 0,
}

root struct Brain {
    actions:        ActionDef[>..] = [],
    cooldown_until: f32[32]        = [0.0; 32],
    last_scores:    f32[32]        = [0.0; 32],
    current_idx:    i64            = -1,
    sim_time:       f32            = 0.0,
}

fn eval_curve(c: Consideration, raw_x: f32) -> f32 {
    let x = clamp(raw_x, 0.0, 1.0);
    var y: f32 = x;
    if c.curve == CURVE_LINEAR {
        y = c.slope * (x - c.offset) + c.offset;
    } else if c.curve == CURVE_QUAD {
        let u = clamp((x - c.offset) * c.slope, 0.0, 1.0);
        y = pow(u, max(0.2, c.exponent));
    } else if c.curve == CURVE_INVERSE {
        y = 1.0 - clamp(c.slope * x + c.offset, 0.0, 1.0);
    } else if c.curve == CURVE_LOGISTIC {
        let k = clamp(-c.slope * 8.0 * (x - c.offset), -16.0, 16.0);
        y = 1.0 / (1.0 + exp(k));
    } else if c.curve == CURVE_STEP {
        y = if x >= c.offset { 1.0 } else { 0.0 };
    }
    y = clamp(y, 0.0, 1.0);
    return if c.invert { 1.0 - y } else { y };
}

fn add_action(b: Brain&, def: ActionDef) -> i64 {
    if b.actions.len >= MAX_ACTIONS { return -1; }
    let idx = b.actions.len;
    b.actions.push(def);
    return idx;
}

fn add_consideration(b: Brain&, action_idx: i64, c: Consideration) -> bool {
    if !valid_action_index(action_idx, b.actions.len) { return false; }
    let cc = b.actions[action_idx].cons_count;
    if cc < 0 || cc >= MAX_CONSIDERATIONS { return false; }
    b.actions[action_idx].considerations[cc] = c;
    b.actions[action_idx].cons_count = cc + 1;
    return true;
}

fn score_action(a: const ActionDef&, inputs: const f32[:], is_current: bool) -> f32 {
    if a.cons_count <= 0 { return max(0.0, a.base_weight); }
    var prod: f32 = 1.0;
    for i in a.cons_count {
        let c = a.considerations[i];
        let v = if c.input_idx >= 0 && c.input_idx < inputs.len { inputs[c.input_idx] } else { 0.0 };
        prod *= eval_curve(c, v);
        if prod <= 0.0001 { return 0.0; }
    }
    // Dave Mark compensation factor so actions with more considerations aren't unfairly penalized.
    let mod_f = 1.0 - (1.0 / (a.cons_count as f32));
    let makeup = (1.0 - prod) * mod_f;
    let compensated = prod + makeup * prod;
    let hyst = if is_current { a.hysteresis } else { 0.0 };
    return max(0.0, compensated * max(0.0, a.base_weight) + hyst);
}

// Select highest-utility action deterministically (returns action_id, -1 if none eligible).
fn decide(b: Brain&, inputs: const f32[:], dt: f32) -> i32, f32 {
    b.sim_time += max(0.0, dt);
    var best_idx: i64 = -1;
    var best_score: f32 = -1.0;
    for i in b.actions.len {
        let a = b.actions[i];
        if b.sim_time < b.cooldown_until[i] && i != b.current_idx {
            b.last_scores[i] = 0.0;
            continue;
        }
        let sc = score_action(a, inputs, i == b.current_idx);
        b.last_scores[i] = sc;
        if sc > best_score {
            best_score = sc;
            best_idx = i;
        }
    }
    if best_idx >= 0 && valid_action_index(best_idx, b.actions.len) {
        if best_idx != b.current_idx && b.current_idx >= 0 && b.current_idx < MAX_ACTIONS {
            let prev = b.actions[b.current_idx];
            if prev.cooldown_sec > 0.0 {
                b.cooldown_until[b.current_idx] = b.sim_time + prev.cooldown_sec;
            }
        }
        b.current_idx = best_idx;
        return b.actions[best_idx].action_id, best_score;
    }
    b.current_idx = -1;
    return -1, 0.0;
}
