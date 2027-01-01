// Pure-K, KRun-Safe Automatic 3D Mesh Distance Field (MDF) Brick Atlas Baker for Lumen GI.
// Converts arbitrary `geometry::MeshData` (.glb / .pipe / .obj) into exact point-to-triangle
// 8x8x8 signed distance field bricks (u8 unorm, 128 = zero iso-surface) with trilinear world queries
// and DDC digest hashing so Lumen traces true mesh geometry instead of manual box/sphere proxies.
namespace mesh_sdf_bake;

import std;
import vec;
import math;
import engine.domain.geometry;

let BRICK_DIM:      i64 = 8;
let BRICK_VOXELS:   i64 = 512; // 8 * 8 * 8
let MAX_MDF_BRICKS: i64 = 64;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_brick_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_MDF_BRICKS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn voxel_flat_index(x: i64, y: i64, z: i64) -> i64
    requires x >= 0 && x < 8 && y >= 0 && y < 8 && z >= 0 && z < 8
    ensures result >= 0 && result < 512
{
    return z * 64 + y * 8 + x;
}

fn clamp_dist_u8(q: i64) -> i64
    ensures result >= 0 && result <= 255
{
    if q < 0 { return 0; }
    if q > 255 { return 255; }
    return q;
}

fn atlas_byte_size(brick_count: i64) -> i64
    requires brick_count >= 0 && brick_count <= MAX_MDF_BRICKS
    ensures result == brick_count * 512 && result >= 0 && result <= 32768
{
    return brick_count * 512;
}

// Per-frame Lumen Mesh Distance Field brick baking budget (prevents dynamic mesh bake hitches).
fn mdf_bake_budget(dirty_bricks: i64, max_per_frame: i64) -> i64
    ensures result >= 0 && result <= MAX_MDF_BRICKS
{
    if dirty_bricks <= 0 || max_per_frame <= 0 { return 0; }
    let d = if dirty_bricks > MAX_MDF_BRICKS { MAX_MDF_BRICKS } else { dirty_bricks };
    let m = if max_per_frame > MAX_MDF_BRICKS { MAX_MDF_BRICKS } else { max_per_frame };
    if d <= m { return d; }
    return m;
}

struct MdfBrick {
    aabb_min:   float3  = float3 { -1.0, -1.0, -1.0 },
    aabb_max:   float3  = float3 {  1.0,  1.0,  1.0 },
    max_dist:   f32     = 1.0,
    voxels:     u8[512] = [255; 512], // 128 = 0.0, <128 inside, >128 outside
    digest:     u64     = 0,
}

root struct MdfAtlas {
    bricks: MdfBrick[>..] = [],
}

fn point_tri_dist_sq(p: float3, a: float3, b: float3, c: float3) -> f32 {
    let ab = b - a;
    let ac = c - a;
    let ap = p - a;
    let d1 = dot(ab, ap);
    let d2 = dot(ac, ap);
    if d1 <= 0.0 && d2 <= 0.0 { return dot(ap, ap); }

    let bp = p - b;
    let d3 = dot(ab, bp);
    let d4 = dot(ac, bp);
    if d3 >= 0.0 && d4 <= d3 { return dot(bp, bp); }

    let vc = d1 * d4 - d3 * d2;
    if vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0 {
        let v = d1 / max(0.000001, d1 - d3);
        let q = a + ab * float3 { v, v, v } - p;
        return dot(q, q);
    }

    let cp = p - c;
    let d5 = dot(ab, cp);
    let d6 = dot(ac, cp);
    if d6 >= 0.0 && d5 <= d6 { return dot(cp, cp); }

    let vb = d5 * d2 - d1 * d6;
    if vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0 {
        let w = d2 / max(0.000001, d2 - d6);
        let q = a + ac * float3 { w, w, w } - p;
        return dot(q, q);
    }

    let va = d3 * d6 - d5 * d4;
    if va <= 0.0 && (d4 - d3) >= 0.0 && (d5 - d6) >= 0.0 {
        let w = (d4 - d3) / max(0.000001, (d4 - d3) + (d5 - d6));
        let q = b + (c - b) * float3 { w, w, w } - p;
        return dot(q, q);
    }

    let denom = 1.0 / max(0.000001, va + vb + vc);
    let v = vb * denom;
    let w = vc * denom;
    let q = a + ab * float3 { v, v, v } + ac * float3 { w, w, w } - p;
    return dot(q, q);
}

