// Pure-K, KRun-safe Deterministic Behavior Tree + Blackboard (game-agnostic AI Native core).
// Enforces a formally verified per-tick node evaluation budget so AI-authored trees never hang.
namespace ai_bt;

import std;
import vec;
import math;

let ST_FAILURE: i32 = 0;
let ST_SUCCESS: i32 = 1;
let ST_RUNNING: i32 = 2;

let NODE_ACTION:   i32 = 0;
let NODE_SEQUENCE: i32 = 1;
let NODE_SELECTOR: i32 = 2;
let NODE_INVERTER: i32 = 3;
let NODE_COOLDOWN: i32 = 4;
let NODE_GUARD_GT: i32 = 5; // succeeds & runs child iff blackboard.f32[key] > param

let MAX_NODES:      i64 = 128;
let MAX_CHILDREN:   i64 = 8;
let MAX_TICK_STEPS: i64 = 256;
let MAX_BB_SLOTS:   i64 = 64;

// Formally verified step budget guard (returns next step count, or -1 if budget exhausted).
fn next_tick_step(steps_used: i64, max_steps: i64) -> i64
    requires max_steps > 0 && max_steps <= 1024
    requires steps_used >= 0 && steps_used <= max_steps
    ensures result == -1 || (result > steps_used && result <= max_steps)
{
    if steps_used >= max_steps { return -1; }
    return steps_used + 1;
}

// Bounds-checked blackboard slot validator (native K prover target).
fn valid_bb_slot(slot: i64) -> bool
    ensures result == (slot >= 0 && slot < 64)
{
    return slot >= 0 && slot < 64;
}

struct Node {
    kind:        i32    = NODE_ACTION,
    action_id:   i32    = 0,    // caller action dispatch ID for NODE_ACTION
    bb_key:      i32    = 0,    // blackboard slot for NODE_GUARD_GT
    param:       f32    = 0.0,  // cooldown duration or guard threshold
    children:    i32[8] = [-1; 8],
    child_count: i32    = 0,
}

root struct Tree {
    nodes: Node[>..] = [],
    root:  i32       = -1,
}

root struct Blackboard {
    f_vals: f32[64]    = [0.0; 64],
    i_vals: i64[64]    = [0; 64],
    v_vals: float3[64] = [float3 { 0.0, 0.0, 0.0 }; 64],
}

root struct Instance {
    cooldown_until: f32[128] = [0.0; 128],
    last_status:    i32[128] = [0; 128],
    active_action:  i32      = -1,
    last_steps:     i64      = 0,
    sim_time:       f32      = 0.0,
}

fn bb_set_f32(bb: Blackboard&, key: i64, v: f32) {
    if valid_bb_slot(key) { bb.f_vals[key] = v; }
}

fn bb_get_f32(bb: const Blackboard&, key: i64) -> f32 {
    return if valid_bb_slot(key) { bb.f_vals[key] } else { 0.0 };
}

fn bb_set_i64(bb: Blackboard&, key: i64, v: i64) {
    if valid_bb_slot(key) { bb.i_vals[key] = v; }
}

fn bb_get_i64(bb: const Blackboard&, key: i64) -> i64 {
    return if valid_bb_slot(key) { bb.i_vals[key] } else { 0 };
}

fn bb_set_vec3(bb: Blackboard&, key: i64, v: float3) {
    if valid_bb_slot(key) { bb.v_vals[key] = v; }
}

fn bb_get_vec3(bb: const Blackboard&, key: i64) -> float3 {
    return if valid_bb_slot(key) { bb.v_vals[key] } else { float3 { 0.0, 0.0, 0.0 } };
}

fn add_node(t: Tree&, n: Node) -> i32 {
    if t.nodes.len >= MAX_NODES { return -1; }
    let idx = t.nodes.len as i32;
    t.nodes.push(n);
    if t.root < 0 { t.root = idx; }
    return idx;
}

fn add_child(t: Tree&, parent: i32, child: i32) -> bool {
    if parent < 0 || parent >= t.nodes.len || child < 0 || child >= t.nodes.len || parent == child {
        return false;
    }
    let cc = t.nodes[parent].child_count;
    if cc < 0 || cc >= MAX_CHILDREN { return false; }
    t.nodes[parent].children[cc] = child;
    t.nodes[parent].child_count = cc + 1;
    return true;
}

recursive fn eval_node<Act: fn(i32, Blackboard&) -> i32>(
    t: const Tree&, inst: Instance&, bb: Blackboard&, node_idx: i32, steps: i64&, depth: i64
) -> i32 {
    if node_idx < 0 || node_idx >= t.nodes.len || depth >= 16 { return ST_FAILURE; }
    let next_steps = next_tick_step(steps, MAX_TICK_STEPS);
    if next_steps < 0 { return ST_FAILURE; }
    steps = next_steps;

    let n = t.nodes[node_idx];
    var st = ST_FAILURE;
    if n.kind == NODE_ACTION {
        st = Act(n.action_id, bb);
        if st == ST_RUNNING || st == ST_SUCCESS { inst.active_action = n.action_id; }
    } else if n.kind == NODE_SEQUENCE {
        st = ST_SUCCESS;
        for i in n.child_count {
            let cs = eval_node(t, inst, bb, n.children[i], steps, depth + 1, Act);
            if cs != ST_SUCCESS { st = cs; break; }
        }
    } else if n.kind == NODE_SELECTOR {
        st = ST_FAILURE;
        for i in n.child_count {
            let cs = eval_node(t, inst, bb, n.children[i], steps, depth + 1, Act);
            if cs != ST_FAILURE { st = cs; break; }
        }
    } else if n.kind == NODE_INVERTER {
        if n.child_count > 0 {
            let cs = eval_node(t, inst, bb, n.children[0], steps, depth + 1, Act);
            if cs == ST_SUCCESS { st = ST_FAILURE; }
            else if cs == ST_FAILURE { st = ST_SUCCESS; }
            else { st = ST_RUNNING; }
        }
    } else if n.kind == NODE_COOLDOWN {
        if inst.sim_time < inst.cooldown_until[node_idx] {
            st = ST_FAILURE;
        } else if n.child_count > 0 {
            st = eval_node(t, inst, bb, n.children[0], steps, depth + 1, Act);
            if st == ST_SUCCESS { inst.cooldown_until[node_idx] = inst.sim_time + max(0.0, n.param); }
        }
    } else if n.kind == NODE_GUARD_GT {
        if bb_get_f32(bb, n.bb_key) > n.param && n.child_count > 0 {
            st = eval_node(t, inst, bb, n.children[0], steps, depth + 1, Act);
        }
    }
    inst.last_status[node_idx] = st;
    return st;
}

fn tick<Act: fn(i32, Blackboard&) -> i32>(
    t: const Tree&, inst: Instance&, bb: Blackboard&, dt: f32
) -> i32 {
    inst.sim_time += max(0.0, dt);
    inst.active_action = -1;
    var steps: i64 = 0;
    let st = eval_node(t, inst, bb, t.root, steps, 0, Act);
    inst.last_steps = steps;
    return st;
}

fn debug_json(inst: const Instance&, out: u8[>..]&) {
    out.clear();
    out.append("{\"active_action\":"); format(out, inst.active_action);
    out.append(",\"steps\":"); format(out, inst.last_steps);
    out.push('}');
}
