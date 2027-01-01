// Pure-K UE5.5 AssetRegistry / PrimaryDataAsset Tag-Filter Metadata Index (KRun-safe).
// Enables zero-load sub-microsecond asset search by asset kind + required/excluded tag bitmasks
// and bundle memory budgeting for both Editor UI and AI Agents.
namespace asset_registry;

import std;

let MAX_REG_ASSETS: i64 = 128;

let ASSET_MESH:  i64 = 0;
let ASSET_MAT:   i64 = 1;
let ASSET_TEX:   i64 = 2;
let ASSET_AUDIO: i64 = 3;
let ASSET_WORLD: i64 = 4;
let ASSET_ANIM:  i64 = 5;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_asset_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_REG_ASSETS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_asset_kind(k: i64) -> bool
    ensures result == (k >= ASSET_MESH && k <= ASSET_ANIM)
{
    return k >= ASSET_MESH && k <= ASSET_ANIM;
}

fn asset_size_nonneg(kb: i64) -> i64
    ensures result >= 0 && result <= 10000000
{
    if kb < 0 { return 0; }
    if kb > 10000000 { return 10000000; }
    return kb;
}

fn version_monotone_inc(ver: i64) -> i64
    requires ver >= 1 && ver < 1000000
    ensures result == ver + 1 && result > ver
{
    return ver + 1;
}

fn query_count_bounded(found: i64, limit: i64) -> bool
    requires found >= 0 && limit >= 0 && limit <= MAX_REG_ASSETS
    ensures result == (found < limit)
{
    return found < limit;
}

fn valid_bundle_id(bid: i64) -> bool
    ensures result == (bid >= 0 && bid < 32)
{
    return bid >= 0 && bid < 32;
}

// Incremental AssetRegistry metadata scan batch size per frame (avoids main-thread stalls).
fn incremental_scan_batch(remaining: i64, max_batch: i64) -> i64
    ensures result >= 0 && result <= MAX_REG_ASSETS
{
    if remaining <= 0 || max_batch <= 0 { return 0; }
    let r = if remaining > MAX_REG_ASSETS { MAX_REG_ASSETS } else { remaining };
    let m = if max_batch > MAX_REG_ASSETS { MAX_REG_ASSETS } else { max_batch };
    if r <= m { return r; }
    return m;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct AssetMeta {
    asset_id:   i64 = 0,
    asset_kind: i64 = ASSET_MESH,
    tag_mask:   i64 = 0,
    bundle_id:  i64 = 0,
    size_kb:    i64 = 0,
    dep_count:  i64 = 0,
    version:    i64 = 1,
}

struct AssetRegistry {
    items:      AssetMeta[128] = [AssetMeta { .. }; 128],
    item_count: i64            = 0,
}

fn register_asset(reg: AssetRegistry&, asset_id: i64, kind: i64, tag_mask: i64,
                  bundle_id: i64, size_kb: i64, dep_count: i64 = 0) -> i64 {
    if reg.item_count >= MAX_REG_ASSETS || !valid_asset_kind(kind) || !valid_bundle_id(bundle_id) { return -1; }
    let idx = reg.item_count;
    reg.items[idx] = AssetMeta {
        asset_id: asset_id, asset_kind: kind, tag_mask: tag_mask, bundle_id: bundle_id,
        size_kb: asset_size_nonneg(size_kb), dep_count: max(0, dep_count), version: 1,
    };
    reg.item_count += 1;
    return idx;
}

fn update_asset_tags(reg: AssetRegistry&, idx: i64, new_tags: i64) -> bool {
    let n = min(reg.item_count, MAX_REG_ASSETS);
    if !valid_asset_idx(idx, n) { return false; }
    reg.items[idx].tag_mask = new_tags;
    let v = clamp(reg.items[idx].version, 1, 999999);
    reg.items[idx].version = version_monotone_inc(v);
    return true;
}

// Zero-allocation query by kind (-1 = any), required tag bitmask, and excluded tag bitmask.
fn query_assets(reg: const AssetRegistry&, kind_filter: i64, req_tags: i64,
                excl_tags: i64, out_ids: i64[:]) -> i64 {
    let n = min(reg.item_count, MAX_REG_ASSETS);
    let lim = min(out_ids.len, MAX_REG_ASSETS);
    var found: i64 = 0;
    for i in n {
        if !query_count_bounded(found, lim) { break; }
        let a = reg.items[i];
        if kind_filter >= 0 && a.asset_kind != kind_filter { continue; }
        if (a.tag_mask & req_tags) != req_tags { continue; }
        if (a.tag_mask & excl_tags) != 0 { continue; }
        out_ids[found] = a.asset_id;
        found += 1;
    }
    return found;
}

fn bundle_total_kb(reg: const AssetRegistry&, bundle_id: i64) -> i64 {
    if !valid_bundle_id(bundle_id) { return 0; }
    let n = min(reg.item_count, MAX_REG_ASSETS);
    var sum: i64 = 0;
    for i in n {
        if reg.items[i].bundle_id == bundle_id { sum += reg.items[i].size_kb; }
    }
    return sum;
}
