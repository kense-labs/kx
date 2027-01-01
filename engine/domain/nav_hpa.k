// Pure-K UE5.5 Hierarchical NavMesh (HPA*) & Off-Mesh Traversal Link Graph (KRun-safe).
// Supports multi-region abstract pathfinding with dynamic Walk/Jump/Climb/Zipline/Teleport links
// and zero-allocation bounded shortest-path planning with instant runtime link toggling.
namespace nav_hpa;

import std;
import vec;

let MAX_HPA_REGIONS: i64 = 64;
let MAX_HPA_LINKS:   i64 = 128;
let MAX_HPA_PATH:    i64 = 64;

let LINK_WALK:     i64 = 0;
let LINK_JUMP:     i64 = 1;
let LINK_CLIMB:    i64 = 2;
let LINK_ZIPLINE:  i64 = 3;
let LINK_TELEPORT: i64 = 4;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_region_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_HPA_REGIONS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_link_idx(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_HPA_LINKS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_link_kind(kind: i64) -> bool
    ensures result == (kind >= LINK_WALK && kind <= LINK_TELEPORT)
{
    return kind >= LINK_WALK && kind <= LINK_TELEPORT;
}

fn link_cost_positive(c: i64) -> i64
    ensures result >= 1 && result <= 100000
{
    if c < 1 { return 1; }
    if c > 100000 { return 100000; }
    return c;
}

fn path_len_bounded(n: i64) -> bool
    ensures result == (n >= 0 && n <= MAX_HPA_PATH)
{
    return n >= 0 && n <= MAX_HPA_PATH;
}

fn relax_improves_dist(cur_d: i64, alt_d: i64) -> bool
    requires cur_d >= 0 && alt_d >= 0
    ensures result == (alt_d < cur_d)
{
    return alt_d < cur_d;
}

// Per-frame HPA* navigation query dispatch budget across pending AI agents.
fn nav_query_budget(pending_agents: i64, max_queries: i64) -> i64
    ensures result >= 0 && result <= MAX_HPA_REGIONS
{
    if pending_agents <= 0 || max_queries <= 0 { return 0; }
    let p = if pending_agents > MAX_HPA_REGIONS { MAX_HPA_REGIONS } else { pending_agents };
    let m = if max_queries > MAX_HPA_REGIONS { MAX_HPA_REGIONS } else { max_queries };
    if p <= m { return p; }
    return m;
}

struct HpaRegion {
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    area_id: i64   = 0,
}

struct OffMeshLink {
    from_reg:      i64  = 0,
    to_reg:        i64  = 0,
    kind:          i64  = LINK_WALK,
    cost:          i64  = 10,
    bidirectional: bool = true,
    enabled:       bool = true,
}

struct HpaGraph {
    regions:      HpaRegion[64]    = [HpaRegion { .. }; 64],
    region_count: i64              = 0,
    links:        OffMeshLink[128] = [OffMeshLink { .. }; 128],
    link_count:   i64              = 0,
}

struct HpaPath {
    nodes:      i64[64] = [0; 64],
    len:        i64     = 0,
    total_cost: i64     = 0,
    used_offmesh: i64   = 0,
    found:      bool    = false,
}

fn add_region(g: HpaGraph&, center: float3, area_id: i64) -> i64 {
    if g.region_count >= MAX_HPA_REGIONS { return -1; }
    let idx = g.region_count;
    g.regions[idx] = HpaRegion { center: center, area_id: area_id };
    g.region_count += 1;
    return idx;
}

fn add_link(g: HpaGraph&, from_reg: i64, to_reg: i64, kind: i64, cost: i64, bidir: bool) -> i64 {
    let rc = min(g.region_count, MAX_HPA_REGIONS);
    if g.link_count >= MAX_HPA_LINKS || !valid_region_idx(from_reg, rc) || !valid_region_idx(to_reg, rc) { return -1; }
    if !valid_link_kind(kind) { return -1; }
    let idx = g.link_count;
    g.links[idx] = OffMeshLink {
        from_reg: from_reg, to_reg: to_reg, kind: kind, cost: link_cost_positive(cost),
        bidirectional: bidir, enabled: true,
    };
    g.link_count += 1;
    return idx;
}

fn set_link_enabled(g: HpaGraph&, link_idx: i64, en: bool) -> bool {
    let lc = min(g.link_count, MAX_HPA_LINKS);
    if !valid_link_idx(link_idx, lc) { return false; }
    g.links[link_idx].enabled = en;
    return true;
}

// Zero-allocation bounded HPA* shortest-path search honoring Off-Mesh capability bitmask & dynamic link switches.
fn find_hpa_path(g: const HpaGraph&, start_reg: i64, goal_reg: i64, allow_mask: i64, out_p: HpaPath&) -> bool {
    out_p = HpaPath { .. };
    let rc = min(g.region_count, MAX_HPA_REGIONS);
    let lc = min(g.link_count, MAX_HPA_LINKS);
    if !valid_region_idx(start_reg, rc) || !valid_region_idx(goal_reg, rc) { return false; }

    let inf: i64 = 100000000;
    var dist: i64[64] = [100000000; 64];
    var prev: i64[64] = [-1; 64];
    var prev_kind: i64[64] = [0; 64];
    var visited: bool[64] = [false; 64];
    dist[start_reg] = 0;

    for _ in rc {
        var u: i64 = -1;
        var best_d: i64 = inf;
        for i in rc {
            if !visited[i] && dist[i] < best_d {
                best_d = dist[i];
                u = i;
            }
        }
        if u < 0 || u == goal_reg { break; }
        visited[u] = true;

        for li in lc {
            let lk = g.links[li];
            if !lk.enabled { continue; }
            let bit: i64 = 1 << lk.kind;
            if (allow_mask & bit) == 0 { continue; }
            var v: i64 = -1;
            if lk.from_reg == u { v = lk.to_reg; }
            else if lk.bidirectional && lk.to_reg == u { v = lk.from_reg; }
            if v >= 0 && valid_region_idx(v, rc) && !visited[v] {
                let alt = dist[u] + link_cost_positive(lk.cost);
                if relax_improves_dist(dist[v], alt) {
                    dist[v] = alt;
                    prev[v] = u;
                    prev_kind[v] = lk.kind;
                }
            }
        }
    }

    if dist[goal_reg] >= inf { return false; }
    var rev: i64[64] = [0; 64];
    var rlen: i64 = 0;
    var cur = goal_reg;
    while cur >= 0 && rlen < MAX_HPA_PATH {
        rev[rlen] = cur;
        if cur != start_reg && prev_kind[cur] != LINK_WALK { out_p.used_offmesh += 1; }
        rlen += 1;
        if cur == start_reg { break; }
        cur = prev[cur];
    }
    if !path_len_bounded(rlen) || rlen <= 0 || rev[rlen - 1] != start_reg { return false; }
    for i in rlen { out_p.nodes[i] = rev[rlen - 1 - i]; }
    out_p.len = rlen;
    out_p.total_cost = dist[goal_reg];
    out_p.found = true;
    return true;
}
