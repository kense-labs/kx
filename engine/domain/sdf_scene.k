// Pure-K Software Lumen Global Signed Distance Field (Global SDF) & Surface Radiance Cache Domain.
// Packs a 64x32x64 3D world-space volume into a single 512x256 2D atlas (8x8 Z-slices) so every GPU
// backend (Metal, Vulkan, D3D12) updates all 131,072 voxels in ONE compute dispatch!
namespace sdf_scene;

import std;
import vec;
import math;

let SDF_W:         i64 = 64;
let SDF_H:         i64 = 32;
let SDF_D:         i64 = 64;
let SDF_COLS:      i64 = 8;
let SDF_ROWS:      i64 = 8;
let SDF_ATLAS_W:   i64 = 512; // 64 * 8
let SDF_ATLAS_H:   i64 = 256; // 32 * 8
let SDF_MAX_PRIMS: i64 = 1024;
let SDF_CLIPMAP_TIERS: i64 = 2; // Tier 0: 0.5m near high-res, Tier 1: 2.0m far world

// Formal dual-tier clipmap validator (native K SMT target).
fn valid_clipmap_tier(tier: i64) -> bool
    ensures result == (tier >= 0 && tier < 2)
{
    return tier >= 0 && tier < 2;
}

// Formal 2-tier cascaded Global SDF nesting invariant (native K SMT target):
// Far clipmap voxel size must be at least 2x near clipmap so near volume is strictly nested inside far.
fn valid_cascade_nesting(near_vs_cm: i64, far_vs_cm: i64) -> bool
    ensures result == (near_vs_cm > 0 && near_vs_cm <= 400 && far_vs_cm <= 800 && far_vs_cm >= near_vs_cm * 2)
{
    return near_vs_cm > 0 && near_vs_cm <= 400 && far_vs_cm <= 800 && far_vs_cm >= near_vs_cm * 2;
}

// Formal deterministic cascade tier selector (native K SMT target):
// Selects Tier 0 (fine near SDF) inside near half-extent, else Tier 1 (wide far SDF).
fn select_cascade_tier(dist_cm: i64, near_half_cm: i64) -> i64
    requires dist_cm >= 0 && near_half_cm > 0
    ensures result == 0 || result == 1
{
    if dist_cm < near_half_cm { return 0; }
    return 1;
}

let PRIM_NONE:         i32 = 0;
let PRIM_BOX:          i32 = 1;
let PRIM_SPHERE:       i32 = 2;
let PRIM_EMISSIVE_BOX: i32 = 3;

// Formal voxel bounds guard (native K SMT target).
fn valid_voxel(x: i64, y: i64, z: i64) -> bool
    ensures result == (x >= 0 && x < 64 && y >= 0 && y < 32 && z >= 0 && z < 64)
{
    return x >= 0 && x < 64 && y >= 0 && y < 32 && z >= 0 && z < 64;
}

// Formal 3D -> 2D atlas X coordinate proof: guaranteed strictly inside [0, 512) (native K SMT target).
fn atlas_pixel_x(x: i64, z: i64) -> i64
    requires x >= 0 && x < 64 && z >= 0 && z < 64
    ensures result >= 0 && result < 512
{
    let tx = z - (z / 8) * 8;
    return tx * 64 + x;
}

// Formal 3D -> 2D atlas Y coordinate proof: guaranteed strictly inside [0, 256) (native K SMT target).
fn atlas_pixel_y(y: i64, z: i64) -> i64
    requires y >= 0 && y < 32 && z >= 0 && z < 64
    ensures result >= 0 && result < 256
{
    let ty = z / 8;
    return ty * 32 + y;
}

// 64-byte GPU-aligned SDF scene primitive (4 x float4).
struct SdfPrim {
    pos_kind:     float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // xyz: world center, w: PRIM_*
    half_rad:     float4 = float4 { 1.0, 1.0, 1.0, 0.0 }, // xyz: box half extents (or x=sphere radius)
    albedo_rough: float4 = float4 { 0.7, 0.7, 0.7, 0.6 }, // rgb: linear albedo, w: roughness
    emissive_pad: float4 = float4 { 0.0, 0.0, 0.0, 0.0 }, // rgb: HDR emissive radiance, w: unused
}

root struct Scene {
    prims:      SdfPrim[>..] = [],
    origin:     float3       = float3 { -32.0, -4.0, -32.0 },
    voxel_size: f32          = 1.0,
}

fn clear(s: Scene&) {
    s.prims.clear();
}

