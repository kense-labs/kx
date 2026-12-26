// Pure-K Asset Dependency Graph & Cook-Time BFS Tree-Shaker (UE5 Asset Cooker, S6).
// Prunes unreachable orphan assets before `.kxpak` packaging and fails closed on missing dependencies.
namespace asset_cooker;

import std;

let MAX_COOK_ASSETS: i64 = 128;
let MAX_COOK_EDGES: i64  = 256;

let ASSET_MESH: i64      = 0;
let ASSET_TEX: i64       = 1;
let ASSET_MAT: i64       = 2;
let ASSET_BLUEPRINT: i64 = 3;
let ASSET_SCENE: i64     = 4;
let ASSET_AUDIO: i64     = 5;

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_cook_asset_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_COOK_ASSETS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_cook_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_COOK_ASSETS)
{
    return count >= 0 && count <= MAX_COOK_ASSETS;
}

fn valid_cook_edge_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_COOK_EDGES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_cook_edge_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_COOK_EDGES)
{
    return count >= 0 && count <= MAX_COOK_EDGES;
}

fn cook_graph_complete(missing_count: i64, reachable_count: i64) -> bool
    requires missing_count >= 0 && reachable_count >= 0
    ensures result == (missing_count == 0 && reachable_count > 0)
{
    return missing_count == 0 && reachable_count > 0;
}

fn cook_pruned_valid(total: i64, reachable: i64, pruned: i64) -> bool
    requires total >= 0 && reachable >= 0 && pruned >= 0 && reachable <= total
    ensures result == (pruned == total - reachable)
{
    return pruned == total - reachable;
}

// Every asset emitted by the incremental cooker carries a non-zero digest of
// the source bytes that produced it. Zero is reserved for an unknown source
// and is rejected by the manifest layer rather than being treated as a hit.
fn source_digest_valid(digest: u64) -> bool
    ensures result == (digest != 0)
{
    return digest != 0;
}

fn dirty_partition_valid(total: i64, dirty: i64, cache_hits: i64) -> bool
    requires total >= 0 && total <= MAX_COOK_ASSETS && dirty >= 0 && dirty <= total &&
             cache_hits >= 0 && cache_hits <= total
    ensures result == (dirty + cache_hits == total)
{
    return dirty >= 0 && cache_hits >= 0 && dirty + cache_hits == total;
}

fn source_digest_slot_valid(idx: i64, count: i64, digest: u64) -> bool
    requires count >= 0 && count <= MAX_COOK_ASSETS && digest != 0
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count && digest != 0;
}

struct CookAsset {
    id:        u64  = 0,
    kind:      i64  = 0,
    byte_size: i64  = 0,
    exists:    bool = true,
    is_root:   bool = false,
    source_digest: u64 = 0,
}

struct CookEdge {
    from_idx: i64 = 0,
    to_idx:   i64 = 0,
}

root struct CookGraph {
    assets: CookAsset[>..],
    edges:  CookEdge[>..],
}

struct CookReport {
    ok:              bool      = false,
    total_assets:    i64       = 0,
    reachable_count: i64       = 0,
    pruned_count:    i64       = 0,
    missing_count:   i64       = 0,
    cooked_bytes:    i64       = 0,
    saved_bytes:     i64       = 0,
    reachable:       bool[128] = [false; 128],
}

// Delta between the current source graph and the last valid manifest. `dirty`
// is indexed by the current graph, while `cache_hit_count` is the exact count
// of unchanged candidates that can reuse cooked output.
struct CookDelta {
    valid:           bool      = false,
    cold_start:      bool      = false,
    total_assets:    i64       = 0,
    dirty_count:     i64       = 0,
    cache_hit_count: i64       = 0,
    dirty:           bool[128] = [false; 128],
}

fn clear(g: CookGraph&) {
    g.assets.clear();
    g.edges.clear();
}

fn add_asset(g: CookGraph&, id: u64, kind: i64, byte_size: i64,
             exists: bool = true, is_root: bool = false) -> i64 {
    if g.assets.len >= MAX_COOK_ASSETS { return -1; }
    let idx = g.assets.len;
    g.assets.push(CookAsset {
        id: id,
        kind: kind,
        byte_size: max(0, byte_size),
        exists: exists,
        is_root: is_root,
    });
    return idx;
}

fn set_source_digest(g: CookGraph&, idx: i64, digest: u64) -> bool {
    if !source_digest_slot_valid(idx, g.assets.len, digest) { return false; }
    g.assets[idx].source_digest = digest;
    return true;
}

