// Pure-K, KRun-Safe Content-Addressed Derived Data Cache (UE5 DDC) Index & Quota Manager.
// Computes deterministic 128-bit content keys from (source_digest, schema_ver, platform_id, cook_flags),
// formats sharded disk filenames, and enforces bounded LRU disk-byte budgets.
namespace ddc_cache;

import std;

let MAX_DDC_ENTRIES: i64 = 256;
let PLAT_MACOS_ARM64: i32 = 1;
let PLAT_MACOS_X64:   i32 = 2;
let PLAT_WIN_X64:     i32 = 3;
let PLAT_LINUX_X64:   i32 = 4;
let PLAT_MOBILE:      i32 = 5;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_ddc_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_DDC_ENTRIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn ddc_within_quota(used_bytes: i64, quota_bytes: i64) -> bool
    requires used_bytes >= 0 && quota_bytes >= 0
    ensures result == (used_bytes <= quota_bytes)
{
    return used_bytes <= quota_bytes;
}

fn hit_rate_pct(hits: i64, misses: i64) -> i64
    requires hits >= 0 && misses >= 0 && hits <= 1000000 && misses <= 1000000
    ensures result >= 0 && result <= 100
{
    let total = hits + misses;
    if total == 0 { return 0; }
    let pct = (hits * 100) / total;
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

// Per-frame DDC LRU eviction cap (prevents cache trim IO spikes).
fn ddc_evict_budget(over_entries: i64, max_evict: i64) -> i64
    ensures result >= 0 && result <= MAX_DDC_ENTRIES
{
    if over_entries <= 0 || max_evict <= 0 { return 0; }
    let o = if over_entries > MAX_DDC_ENTRIES { MAX_DDC_ENTRIES } else { over_entries };
    let m = if max_evict > MAX_DDC_ENTRIES { MAX_DDC_ENTRIES } else { max_evict };
    if o <= m { return o; }
    return m;
}

struct DdcKey {
    h1: u64 = 0,
    h2: u64 = 0,
}

struct DdcEntry {
    alive:      bool   = false,
    key:        DdcKey = DdcKey { .. },
    byte_size:  i64    = 0,
    last_touch: i64    = 0,
    pinned:     bool   = false,
}

root struct DdcIndex {
    entries:     DdcEntry[>..] = [],
    used_bytes:  i64           = 0,
    quota_bytes: i64           = 67108864, // 64 MiB default
    tick:        i64           = 0,
    hits:        i64           = 0,
    misses:      i64           = 0,
    evictions:   i64           = 0,
}

fn make_key(source_digest: u64, schema_ver: i32, platform_id: i32, cook_flags: u64) -> DdcKey {
    var h1: u64 = 14695981039346656037 ^ source_digest;
    h1 = (h1 ^ (schema_ver as u64)) * 1099511628211;
    h1 = (h1 ^ ((platform_id as u64) << 16)) * 1099511628211;
    h1 = (h1 ^ cook_flags) * 1099511628211;

    var h2: u64 = 0x9e3779b97f4a7c15 ^ (source_digest * 0xbf58476d1ce4e5b9);
    h2 = (h2 ^ ((cook_flags << 7) | (schema_ver as u64))) * 0x94d049bb133111eb;
    h2 = (h2 ^ (platform_id as u64)) * 0x94d049bb133111eb;
    return DdcKey { h1: h1, h2: h2 };
}

fn keys_equal(a: DdcKey, b: DdcKey) -> bool {
    return a.h1 == b.h1 && a.h2 == b.h2;
}

fn hex_char(v: u64) -> u8 {
    let n = (v & 15) as u8;
    return if n < 10 { 48 + n } else { 97 + (n - 10) };
}

// Sharded relative path: "<hh>/<32-hex>.kxddc"
fn key_rel_path(k: DdcKey, out: u8[>..]&) {
    out.clear();
    out.push(hex_char(k.h1 >> 60));
    out.push(hex_char(k.h1 >> 56));
    out.push('/');
    for s in 16 { out.push(hex_char(k.h1 >> (((15 - s) * 4) as u64))); }
    for s in 16 { out.push(hex_char(k.h2 >> (((15 - s) * 4) as u64))); }
    out.append(".kxddc");
}

fn init(idx: DdcIndex&, quota_bytes: i64 = 67108864) {
    idx.entries.clear();
    idx.used_bytes = 0;
    idx.quota_bytes = max(1024, quota_bytes);
    idx.tick = 0;
    idx.hits = 0;
    idx.misses = 0;
    idx.evictions = 0;
}

fn lookup(idx: DdcIndex&, key: DdcKey) -> i64 {
    idx.tick += 1;
    for i in idx.entries.len {
        if idx.entries[i].alive && keys_equal(idx.entries[i].key, key) {
            idx.entries[i].last_touch = idx.tick;
            idx.hits += 1;
            return i;
        }
    }
    idx.misses += 1;
    return -1;
}

fn evict_one_lru(idx: DdcIndex&) -> bool {
    var victim: i64 = -1;
    var oldest: i64 = 9223372036854775807;
    for i in idx.entries.len {
        if idx.entries[i].alive && !idx.entries[i].pinned && idx.entries[i].last_touch < oldest {
            oldest = idx.entries[i].last_touch;
            victim = i;
        }
    }
    if victim < 0 { return false; }
    idx.used_bytes -= idx.entries[victim].byte_size;
    if idx.used_bytes < 0 { idx.used_bytes = 0; }
    idx.entries[victim].alive = false;
    idx.entries[victim].byte_size = 0;
    idx.evictions += 1;
    return true;
}

fn put(idx: DdcIndex&, key: DdcKey, byte_size: i64, pinned: bool = false) -> bool {
    if byte_size < 0 || byte_size > idx.quota_bytes { return false; }
    idx.tick += 1;
    // Update existing entry in place if present.
    for i in idx.entries.len {
        if idx.entries[i].alive && keys_equal(idx.entries[i].key, key) {
            let old_sz = idx.entries[i].byte_size;
            let delta = byte_size - old_sz;
            while delta > 0 && idx.used_bytes + delta > idx.quota_bytes {
                if !evict_one_lru(idx) { return false; }
            }
            idx.used_bytes += delta;
            idx.entries[i].byte_size = byte_size;
            idx.entries[i].last_touch = idx.tick;
            idx.entries[i].pinned = pinned;
            return true;
        }
    }
    while idx.used_bytes + byte_size > idx.quota_bytes {
        if !evict_one_lru(idx) { return false; }
    }
    var free_slot: i64 = -1;
    for i in idx.entries.len {
        if !idx.entries[i].alive { free_slot = i; break; }
    }
    if free_slot < 0 {
        if idx.entries.len >= MAX_DDC_ENTRIES {
            if !evict_one_lru(idx) { return false; }
            for i in idx.entries.len {
                if !idx.entries[i].alive { free_slot = i; break; }
            }
        }
    }
    let e = DdcEntry { alive: true, key: key, byte_size: byte_size, last_touch: idx.tick, pinned: pinned };
    if free_slot >= 0 {
        idx.entries[free_slot] = e;
    } else {
        idx.entries.push(e);
    }
    idx.used_bytes += byte_size;
    return ddc_within_quota(idx.used_bytes, idx.quota_bytes);
}
