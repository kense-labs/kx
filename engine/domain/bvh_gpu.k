// Pure-K GPU Linear SAH-BVH Builder & CPU Verification Oracle (UE5 Path Tracer Foundation, S1).
// Zero-pointer 16-byte aligned SSBO layout (`GpuBvhNode` + `GpuBvhTri`) for direct `bytes_of` GPU upload.
namespace bvh_gpu;

import std;
import vec;
import math;

let MAX_BVH_TRIS: i64       = 2048;
let MAX_BVH_NODES: i64      = 4096;
let MAX_BVH_STACK: i64      = 32;
let MAX_PT_BOUNCES: i64     = 6;
let MAX_PT_SPP: i64         = 256;
let MAX_BLAS_COUNT: i64     = 32;
let MAX_TLAS_INSTANCES: i64 = 128;
let MAX_OCT_GRID: i64       = 32;

// --- Native K Formal Verification Contracts (12 LIA SMT obligations) ---

fn valid_bvh_node_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_BVH_NODES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_bvh_tri_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_BVH_TRIS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_bvh_stack_ptr(sp: i64) -> bool
    ensures result == (sp >= 0 && sp <= MAX_BVH_STACK)
{
    return sp >= 0 && sp <= MAX_BVH_STACK;
}

fn clamp_pt_bounces(b: i64) -> i64
    ensures result >= 1 && result <= MAX_PT_BOUNCES
{
    if b < 1 { return 1; }
    if b > MAX_PT_BOUNCES { return MAX_PT_BOUNCES; }
    return b;
}

fn valid_pt_spp(spp: i64) -> bool
    ensures result == (spp >= 1 && spp <= MAX_PT_SPP)
{
    return spp >= 1 && spp <= MAX_PT_SPP;
}

fn valid_blas_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_BLAS_COUNT
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_tlas_inst_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_TLAS_INSTANCES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_tlas_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_TLAS_INSTANCES)
{
    return count >= 0 && count <= MAX_TLAS_INSTANCES;
}

fn valid_oct_grid(grid_n: i64) -> bool
    ensures result == (grid_n >= 2 && grid_n <= MAX_OCT_GRID)
{
    return grid_n >= 2 && grid_n <= MAX_OCT_GRID;
}

fn valid_oct_cell(idx: i64, grid_n: i64) -> bool
    requires grid_n >= 2 && grid_n <= MAX_OCT_GRID
    ensures result == (idx >= 0 && idx < grid_n)
{
    return idx >= 0 && idx < grid_n;
}

fn valid_tlas_rot_deg(deg: i64) -> bool
    ensures result == (deg >= -360 && deg <= 360)
{
    return deg >= -360 && deg <= 360;
}

// Per-frame BLAS refit budget clamp (prevents dynamic skinning/destruction from breaching 8.33ms).
fn clamp_refit_budget(dirty_blas: i64, max_refits: i64) -> i64
    ensures result >= 0 && result <= MAX_BLAS_COUNT
{
    if dirty_blas <= 0 || max_refits <= 0 { return 0; }
    let d = if dirty_blas > MAX_BLAS_COUNT { MAX_BLAS_COUNT } else { dirty_blas };
    let lim = if max_refits > MAX_BLAS_COUNT { MAX_BLAS_COUNT } else { max_refits };
    if d <= lim { return d; }
    return lim;
}

// --- Octahedral Impostor Atlas Codec (Far-Distance HLOD Foliage & Props, Wave 10 U1) ---

fn oct_encode(dir_in: float3) -> float2 {
    let d = normalize(dir_in);
    let l1 = max(1.0e-5, abs(d.x) + abs(d.y) + abs(d.z));
    var px = d.x / l1;
    var pz = d.z / l1;
    if d.y < 0.0 {
        let sx: f32 = if px >= 0.0 { 1.0 } else { -1.0 };
        let sz: f32 = if pz >= 0.0 { 1.0 } else { -1.0 };
        let ox = (1.0 - abs(pz)) * sx;
        let oz = (1.0 - abs(px)) * sz;
        px = ox; pz = oz;
    }
    return float2 { clamp(px * 0.5 + 0.5, 0.0, 1.0), clamp(pz * 0.5 + 0.5, 0.0, 1.0) };
}

