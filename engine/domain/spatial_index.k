// Pure-K deterministic spatial acceleration structures (KRun-safe, game-agnostic):
//   1. SpatialHash3D: O(1) dynamic cell grid for fast neighborhood / sphere / AABB queries
//   2. DynamicBvh:    AABB hierarchy for raycast, frustum, and broadphase overlap queries
// Every query returns entity IDs sorted deterministically in ascending order.
namespace spatial_index;

import std;
import vec;
import math;
import engine.domain.culling;
import engine.domain.semantic_layers;

let HASH_BUCKETS: i64 = 1024;
let MAX_COORD:    i64 = 1000000;

// Deterministic spatial cell hash in [0, HASH_BUCKETS). Native K formal verification target.
fn cell_bucket(cx: i64, cy: i64, cz: i64) -> i64
    requires cx >= -1000000 && cx <= 1000000
    requires cy >= -1000000 && cy <= 1000000
    requires cz >= -1000000 && cz <= 1000000
    ensures result >= 0 && result < 1024
{
    let h0 = cx * 73856093 + cy * 19349663 + cz * 83492791;
    let r = h0 % 1024;
    return if r < 0 { r + 1024 } else { r };
}

// Clamped integer grid coordinate for safe bounded range iteration.
fn clamp_cell(v: i64) -> i64
    ensures result >= -1000000 && result <= 1000000
{
    if v < -MAX_COORD { return -MAX_COORD; }
    if v > MAX_COORD { return MAX_COORD; }
    return v;
}

struct HashEntry {
    entity:     i64    = -1,
    center:     float3 = float3 { 0.0, 0.0, 0.0 },
    half:       float3 = float3 { 0.5, 0.5, 0.5 },
    cx:         i64    = 0,
    cy:         i64    = 0,
    cz:         i64    = 0,
    next:       i64    = -1,
    layer_mask: u32    = 0xFFFFFFFF,
    active:     bool   = false,
}

root struct SpatialHash3D {
    cell_size: f32            = 4.0,
    buckets:   i64[>..]       = [], // head entry index per hash bucket (-1 if empty)
    entries:   HashEntry[>..] = [],
    entity_to: i64[>..]       = [], // entity id -> entry index (-1 if absent)
    count:     i64            = 0,
}

fn hash_init(h: SpatialHash3D&, cell_size: f32 = 4.0) {
    h.cell_size = max(0.25, cell_size);
    h.buckets.clear();
    h.buckets.resize(HASH_BUCKETS, -1);
    h.entries.clear();
    h.entity_to.clear();
    h.count = 0;
}

fn hash_clear(h: SpatialHash3D&) {
    if h.buckets.len != HASH_BUCKETS { h.buckets.resize(HASH_BUCKETS, -1); }
    else { for i in HASH_BUCKETS { h.buckets[i] = -1; } }
    h.entries.clear();
    h.entity_to.clear();
    h.count = 0;
}

fn world_to_grid(h: const SpatialHash3D&, p: float3) -> i64, i64, i64 {
    let inv = 1.0 / max(0.25, h.cell_size);
    let cx = clamp_cell(floor(p.x * inv) as i64);
    let cy = clamp_cell(floor(p.y * inv) as i64);
    let cz = clamp_cell(floor(p.z * inv) as i64);
    return cx, cy, cz;
}

fn hash_unlink(h: SpatialHash3D&, entry_idx: i64) {
    let e = h.entries[entry_idx];
    let b = cell_bucket(e.cx, e.cy, e.cz);
    var prev: i64 = -1;
    var cur = h.buckets[b];
    while cur >= 0 {
        let nxt = h.entries[cur].next;
        if cur == entry_idx {
            if prev < 0 { h.buckets[b] = nxt; }
            else { h.entries[prev].next = nxt; }
            h.entries[entry_idx].next = -1;
            return;
        }
        prev = cur;
        cur = nxt;
    }
}

