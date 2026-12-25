// Pure-K Frustum Culling & Hysteresis Multi-LOD Selector (KRun-safe).
// Extracts the 6 normalized Gribb-Hartmann clip planes from any view-projection matrix,
// performs exact sphere/AABB visibility culling, and selects LOD0..LOD3 with integer
// hysteresis bands (verified exhaustively by CBMC Rule R8).
namespace culling;

import std;
import vec;
import math;

let LOD_ULTRA:  i64 = 0; // 0..28m
let LOD_HIGH:   i64 = 1; // 28..68m
let LOD_MEDIUM: i64 = 2; // 68..140m
let LOD_FAR:    i64 = 3; // >= 140m

let THRESH_01_MM: i64 = 28000;
let THRESH_12_MM: i64 = 68000;
let THRESH_23_MM: i64 = 140000;
let MAX_HYS_MM:   i64 = 5000;

struct Plane {
    n: float3 = float3 { 0.0, 1.0, 0.0 },
    d: f32    = 0.0,
}

struct Frustum {
    planes: Plane[6] = [Plane { .. }; 6],
}

fn norm_plane(a: f32, b: f32, c: f32, d: f32) -> Plane {
    let len = sqrt(a * a + b * b + c * c);
    if len < 0.000001 {
        return Plane { n: float3 { 0.0, 1.0, 0.0 }, d: 0.0 };
    }
    let inv = 1.0 / len;
    return Plane { n: float3 { a * inv, b * inv, c * inv }, d: d * inv };
}

// Gribb-Hartmann frustum extraction from column-major view-projection matrix (c0..c3).
// Clip space convention: -w <= x, y <= w, 0 <= z <= w (Metal / Vulkan / SDL3 GPU).
fn extract_frustum(c0: float4, c1: float4, c2: float4, c3: float4) -> Frustum {
    // Rows r0..r3 of M = [c0 c1 c2 c3]
    let r0x = c0.x; let r0y = c1.x; let r0z = c2.x; let r0w = c3.x;
    let r1x = c0.y; let r1y = c1.y; let r1z = c2.y; let r1w = c3.y;
    let r2x = c0.z; let r2y = c1.z; let r2z = c2.z; let r2w = c3.z;
    let r3x = c0.w; let r3y = c1.w; let r3z = c2.w; let r3w = c3.w;
    var f = Frustum { .. };
    f.planes[0] = norm_plane(r3x + r0x, r3y + r0y, r3z + r0z, r3w + r0w); // Left
    f.planes[1] = norm_plane(r3x - r0x, r3y - r0y, r3z - r0z, r3w - r0w); // Right
    f.planes[2] = norm_plane(r3x + r1x, r3y + r1y, r3z + r1z, r3w + r1w); // Bottom
    f.planes[3] = norm_plane(r3x - r1x, r3y - r1y, r3z - r1z, r3w - r1w); // Top
    f.planes[4] = norm_plane(r2x,       r2y,       r2z,       r2w);       // Near (z >= 0)
    f.planes[5] = norm_plane(r3x - r2x, r3y - r2y, r3z - r2z, r3w - r2w); // Far  (z <= w)
    return f;
}

fn sphere_visible(f: const Frustum&, center: float3, radius: f32) -> bool {
    let r = max(0.0, radius);
    for i in 6 {
        let p = f.planes[i];
        if dot(p.n, center) + p.d < -r {
            return false;
        }
    }
    return true;
}

fn aabb_visible(f: const Frustum&, center: float3, half: float3) -> bool {
    let hx = abs(half.x);
    let hy = abs(half.y);
    let hz = abs(half.z);
    for i in 6 {
        let p = f.planes[i];
        let eff = hx * abs(p.n.x) + hy * abs(p.n.y) + hz * abs(p.n.z);
        if dot(p.n, center) + p.d < -eff {
            return false;
        }
    }
    return true;
}

// Deterministic integer hysteresis LOD selector (CBMC Rule R8 target).
// Returns LOD tier in [0, 3], preventing LOD popping near distance thresholds via +/- hys_mm band.
fn select_lod(dist_mm: i64, prev_lod: i64, hys_mm: i64) -> i64 {
    let d = if dist_mm < 0 { 0 } else { dist_mm };
    let h = if hys_mm < 0 { 0 } else if hys_mm > MAX_HYS_MM { MAX_HYS_MM } else { hys_mm };

    // Base tier without hysteresis when prev_lod is outside [0, 3]
    let base: i64 = if d < THRESH_01_MM { LOD_ULTRA }
                    else if d < THRESH_12_MM { LOD_HIGH }
                    else if d < THRESH_23_MM { LOD_MEDIUM }
                    else { LOD_FAR };
    if prev_lod < LOD_ULTRA || prev_lod > LOD_FAR || h == 0 {
        return base;
    }

    // Apply dead-zone hysteresis around each boundary so objects don't flicker between LODs
    if prev_lod == LOD_ULTRA {
        if d < THRESH_01_MM + h { return LOD_ULTRA; }
        return base;
    }
    if prev_lod == LOD_HIGH {
        if d >= THRESH_01_MM - h && d < THRESH_12_MM + h { return LOD_HIGH; }
        return base;
    }
    if prev_lod == LOD_MEDIUM {
        if d >= THRESH_12_MM - h && d < THRESH_23_MM + h { return LOD_MEDIUM; }
        return base;
    }
    if d >= THRESH_23_MM - h { return LOD_FAR; }
    return base;
}

