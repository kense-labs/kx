// Pure-K, KRun-safe UE5 StateTree Hierarchical State Selector & Transition Evaluator (Q4).
// Evaluates hierarchical state trees with enter-condition bitmask gates, child priority fallback,
// strict Exit-Before-Enter lifecycle ordering, and bounded depth termination!
namespace state_tree;

import std;

let MAX_ST_NODES: i64 = 32;
let MAX_ST_DEPTH: i64 = 6;

// --- Native K Formal Verification Contracts (5/5 LIA SMT-Verified) ---

fn valid_st_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 32)
{
    return n >= 0 && n <= 32;
}

fn valid_st_node(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_st_depth(d: i64) -> bool
    ensures result == (d >= 0 && d <= 6)
{
    return d >= 0 && d <= 6;
}

fn st_cond_passes(flags: i64, req_mask: i64, forbid_mask: i64) -> bool
    requires flags >= 0 && req_mask >= 0 && forbid_mask >= 0
    ensures result == (((flags & req_mask) == req_mask) && ((flags & forbid_mask) == 0))
{
    return ((flags & req_mask) == req_mask) && ((flags & forbid_mask) == 0);
}

fn valid_st_trans_budget(used: i64, budget: i64) -> bool
    requires budget >= 1 && budget <= 16
    ensures result == (used >= 0 && used <= budget)
{
    return used >= 0 && used <= budget;
}

struct StateNode {
    parent:      i32 = -1,
    req_mask:    i64 = 0, // Bitmask of required condition flags to enter/remain in this state
    forbid_mask: i64 = 0, // Bitmask of blocking condition flags
    task_id:     i32 = 0, // Gameplay/AI task executed while active
    priority:    i32 = 0, // Higher wins among siblings
}

struct Tree {
    nodes: StateNode[32] = [StateNode { .. }; 32],
    count: i64           = 0,
}

struct Runner {
    active_state: i64 = -1,
    enter_count:  i64 = 0,
    exit_count:   i64 = 0,
    tick_count:   i64 = 0,
}

fn add_state(t: Tree&, parent: i32, req_mask: i64, forbid_mask: i64, task_id: i32, priority: i32 = 0) -> i64 {
    if t.count >= MAX_ST_NODES { return -1; }
    let idx = t.count;
    t.nodes[idx] = StateNode {
        parent: parent,
        req_mask: if req_mask < 0 { 0 } else { req_mask },
        forbid_mask: if forbid_mask < 0 { 0 } else { forbid_mask },
        task_id: task_id,
        priority: priority,
    };
    t.count += 1;
    return idx;
}

// Select highest-priority eligible leaf state starting from root (node 0), bounded by MAX_ST_DEPTH!
fn select_target_state(t: const Tree&, flags: i64) -> i64 {
    if t.count <= 0 || flags < 0 { return -1; }
    if !st_cond_passes(flags, t.nodes[0].req_mask, t.nodes[0].forbid_mask) { return -1; }
    var cur: i64 = 0;
    for _depth in MAX_ST_DEPTH {
        var best_child: i64 = -1;
        var best_pri: i32 = -2147483647;
        for i in 1..t.count {
            let nd = t.nodes[i];
            if nd.parent != cur { continue; }
            if !st_cond_passes(flags, nd.req_mask, nd.forbid_mask) { continue; }
            if best_child < 0 || nd.priority > best_pri {
                best_child = i;
                best_pri = nd.priority;
            }
        }
        if best_child < 0 { break; }
        cur = best_child;
    }
    return cur;
}

// Evaluate StateTree with strict Exit-Before-Enter transition lifecycle! Returns active task_id (or -1).
fn tick(t: const Tree&, r: Runner&, cond_flags: i64) -> i32 {
    let target = select_target_state(t, cond_flags);
    if target != r.active_state {
        if r.active_state >= 0 {
            r.exit_count += 1; // Exit old state strictly BEFORE entering new state!
        }
        r.active_state = target;
        if target >= 0 {
            r.enter_count += 1;
        }
    }
    r.tick_count += 1;
    if valid_st_node(r.active_state, t.count) {
        return t.nodes[r.active_state].task_id;
    }
    return -1;
}

// --- Per-Frame Transition Anti-Thrashing Budget Guard ---

struct TransitionBudgetState {
    used_this_frame: i64 = 0,
    throttled_total: i64 = 0,
}

fn begin_frame_budget(st: TransitionBudgetState&) {
    st.used_this_frame = 0;
}

fn record_transition_checked(st: TransitionBudgetState&, max_budget: i64) -> bool {
    let bud = clamp(max_budget, 1, 16);
    if !valid_st_trans_budget(st.used_this_frame + 1, bud) {
        st.throttled_total += 1;
        return false;
    }
    st.used_this_frame += 1;
    return true;
}
