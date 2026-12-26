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

struct CookAsset {
    id:        u64  = 0,
    kind:      i64  = 0,
    byte_size: i64  = 0,
    exists:    bool = true,
    is_root:   bool = false,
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