// =========================================================================
// Deterministic Conservative Hierarchical-Z (Hi-Z) Occlusion Pyramid
// 64x32 base -> 32x16 -> 16x8 -> 8x4 -> 4x2 -> 2x1 -> 1x1 (2,731 cells)
// =========================================================================

let HIZ_W0:     i64 = 64;
let HIZ_H0:     i64 = 32;
let HIZ_MIPS:   i64 = 7;
let HIZ_TOTAL:  i64 = 2731; // 2048 + 512 + 128 + 32 + 8 + 2 + 1

// Formal bounds-checked mip base offset (native K verification target).
fn hiz_mip_offset(mip: i64) -> i64
    requires mip >= 0 && mip < 7
    ensures result >= 0 && result < 2731
{
    if mip == 0 { return 0; }
    if mip == 1 { return 2048; }
    if mip == 2 { return 2560; }
    if mip == 3 { return 2688; }
    if mip == 4 { return 2720; }
    if mip == 5 { return 2728; }
    return 2730;
}

fn hiz_mip_width(mip: i64) -> i64
    requires mip >= 0 && mip < 7
    ensures result >= 1 && result <= 64
{
    if mip == 0 { return 64; }
    if mip == 1 { return 32; }
    if mip == 2 { return 16; }
    if mip == 3 { return 8; }
    if mip == 4 { return 4; }
    if mip == 5 { return 2; }
    return 1;
}

fn hiz_mip_height(mip: i64) -> i64
    requires mip >= 0 && mip < 7
    ensures result >= 1 && result <= 32
{
    if mip == 0 { return 32; }
    if mip == 1 { return 16; }
    if mip == 2 { return 8; }
    if mip == 3 { return 4; }
    if mip == 4 { return 2; }
    return 1;
}

// Formal bounds-checked base-level Hi-Z cell index (native K verification target).
fn hiz_mip0_index(x: i64, y: i64) -> i64
    ensures result == -1 || (result >= 0 && result < 2048)
{
    if x < 0 || x >= 64 || y < 0 || y >= 32 { return -1; }
    return y * 64 + x;
}

fn hiz_cell_index(mip: i64, x: i64, y: i64) -> i64 {
    if mip < 0 || mip >= HIZ_MIPS { return -1; }
    let w = hiz_mip_width(mip);
    let h = hiz_mip_height(mip);
    if x < 0 || x >= w || y < 0 || y >= h { return -1; }
    return hiz_mip_offset(mip) + y * w + x;
}

struct HiZBuffer {
    depth: f32[2731] = [1.0; 2731],
}

fn hiz_clear(hz: HiZBuffer&) {
    for i in HIZ_TOTAL { hz.depth[i] = 1.0; }
}

fn project_clip_point(c0: float4, c1: float4, c2: float4, c3: float4, p: float3) -> float4 {
    return float4 {
        c0.x * p.x + c1.x * p.y + c2.x * p.z + c3.x,
        c0.y * p.x + c1.y * p.y + c2.y * p.z + c3.y,
        c0.z * p.x + c1.z * p.y + c2.z * p.z + c3.z,
        c0.w * p.x + c1.w * p.y + c2.w * p.z + c3.w,
    };
}

// Conservative inner-silhouette occluder stamp: uses MAX corner Z (farthest point of occluder)
// and shrinks screen rect by 1 texel inward so partial boundary coverage never falsely occludes!
fn hiz_rasterize_occluder(hz: HiZBuffer&, c0: float4, c1: float4, c2: float4, c3: float4,
                          center: float3, half: float3) {
    var min_u: f32 = 2.0; var max_u: f32 = -1.0;
    var min_v: f32 = 2.0; var max_v: f32 = -1.0;
    var far_z: f32 = 0.0;
    for ci in 8 {
        let sx: f32 = if (ci & 1) != 0 { 1.0 } else { -1.0 };
        let sy: f32 = if (ci & 2) != 0 { 1.0 } else { -1.0 };
        let sz: f32 = if (ci & 4) != 0 { 1.0 } else { -1.0 };
        let wp = float3 { center.x + sx * half.x, center.y + sy * half.y, center.z + sz * half.z };
        let cl = project_clip_point(c0, c1, c2, c3, wp);
        if cl.w <= 0.05 { return; } // Conservative: skip near-plane clipping occluders
        let inv_w = 1.0 / cl.w;
        let u = (cl.x * inv_w) * 0.5 + 0.5;
        let v = (cl.y * inv_w) * 0.5 + 0.5;
        let z = clamp(cl.z * inv_w, 0.0, 1.0);
        if u < min_u { min_u = u; }
        if u > max_u { max_u = u; }
        if v < min_v { min_v = v; }
        if v > max_v { max_v = v; }
        if z > far_z { far_z = z; }
    }
    let x0 = clamp((floor(min_u * 64.0) as i64) + 1, 0, 63);
    let x1 = clamp((floor(max_u * 64.0) as i64) - 1, -1, 63);
    let y0 = clamp((floor(min_v * 32.0) as i64) + 1, 0, 31);
    let y1 = clamp((floor(max_v * 32.0) as i64) - 1, -1, 31);
    if x0 > x1 || y0 > y1 { return; }
    for y in y0..(y1 + 1) {
        for x in x0..(x1 + 1) {
            let idx = hiz_cell_index(0, x, y);
            if idx >= 0 && far_z < hz.depth[idx] {
                hz.depth[idx] = far_z;
            }
        }
    }
}