fn oct_decode(uv: float2) -> float3 {
    let px = clamp(uv.x, 0.0, 1.0) * 2.0 - 1.0;
    let pz = clamp(uv.y, 0.0, 1.0) * 2.0 - 1.0;
    let py = 1.0 - abs(px) - abs(pz);
    var rx = px;
    var rz = pz;
    if py < 0.0 {
        let sx: f32 = if px >= 0.0 { 1.0 } else { -1.0 };
        let sz: f32 = if pz >= 0.0 { 1.0 } else { -1.0 };
        rx = (1.0 - abs(pz)) * sx;
        rz = (1.0 - abs(px)) * sz;
    }
    return normalize(float3 { rx, py, rz });
}

fn oct_atlas_cell(dir: float3, grid_n: i64) -> i64, i64 {
    let gn = clamp(grid_n, 2, MAX_OCT_GRID);
    let uv = oct_encode(dir);
    let gf: f32 = gn;
    let cx = clamp(floor(uv.x * gf) as i64, 0, gn - 1);
    let cy = clamp(floor(uv.y * gf) as i64, 0, gn - 1);
    return cx, cy;
}

// GPU SSBO Node (32 bytes = 2 float4s):
//   bmin_left:  xyz = AABB min, w = left_child (if tri_count == 0) OR first_tri (if tri_count > 0)
//   bmax_count: xyz = AABB max, w = tri_count (0 => internal node with children [left, left+1]; >0 => leaf)
struct GpuBvhNode {
    bmin_left:  float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    bmax_count: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
}

// GPU SSBO Triangle (64 bytes = 4 float4s):
//   v0_emit:  xyz = v0,  w = emissive_strength
//   e1_rough: xyz = v1-v0, w = roughness
//   e2_metal: xyz = v2-v0, w = metallic
//   albedo_a: rgb = linear albedo, a = 1.0
struct GpuBvhTri {
    v0_emit:  float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    e1_rough: float4 = float4 { 0.0, 0.0, 0.0, 0.5 },
    e2_metal: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    albedo_a: float4 = float4 { 0.7, 0.7, 0.7, 1.0 },
}

root struct BvhScene {
    nodes:      GpuBvhNode[>..],
    tris:       GpuBvhTri[>..],
    max_depth:  i64 = 0,
    leaf_count: i64 = 0,
}

fn clear(sc: BvhScene&) {
    sc.nodes.clear();
    sc.tris.clear();
    sc.max_depth = 0;
    sc.leaf_count = 0;
}

fn add_tri(sc: BvhScene&, v0: float3, v1: float3, v2: float3,
           albedo: float3, rough: f32 = 0.5, metal: f32 = 0.0, emissive: f32 = 0.0) -> bool {
    if sc.tris.len >= MAX_BVH_TRIS { return false; }
    let e1 = v1 - v0;
    let e2 = v2 - v0;
    sc.tris.push(GpuBvhTri {
        v0_emit:  float4 { v0.x, v0.y, v0.z, max(0.0, emissive) },
        e1_rough: float4 { e1.x, e1.y, e1.z, clamp(rough, 0.04, 0.99) },
        e2_metal: float4 { e2.x, e2.y, e2.z, clamp(metal, 0.0, 1.0) },
        albedo_a: float4 { clamp(albedo.x, 0.0, 2.0), clamp(albedo.y, 0.0, 2.0), clamp(albedo.z, 0.0, 2.0), 1.0 },
    });
    return true;
}

fn add_quad(sc: BvhScene&, p0: float3, p1: float3, p2: float3, p3: float3,
            albedo: float3, rough: f32 = 0.5, metal: f32 = 0.0, emissive: f32 = 0.0) -> i64 {
    var added: i64 = 0;
    if add_tri(sc, p0, p1, p2, albedo, rough, metal, emissive) { added += 1; }
    if add_tri(sc, p0, p2, p3, albedo, rough, metal, emissive) { added += 1; }
    return added;
}

fn add_box(sc: BvhScene&, bmin: float3, bmax: float3,
           albedo: float3, rough: f32 = 0.5, metal: f32 = 0.0, emissive: f32 = 0.0) -> i64 {
    let x0 = bmin.x; let y0 = bmin.y; let z0 = bmin.z;
    let x1 = bmax.x; let y1 = bmax.y; let z1 = bmax.z;
    let c000 = float3 { x0, y0, z0 }; let c100 = float3 { x1, y0, z0 };
    let c110 = float3 { x1, y1, z0 }; let c010 = float3 { x0, y1, z0 };
    let c001 = float3 { x0, y0, z1 }; let c101 = float3 { x1, y0, z1 };
    let c111 = float3 { x1, y1, z1 }; let c011 = float3 { x0, y1, z1 };
    var n: i64 = 0;
    n += add_quad(sc, c001, c101, c111, c011, albedo, rough, metal, emissive); // +Z
    n += add_quad(sc, c100, c000, c010, c110, albedo, rough, metal, emissive); // -Z
    n += add_quad(sc, c101, c100, c110, c111, albedo, rough, metal, emissive); // +X
    n += add_quad(sc, c000, c001, c011, c010, albedo, rough, metal, emissive); // -X
    n += add_quad(sc, c011, c111, c110, c010, albedo, rough, metal, emissive); // +Y
    n += add_quad(sc, c000, c100, c101, c001, albedo, rough, metal, emissive); // -Y
    return n;
}