// Moller-Trumbore ray (+X direction with tiny jitter) for inside/outside parity sign test.
fn ray_hits_tri_px(o: float3, a: float3, b: float3, c: float3) -> bool {
    let dir = float3 { 1.0, 0.00137, 0.00291 };
    let e1 = b - a;
    let e2 = c - a;
    let h = cross(dir, e2);
    let det = dot(e1, h);
    if abs(det) < 1.0e-7 { return false; }
    let inv = 1.0 / det;
    let s = o - a;
    let u = inv * dot(s, h);
    if u < 0.0 || u > 1.0 { return false; }
    let q = cross(s, e1);
    let v = inv * dot(dir, q);
    if v < 0.0 || u + v > 1.0 { return false; }
    let t = inv * dot(e2, q);
    return t > 1.0e-5;
}

// Bake a single 8x8x8 Mesh Distance Field brick directly from any `geometry::MeshData`!
fn bake_mesh_brick(mesh: const geometry::MeshData&, pad_frac: f32, out: MdfBrick&) -> bool {
    out = MdfBrick { .. };
    let vc = mesh.verts.len;
    let ic = mesh.indices.len;
    if vc < 3 || ic < 3 || (ic % 3) != 0 { return false; }

    var bmin = mesh.verts[0].pos;
    var bmax = mesh.verts[0].pos;
    for i in 1..vc {
        let p = mesh.verts[i].pos;
        if p.x < bmin.x { bmin.x = p.x; }
        if p.y < bmin.y { bmin.y = p.y; }
        if p.z < bmin.z { bmin.z = p.z; }
        if p.x > bmax.x { bmax.x = p.x; }
        if p.y > bmax.y { bmax.y = p.y; }
        if p.z > bmax.z { bmax.z = p.z; }
    }
    let ext = bmax - bmin;
    let diag = max(0.05, length(ext));
    let margin = diag * clamp(pad_frac, 0.05, 0.5);
    out.aabb_min = bmin - float3 { margin, margin, margin };
    out.aabb_max = bmax + float3 { margin, margin, margin };
    out.max_dist = max(0.1, length(out.aabb_max - out.aabb_min) * 0.5);

    let tri_count = ic / 3;
    var h: u64 = 14695981039346656037;
    for z in 8 {
        let fz = (z as f32 + 0.5) / 8.0;
        let wz = out.aabb_min.z + fz * (out.aabb_max.z - out.aabb_min.z);
        for y in 8 {
            let fy = (y as f32 + 0.5) / 8.0;
            let wy = out.aabb_min.y + fy * (out.aabb_max.y - out.aabb_min.y);
            for x in 8 {
                let fx = (x as f32 + 0.5) / 8.0;
                let wx = out.aabb_min.x + fx * (out.aabb_max.x - out.aabb_min.x);
                let pt = float3 { wx, wy, wz };
                var best_d2: f32 = 1.0e20;
                var hits: i64 = 0;
                for ti in tri_count {
                    let i0 = mesh.indices[ti * 3] as i64;
                    let i1 = mesh.indices[ti * 3 + 1] as i64;
                    let i2 = mesh.indices[ti * 3 + 2] as i64;
                    if i0 < 0 || i0 >= vc || i1 < 0 || i1 >= vc || i2 < 0 || i2 >= vc { continue; }
                    let a = mesh.verts[i0].pos;
                    let b = mesh.verts[i1].pos;
                    let c = mesh.verts[i2].pos;
                    let d2 = point_tri_dist_sq(pt, a, b, c);
                    if d2 < best_d2 { best_d2 = d2; }
                    if ray_hits_tri_px(pt, a, b, c) { hits += 1; }
                }
                let dist = sqrt(max(0.0, best_d2));
                let signed_d = if (hits & 1) == 1 { -dist } else { dist };
                let norm_d = clamp(signed_d / out.max_dist, -1.0, 1.0);
                let q = clamp_dist_u8(round((norm_d * 0.5 + 0.5) * 255.0) as i64) as u8;
                let idx = voxel_flat_index(x, y, z);
                out.voxels[idx] = q;
                h = (h ^ q) * 1099511628211;
            }
        }
    }
    out.digest = h;
    return true;
}

