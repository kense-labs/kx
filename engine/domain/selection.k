// Pure-K, KRun-safe Generic Selection, Control Groups, and Command Queue Primitives.
// Supports 2D screen-space marquee box selection via 3D view-projection, 10 control groups,
// and Shift-queued multi-waypoint command buffers (completely game-agnostic).
namespace selection;

import std;
import vec;
import math;

let MAX_SELECTED: i64 = 512;
let MAX_GROUPS:   i64 = 10;
let MAX_QUEUE:    i64 = 16;

// Bounds-checked control group index validator (native K prover target).
fn valid_group_slot(slot: i64) -> bool
    ensures result == (slot >= 0 && slot < 10)
{
    return slot >= 0 && slot < 10;
}

struct SelectableItem {
    entity_id: i64    = -1,
    world_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    selectable: bool  = true,
}

// Project a 3D world point through column-major 4x4 VP columns (c0..c3) to NDC [0..1] screen UV.
fn project_to_uv(c0: float4, c1: float4, c2: float4, c3: float4, p: float3) -> float2, bool {
    let cx = c0.x * p.x + c1.x * p.y + c2.x * p.z + c3.x;
    let cy = c0.y * p.x + c1.y * p.y + c2.y * p.z + c3.y;
    let cz = c0.z * p.x + c1.z * p.y + c2.z * p.z + c3.z;
    let cw = c0.w * p.x + c1.w * p.y + c2.w * p.z + c3.w;
    if cw <= 0.001 || cz < 0.0 || cz > cw { return float2 { -1.0, -1.0 }, false; }
    let inv_w = 1.0 / cw;
    let u = cx * inv_w * 0.5 + 0.5;
    let v = 0.5 - cy * inv_w * 0.5;
    return float2 { u, v }, true;
}

// Select all items projecting inside normalized screen rectangle [u0..u1] x [v0..v1].
fn marquee_select(c0: float4, c1: float4, c2: float4, c3: float4,
                  rect_a: float2, rect_b: float2,
                  items: const SelectableItem[:], out_ids: i64[>..]&) -> i64 {
    out_ids.clear();
    let umin = min(rect_a.x, rect_b.x);
    let umax = max(rect_a.x, rect_b.x);
    let vmin = min(rect_a.y, rect_b.y);
    let vmax = max(rect_a.y, rect_b.y);
    for it in items {
        if !it.selectable || out_ids.len >= MAX_SELECTED { continue; }
        let uv, vis = project_to_uv(c0, c1, c2, c3, it.world_pos);
        if vis && uv.x >= umin && uv.x <= umax && uv.y >= vmin && uv.y <= vmax {
            out_ids.push(it.entity_id);
        }
    }
    return out_ids.len;
}

struct GroupSlot {
    start: i64 = 0,
    len:   i64 = 0,
}

struct Order {
    kind:      i32    = 0,
    target_id: i64    = -1,
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
}

root struct State {
    selected:    i64[>..]      = [],
    groups:      GroupSlot[10] = [GroupSlot { .. }; 10],
    group_arena: i64[>..]      = [],
    orders:      Order[16]     = [Order { .. }; 16],
    order_count: i64           = 0,
}

fn save_group(s: State&, slot: i64) -> bool {
    if !valid_group_slot(slot) { return false; }
    let start = s.group_arena.len;
    for id in s.selected { s.group_arena.push(id); }
    s.groups[slot] = GroupSlot { start: start, len: s.selected.len };
    return true;
}

fn recall_group(s: State&, slot: i64) -> i64 {
    if !valid_group_slot(slot) { return 0; }
    let g = s.groups[slot];
    s.selected.clear();
    for i in g.len {
        let idx = g.start + i;
        if idx >= 0 && idx < s.group_arena.len { s.selected.push(s.group_arena[idx]); }
    }
    return s.selected.len;
}

fn enqueue_order(s: State&, ord: Order, append_mode: bool) -> bool {
    if !append_mode { s.order_count = 0; }
    if s.order_count >= MAX_QUEUE { return false; }
    s.orders[s.order_count] = ord;
    s.order_count += 1;
    return true;
}

fn pop_order(s: State&) -> Order, bool {
    if s.order_count <= 0 { return Order { .. }, false; }
    let front = s.orders[0];
    for i in 1..s.order_count { s.orders[i - 1] = s.orders[i]; }
    s.order_count -= 1;
    return front, true;
}