fn tri_bounds(t: const GpuBvhTri&) -> float3, float3, float3 {
    let v0 = float3 { t.v0_emit.x, t.v0_emit.y, t.v0_emit.z };
    let v1 = v0 + float3 { t.e1_rough.x, t.e1_rough.y, t.e1_rough.z };
    let v2 = v0 + float3 { t.e2_metal.x, t.e2_metal.y, t.e2_metal.z };
    let bmin = float3 {
        min(v0.x, min(v1.x, v2.x)),
        min(v0.y, min(v1.y, v2.y)),
        min(v0.z, min(v1.z, v2.z)),
    };
    let bmax = float3 {
        max(v0.x, max(v1.x, v2.x)),
        max(v0.y, max(v1.y, v2.y)),
        max(v0.z, max(v1.z, v2.z)),
    };
    let ctr = (v0 + v1 + v2) * float3 { 0.33333334, 0.33333334, 0.33333334 };
    return bmin, bmax, ctr;
}

fn range_bounds(tris: const GpuBvhTri[:], first: i64, count: i64) -> float3, float3 {
    var bmin = float3 {  1.0e9,  1.0e9,  1.0e9 };
    var bmax = float3 { -1.0e9, -1.0e9, -1.0e9 };
    for i in first..(first + count) {
        let tmin, tmax, _ = tri_bounds(tris[i]);
        bmin = float3 { min(bmin.x, tmin.x), min(bmin.y, tmin.y), min(bmin.z, tmin.z) };
        bmax = float3 { max(bmax.x, tmax.x), max(bmax.y, tmax.y), max(bmax.z, tmax.z) };
    }
    return bmin, bmax;
}

fn aabb_half_area(bmin: float3, bmax: float3) -> f32 {
    let d = float3 { max(0.0, bmax.x - bmin.x), max(0.0, bmax.y - bmin.y), max(0.0, bmax.z - bmin.z) };
    return d.x * d.y + d.y * d.z + d.z * d.x;
}

fn axis_val(v: float3, ax: i64) -> f32 {
    if ax == 0 { return v.x; }
    if ax == 1 { return v.y; }
    return v.z;
}

struct BuildWork {
    node_idx: i64 = 0,
    first:    i64 = 0,
    count:    i64 = 0,
    depth:    i64 = 0,
}

