// Deformable TriMesh BVH Collider with O(N) Zero-Alloc Bottom-Up Refit & Raycast (Wave 16 AB3).
namespace trimesh_bvh;

import std;
import math;
import vec;

const MAX_TM_VERTS: i64 = 256;
const MAX_TM_TRIS:  i64 = 256;
const MAX_TM_NODES: i64 = 512;

fn valid_tm_vert(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_TM_VERTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_tm_tri(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_TM_TRIS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_tm_node(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_TM_NODES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn bvh_node_bounds_valid(min_mm: i64, max_mm: i64) -> bool
    ensures result == (min_mm <= max_mm)
{
    return min_mm <= max_mm;
}

fn refit_order_bottom_up(parent_idx: i64, child_idx: i64) -> bool
    requires parent_idx >= 0 && parent_idx < MAX_TM_NODES && child_idx >= 0 && child_idx < MAX_TM_NODES
    ensures result == (parent_idx < child_idx)
{
    return parent_idx < child_idx;
}

fn hit_t_within_max(t_mm: i64, max_mm: i64) -> bool
    requires max_mm >= 0
    ensures result == (t_mm >= 0 && t_mm <= max_mm)
{
    return t_mm >= 0 && t_mm <= max_mm;
}

// Per-frame deformable TriMesh BVH node refit budget.
fn trimesh_refit_budget(dirty_nodes: i64, max_refits: i64) -> i64
    ensures result >= 0 && result <= MAX_TM_NODES
{
    if dirty_nodes <= 0 || max_refits <= 0 { return 0; }
    let d = if dirty_nodes > MAX_TM_NODES { MAX_TM_NODES } else { dirty_nodes };
    let m = if max_refits > MAX_TM_NODES { MAX_TM_NODES } else { max_refits };
    if d <= m { return d; }
    return m;
}

struct TmNode {
    bmin:  float3 = float3 { 0.0, 0.0, 0.0 },
    bmax:  float3 = float3 { 0.0, 0.0, 0.0 },
    left:  i64    = -1,
    right: i64    = -1,
    tri0:  i64    = -1,
    tcnt:  i64    = 0,
}

struct TriMeshBvh {
    verts:      float3[256] = [float3 { 0.0, 0.0, 0.0 }; 256],
    vert_count: i64         = 0,
    i0:         i64[256]    = [0; 256],
    i1:         i64[256]    = [0; 256],
    i2:         i64[256]    = [0; 256],
    tri_count:  i64         = 0,
    nodes:      TmNode[512] = [TmNode { .. }; 512],
    node_count: i64         = 0,
    dirty:      bool        = false,
    refits:     i64         = 0,
}

fn v3_min(a: float3, b: float3) -> float3 {
    return float3 { min(a.x, b.x), min(a.y, b.y), min(a.z, b.z) };
}

fn v3_max(a: float3, b: float3) -> float3 {
    return float3 { max(a.x, b.x), max(a.y, b.y), max(a.z, b.z) };
}

fn tri_bounds(m: const TriMeshBvh&, ti: i64) -> float3, float3 {
    let a = m.verts[m.i0[ti]];
    let b = m.verts[m.i1[ti]];
    let c = m.verts[m.i2[ti]];
    return v3_min(a, v3_min(b, c)), v3_max(a, v3_max(b, c));
}

// Build a deformable `(nx x nz)` terrain/cloth grid mesh (e.g. 6x6 -> 72 tris, 49 verts).
fn build_grid_mesh(m: TriMeshBvh&, nx: i64, nz: i64, size_x: f32, size_z: f32) -> i64 {
    m = TriMeshBvh { .. };
    let gx = clamp(nx, 1, 10);
    let gz = clamp(nz, 1, 10);
    let vx = gx + 1;
    let vz = gz + 1;
    let gxf: f32 = gx;
    let gzf: f32 = gz;
    for z in vz {
        for x in vx {
            let xf: f32 = x; let zf: f32 = z;
            m.verts[m.vert_count] = float3 { (xf / gxf - 0.5) * size_x, 0.0, (zf / gzf - 0.5) * size_z };
            m.vert_count += 1;
        }
    }
    for z in gz {
        for x in gx {
            let v00 = z * vx + x;
            let v10 = v00 + 1;
            let v01 = v00 + vx;
            let v11 = v01 + 1;
            if m.tri_count + 2 <= MAX_TM_TRIS {
                m.i0[m.tri_count] = v00; m.i1[m.tri_count] = v01; m.i2[m.tri_count] = v10;
                m.tri_count += 1;
                m.i0[m.tri_count] = v10; m.i1[m.tri_count] = v01; m.i2[m.tri_count] = v11;
                m.tri_count += 1;
            }
        }
    }
    return build_bvh(m);
}

recursive fn build_sub(m: TriMeshBvh&, t_start: i64, t_cnt: i64) -> i64 {
    if m.node_count >= MAX_TM_NODES || t_cnt <= 0 { return -1; }
    let ni = m.node_count;
    m.node_count += 1;
    var bmin, bmax = tri_bounds(m, t_start);
    for k in 1..t_cnt {
        let a, b = tri_bounds(m, t_start + k);
        bmin = v3_min(bmin, a); bmax = v3_max(bmax, b);
    }
    if t_cnt <= 2 || m.node_count + 2 > MAX_TM_NODES {
        m.nodes[ni] = TmNode { bmin: bmin, bmax: bmax, left: -1, right: -1, tri0: t_start, tcnt: t_cnt };
        return ni;
    }
    let mid = t_cnt / 2;
    let l = build_sub(m, t_start, mid);
    let r = build_sub(m, t_start + mid, t_cnt - mid);
    m.nodes[ni] = TmNode { bmin: bmin, bmax: bmax, left: l, right: r, tri0: -1, tcnt: 0 };
    return ni;
}

fn build_bvh(m: TriMeshBvh&) -> i64 {
    m.node_count = 0;
    if m.tri_count <= 0 { return 0; }
    let _ = build_sub(m, 0, min(m.tri_count, MAX_TM_TRIS));
    m.dirty = false;
    return m.node_count;
}

fn deform_vertex(m: TriMeshBvh&, vidx: i64, new_pos: float3) -> bool {
    let vc = min(m.vert_count, MAX_TM_VERTS);
    if !valid_tm_vert(vidx, vc) { return false; }
    m.verts[vidx] = new_pos;
    m.dirty = true;
    return true;
}

// O(N) zero-allocation bottom-up BVH AABB refit after real-time vertex/terrain deformation!
fn refit_bvh(m: TriMeshBvh&) -> i64 {
    let nc = min(m.node_count, MAX_TM_NODES);
    if nc <= 0 { return 0; }
    var i = nc - 1;
    while i >= 0 {
        let nd = m.nodes[i];
        if nd.tcnt > 0 && nd.tri0 >= 0 {
            var bmin, bmax = tri_bounds(m, nd.tri0);
            for k in 1..nd.tcnt {
                let a, b = tri_bounds(m, nd.tri0 + k);
                bmin = v3_min(bmin, a); bmax = v3_max(bmax, b);
            }
            m.nodes[i].bmin = bmin;
            m.nodes[i].bmax = bmax;
        } else if valid_tm_node(nd.left, nc) && valid_tm_node(nd.right, nc) {
            if refit_order_bottom_up(i, nd.left) && refit_order_bottom_up(i, nd.right) {
                m.nodes[i].bmin = v3_min(m.nodes[nd.left].bmin, m.nodes[nd.right].bmin);
                m.nodes[i].bmax = v3_max(m.nodes[nd.left].bmax, m.nodes[nd.right].bmax);
            }
        }
        i -= 1;
    }
    m.dirty = false;
    m.refits += 1;
    return nc;
}

fn ray_aabb_hit(ro: float3, inv_d: float3, bmin: float3, bmax: float3, max_t: f32) -> bool {
    let t0 = (bmin - ro) * inv_d;
    let t1 = (bmax - ro) * inv_d;
    let tmin_v = v3_min(t0, t1);
    let tmax_v = v3_max(t0, t1);
    let t_en = max(max(tmin_v.x, tmin_v.y), max(tmin_v.z, 0.0));
    let t_ex = min(min(tmax_v.x, tmax_v.y), min(tmax_v.z, max_t));
    return t_ex >= t_en;
}

fn ray_tri_hit(ro: float3, rd: float3, a: float3, b: float3, c: float3, best_t: f32) -> bool, f32 {
    let e1 = b - a;
    let e2 = c - a;
    let h = cross(rd, e2);
    let det = dot(e1, h);
    if abs(det) < 1.0e-6 { return false, best_t; }
    let inv = 1.0 / det;
    let s = ro - a;
    let u = inv * dot(s, h);
    if u < 0.0 || u > 1.0 { return false, best_t; }
    let q = cross(s, e1);
    let v = inv * dot(rd, q);
    if v < 0.0 || u + v > 1.0 { return false, best_t; }
    let t = inv * dot(e2, q);
    if t > 1.0e-4 && t < best_t { return true, t; }
    return false, best_t;
}

// BVH-accelerated exact raycast against deformed TriMesh (returns hit, hit_t, hit_tri_idx).
fn raycast_trimesh(m: const TriMeshBvh&, ro: float3, rd_in: float3, max_t: f32) -> bool, f32, i64 {
    let nc = min(m.node_count, MAX_TM_NODES);
    if nc <= 0 { return false, max_t, -1; }
    let rd = normalize(rd_in);
    let inv_d = float3 {
        if abs(rd.x) < 1.0e-7 { 1.0e7 } else { 1.0 / rd.x },
        if abs(rd.y) < 1.0e-7 { 1.0e7 } else { 1.0 / rd.y },
        if abs(rd.z) < 1.0e-7 { 1.0e7 } else { 1.0 / rd.z },
    };
    var stack: i64[64] = [0; 64];
    var sp: i64 = 1;
    var best_t = max(0.01, max_t);
    var best_tri: i64 = -1;

    while sp > 0 {
        sp -= 1;
        let ni = stack[sp];
        if !valid_tm_node(ni, nc) { continue; }
        let nd = m.nodes[ni];
        if !ray_aabb_hit(ro, inv_d, nd.bmin, nd.bmax, best_t) { continue; }
        if nd.tcnt > 0 && nd.tri0 >= 0 {
            for k in nd.tcnt {
                let ti = nd.tri0 + k;
                if !valid_tm_tri(ti, min(m.tri_count, MAX_TM_TRIS)) { continue; }
                let ok, t = ray_tri_hit(ro, rd, m.verts[m.i0[ti]], m.verts[m.i1[ti]], m.verts[m.i2[ti]], best_t);
                if ok { best_t = t; best_tri = ti; }
            }
        } else {
            if nd.left >= 0 && sp < 64 { stack[sp] = nd.left; sp += 1; }
            if nd.right >= 0 && sp < 64 { stack[sp] = nd.right; sp += 1; }
        }
    }
    return best_tri >= 0, best_t, best_tri;
}