fn hash_upsert(h: SpatialHash3D&, entity: i64, center: float3, half: float3,
               layer_mask: u32 = 0xFFFFFFFF) {
    if entity < 0 { return; }
    if h.buckets.len != HASH_BUCKETS { hash_init(h, h.cell_size); }
    while h.entity_to.len <= entity { h.entity_to.push(-1); }
    let cx, cy, cz = world_to_grid(h, center);
    let b = cell_bucket(cx, cy, cz);
    let existing = h.entity_to[entity];
    if existing >= 0 && existing < h.entries.len && h.entries[existing].active {
        let old = h.entries[existing];
        h.entries[existing].center = center;
        h.entries[existing].half = float3 { max(0.0, half.x), max(0.0, half.y), max(0.0, half.z) };
        h.entries[existing].layer_mask = layer_mask;
        if old.cx == cx && old.cy == cy && old.cz == cz { return; }
        hash_unlink(h, existing);
        h.entries[existing].cx = cx;
        h.entries[existing].cy = cy;
        h.entries[existing].cz = cz;
        h.entries[existing].next = h.buckets[b];
        h.buckets[b] = existing;
        return;
    }
    let idx = h.entries.len;
    h.entries.push(HashEntry {
        entity: entity,
        center: center,
        half: float3 { max(0.0, half.x), max(0.0, half.y), max(0.0, half.z) },
        cx: cx, cy: cy, cz: cz,
        next: h.buckets[b],
        layer_mask: layer_mask,
        active: true,
    });
    h.buckets[b] = idx;
    h.entity_to[entity] = idx;
    h.count += 1;
}

fn hash_remove(h: SpatialHash3D&, entity: i64) -> bool {
    if entity < 0 || entity >= h.entity_to.len { return false; }
    let idx = h.entity_to[entity];
    if idx < 0 || idx >= h.entries.len || !h.entries[idx].active { return false; }
    hash_unlink(h, idx);
    h.entries[idx].active = false;
    h.entity_to[entity] = -1;
    h.count -= 1;
    return true;
}

// Insertion sort for small/medium deterministic ID outputs (in-place, zero heap churn).
fn sort_ids(out: i64[>..]&) {
    for i in 1..out.len {
        let key = out[i];
        var j = i - 1;
        while j >= 0 && out[j] > key {
            out[j + 1] = out[j];
            j -= 1;
        }
        out[j + 1] = key;
    }
}

fn aabb_overlaps(ac: float3, ah: float3, bc: float3, bh: float3) -> bool {
    return abs(ac.x - bc.x) <= (ah.x + bh.x)
        && abs(ac.y - bc.y) <= (ah.y + bh.y)
        && abs(ac.z - bc.z) <= (ah.z + bh.z);
}

fn hash_query_aabb(h: const SpatialHash3D&, center: float3, half: float3, out: i64[>..]&, margin: f32 = 0.0) -> i64 {
    out.clear();
    if h.buckets.len != HASH_BUCKETS || h.count <= 0 { return 0; }
    let eff_pad = max(0.0, margin);
    let qmin = float3 { center.x - half.x - eff_pad, center.y - half.y - eff_pad, center.z - half.z - eff_pad };
    let qmax = float3 { center.x + half.x + eff_pad, center.y + half.y + eff_pad, center.z + half.z + eff_pad };
    let x0, y0, z0 = world_to_grid(h, qmin);
    let x1, y1, z1 = world_to_grid(h, qmax);
    // Bound span to avoid pathological queries over huge AABBs; fall back to linear scan if span > 16^3.
    let span = (x1 - x0 + 1) * (y1 - y0 + 1) * (z1 - z0 + 1);
    if span > 4096 {
        for e in h.entries {
            if e.active && aabb_overlaps(e.center, e.half, center, half) {
                out.push(e.entity);
            }
        }
        sort_ids(out);
        return out.len;
    }
    var cz = z0;
    while cz <= z1 {
        var cy = y0;
        while cy <= y1 {
            var cx = x0;
            while cx <= x1 {
                let b = cell_bucket(cx, cy, cz);
                var cur = h.buckets[b];
                while cur >= 0 {
                    let e = h.entries[cur];
                    if e.active && e.cx == cx && e.cy == cy && e.cz == cz
                       && aabb_overlaps(e.center, e.half, center, half) {
                        out.push(e.entity);
                    }
                    cur = e.next;
                }
                cx += 1;
            }
            cy += 1;
        }
        cz += 1;
    }
    sort_ids(out);
    return out.len;
}