// Iterative Top-Down Binned-SAH Linear BVH Builder (guarantees stack depth < MAX_BVH_STACK).
fn build_bvh(sc: BvhScene&) -> i64 {
    sc.nodes.clear();
    sc.max_depth = 0;
    sc.leaf_count = 0;
    let total = sc.tris.len;
    if total <= 0 { return 0; }

    sc.nodes.push(GpuBvhNode { .. });
    var stack: BuildWork[64] = [BuildWork { .. }; 64];
    var sp: i64 = 0;
    stack[sp] = BuildWork { node_idx: 0, first: 0, count: total, depth: 0 };
    sp += 1;

    while sp > 0 {
        sp -= 1;
        let w = stack[sp];
        if w.depth > sc.max_depth { sc.max_depth = w.depth; }
        let bmin, bmax = range_bounds(sc.tris[..], w.first, w.count);
        let can_split = w.count > 4 && w.depth < (MAX_BVH_STACK - 6) && (sc.nodes.len + 2) <= MAX_BVH_NODES && (sp + 2) <= 64;

        var best_axis: i64 = -1;
        var best_split: f32 = 0.0;
        var best_cost: f32 = 1.0e30;

        if can_split {
            // Centroid bounds
            var cmin = float3 {  1.0e9,  1.0e9,  1.0e9 };
            var cmax = float3 { -1.0e9, -1.0e9, -1.0e9 };
            for i in w.first..(w.first + w.count) {
                let _, _, c = tri_bounds(sc.tris[i]);
                cmin = float3 { min(cmin.x, c.x), min(cmin.y, c.y), min(cmin.z, c.z) };
                cmax = float3 { max(cmax.x, c.x), max(cmax.y, c.y), max(cmax.z, c.z) };
            }
            let parent_area = max(1.0e-5, aabb_half_area(bmin, bmax));
            let leaf_cost = w.count * parent_area;
            best_cost = leaf_cost * 1.05;

            // Evaluate 4 candidate SAH splits per axis
            for ax in 3 {
                let lo = axis_val(cmin, ax);
                let hi = axis_val(cmax, ax);
                let span = hi - lo;
                if span < 1.0e-4 { continue; }
                for bi in 1..5 {
                    let sp_val = lo + span * bi * 0.2;
                    var lmin = float3 {  1.0e9,  1.0e9,  1.0e9 };
                    var lmax = float3 { -1.0e9, -1.0e9, -1.0e9 };
                    var rmin = float3 {  1.0e9,  1.0e9,  1.0e9 };
                    var rmax = float3 { -1.0e9, -1.0e9, -1.0e9 };
                    var lc: i64 = 0;
                    var rc: i64 = 0;
                    for i in w.first..(w.first + w.count) {
                        let tmin, tmax, c = tri_bounds(sc.tris[i]);
                        if axis_val(c, ax) < sp_val {
                            lmin = float3 { min(lmin.x, tmin.x), min(lmin.y, tmin.y), min(lmin.z, tmin.z) };
                            lmax = float3 { max(lmax.x, tmax.x), max(lmax.y, tmax.y), max(lmax.z, tmax.z) };
                            lc += 1;
                        } else {
                            rmin = float3 { min(rmin.x, tmin.x), min(rmin.y, tmin.y), min(rmin.z, tmin.z) };
                            rmax = float3 { max(rmax.x, tmax.x), max(rmax.y, tmax.y), max(rmax.z, tmax.z) };
                            rc += 1;
                        }
                    }
                    if lc > 0 && rc > 0 {
                        let cost = lc * aabb_half_area(lmin, lmax) + rc * aabb_half_area(rmin, rmax);
                        if cost < best_cost {
                            best_cost = cost;
                            best_axis = ax;
                            best_split = sp_val;
                        }
                    }
                }
            }
        }

        if best_axis < 0 {
            sc.nodes[w.node_idx] = GpuBvhNode {
                bmin_left:  float4 { bmin.x, bmin.y, bmin.z, w.first },
                bmax_count: float4 { bmax.x, bmax.y, bmax.z, w.count },
            };
            sc.leaf_count += 1;
            continue;
        }

        // Partition triangles in-place around best_split
        var i = w.first;
        var j = w.first + w.count - 1;
        while i <= j {
            let _, _, ci = tri_bounds(sc.tris[i]);
            if axis_val(ci, best_axis) < best_split {
                i += 1;
            } else {
                let tmp = sc.tris[i];
                sc.tris[i] = sc.tris[j];
                sc.tris[j] = tmp;
                j -= 1;
            }
        }
        let left_cnt = i - w.first;
        if left_cnt <= 0 || left_cnt >= w.count {
            // Fallback median split
            let mid = w.count / 2;
            let left_idx = sc.nodes.len;
            sc.nodes.push(GpuBvhNode { .. });
            sc.nodes.push(GpuBvhNode { .. });
            sc.nodes[w.node_idx] = GpuBvhNode {
                bmin_left:  float4 { bmin.x, bmin.y, bmin.z, left_idx },
                bmax_count: float4 { bmax.x, bmax.y, bmax.z, 0.0 },
            };
            stack[sp] = BuildWork { node_idx: left_idx + 1, first: w.first + mid, count: w.count - mid, depth: w.depth + 1 };
            sp += 1;
            stack[sp] = BuildWork { node_idx: left_idx, first: w.first, count: mid, depth: w.depth + 1 };
            sp += 1;
        } else {
            let left_idx = sc.nodes.len;
            sc.nodes.push(GpuBvhNode { .. });
            sc.nodes.push(GpuBvhNode { .. });
            sc.nodes[w.node_idx] = GpuBvhNode {
                bmin_left:  float4 { bmin.x, bmin.y, bmin.z, left_idx },
                bmax_count: float4 { bmax.x, bmax.y, bmax.z, 0.0 },
            };
            stack[sp] = BuildWork { node_idx: left_idx + 1, first: w.first + left_cnt, count: w.count - left_cnt, depth: w.depth + 1 };
            sp += 1;
            stack[sp] = BuildWork { node_idx: left_idx, first: w.first, count: left_cnt, depth: w.depth + 1 };
            sp += 1;
        }
    }
    return sc.nodes.len;
}