fn add_dep(g: CookGraph&, from_idx: i64, to_idx: i64) -> bool {
    let ac = g.assets.len;
    if !valid_cook_count(ac) { return false; }
    if !valid_cook_asset_idx(from_idx, ac) || !valid_cook_asset_idx(to_idx, ac) { return false; }
    if g.edges.len >= MAX_COOK_EDGES { return false; }
    g.edges.push(CookEdge { from_idx: from_idx, to_idx: to_idx });
    return true;
}

// BFS Reachability Tree-Shaker + Fail-Closed Missing-Dependency Detector.
fn analyze_and_treeshake(g: const CookGraph&) -> CookReport {
    var rep = CookReport { .. };
    let ac = min(g.assets.len, MAX_COOK_ASSETS);
    let ec = min(g.edges.len, MAX_COOK_EDGES);
    rep.total_assets = ac;
    if ac <= 0 { return rep; }

    var q: i64[128] = [0; 128];
    var q_head: i64 = 0;
    var q_tail: i64 = 0;

    // Seed BFS queue with all root scene/entry assets
    for i in ac {
        if g.assets[i].is_root && !rep.reachable[i] {
            rep.reachable[i] = true;
            q[q_tail] = i;
            q_tail += 1;
        }
    }

    // BFS transitive closure across all dependency edges
    while q_head < q_tail {
        let cur = q[q_head];
        q_head += 1;
        for ei in ec {
            if !valid_cook_edge_idx(ei, ec) { continue; }
            let e = g.edges[ei];
            if e.from_idx == cur && valid_cook_asset_idx(e.to_idx, ac) {
                if !rep.reachable[e.to_idx] {
                    rep.reachable[e.to_idx] = true;
                    if q_tail < MAX_COOK_ASSETS {
                        q[q_tail] = e.to_idx;
                        q_tail += 1;
                    }
                }
            }
        }
    }

    for i in ac {
        if rep.reachable[i] {
            rep.reachable_count += 1;
            if g.assets[i].exists {
                rep.cooked_bytes += g.assets[i].byte_size;
            } else {
                rep.missing_count += 1;
            }
        } else {
            rep.pruned_count += 1;
            rep.saved_bytes += g.assets[i].byte_size;
        }
    }
    rep.ok = cook_graph_complete(rep.missing_count, rep.reachable_count)
          && cook_pruned_valid(rep.total_assets, rep.reachable_count, rep.pruned_count);
    return rep;
}

// Collect cooked asset indices (returns empty list when fail-closed missing dependency detected).
fn collect_cooked_indices(g: const CookGraph&, out_idx: i64[>..]&) -> CookReport {
    out_idx.clear();
    let rep = analyze_and_treeshake(g);
    if !rep.ok { return rep; }
    for i in rep.total_assets {
        if rep.reachable[i] { out_idx.push(i); }
    }
    return rep;
}

fn find_asset_by_id(g: const CookGraph&, id: u64) -> i64 {
    let ac = min(g.assets.len, MAX_COOK_ASSETS);
    for i in ac {
        if g.assets[i].id == id { return i; }
    }
    return -1;
}

fn has_edge_by_id(g: const CookGraph&, from_id: u64, to_id: u64) -> bool {
    let fi = find_asset_by_id(g, from_id);
    let ti = find_asset_by_id(g, to_id);
    if fi < 0 || ti < 0 { return false; }
    let ec = min(g.edges.len, MAX_COOK_EDGES);
    for i in ec {
        let e = g.edges[i];
        if e.from_idx == fi && e.to_idx == ti { return true; }
    }
    return false;
}

fn graph_copy_count_valid(src_assets: i64, src_edges: i64,
                          dst_assets: i64, dst_edges: i64) -> bool
    requires src_assets >= 0 && src_assets <= MAX_COOK_ASSETS &&
             src_edges >= 0 && src_edges <= MAX_COOK_EDGES &&
             dst_assets >= 0 && dst_assets <= MAX_COOK_ASSETS &&
             dst_edges >= 0 && dst_edges <= MAX_COOK_EDGES
    ensures result == (src_assets == dst_assets && src_edges == dst_edges)
{
    return src_assets == dst_assets && src_edges == dst_edges;
}

