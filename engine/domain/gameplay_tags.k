// Pure-K, KRun-safe Gameplay Tag Container & Attribute Modifier Stack (UE5 GAS-aligned).
// O(1) 64-tag bitmask matching (HasAll / HasAny / BlockedBy) + deterministic timed
// Additive / Multiplicative / Override attribute aggregation with clamping.
namespace gameplay_tags;

import std;
import math;

let MAX_TAGS:      i64 = 64;
let MAX_ATTRS:     i64 = 16;
let MAX_MODIFIERS: i64 = 32;

let MOD_ADD:      i32 = 0;
let MOD_MULT:     i32 = 1;
let MOD_OVERRIDE: i32 = 2;

// Formal tag bit bounds validator (native K formal verification target).
fn valid_tag_id(tag_id: i64) -> bool
    ensures result == (tag_id >= 0 && tag_id < 64)
{
    return tag_id >= 0 && tag_id < 64;
}

// Formal attribute slot validator (native K formal verification target).
fn valid_attr_id(attr_id: i64) -> bool
    ensures result == (attr_id >= 0 && attr_id < 16)
{
    return attr_id >= 0 && attr_id < 16;
}

struct TagSet {
    bits: u64 = 0,
}

fn tag_bit(tag_id: i64) -> u64 {
    if !valid_tag_id(tag_id) { return 0; }
    return (1 as u64) << (tag_id as u64);
}

fn add_tag(ts: TagSet&, tag_id: i64) { ts.bits |= tag_bit(tag_id); }
fn remove_tag(ts: TagSet&, tag_id: i64) { ts.bits &= ~tag_bit(tag_id); }
fn has_tag(ts: TagSet, tag_id: i64) -> bool { return (ts.bits & tag_bit(tag_id)) != 0; }
fn has_all(ts: TagSet, req: TagSet) -> bool { return (ts.bits & req.bits) == req.bits; }
fn has_any(ts: TagSet, req: TagSet) -> bool { return (ts.bits & req.bits) != 0; }
fn passes_query(ts: TagSet, required: TagSet, blocked: TagSet) -> bool {
    return has_all(ts, required) && !has_any(ts, blocked);
}

struct Attribute {
    base_val: f32 = 0.0,
    min_val:  f32 = 0.0,
    max_val:  f32 = 1000.0,
    curr_val: f32 = 0.0,
}

struct Modifier {
    active:        bool   = false,
    attr_id:       i32    = 0,
    op:            i32    = MOD_ADD,
    magnitude:     f32    = 0.0,
    remaining_sec: f32    = -1.0, // < 0 = permanent until removed
    grant_tag:     i32    = -1,   // optional tag granted while active
    source_id:     i64    = 0,
}

struct AttributeSet {
    attrs:      Attribute[16] = [Attribute { .. }; 16],
    mods:       Modifier[32]  = [Modifier { .. }; 32],
    base_tags:  TagSet        = TagSet { .. },
    eff_tags:   TagSet        = TagSet { .. },
}

fn init_attr(as_: AttributeSet&, attr_id: i64, base_v: f32, min_v: f32, max_v: f32) {
    if !valid_attr_id(attr_id) { return; }
    let lo = min(min_v, max_v);
    let hi = max(min_v, max_v);
    let b = clamp(base_v, lo, hi);
    as_.attrs[attr_id] = Attribute { base_val: b, min_val: lo, max_val: hi, curr_val: b };
}

fn recompute(as_: AttributeSet&) {
    as_.eff_tags = as_.base_tags;
    for a in MAX_ATTRS {
        var add_sum: f32 = 0.0;
        var mult_prod: f32 = 1.0;
        var has_ov = false;
        var ov_val: f32 = 0.0;
        for m in MAX_MODIFIERS {
            let md = as_.mods[m];
            if !md.active { continue; }
            if a == 0 && md.grant_tag >= 0 { add_tag(as_.eff_tags, md.grant_tag); }
            if md.attr_id != a { continue; }
            if md.op == MOD_ADD           { add_sum += md.magnitude; }
            else if md.op == MOD_MULT     { mult_prod *= md.magnitude; }
            else if md.op == MOD_OVERRIDE { has_ov = true; ov_val = md.magnitude; }
        }
        let raw = if has_ov { ov_val } else { (as_.attrs[a].base_val + add_sum) * mult_prod };
        as_.attrs[a].curr_val = clamp(raw, as_.attrs[a].min_val, as_.attrs[a].max_val);
    }
}

fn apply_modifier(as_: AttributeSet&, md: Modifier) -> i32 {
    if !valid_attr_id(md.attr_id) { return -1; }
    for i in MAX_MODIFIERS {
        if !as_.mods[i].active {
            var m = md;
            m.active = true;
            as_.mods[i] = m;
            recompute(as_);
            return i as i32;
        }
    }
    return -1;
}

fn tick_modifiers(as_: AttributeSet&, dt: f32) -> i64 {
    let d = max(0.0, dt);
    var expired: i64 = 0;
    for i in MAX_MODIFIERS {
        if !as_.mods[i].active || as_.mods[i].remaining_sec < 0.0 { continue; }
        as_.mods[i].remaining_sec -= d;
        if as_.mods[i].remaining_sec <= 0.0 {
            as_.mods[i].active = false;
            expired += 1;
        }
    }
    if expired > 0 { recompute(as_); }
    return expired;
}
