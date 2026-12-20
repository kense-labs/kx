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