// Make an owned bounded snapshot for incremental comparison. K collection
// assignment may retain shared storage, so the snapshot is rebuilt through the
// same checked constructors used by the live cooker.
fn copy_graph(src: const CookGraph&, dst: CookGraph&) -> bool
    requires src.assets.len >= 0 && src.assets.len <= MAX_COOK_ASSETS &&
             src.edges.len >= 0 && src.edges.len <= MAX_COOK_EDGES
{
    dst.clear();
    let ac = min(src.assets.len, MAX_COOK_ASSETS);
    for i in ac {
        let a = src.assets[i];
        let idx = add_asset(dst, a.id, a.kind, a.byte_size, a.exists, a.is_root);
        if idx != i || !set_source_digest(dst, idx, a.source_digest) { dst.clear(); return false; }
    }
    let ec = min(src.edges.len, MAX_COOK_EDGES);
    for i in ec {
        let e = src.edges[i];
        if !valid_cook_asset_idx(e.from_idx, ac) || !valid_cook_asset_idx(e.to_idx, ac) ||
           !add_dep(dst, e.from_idx, e.to_idx) { dst.clear(); return false; }
    }
    return graph_copy_count_valid(ac, ec, dst.assets.len, dst.edges.len);
}

// Compare source identity and graph topology, then propagate a dependency's
// change to every reachable parent. This is deliberately bounded and stable
// so a malformed graph cannot turn an unknown asset into a cache hit.
fn compute_dirty_closure(current: const CookGraph&, previous: const CookGraph&,
                         previous_valid: bool) -> CookDelta
    requires current.assets.len >= 0 && current.assets.len <= MAX_COOK_ASSETS &&
             current.edges.len >= 0 && current.edges.len <= MAX_COOK_EDGES &&
             previous.assets.len >= 0 && previous.assets.len <= MAX_COOK_ASSETS &&
             previous.edges.len >= 0 && previous.edges.len <= MAX_COOK_EDGES
{
    var out = CookDelta { .. };
    let ac = min(current.assets.len, MAX_COOK_ASSETS);
    out.total_assets = ac;
    if !previous_valid {
        out.cold_start = true;
        for i in ac { out.dirty[i] = true; }
    } else {
        for i in ac {
            let a = current.assets[i];
            let pi = find_asset_by_id(previous, a.id);
            if pi < 0 {
                out.dirty[i] = true;
            } else {
                let p = previous.assets[pi];
                out.dirty[i] = a.kind != p.kind || a.byte_size != p.byte_size ||
                               a.exists != p.exists || a.is_root != p.is_root ||
                               !source_digest_valid(a.source_digest) ||
                               a.source_digest != p.source_digest;
            }
        }
        // A removed or added edge invalidates its source asset. This catches
        // dependency edits even if all source payload digests stayed stable.
        let ec = min(current.edges.len, MAX_COOK_EDGES);
        for i in ec {
            let e = current.edges[i];
            if valid_cook_asset_idx(e.from_idx, ac) && valid_cook_asset_idx(e.to_idx, ac) {
                let from_id = current.assets[e.from_idx].id;
                let to_id = current.assets[e.to_idx].id;
                if !has_edge_by_id(previous, from_id, to_id) { out.dirty[e.from_idx] = true; }
            }
        }
        let pec = min(previous.edges.len, MAX_COOK_EDGES);
        for i in pec {
            let e = previous.edges[i];
            if valid_cook_asset_idx(e.from_idx, previous.assets.len) &&
               valid_cook_asset_idx(e.to_idx, previous.assets.len) {
                let from_id = previous.assets[e.from_idx].id;
                let to_id = previous.assets[e.to_idx].id;
                if !has_edge_by_id(current, from_id, to_id) {
                    let cur_from = find_asset_by_id(current, from_id);
                    if cur_from >= 0 { out.dirty[cur_from] = true; }
                }
            }
        }
        // Reverse dependency closure. A changed material/mesh invalidates the
        // scene and every other parent that consumes it.
        var changed = true;
        var rounds: i64 = 0;
        while changed && rounds < MAX_COOK_ASSETS {
            changed = false;
            rounds += 1;
            for ei in ec {
                let e = current.edges[ei];
                if valid_cook_asset_idx(e.from_idx, ac) && valid_cook_asset_idx(e.to_idx, ac) &&
                   out.dirty[e.to_idx] && !out.dirty[e.from_idx] {
                    out.dirty[e.from_idx] = true;
                    changed = true;
                }
            }
        }
    }
    for i in ac {
        if out.dirty[i] { out.dirty_count += 1; }
        else { out.cache_hit_count += 1; }
    }
    out.valid = dirty_partition_valid(out.total_assets, out.dirty_count, out.cache_hit_count);
    return out;
}
