// Pure-K, KRun-safe Godot-Aligned RenderingServer MultiMesh RID Pool.
// Enables high-density ECS / crowd / foliage / debris rendering (10,000+ instances)
// directly via generational RIDs without SceneTree node overhead.
namespace render_server;

import std;
import vec;
import math;

let MAX_MULTIMESHES:     i64 = 128;
let MAX_TOTAL_INSTANCES: i64 = 32768;

// Generational anti-ABA MultiMesh RID validator (native K formal verification target).
fn valid_multimesh_rid(slot: i64, gen: u32, pool_len: i64, alive: bool, slot_gen: u32) -> bool
    requires pool_len >= 0 && pool_len <= 128
    ensures result == (slot >= 0 && slot < pool_len && alive && slot_gen == gen)
{
    return slot >= 0 && slot < pool_len && alive && slot_gen == gen;
}

// Bounds-checked flat instance index resolver (native K formal verification target).
fn instance_flat_index(start: i64, count: i64, idx: i64, arena_len: i64) -> i64
    requires start >= 0 && count >= 0 && arena_len >= 0 && arena_len <= 32768
    requires start <= arena_len && count <= arena_len - start
    ensures result == -1 || (result >= 0 && result < arena_len)
{
    if idx < 0 || idx >= count { return -1; }
    return start + idx;
}

struct MultiMeshRid {
    slot: i32 = -1,
    gen:  u32 = 0,
}

struct MultiMeshInstance {
    position:    float3 = float3 { 0.0, 0.0, 0.0 },
    rotation:    float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale:       float3 = float3 { 1.0, 1.0, 1.0 },
    color:       u8[4]  = [255, 255, 255, 255],
    mat_id:      i32    = 0,
    custom_data: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
}

struct MultiMeshEntry {
    alive:       bool = false,
    gen:         u32  = 1,
    mesh_id:     i64  = -1,
    start:       i64  = 0,
    capacity:    i64  = 0,
    visible_cnt: i64  = 0,
    cast_shadow: bool = true,
    dirty:       bool = true,
}

root struct MultiMeshPool {
    entries:   MultiMeshEntry[>..]    = [],
    instances: MultiMeshInstance[>..] = [],
}

fn is_valid(p: const MultiMeshPool&, rid: MultiMeshRid) -> bool {
    if rid.slot < 0 || rid.slot >= p.entries.len { return false; }
    let e = p.entries[rid.slot];
    return valid_multimesh_rid(rid.slot, rid.gen, p.entries.len, e.alive, e.gen);
}

fn create_multimesh(p: MultiMeshPool&, mesh_id: i64, capacity: i64, cast_shadow: bool = true) -> MultiMeshRid {
    if capacity <= 0 || p.instances.len + capacity > MAX_TOTAL_INSTANCES {
        return MultiMeshRid { .. };
    }
    var slot: i64 = -1;
    for i in p.entries.len {
        if !p.entries[i].alive && p.entries[i].capacity >= capacity {
            slot = i;
            break;
        }
    }
    if slot >= 0 {
        let next_gen = p.entries[slot].gen + 1;
        p.entries[slot].alive = true;
        p.entries[slot].gen = next_gen;
        p.entries[slot].mesh_id = mesh_id;
        p.entries[slot].visible_cnt = capacity;
        p.entries[slot].cast_shadow = cast_shadow;
        p.entries[slot].dirty = true;
        return MultiMeshRid { slot: slot as i32, gen: next_gen };
    }
    if p.entries.len >= MAX_MULTIMESHES { return MultiMeshRid { .. }; }
    let start = p.instances.len;
    for _i in capacity { p.instances.push(MultiMeshInstance { .. }); }
    let idx = p.entries.len;
    p.entries.push(MultiMeshEntry {
        alive: true, gen: 1, mesh_id: mesh_id, start: start,
        capacity: capacity, visible_cnt: capacity, cast_shadow: cast_shadow, dirty: true,
    });
    return MultiMeshRid { slot: idx as i32, gen: 1 };
}

fn set_instance(p: MultiMeshPool&, rid: MultiMeshRid, idx: i64, inst: MultiMeshInstance) -> bool {
    if !is_valid(p, rid) { return false; }
    let e = p.entries[rid.slot];
    let flat = instance_flat_index(e.start, e.capacity, idx, p.instances.len);
    if flat < 0 { return false; }
    p.instances[flat] = inst;
    p.entries[rid.slot].dirty = true;
    return true;
}

fn set_visible_count(p: MultiMeshPool&, rid: MultiMeshRid, count: i64) -> bool {
    if !is_valid(p, rid) { return false; }
    p.entries[rid.slot].visible_cnt = clamp(count, 0, p.entries[rid.slot].capacity);
    p.entries[rid.slot].dirty = true;
    return true;
}

fn free_multimesh(p: MultiMeshPool&, rid: MultiMeshRid) -> bool {
    if !is_valid(p, rid) { return false; }
    p.entries[rid.slot].alive = false;
    p.entries[rid.slot].visible_cnt = 0;
    return true;
}