fn ray_aabb_slab(ro: float3, inv_d: float3, bmin: float3, bmax: float3, t_best: f32) -> bool, f32 {
    let tx1 = (bmin.x - ro.x) * inv_d.x;
    let tx2 = (bmax.x - ro.x) * inv_d.x;
    var tmin = min(tx1, tx2);
    var tmax = max(tx1, tx2);
    let ty1 = (bmin.y - ro.y) * inv_d.y;
    let ty2 = (bmax.y - ro.y) * inv_d.y;
    tmin = max(tmin, min(ty1, ty2));
    tmax = min(tmax, max(ty1, ty2));
    let tz1 = (bmin.z - ro.z) * inv_d.z;
    let tz2 = (bmax.z - ro.z) * inv_d.z;
    tmin = max(tmin, min(tz1, tz2));
    tmax = min(tmax, max(tz1, tz2));
    let hit = tmax >= max(0.0001, tmin) && tmin < t_best;
    return hit, max(0.0, tmin);
}

fn ray_tri_mt(ro: float3, rd: float3, t: const GpuBvhTri&, t_best: f32) -> bool, f32 {
    let v0 = float3 { t.v0_emit.x, t.v0_emit.y, t.v0_emit.z };
    let e1 = float3 { t.e1_rough.x, t.e1_rough.y, t.e1_rough.z };
    let e2 = float3 { t.e2_metal.x, t.e2_metal.y, t.e2_metal.z };
    let h = cross(rd, e2);
    let a = dot(e1, h);
    if abs(a) < 1.0e-6 { return false, t_best; }
    let f = 1.0 / a;
    let s = ro - v0;
    let u = f * dot(s, h);
    if u < 0.0 || u > 1.0 { return false, t_best; }
    let q = cross(s, e1);
    let v = f * dot(rd, q);
    if v < 0.0 || (u + v) > 1.0 { return false, t_best; }
    let dist = f * dot(e2, q);
    if dist > 0.0005 && dist < t_best { return true, dist; }
    return false, t_best;
}

// CPU Iterative Stack Ray-BVH Oracle (mirrors GPU `PATH_TRACE_CS` traversal bit-for-bit in structure).
fn cpu_raycast(sc: const BvhScene&, ro: float3, rd_in: float3, t_max: f32 = 1000.0) -> bool, f32, i64 {
    if sc.nodes.len <= 0 || sc.tris.len <= 0 { return false, t_max, -1; }
    let rd = normalize(rd_in);
    let inv_d = float3 {
        if abs(rd.x) > 1.0e-6 { 1.0 / rd.x } else { 1.0e6 },
        if abs(rd.y) > 1.0e-6 { 1.0 / rd.y } else { 1.0e6 },
        if abs(rd.z) > 1.0e-6 { 1.0 / rd.z } else { 1.0e6 },
    };
    var stack: i64[32] = [0; 32];
    var sp: i64 = 0;
    stack[sp] = 0;
    sp += 1;

    var best_t = t_max;
    var best_tri: i64 = -1;
    let n_cnt = sc.nodes.len;
    let t_cnt = sc.tris.len;

    while sp > 0 {
        sp -= 1;
        let ni = stack[sp];
        if !valid_bvh_node_idx(ni, n_cnt) { continue; }
        let nd = sc.nodes[ni];
        let bmin = float3 { nd.bmin_left.x, nd.bmin_left.y, nd.bmin_left.z };
        let bmax = float3 { nd.bmax_count.x, nd.bmax_count.y, nd.bmax_count.z };
        let hit_box, _ = ray_aabb_slab(ro, inv_d, bmin, bmax, best_t);
        if !hit_box { continue; }
        let cnt = round(nd.bmax_count.w) as i64;
        let lf  = round(nd.bmin_left.w) as i64;
        if cnt > 0 {
            for ti in lf..(lf + cnt) {
                if !valid_bvh_tri_idx(ti, t_cnt) { continue; }
                let thit, td = ray_tri_mt(ro, rd, sc.tris[ti], best_t);
                if thit { best_t = td; best_tri = ti; }
            }
        } else {
            if sp + 2 <= MAX_BVH_STACK {
                stack[sp] = lf + 1; sp += 1;
                stack[sp] = lf;     sp += 1;
            }
        }
    }
    return best_tri >= 0, best_t, best_tri;
}

