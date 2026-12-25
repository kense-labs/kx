// Pure-K, KRun-safe Shared Resource Registry (Godot Resource-aligned).
// Provides generational RID handles (anti-ABA), path/content-hash deduplication,
// reference counting, and deterministic LRU budget eviction (never evicting live refs).
namespace resource_db;

import std;

let MAX_RESOURCES: i64 = 1024;

let RES_MESH:           i32 = 1;
let RES_MATERIAL:       i32 = 2;
let RES_TEXTURE:        i32 = 3;
let RES_ANIM_CLIP:      i32 = 4;
let RES_AUDIO:          i32 = 5;
let RES_BEHAVIOR_TREE:  i32 = 6;
let RES_UTILITY_BRAIN:  i32 = 7;
let RES_SURFACE_SHADER: i32 = 8;

// Generational anti-ABA resource handle validator (native K formal verification target).
fn validate_res_handle(slot: i64, gen: u32, pool_len: i64, alive: bool, slot_gen: u32) -> bool
    requires pool_len >= 0 && pool_len <= 1024
    ensures result == (slot >= 0 && slot < pool_len && alive && slot_gen == gen)
{
    return slot >= 0 && slot < pool_len && alive && slot_gen == gen;
}

// Underflow-safe reference count decrement (native K formal verification target).
fn safe_ref_dec(ref_count: i64) -> i64
    requires ref_count >= 0 && ref_count <= 1000000
    ensures result >= 0 && (ref_count == 0 || result == ref_count - 1)
{
    if ref_count <= 0 { return 0; }
    return ref_count - 1;
}

// Strict LRU eviction safety guard: NEVER evict an active resource with ref_count > 0!
fn can_evict_entry(alive: bool, ref_count: i64, pinned: bool) -> bool
    requires ref_count >= 0
    ensures result == (alive && ref_count == 0 && !pinned)
{
    return alive && ref_count == 0 && !pinned;
}

struct ResId {
    slot: i32 = -1,
    gen:  u32 = 0,
    kind: i32 = 0,
}

struct ResEntry {
    alive:      bool   = false,
    pinned:     bool   = false,
    gen:        u32    = 1,
    kind:       i32    = 0,
    key_hash:   u64    = 0,
    path:       u8[96] = [0; 96],
    path_len:   i64    = 0,
    ref_count:  i64    = 0,
    size_bytes: i64    = 0,
    last_touch: i64    = 0,
    payload_id: i64    = -1, // backend-specific slot (mesh_id, mat_id, bank_id, etc.)
}

root struct Store {
    entries:      ResEntry[>..] = [],
    budget_bytes: i64           = 268435456, // 256 MiB default budget
    used_bytes:   i64           = 0,
    clock_tick:   i64           = 0,
    evicted_cnt:  i64           = 0,
}

fn fnv1a_key(kind: i32, path: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    h = (h ^ (kind as u64)) * 1099511628211;
    for b in path {
        h = (h ^ b) * 1099511628211;
    }
    return h;
}

fn copy96(src: const u8[:], dst: u8[96]&) -> i64 {
    let n = if src.len < 96 { src.len } else { 96 };
    for i in n { dst[i] = src[i]; }
    for i in n..96 { dst[i] = 0; }
    return n;
}

fn eq96(buf: const u8[96]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn is_valid(s: const Store&, id: ResId) -> bool {
    if id.slot < 0 || id.slot >= s.entries.len { return false; }
    let e = s.entries[id.slot];
    return validate_res_handle(id.slot, id.gen, s.entries.len, e.alive, e.gen) && e.kind == id.kind;
}

// Intern a shared resource by (kind, path): deduplicates existing live entry or allocates/reuses a slot.
fn intern(s: Store&, kind: i32, path: const u8[:], size_bytes: i64, payload_id: i64,
          pinned: bool = false) -> ResId {
    if path.len == 0 || size_bytes < 0 { return ResId { .. }; }
    s.clock_tick += 1;
    let h = fnv1a_key(kind, path);
    // Deduplicate against live entries
    for i in s.entries.len {
        let e = s.entries[i];
        if e.alive && e.kind == kind && e.key_hash == h && eq96(e.path, e.path_len, path) {
            s.entries[i].ref_count += 1;
            s.entries[i].last_touch = s.clock_tick;
            if pinned { s.entries[i].pinned = true; }
            return ResId { slot: i as i32, gen: s.entries[i].gen, kind: kind };
        }
    }
    // Reuse a freed slot if available
    var slot: i64 = -1;
    for i in s.entries.len {
        if !s.entries[i].alive { slot = i; break; }
    }
    if slot < 0 {
        if s.entries.len >= MAX_RESOURCES { return ResId { .. }; }
        slot = s.entries.len;
        s.entries.push(ResEntry { .. });
    }
    let next_gen = s.entries[slot].gen + 1;
    var entry = ResEntry {
        alive: true, pinned: pinned, gen: next_gen, kind: kind,
        key_hash: h, ref_count: 1, size_bytes: size_bytes,
        last_touch: s.clock_tick, payload_id: payload_id, ..
    };
    entry.path_len = copy96(path, entry.path);
    s.entries[slot] = entry;
    s.used_bytes += size_bytes;
    return ResId { slot: slot as i32, gen: next_gen, kind: kind };
}

fn acquire(s: Store&, id: ResId) -> bool {
    if !is_valid(s, id) { return false; }
    s.clock_tick += 1;
    s.entries[id.slot].ref_count += 1;
    s.entries[id.slot].last_touch = s.clock_tick;
    return true;
}

fn release(s: Store&, id: ResId) -> bool {
    if !is_valid(s, id) { return false; }
    s.clock_tick += 1;
    s.entries[id.slot].ref_count = safe_ref_dec(s.entries[id.slot].ref_count);
    s.entries[id.slot].last_touch = s.clock_tick;
    return true;
}

// Deterministically evict least-recently-used unreferenced resources until used_bytes <= budget_bytes.
fn evict_lru_to_budget(s: Store&, out_evicted_payloads: i64[>..]&) -> i64 {
    out_evicted_payloads.clear();
    var evicted: i64 = 0;
    while s.used_bytes > s.budget_bytes {
        var victim: i64 = -1;
        var oldest_t: i64 = 9223372036854775807;
        for i in s.entries.len {
            let e = s.entries[i];
            if can_evict_entry(e.alive, e.ref_count, e.pinned) && e.last_touch < oldest_t {
                oldest_t = e.last_touch;
                victim = i;
            }
        }
        if victim < 0 { break; }
        let sz = s.entries[victim].size_bytes;
        out_evicted_payloads.push(s.entries[victim].payload_id);
        s.entries[victim].alive = false;
        s.entries[victim].ref_count = 0;
        s.entries[victim].size_bytes = 0;
        s.used_bytes = if s.used_bytes > sz { s.used_bytes - sz } else { 0 };
        s.evicted_cnt += 1;
        evicted += 1;
    }
    return evicted;
}