fn hash_query_sphere(h: const SpatialHash3D&, center: float3, radius: f32, out: i64[>..]&,
                     max_entity_radius: f32 = 2.0, query_mask: u32 = 0xFFFFFFFF) -> i64 {
    let r = max(0.0, radius);
    let qh = float3 { r, r, r };
    var cands: i64[>..] = [];
    let _ = hash_query_aabb(h, center, qh, cands, max(0.0, max_entity_radius));
    out.clear();
    let r2 = r * r;
    for eid in cands {
        let idx = h.entity_to[eid];
        if idx < 0 { continue; }
        let e = h.entries[idx];
        if !semantic_layers::query_matches(e.layer_mask, query_mask) { continue; }
        let dx = max(0.0, abs(center.x - e.center.x) - e.half.x);
        let dy = max(0.0, abs(center.y - e.center.y) - e.half.y);
        let dz = max(0.0, abs(center.z - e.center.z) - e.half.z);
        if dx * dx + dy * dy + dz * dz <= r2 {
            out.push(eid);
        }
    }
    return out.len;
}

// --- Deterministic Flat AABB BVH (top-down median-split build + frustum/ray/AABB queries) ---

struct BvhItem {
    entity: i64    = -1,
    bmin:   float3 = float3 { 0.0, 0.0, 0.0 },
    bmax:   float3 = float3 { 0.0, 0.0, 0.0 },
}

struct BvhNode {
    bmin:   float3 = float3 { 0.0, 0.0, 0.0 },
    bmax:   float3 = float3 { 0.0, 0.0, 0.0 },
    left:   i64    = -1,
    right:  i64    = -1,
    entity: i64    = -1, // >= 0 for leaf
}

root struct DynamicBvh {
    nodes: BvhNode[>..] = [],
    root:  i64          = -1,
}

fn bvh_valid_node(idx: i64, node_count: i64) -> bool
    requires node_count >= 0
    ensures result == (idx >= 0 && idx < node_count)
{
    return idx >= 0 && idx < node_count;
}

fn bvh_union_min(a: float3, b: float3) -> float3 {
    return float3 { min(a.x, b.x), min(a.y, b.y), min(a.z, b.z) };
}

fn bvh_union_max(a: float3, b: float3) -> float3 {
    return float3 { max(a.x, b.x), max(a.y, b.y), max(a.z, b.z) };
}

recursive fn bvh_build_range(bvh: DynamicBvh&, items: BvhItem[>..]&, lo: i64, hi: i64) -> i64 {
    if lo >= hi { return -1; }
    if hi - lo == 1 {
        let it = items[lo];
        let idx = bvh.nodes.len;
        bvh.nodes.push(BvhNode { bmin: it.bmin, bmax: it.bmax, left: -1, right: -1, entity: it.entity });
        return idx;
    }
    var cmin = items[lo].bmin;
    var cmax = items[lo].bmax;
    for i in (lo + 1)..hi {
        cmin = bvh_union_min(cmin, items[i].bmin);
        cmax = bvh_union_max(cmax, items[i].bmax);
    }
    let ext = cmax - cmin;
    var axis: i64 = 0;
    if ext.y >= ext.x && ext.y >= ext.z { axis = 1; }
    else if ext.z >= ext.x && ext.z >= ext.y { axis = 2; }
    let mid_coord = if axis == 0 { (cmin.x + cmax.x) * 0.5 }
                    else if axis == 1 { (cmin.y + cmax.y) * 0.5 }
                    else { (cmin.z + cmax.z) * 0.5 };
    // Partition in-place around spatial midpoint; fall back to balanced split on ties.
    var p = lo;
    for i in lo..hi {
        let c = if axis == 0 { (items[i].bmin.x + items[i].bmax.x) * 0.5 }
                else if axis == 1 { (items[i].bmin.y + items[i].bmax.y) * 0.5 }
                else { (items[i].bmin.z + items[i].bmax.z) * 0.5 };
        if c < mid_coord {
            let tmp = items[p];
            items[p] = items[i];
            items[i] = tmp;
            p += 1;
        }
    }
    if p == lo || p == hi { p = lo + (hi - lo) / 2; }
    let node_idx = bvh.nodes.len;
    bvh.nodes.push(BvhNode { bmin: cmin, bmax: cmax, left: -1, right: -1, entity: -1 });
    let l = bvh_build_range(bvh, items, lo, p);
    let r = bvh_build_range(bvh, items, p, hi);
    bvh.nodes[node_idx].left = l;
    bvh.nodes[node_idx].right = r;
    if l >= 0 && r >= 0 {
        bvh.nodes[node_idx].bmin = bvh_union_min(bvh.nodes[l].bmin, bvh.nodes[r].bmin);
        bvh.nodes[node_idx].bmax = bvh_union_max(bvh.nodes[l].bmax, bvh.nodes[r].bmax);
    }
    return node_idx;
}