// --- Two-Level Instanced GPU Ray-Tracing (TLAS -> BLAS, Wave 9 T1) ---

struct GpuBlasDesc {
    node_offset: i64    = 0,
    node_count:  i64    = 0,
    tri_offset:  i64    = 0,
    tri_count:   i64    = 0,
    local_min:   float3 = float3 { 0.0, 0.0, 0.0 },
    local_max:   float3 = float3 { 0.0, 0.0, 0.0 },
}

// 112-byte GPU SSBO Full 3x4 Affine TLAS Instance (7 float4s, supports arbitrary 3D rotation + scale + translation!):
//   wmin_root: xyz = world AABB min (tight across all 8 rotated corners), w = BLAS root node offset
//   wmax_ncnt: xyz = world AABB max, w = BLAS node count
//   inv_r0:    row 0 of 3x4 inverse affine matrix M_inv (world -> BLAS local)
//   inv_r1:    row 1 of 3x4 inverse affine matrix M_inv
//   inv_r2:    row 2 of 3x4 inverse affine matrix M_inv
//   tint_emit: rgb = albedo tint multiplier, w = emissive override (>=0 adds emissive)
//   mat_toff:  x = metallic override (-1 = BLAS), y = rough override (-1 = BLAS), z = 0, w = BLAS tri offset
struct GpuTlasInstance {
    wmin_root: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    wmax_ncnt: float4 = float4 { 0.0, 0.0, 0.0, 0.0 },
    inv_r0:    float4 = float4 { 1.0, 0.0, 0.0, 0.0 },
    inv_r1:    float4 = float4 { 0.0, 1.0, 0.0, 0.0 },
    inv_r2:    float4 = float4 { 0.0, 0.0, 1.0, 0.0 },
    tint_emit: float4 = float4 { 1.0, 1.0, 1.0, 0.0 },
    mat_toff:  float4 = float4 { -1.0, -1.0, 0.0, 0.0 },
}

root struct TlasScene {
    nodes:     GpuBvhNode[>..],
    tris:      GpuBvhTri[>..],
    blases:    GpuBlasDesc[>..],
    instances: GpuTlasInstance[>..],
}

fn tlas_clear(ts: TlasScene&) {
    ts.nodes.clear();
    ts.tris.clear();
    ts.blases.clear();
    ts.instances.clear();
}

// Build a standalone BLAS from `local_sc` and append it into `ts`'s shared node/tri pools!
fn tlas_register_blas(ts: TlasScene&, local_sc: BvhScene&) -> i64 {
    if ts.blases.len >= MAX_BLAS_COUNT { return -1; }
    let built = build_bvh(local_sc);
    if built <= 0 || local_sc.tris.len <= 0 { return -1; }
    if (ts.nodes.len + local_sc.nodes.len) > MAX_BVH_NODES { return -1; }
    if (ts.tris.len + local_sc.tris.len) > MAX_BVH_TRIS { return -1; }

    let node_off = ts.nodes.len;
    let tri_off  = ts.tris.len;
    let lmin, lmax = range_bounds(local_sc.tris[..], 0, local_sc.tris.len);

    // Relocate local node child / triangle indices by node_off / tri_off so GPU traversal stays O(1) flat!
    for ni in local_sc.nodes.len {
        var nd = local_sc.nodes[ni];
        let cnt = round(nd.bmax_count.w) as i64;
        let lf  = round(nd.bmin_left.w) as i64;
        if cnt > 0 {
            nd.bmin_left.w = lf + tri_off;
        } else {
            nd.bmin_left.w = lf + node_off;
        }
        ts.nodes.push(nd);
    }
    for ti in local_sc.tris.len {
        ts.tris.push(local_sc.tris[ti]);
    }
    let bid = ts.blases.len;
    ts.blases.push(GpuBlasDesc {
        node_offset: node_off,
        node_count:  local_sc.nodes.len,
        tri_offset:  tri_off,
        tri_count:   local_sc.tris.len,
        local_min:   lmin,
        local_max:   lmax,
    });
    return bid;
}

