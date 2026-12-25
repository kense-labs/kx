// Pure-K, KRun-safe Spatial Interest Management & Starvation-Free Priority Accumulator (UE5 Iris-aligned).
// Filters replicated entities by spatial relevance radius, accumulates starvation-free priority
// across ticks, and packs the highest-priority batch strictly within a per-packet byte budget.
namespace net_interest;

import std;
import vec;
import math;

let MAX_NET_ENTITIES: i64 = 256;

// Overflow-free packet byte budget guard (native K formal verification target).
fn can_fit_budget(used_bytes: i64, item_bytes: i64, budget_bytes: i64) -> bool
    requires used_bytes >= 0 && budget_bytes >= 0 && budget_bytes <= 65536
    ensures result == (item_bytes > 0 && used_bytes <= budget_bytes && item_bytes <= budget_bytes - used_bytes)
{
    return item_bytes > 0 && used_bytes <= budget_bytes && item_bytes <= budget_bytes - used_bytes;
}

// Bounds-checked replicated entity index validator (native K formal verification target).
fn valid_entity_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct NetEntity {
    alive:          bool   = false,
    entity_id:      i64    = 0,
    pos:            float3 = float3 { 0.0, 0.0, 0.0 },
    vel:            float3 = float3 { 0.0, 0.0, 0.0 },
    relevancy_dist: f32    = 120.0,
    always_rel:     bool   = false,
    base_weight:    f32    = 1.0,
    byte_cost:      i64    = 24,
    dirty:          bool   = true,
    priority_acc:   f32    = 0.0,
    last_sent_tick: i64    = -1,
    sent_count:     i64    = 0,
}

root struct Manager {
    entities: NetEntity[>..] = [],
}

fn register_entity(m: Manager&, entity_id: i64, pos: float3, byte_cost: i64,
                   relevancy_dist: f32 = 120.0, always_rel: bool = false, base_weight: f32 = 1.0) -> i64 {
    if m.entities.len >= MAX_NET_ENTITIES || byte_cost <= 0 { return -1; }
    let idx = m.entities.len;
    m.entities.push(NetEntity {
        alive: true, entity_id: entity_id, pos: pos,
        relevancy_dist: max(1.0, relevancy_dist), always_rel: always_rel,
        base_weight: clamp(base_weight, 0.1, 100.0), byte_cost: clamp(byte_cost, 1, 1400),
        dirty: true, priority_acc: 0.0, last_sent_tick: -1, sent_count: 0, ..
    });
    return idx;
}

fn update_entity(m: Manager&, idx: i64, pos: float3, vel: float3, dirty: bool) {
    if !valid_entity_slot(idx, m.entities.len) { return; }
    m.entities[idx].pos = pos;
    m.entities[idx].vel = vel;
    if dirty { m.entities[idx].dirty = true; }
}

// Select highest-priority relevant entities strictly within `byte_budget`.
// Returns (selected_count, total_bytes_used).
fn select_batch(m: Manager&, viewer_pos: float3, tick: i64, byte_budget: i64,
                out_entity_ids: i64[>..]&) -> i64, i64 {
    out_entity_ids.clear();
    let budget = clamp(byte_budget, 0, 65536);
    var eligible: bool[256] = [false; 256];

    // 1. Relevance check + starvation-free priority accumulation
    for i in m.entities.len {
        let e = m.entities[i];
        if !e.alive { continue; }
        let dist = length(e.pos - viewer_pos);
        if !e.always_rel && dist > e.relevancy_dist { continue; }
        eligible[i] = true;
        let dist_factor = 1.0 / (1.0 + dist * 0.05);
        let speed_boost = 1.0 + min(3.0, length(e.vel) * 0.15);
        let dirty_boost: f32 = if e.dirty { 2.0 } else { 0.35 };
        m.entities[i].priority_acc += e.base_weight * dist_factor * speed_boost * dirty_boost;
    }

    // 2. Greedy selection by accumulated priority strictly within byte budget
    var used_bytes: i64 = 0;
    var picked: bool[256] = [false; 256];
    for _step in m.entities.len {
        var best_i: i64 = -1;
        var best_p: f32 = -1.0;
        for i in m.entities.len {
            if !eligible[i] || picked[i] { continue; }
            if !can_fit_budget(used_bytes, m.entities[i].byte_cost, budget) { continue; }
            if m.entities[i].priority_acc > best_p {
                best_p = m.entities[i].priority_acc;
                best_i = i;
            }
        }
        if best_i < 0 { break; }
        picked[best_i] = true;
        used_bytes += m.entities[best_i].byte_cost;
        m.entities[best_i].priority_acc = 0.0;
        m.entities[best_i].dirty = false;
        m.entities[best_i].last_sent_tick = tick;
        m.entities[best_i].sent_count += 1;
        out_entity_ids.push(m.entities[best_i].entity_id);
    }
    return out_entity_ids.len, used_bytes;
}