fn bvh_build(bvh: DynamicBvh&, src_items: const BvhItem[:]) {
    bvh.nodes.clear();
    bvh.root = -1;
    if src_items.len == 0 { return; }
    var items: BvhItem[>..] = [];
    for it in src_items { items.push(it); }
    bvh.root = bvh_build_range(bvh, items, 0, items.len);
}

fn ray_aabb_hit(origin: float3, inv_dir: float3, max_t: f32, bmin: float3, bmax: float3) -> bool, f32 {
    let t1x = (bmin.x - origin.x) * inv_dir.x;
    let t2x = (bmax.x - origin.x) * inv_dir.x;
    var tmin = min(t1x, t2x);
    var tmax = max(t1x, t2x);
    let t1y = (bmin.y - origin.y) * inv_dir.y;
    let t2y = (bmax.y - origin.y) * inv_dir.y;
    tmin = max(tmin, min(t1y, t2y));
    tmax = min(tmax, max(t1y, t2y));
    let t1z = (bmin.z - origin.z) * inv_dir.z;
    let t2z = (bmax.z - origin.z) * inv_dir.z;
    tmin = max(tmin, min(t1z, t2z));
    tmax = min(tmax, max(t1z, t2z));
    if tmax >= max(0.0, tmin) && tmin <= max_t {
        return true, max(0.0, tmin);
    }
    return false, max_t;
}

fn bvh_query_frustum(bvh: const DynamicBvh&, f: const culling::Frustum&, out: i64[>..]&) -> i64 {
    out.clear();
    if !bvh_valid_node(bvh.root, bvh.nodes.len) { return 0; }
    var stack: i64[>..] = [];
    stack.push(bvh.root);
    while stack.len > 0 {
        let idx = stack.pop();
        if !bvh_valid_node(idx, bvh.nodes.len) { continue; }
        let n = bvh.nodes[idx];
        let c = (n.bmin + n.bmax) * float3 { 0.5, 0.5, 0.5 };
        let h = (n.bmax - n.bmin) * float3 { 0.5, 0.5, 0.5 };
        if !culling::aabb_visible(f, c, h) { continue; }
        if n.entity >= 0 {
            out.push(n.entity);
        } else {
            if n.right >= 0 { stack.push(n.right); }
            if n.left >= 0 { stack.push(n.left); }
        }
    }
    sort_ids(out);
    return out.len;
}

fn bvh_raycast_closest(bvh: const DynamicBvh&, origin: float3, dir: float3, max_dist: f32) -> i64, f32 {
    if !bvh_valid_node(bvh.root, bvh.nodes.len) || max_dist <= 0.0 { return -1, max_dist; }
    let eps: f32 = 0.000001;
    let dx = if abs(dir.x) < eps { if dir.x < 0.0 { -eps } else { eps } } else { dir.x };
    let dy = if abs(dir.y) < eps { if dir.y < 0.0 { -eps } else { eps } } else { dir.y };
    let dz = if abs(dir.z) < eps { if dir.z < 0.0 { -eps } else { eps } } else { dir.z };
    let inv_dir = float3 { 1.0 / dx, 1.0 / dy, 1.0 / dz };
    var best_ent: i64 = -1;
    var best_t: f32 = max_dist;
    var stack: i64[>..] = [];
    stack.push(bvh.root);
    while stack.len > 0 {
        let idx = stack.pop();
        if !bvh_valid_node(idx, bvh.nodes.len) { continue; }
        let n = bvh.nodes[idx];
        let hit, t = ray_aabb_hit(origin, inv_dir, best_t, n.bmin, n.bmax);
        if !hit { continue; }
        if n.entity >= 0 {
            if t < best_t || (t == best_t && (best_ent < 0 || n.entity < best_ent)) {
                best_t = t;
                best_ent = n.entity;
            }
        } else {
            if n.right >= 0 { stack.push(n.right); }
            if n.left >= 0 { stack.push(n.left); }
        }
    }
    return best_ent, best_t;
}
