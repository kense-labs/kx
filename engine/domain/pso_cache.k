// Pure-K UE5 Pipeline State Object (PSO) Pre-Warming Cache Manifest (Wave 9 T6).
// Deduplicates shader+blend+depth+cull+MRT pipeline keys, tracks hit/miss telemetry,
// and serializes deterministic binary manifests for zero-hitch startup pre-warming.
namespace pso_cache;

import std;

let MAX_PSO_ENTRIES: i64 = 128;
let PSO_MAGIC: u32       = 0x314F5350; // "PSO1"

let BLEND_OPAQUE: i64 = 0;
let BLEND_ALPHA: i64  = 1;
let BLEND_ADD: i64    = 2;
let BLEND_MAX: i64    = 2;

// --- Native K Formal Verification Contracts (4 LIA SMT obligations) ---

fn valid_pso_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_PSO_ENTRIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_pso_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_PSO_ENTRIES)
{
    return count >= 0 && count <= MAX_PSO_ENTRIES;
}

fn valid_pso_blend(blend: i64) -> bool
    ensures result == (blend >= BLEND_OPAQUE && blend <= BLEND_MAX)
{
    return blend >= BLEND_OPAQUE && blend <= BLEND_MAX;
}

fn pso_hit_rate_pct(hits: i64, total: i64) -> i64
    requires hits >= 0 && total >= 0 && hits <= total && total <= 1000000
    ensures result >= 0 && result <= 100
{
    if total == 0 { return 0; }
    if hits == total { return 100; }
    let r = (hits * 100) / total;
    if r < 0 { return 0; }
    if r > 100 { return 100; }
    return r;
}

struct PsoKey {
    vs_hash:     u64 = 0,
    fs_hash:     u64 = 0,
    blend_mode:  i64 = BLEND_OPAQUE,
    depth_flags: i64 = 3, // bit0=test, bit1=write
    cull_mode:   i64 = 2, // 0=none, 1=front, 2=back
    mrt_mask:    i64 = 1, // bitmask of active color attachments
}

struct Cache {
    entries: PsoKey[128] = [PsoKey { .. }; 128],
    count:   i64         = 0,
    hits:    i64         = 0,
    misses:  i64         = 0,
}

fn key_equal(a: PsoKey, b: PsoKey) -> bool {
    return a.vs_hash == b.vs_hash && a.fs_hash == b.fs_hash
        && a.blend_mode == b.blend_mode && a.depth_flags == b.depth_flags
        && a.cull_mode == b.cull_mode && a.mrt_mask == b.mrt_mask;
}

// Look up or insert a PSO key; returns `(slot_idx, was_cache_hit)`.
fn record_or_hit(c: Cache&, k: PsoKey) -> i64, bool {
    if !valid_pso_count(c.count) || !valid_pso_blend(k.blend_mode) { return -1, false; }
    for i in c.count {
        if key_equal(c.entries[i], k) {
            c.hits += 1;
            return i, true;
        }
    }
    if c.count >= MAX_PSO_ENTRIES { return -1, false; }
    let slot = c.count;
    c.entries[slot] = k;
    c.count += 1;
    c.misses += 1;
    return slot, false;
}

fn push_u32_le(out: u8[>..]&, v: u32) {
    out.push((v & 255) as u8);
    out.push(((v >> 8) & 255) as u8);
    out.push(((v >> 16) & 255) as u8);
    out.push(((v >> 24) & 255) as u8);
}

fn push_u64_le(out: u8[>..]&, v: u64) {
    push_u32_le(out, (v & 4294967295) as u32);
    push_u32_le(out, ((v >> 32) & 4294967295) as u32);
}

fn read_u32_le(buf: const u8[:], off: i64) -> u32 {
    let b0: u32 = buf[off];
    let b1: u32 = buf[off + 1];
    let b2: u32 = buf[off + 2];
    let b3: u32 = buf[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn read_u64_le(buf: const u8[:], off: i64) -> u64 {
    let lo = read_u32_le(buf, off) as u64;
    let hi = read_u32_le(buf, off + 4) as u64;
    return lo | (hi << 32);
}

// Serialize PSO cache manifest into compact binary (8B header + 24B/entry) for startup pre-warming!
fn serialize_manifest(c: const Cache&, out: u8[>..]&) -> bool {
    out.clear();
    if !valid_pso_count(c.count) { return false; }
    push_u32_le(out, PSO_MAGIC);
    push_u32_le(out, (c.count & 255) as u32);
    for i in c.count {
        let e = c.entries[i];
        push_u64_le(out, e.vs_hash);
        push_u64_le(out, e.fs_hash);
        let packed = ((e.blend_mode & 15) | ((e.depth_flags & 15) << 4)
                    | ((e.cull_mode & 15) << 8) | ((e.mrt_mask & 255) << 12)) as u32;
        push_u32_le(out, packed);
        push_u32_le(out, 0);
    }
    return true;
}

// Deserialize binary PSO manifest into `out_cache` (strict magic & length validation).
fn deserialize_manifest(buf: const u8[:], out_cache: Cache&) -> bool {
    out_cache = Cache { .. };
    if buf.len < 8 { return false; }
    if read_u32_le(buf, 0) != PSO_MAGIC { return false; }
    let cnt = read_u32_le(buf, 4) as i64;
    if !valid_pso_count(cnt) { return false; }
    if buf.len != 8 + cnt * 24 { return false; }
    for i in cnt {
        let off = 8 + i * 24;
        let vh = read_u64_le(buf, off);
        let fh = read_u64_le(buf, off + 8);
        let pk = read_u32_le(buf, off + 16) as i64;
        let bm = pk & 15;
        if !valid_pso_blend(bm) { return false; }
        out_cache.entries[i] = PsoKey {
            vs_hash: vh,
            fs_hash: fh,
            blend_mode: bm,
            depth_flags: (pk >> 4) & 15,
            cull_mode: (pk >> 8) & 15,
            mrt_mask: (pk >> 12) & 255,
        };
    }
    out_cache.count = cnt;
    return true;
}