// Add a transformed (translation + arbitrary 3D Euler rotation + non-uniform scale) TLAS instance!
fn tlas_add_instance(ts: TlasScene&, blas_id: i64, pos: float3, scale: float3,
                     tint: float3 = float3 { 1.0, 1.0, 1.0 }, metallic_ov: f32 = -1.0,
                     emissive_ov: f32 = 0.0, rot_deg: float3 = float3 { 0.0, 0.0, 0.0 }) -> i64 {
    if !valid_blas_idx(blas_id, ts.blases.len) || ts.instances.len >= MAX_TLAS_INSTANCES { return -1; }
    let b = ts.blases[blas_id];
    let sx = max(0.01, abs(scale.x));
    let sy = max(0.01, abs(scale.y));
    let sz = max(0.01, abs(scale.z));

    // Build orthonormal 3x3 rotation R = Rz(roll) * Ry(yaw) * Rx(pitch)
    let d2r: f32 = 0.0174532925;
    let rx = rot_deg.x * d2r; let ry = rot_deg.y * d2r; let rz = rot_deg.z * d2r;
    let cx = cos(rx); let snx = sin(rx);
    let cy = cos(ry); let sny = sin(ry);
    let cz = cos(rz); let snz = sin(rz);

    let r00 = cz * cy;
    let r01 = cz * sny * snx - snz * cx;
    let r02 = cz * sny * cx  + snz * snx;
    let r10 = snz * cy;
    let r11 = snz * sny * snx + cz * cx;
    let r12 = snz * sny * cx  - cz * snx;
    let r20 = -sny;
    let r21 = cy * snx;
    let r22 = cy * cx;

    // Exact tight world AABB across all 8 transformed corners of BLAS local AABB
    var wmin = float3 {  1.0e9,  1.0e9,  1.0e9 };
    var wmax = float3 { -1.0e9, -1.0e9, -1.0e9 };
    for ci in 8 {
        let lx = (if (ci & 1) != 0 { b.local_max.x } else { b.local_min.x }) * sx;
        let ly = (if (ci & 2) != 0 { b.local_max.y } else { b.local_min.y }) * sy;
        let lz = (if (ci & 4) != 0 { b.local_max.z } else { b.local_min.z }) * sz;
        let wx = r00 * lx + r01 * ly + r02 * lz + pos.x;
        let wy = r10 * lx + r11 * ly + r12 * lz + pos.y;
        let wz = r20 * lx + r21 * ly + r22 * lz + pos.z;
        wmin = float3 { min(wmin.x, wx), min(wmin.y, wy), min(wmin.z, wz) };
        wmax = float3 { max(wmax.x, wx), max(wmax.y, wy), max(wmax.z, wz) };
    }

    // Exact inverse affine transform M_inv = S^-1 * R^T * T(-pos)
    let isx = 1.0 / sx; let isy = 1.0 / sy; let isz = 1.0 / sz;
    let i00 = r00 * isx; let i01 = r10 * isx; let i02 = r20 * isx;
    let i10 = r01 * isy; let i11 = r11 * isy; let i12 = r21 * isy;
    let i20 = r02 * isz; let i21 = r12 * isz; let i22 = r22 * isz;
    let i03 = -(i00 * pos.x + i01 * pos.y + i02 * pos.z);
    let i13 = -(i10 * pos.x + i11 * pos.y + i12 * pos.z);
    let i23 = -(i20 * pos.x + i21 * pos.y + i22 * pos.z);

    let iid = ts.instances.len;
    ts.instances.push(GpuTlasInstance {
        wmin_root: float4 { wmin.x, wmin.y, wmin.z, b.node_offset },
        wmax_ncnt: float4 { wmax.x, wmax.y, wmax.z, b.node_count },
        inv_r0:    float4 { i00, i01, i02, i03 },
        inv_r1:    float4 { i10, i11, i12, i13 },
        inv_r2:    float4 { i20, i21, i22, i23 },
        tint_emit: float4 { tint.x, tint.y, tint.z, max(0.0, emissive_ov) },
        mat_toff:  float4 { metallic_ov, -1.0, 0.0, b.tri_offset },
    });
    return iid;
}