fn hiz_build_pyramid(hz: HiZBuffer&) {
    for mip in 1..HIZ_MIPS {
        let w = hiz_mip_width(mip);
        let h = hiz_mip_height(mip);
        let pw = hiz_mip_width(mip - 1);
        let ph = hiz_mip_height(mip - 1);
        for y in h {
            for x in w {
                let px0 = x * 2;
                let py0 = y * 2;
                let px1 = min(px0 + 1, pw - 1);
                let py1 = min(py0 + 1, ph - 1);
                let i00 = hiz_cell_index(mip - 1, px0, py0);
                let i10 = hiz_cell_index(mip - 1, px1, py0);
                let i01 = hiz_cell_index(mip - 1, px0, py1);
                let i11 = hiz_cell_index(mip - 1, px1, py1);
                let d0 = max(hz.depth[i00], hz.depth[i10]);
                let d1 = max(hz.depth[i01], hz.depth[i11]);
                let dst = hiz_cell_index(mip, x, y);
                if dst >= 0 { hz.depth[dst] = max(d0, d1); }
            }
        }
    }
}

// Conservative Hi-Z AABB visibility query: returns false ONLY if strictly behind all covered mip texels!
fn hiz_test_aabb(hz: const HiZBuffer&, c0: float4, c1: float4, c2: float4, c3: float4,
                 center: float3, half: float3) -> bool {
    var min_u: f32 = 2.0; var max_u: f32 = -1.0;
    var min_v: f32 = 2.0; var max_v: f32 = -1.0;
    var near_z: f32 = 1.0;
    for ci in 8 {
        let sx: f32 = if (ci & 1) != 0 { 1.0 } else { -1.0 };
        let sy: f32 = if (ci & 2) != 0 { 1.0 } else { -1.0 };
        let sz: f32 = if (ci & 4) != 0 { 1.0 } else { -1.0 };
        let wp = float3 { center.x + sx * half.x, center.y + sy * half.y, center.z + sz * half.z };
        let cl = project_clip_point(c0, c1, c2, c3, wp);
        if cl.w <= 0.05 { return true; } // Intersects near plane -> conservatively visible
        let inv_w = 1.0 / cl.w;
        let u = (cl.x * inv_w) * 0.5 + 0.5;
        let v = (cl.y * inv_w) * 0.5 + 0.5;
        let z = clamp(cl.z * inv_w, 0.0, 1.0);
        if u < min_u { min_u = u; }
        if u > max_u { max_u = u; }
        if v < min_v { min_v = v; }
        if v > max_v { max_v = v; }
        if z < near_z { near_z = z; }
    }
    if max_u < 0.0 || min_u > 1.0 || max_v < 0.0 || min_v > 1.0 { return false; }
    let cu0 = clamp(min_u, 0.0, 0.9999);
    let cu1 = clamp(max_u, 0.0, 0.9999);
    let cv0 = clamp(min_v, 0.0, 0.9999);
    let cv1 = clamp(max_v, 0.0, 0.9999);
    let span_x = (cu1 - cu0) * 64.0;
    let span_y = (cv1 - cv0) * 32.0;
    let span = max(span_x, span_y);
    var mip: i64 = 0;
    var s = span;
    while s > 2.0 && mip < HIZ_MIPS - 1 {
        s *= 0.5;
        mip += 1;
    }
    let mw = hiz_mip_width(mip);
    let mh = hiz_mip_height(mip);
    let x0 = clamp(floor(cu0 * mw) as i64, 0, mw - 1);
    let x1 = clamp(floor(cu1 * mw) as i64, 0, mw - 1);
    let y0 = clamp(floor(cv0 * mh) as i64, 0, mh - 1);
    let y1 = clamp(floor(cv1 * mh) as i64, 0, mh - 1);
    var max_occ_z: f32 = 0.0;
    for y in y0..(y1 + 1) {
        for x in x0..(x1 + 1) {
            let idx = hiz_cell_index(mip, x, y);
            if idx >= 0 && hz.depth[idx] > max_occ_z { max_occ_z = hz.depth[idx]; }
        }
    }
    return near_z <= max_occ_z + 0.0005;
}
