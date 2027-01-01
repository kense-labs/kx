// Pure-K UE5.5 GAS Attribute Aggregator (FAggregator) Multi-Layer Modifier Pipeline (KRun-safe).
// Evaluates deterministic Base -> Additive -> Multiplicative -> Override -> Clamp[Min, Max]
// attribute stacks with zero floating-point drift and exact source-scoped buff/debuff dispelling.
namespace attr_aggregator;

import std;

let MAX_ATTRS: i64 = 16;
let MAX_MODS:  i64 = 64;

let MOD_ADD:       i64 = 0; // value in milli-units added to base
let MOD_MUL_MILLI: i64 = 1; // signed delta to 1000-based multiplier (e.g. +250 = +25%)
let MOD_OVERRIDE:  i64 = 2; // highest-priority override in milli-units

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_attr_id(id: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_ATTRS
    ensures result == (id >= 0 && id < cnt)
{
    return id >= 0 && id < cnt;
}

fn valid_mod_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_MODS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_mod_op(op: i64) -> bool
    ensures result == (op >= MOD_ADD && op <= MOD_OVERRIDE)
{
    return op >= MOD_ADD && op <= MOD_OVERRIDE;
}

fn clamp_attr_milli(val: i64, lo: i64, hi: i64) -> i64
    requires lo <= hi && lo >= -1000000 && hi <= 1000000
    ensures result >= lo && result <= hi
{
    if val < lo { return lo; }
    if val > hi { return hi; }
    return val;
}

fn mul_factor_bounded(sum_mul_milli: i64) -> i64
    ensures result >= 100 && result <= 5000
{
    if sum_mul_milli < 100 { return 100; }
    if sum_mul_milli > 5000 { return 5000; }
    return sum_mul_milli;
}

fn override_wins_priority(cur_p: i64, new_p: i64) -> bool
    ensures result == (new_p >= cur_p)
{
    return new_p >= cur_p;
}

// Per-attribute modifier evaluation budget clamp [0..MAX_MODS].
fn attr_mod_budget(mod_cnt: i64, max_mods: i64) -> i64
    ensures result >= 0 && result <= MAX_MODS
{
    if mod_cnt <= 0 || max_mods <= 0 { return 0; }
    let c = if mod_cnt > MAX_MODS { MAX_MODS } else { mod_cnt };
    let m = if max_mods > MAX_MODS { MAX_MODS } else { max_mods };
    if c <= m { return c; }
    return m;
}

struct AttrSlot {
    base_milli: i64 = 100000,
    min_milli:  i64 = 0,
    max_milli:  i64 = 1000000,
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct AttrMod {
    attr_id:   i64  = 0,
    source_id: i64  = 0,
    op:        i64  = MOD_ADD,
    val_milli: i64  = 0,
    priority:  i64  = 0,
    active:    bool = false,
}

struct AttrAggregator {
    attrs:      AttrSlot[16] = [AttrSlot { .. }; 16],
    attr_count: i64          = 0,
    mods:       AttrMod[64]  = [AttrMod { .. }; 64],
    mod_count:  i64          = 0,
}

fn define_attr(agg: AttrAggregator&, base_milli: i64, min_milli: i64, max_milli: i64) -> i64 {
    if agg.attr_count >= MAX_ATTRS || min_milli > max_milli { return -1; }
    let idx = agg.attr_count;
    let lo = clamp(min_milli, -1000000, 1000000);
    let hi = clamp(max_milli, lo, 1000000);
    agg.attrs[idx] = AttrSlot { base_milli: clamp_attr_milli(base_milli, lo, hi), min_milli: lo, max_milli: hi };
    agg.attr_count += 1;
    return idx;
}

fn add_mod(agg: AttrAggregator&, attr_id: i64, source_id: i64, op: i64, val_milli: i64, priority: i64 = 0) -> i64 {
    let ac = min(agg.attr_count, MAX_ATTRS);
    if !valid_attr_id(attr_id, ac) || !valid_mod_op(op) { return -1; }
    var slot: i64 = -1;
    let mc = min(agg.mod_count, MAX_MODS);
    for i in mc {
        if !agg.mods[i].active { slot = i; break; }
    }
    if slot < 0 {
        if agg.mod_count >= MAX_MODS { return -1; }
        slot = agg.mod_count;
        agg.mod_count += 1;
    }
    agg.mods[slot] = AttrMod {
        attr_id: attr_id, source_id: source_id, op: op, val_milli: val_milli, priority: priority, active: true,
    };
    return slot;
}

// Dispel all active modifiers originating from `source_id` with zero drift!
fn remove_mods_by_source(agg: AttrAggregator&, source_id: i64) -> i64 {
    let mc = min(agg.mod_count, MAX_MODS);
    var removed: i64 = 0;
    for i in mc {
        if !valid_mod_idx(i, mc) { break; }
        if agg.mods[i].active && agg.mods[i].source_id == source_id {
            agg.mods[i].active = false;
            removed += 1;
        }
    }
    return removed;
}

// Deterministic 4-stage GAS evaluation in milli-units: Base -> Add -> Mul -> Override -> Clamp.
fn evaluate_attr_milli(agg: const AttrAggregator&, attr_id: i64) -> i64 {
    let ac = min(agg.attr_count, MAX_ATTRS);
    if !valid_attr_id(attr_id, ac) { return 0; }
    let a = agg.attrs[attr_id];
    var sum_add: i64 = 0;
    var sum_mul: i64 = 1000;
    var has_ovr = false;
    var ovr_prio: i64 = -1000000;
    var ovr_val: i64 = 0;

    let mc = min(agg.mod_count, MAX_MODS);
    for i in mc {
        let m = agg.mods[i];
        if !m.active || m.attr_id != attr_id { continue; }
        if m.op == MOD_ADD { sum_add += m.val_milli; }
        else if m.op == MOD_MUL_MILLI { sum_mul += m.val_milli; }
        else if m.op == MOD_OVERRIDE {
            if !has_ovr || override_wins_priority(ovr_prio, m.priority) {
                has_ovr = true;
                ovr_prio = m.priority;
                ovr_val = m.val_milli;
            }
        }
    }
    let raw = if has_ovr { ovr_val } else {
        let mf = mul_factor_bounded(sum_mul);
        ((a.base_milli + sum_add) * mf) / 1000
    };
    return clamp_attr_milli(raw, a.min_milli, a.max_milli);
}

fn evaluate_attr(agg: const AttrAggregator&, attr_id: i64) -> f32 {
    let vf: f32 = evaluate_attr_milli(agg, attr_id);
    return vf * 0.001;
}