fn set_clipmap_center(s: Scene&, center: float3, voxel_size: f32 = 1.0) {
    let vs = clamp(voxel_size, 0.25, 8.0);
    s.voxel_size = vs;
    // Snap clipmap origin to voxel grid increments to prevent world-space shimmering as camera moves!
    let ox = floor((center.x - SDF_W * 0.5 * vs) / vs) * vs;
    let oy = floor((center.y - SDF_H * 0.5 * vs) / vs) * vs;
    let oz = floor((center.z - SDF_D * 0.5 * vs) / vs) * vs;
    s.origin = float3 { ox, oy, oz };
}

// Double-precision LWC-aware clipmap centering (snaps cleanly without f32 drift at large world offsets!).
fn set_clipmap_center_f64(s: Scene&, world_cx: f64, world_cy: f64, world_cz: f64,
                          origin_x: f64, origin_y: f64, origin_z: f64, voxel_size: f32 = 1.0) {
    let local_c = float3 {
        (world_cx - origin_x) as f32,
        (world_cy - origin_y) as f32,
        (world_cz - origin_z) as f32,
    };
    set_clipmap_center(s, local_c, voxel_size);
}

fn add_box(s: Scene&, center: float3, half: float3, albedo: float3,
           emissive: float3 = float3 { 0.0, 0.0, 0.0 }, roughness: f32 = 0.65) -> i64 {
    if s.prims.len >= SDF_MAX_PRIMS { return -1; }
    let has_em = emissive.x + emissive.y + emissive.z > 0.01;
    let kind: f32 = if has_em { PRIM_EMISSIVE_BOX } else { PRIM_BOX };
    let idx = s.prims.len;
    s.prims.push(SdfPrim {
        pos_kind:     float4 { center.x, center.y, center.z, kind },
        half_rad:     float4 { max(0.05, half.x), max(0.05, half.y), max(0.05, half.z), 0.0 },
        albedo_rough: float4 { albedo.x, albedo.y, albedo.z, clamp(roughness, 0.04, 1.0) },
        emissive_pad: float4 { emissive.x, emissive.y, emissive.z, 0.0 },
    });
    return idx;
}

fn add_sphere(s: Scene&, center: float3, radius: f32, albedo: float3,
              emissive: float3 = float3 { 0.0, 0.0, 0.0 }, roughness: f32 = 0.5) -> i64 {
    if s.prims.len >= SDF_MAX_PRIMS { return -1; }
    let idx = s.prims.len;
    s.prims.push(SdfPrim {
        pos_kind:     float4 { center.x, center.y, center.z, PRIM_SPHERE },
        half_rad:     float4 { max(0.05, radius), max(0.05, radius), max(0.05, radius), 0.0 },
        albedo_rough: float4 { albedo.x, albedo.y, albedo.z, clamp(roughness, 0.04, 1.0) },
        emissive_pad: float4 { emissive.x, emissive.y, emissive.z, 0.0 },
    });
    return idx;
}

fn eval_box_sdf(p: float3, center: float3, half: float3) -> f32 {
    let q = float3 { abs(p.x - center.x) - half.x, abs(p.y - center.y) - half.y, abs(p.z - center.z) - half.z };
    let outside = length(float3 { max(q.x, 0.0), max(q.y, 0.0), max(q.z, 0.0) });
    let inside = min(max(q.x, max(q.y, q.z)), 0.0);
    return outside + inside;
}

// Analytical CPU SDF sphere-tracing reference oracle (matches GPU LUMEN_TRACE_GI_CS).
fn trace_ray(s: const Scene&, origin: float3, dir_in: float3, max_dist: f32 = 48.0) -> bool, f32, float3 {
    let dir = normalize(dir_in);
    var t: f32 = 0.08;
    for _step in 48 {
        if t > max_dist { break; }
        let p = origin + dir * float3 { t, t, t };
        var best_d: f32 = 1e6;
        var best_rad = float3 { 0.0, 0.0, 0.0 };
        for pr in s.prims {
            let k = pr.pos_kind.w;
            if k < 0.5 { continue; }
            let c = float3 { pr.pos_kind.x, pr.pos_kind.y, pr.pos_kind.z };
            let d: f32 = if k > 1.5 && k < 2.5 {
                length(p - c) - pr.half_rad.x
            } else {
                eval_box_sdf(p, c, float3 { pr.half_rad.x, pr.half_rad.y, pr.half_rad.z })
            };
            if d < best_d {
                best_d = d;
                best_rad = float3 {
                    pr.emissive_pad.x + pr.albedo_rough.x * 0.25,
                    pr.emissive_pad.y + pr.albedo_rough.y * 0.25,
                    pr.emissive_pad.z + pr.albedo_rough.z * 0.25,
                };
            }
        }
        if best_d < 0.03 {
            return true, t, best_rad;
        }
        t += max(0.04, best_d);
    }
    return false, max_dist, float3 { 0.0, 0.0, 0.0 };
}
