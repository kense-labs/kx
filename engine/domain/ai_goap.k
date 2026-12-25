// Pure-K, KRun-safe Deterministic GOAP (Goal-Oriented Action Planning) A* Solver.
// Plans multi-step tactical/emergent action chains over 64-bit world-state bitmasks with
// preconditions, effects, dynamic costs, and strict bounded search budget.
namespace ai_goap;

import std;

let MAX_ACTIONS:   i64 = 32;
let MAX_PLAN_LEN:  i64 = 16;
let MAX_NODES:     i64 = 128;

// Formal action index validator (native K formal verification target).
fn valid_action_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal search node slot validator (native K formal verification target).
fn valid_node_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 128
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal plan length bounds guard (native K formal verification target).
fn valid_plan_step(step: i64, len: i64) -> bool
    requires len >= 0 && len <= 16
    ensures result == (step >= 0 && step < len)
{
    return step >= 0 && step < len;
}

// 64-bit world state (bit i = predicate i). `mask` indicates which bits are constrained.
struct StateCond {
    values: u64 = 0,
    mask:   u64 = 0,
}

struct Action {
    id:      i32       = 0,
    cost:    i32       = 1,
    pre:     StateCond = StateCond { .. },
    eff_set: u64       = 0, // bits forced to 1
    eff_clr: u64       = 0, // bits forced to 0
    enabled: bool      = true,
}

struct ActionSet {
    actions: Action[32] = [Action { .. }; 32],
    count:   i64        = 0,
}

struct Plan {
    action_ids:  i32[16] = [-1; 16],
    len:         i64     = 0,
    total_cost:  i64     = 0,
    nodes_used:  i64     = 0,
    found:       bool    = false,
}

struct SearchNode {
    state:      u64  = 0,
    g_cost:     i64  = 0,
    f_cost:     i64  = 0,
    parent:     i32  = -1,
    action_id:  i32  = -1,
    depth:      i32  = 0,
    closed:     bool = false,
}

fn add_action(aset: ActionSet&, a: Action) -> bool {
    if aset.count >= MAX_ACTIONS { return false; }
    var act = a;
    if act.cost < 1 { act.cost = 1; }
    aset.actions[aset.count] = act;
    aset.count += 1;
    return true;
}

fn satisfies(state: u64, cond: StateCond) -> bool {
    return (state & cond.mask) == (cond.values & cond.mask);
}

fn apply_action(state: u64, a: Action) -> u64 {
    return (state | a.eff_set) & (~a.eff_clr);
}

fn popcount_u64(v: u64) -> i64 {
    var x = v;
    var c: i64 = 0;
    while x != 0 {
        x = x & (x - 1);
        c += 1;
    }
    return c;
}

// Admissible heuristic: number of goal predicates currently unsatisfied (minimum 1 action per bit if unit cost).
fn heuristic(state: u64, goal: StateCond) -> i64 {
    let diff = (state ^ goal.values) & goal.mask;
    return popcount_u64(diff);
}

// Deterministic forward A* GOAP planner (zero heap allocations, KRun-safe, bounded <=128 nodes).
fn plan(aset: const ActionSet&, start_state: u64, goal: StateCond) -> Plan {
    var out = Plan { .. };
    if satisfies(start_state, goal) {
        out.found = true;
        return out;
    }
    var nodes: SearchNode[128] = [SearchNode { .. }; 128];
    var ncount: i64 = 1;
    nodes[0] = SearchNode {
        state: start_state, g_cost: 0, f_cost: heuristic(start_state, goal),
        parent: -1, action_id: -1, depth: 0, closed: false,
    };

    var goal_node: i64 = -1;
    for _iter in MAX_NODES {
        var best: i64 = -1;
        var best_f: i64 = 1000000000;
        for i in ncount {
            if !nodes[i].closed && nodes[i].f_cost < best_f {
                best_f = nodes[i].f_cost;
                best = i;
            }
        }
        if best < 0 { break; }
        if satisfies(nodes[best].state, goal) {
            goal_node = best;
            break;
        }
        nodes[best].closed = true;
        if nodes[best].depth >= MAX_PLAN_LEN { continue; }

        let cur_s = nodes[best].state;
        let cur_g = nodes[best].g_cost;
        let cur_d = nodes[best].depth;

        for ai in aset.count {
            let a = aset.actions[ai];
            if !a.enabled || !satisfies(cur_s, a.pre) { continue; }
            let nxt_s = apply_action(cur_s, a);
            if nxt_s == cur_s { continue; }
            let ng = cur_g + a.cost;
            let nf = ng + heuristic(nxt_s, goal);

            var existing: i64 = -1;
            for i in ncount {
                if nodes[i].state == nxt_s { existing = i; break; }
            }
            if existing >= 0 {
                if !nodes[existing].closed && ng < nodes[existing].g_cost {
                    nodes[existing].g_cost = ng;
                    nodes[existing].f_cost = nf;
                    nodes[existing].parent = best as i32;
                    nodes[existing].action_id = a.id;
                    nodes[existing].depth = cur_d + 1;
                }
            } else if ncount < MAX_NODES {
                nodes[ncount] = SearchNode {
                    state: nxt_s, g_cost: ng, f_cost: nf,
                    parent: best as i32, action_id: a.id, depth: cur_d + 1, closed: false,
                };
                ncount += 1;
            }
        }
    }

    out.nodes_used = ncount;
    if goal_node < 0 { return out; }

    var rev: i32[16] = [-1; 16];
    var rlen: i64 = 0;
    var cur = goal_node;
    while cur > 0 && rlen < MAX_PLAN_LEN {
        rev[rlen] = nodes[cur].action_id;
        rlen += 1;
        cur = nodes[cur].parent;
    }
    for i in rlen {
        out.action_ids[i] = rev[rlen - 1 - i];
    }
    out.len = rlen;
    out.total_cost = nodes[goal_node].g_cost;
    out.found = true;
    return out;
}