// CPU Full 3x4 Affine Two-Level TLAS -> BLAS Verification Oracle (returns hit, dist, instance_idx, tri_idx).
fn cpu_raycast_tlas(ts: const TlasScene&, ro: float3, rd_in: float3, t_max: f32 = 1000.0) -> bool, f32, i64, i64 {
    if ts.instances.len <= 0 || ts.nodes.len <= 0 || ts.tris.len <= 0 { return false, t_max, -1, -1; }
    let rd = normalize(rd_in);
    let inv_w = float3 {
        if abs(rd.x) > 1.0e-6 { 1.0 / rd.x } else { 1.0e6 },
        if abs(rd.y) > 1.0e-6 { 1.0 / rd.y } else { 1.0e6 },
        if abs(rd.z) > 1.0e-6 { 1.0 / rd.z } else { 1.0e6 },
    };
    var best_t = t_max;
    var best_inst: i64 = -1;
    var best_tri: i64 = -1;
    let n_cnt = ts.nodes.len;
    let t_cnt = ts.tris.len;

    for ii in ts.instances.len {
        let inst = ts.instances[ii];
        let wmin = float3 { inst.wmin_root.x, inst.wmin_root.y, inst.wmin_root.z };
        let wmax = float3 { inst.wmax_ncnt.x, inst.wmax_ncnt.y, inst.wmax_ncnt.z };
        let hit_i, _ = ray_aabb_slab(ro, inv_w, wmin, wmax, best_t);
        if !hit_i { continue; }

        // Transform world ray via 3x4 inverse affine matrix M_inv (preserves exact world parametric t!)
        let lro = float3 {
            inst.inv_r0.x * ro.x + inst.inv_r0.y * ro.y + inst.inv_r0.z * ro.z + inst.inv_r0.w,
            inst.inv_r1.x * ro.x + inst.inv_r1.y * ro.y + inst.inv_r1.z * ro.z + inst.inv_r1.w,
            inst.inv_r2.x * ro.x + inst.inv_r2.y * ro.y + inst.inv_r2.z * ro.z + inst.inv_r2.w,
        };
        let lrd = float3 {
            inst.inv_r0.x * rd.x + inst.inv_r0.y * rd.y + inst.inv_r0.z * rd.z,
            inst.inv_r1.x * rd.x + inst.inv_r1.y * rd.y + inst.inv_r1.z * rd.z,
            inst.inv_r2.x * rd.x + inst.inv_r2.y * rd.y + inst.inv_r2.z * rd.z,
        };
        let inv_l = float3 {
            if abs(lrd.x) > 1.0e-6 { 1.0 / lrd.x } else { 1.0e6 },
            if abs(lrd.y) > 1.0e-6 { 1.0 / lrd.y } else { 1.0e6 },
            if abs(lrd.z) > 1.0e-6 { 1.0 / lrd.z } else { 1.0e6 },
        };

        var stack: i64[32] = [0; 32];
        var sp: i64 = 0;
        stack[sp] = round(inst.wmin_root.w) as i64;
        sp += 1;
        while sp > 0 {
            sp -= 1;
            let ni = stack[sp];
            if !valid_bvh_node_idx(ni, n_cnt) { continue; }
            let nd = ts.nodes[ni];
            let bmin = float3 { nd.bmin_left.x, nd.bmin_left.y, nd.bmin_left.z };
            let bmax = float3 { nd.bmax_count.x, nd.bmax_count.y, nd.bmax_count.z };
            let hb, _ = ray_aabb_slab(lro, inv_l, bmin, bmax, best_t);
            if !hb { continue; }
            let cnt = round(nd.bmax_count.w) as i64;
            let lf  = round(nd.bmin_left.w) as i64;
            if cnt > 0 {
                for ti in lf..(lf + cnt) {
                    if !valid_bvh_tri_idx(ti, t_cnt) { continue; }
                    let th, td = ray_tri_mt(lro, lrd, ts.tris[ti], best_t);
                    if th { best_t = td; best_inst = ii; best_tri = ti; }
                }
            } else if sp + 2 <= MAX_BVH_STACK {
                stack[sp] = lf + 1; sp += 1;
                stack[sp] = lf;     sp += 1;
            }
        }
    }
    return best_inst >= 0, best_t, best_inst, best_tri;
}

// Per-frame BLAS refit schedule for dynamic ray-traced geometry under 4K 120 FPS budget.
struct RefitSchedule {
    dirty_count:         i64 = 0,
    refitted_this_frame: i64 = 0,
    deferred_count:      i64 = 0,
}

fn plan_blas_refit_budget(dirty_count: i64, max_per_frame: i64) -> RefitSchedule {
    let d = if dirty_count < 0 { 0 } else if dirty_count > MAX_BLAS_COUNT { MAX_BLAS_COUNT } else { dirty_count };
    let refit = clamp_refit_budget(d, max_per_frame);
    let deferred = if d > refit { d - refit } else { 0 };
    return RefitSchedule {
        dirty_count: d,
        refitted_this_frame: refit,
        deferred_count: deferred,
    };
}