fn add_baked_mesh(atlas: MdfAtlas&, mesh: const geometry::MeshData&, pad_frac: f32 = 0.2) -> i64 {
    if atlas.bricks.len >= MAX_MDF_BRICKS { return -1; }
    var br = MdfBrick { .. };
    if !bake_mesh_brick(mesh, pad_frac, br) { return -1; }
    let idx = atlas.bricks.len;
    atlas.bricks.push(br);
    return idx;
}

fn voxel_signed_dist(br: const MdfBrick&, x: i64, y: i64, z: i64) -> f32 {
    let cx = clamp(x, 0, 7);
    let cy = clamp(y, 0, 7);
    let cz = clamp(z, 0, 7);
    let q = br.voxels[voxel_flat_index(cx, cy, cz)] as f32;
    return ((q / 255.0) * 2.0 - 1.0) * br.max_dist;
}

// Trilinear world-space SDF query against a baked 8x8x8 MDF brick (with smooth exterior fallback).
fn sample_brick_local(br: const MdfBrick&, p: float3) -> f32 {
    let ext = br.aabb_max - br.aabb_min;
    let fx = clamp((p.x - br.aabb_min.x) / max(0.0001, ext.x), 0.0, 1.0) * 7.0;
    let fy = clamp((p.y - br.aabb_min.y) / max(0.0001, ext.y), 0.0, 1.0) * 7.0;
    let fz = clamp((p.z - br.aabb_min.z) / max(0.0001, ext.z), 0.0, 1.0) * 7.0;
    let x0 = clamp(floor(fx) as i64, 0, 7);
    let y0 = clamp(floor(fy) as i64, 0, 7);
    let z0 = clamp(floor(fz) as i64, 0, 7);
    let x1 = min(7, x0 + 1);
    let y1 = min(7, y0 + 1);
    let z1 = min(7, z0 + 1);
    let tx = fx - x0;
    let ty = fy - y0;
    let tz = fz - z0;

    let c000 = voxel_signed_dist(br, x0, y0, z0);
    let c100 = voxel_signed_dist(br, x1, y0, z0);
    let c010 = voxel_signed_dist(br, x0, y1, z0);
    let c110 = voxel_signed_dist(br, x1, y1, z0);
    let c001 = voxel_signed_dist(br, x0, y0, z1);
    let c101 = voxel_signed_dist(br, x1, y0, z1);
    let c011 = voxel_signed_dist(br, x0, y1, z1);
    let c111 = voxel_signed_dist(br, x1, y1, z1);

    let c00 = c000 + (c100 - c000) * tx;
    let c10 = c010 + (c110 - c010) * tx;
    let c01 = c001 + (c101 - c001) * tx;
    let c11 = c011 + (c111 - c011) * tx;
    let c0 = c00 + (c10 - c00) * ty;
    let c1 = c01 + (c11 - c01) * ty;
    var d = c0 + (c1 - c0) * tz;

    // Add exterior distance to brick AABB if point lies outside brick bounds.
    let dx = max(0.0, max(br.aabb_min.x - p.x, p.x - br.aabb_max.x));
    let dy = max(0.0, max(br.aabb_min.y - p.y, p.y - br.aabb_max.y));
    let dz = max(0.0, max(br.aabb_min.z - p.z, p.z - br.aabb_max.z));
    let out_d = sqrt(dx * dx + dy * dy + dz * dz);
    if out_d > 0.0 { d = max(d, 0.0) + out_d; }
    return d;
}
