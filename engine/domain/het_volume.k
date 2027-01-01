// Heterogeneous 3D Smoke/Fire Voxel Volume & Beer-Lambert Blackbody Raymarcher (UE5.5 Heterogeneous Volumes — Wave 15 AA1).
namespace het_volume;

import std;
import math;
import vec;

const VOX_DIM:      i64 = 8;
const VOX_TOTAL:    i64 = 512; // 8 * 8 * 8

fn valid_voxel_coord(c: i64) -> bool
    ensures result == (c >= 0 && c < VOX_DIM)
{
    return c >= 0 && c < VOX_DIM;
}

fn voxel_linear_idx(x: i64, y: i64, z: i64) -> i64
    requires x >= 0 && x < VOX_DIM && y >= 0 && y < VOX_DIM && z >= 0 && z < VOX_DIM
    ensures result >= 0 && result < VOX_TOTAL
{
    return (z * VOX_DIM + y) * VOX_DIM + x;
}

fn clamp_density_milli(d: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if d < 0 { return 0; }
    if d > 1000 { return 1000; }
    return d;
}

fn clamp_temp_k(t: i64) -> i64
    ensures result >= 300 && result <= 4000
{
    if t < 300 { return 300; }
    if t > 4000 { return 4000; }
    return t;
}

fn beer_transmittance_bounded(cur_t: i64, absorb_milli: i64) -> i64
    requires cur_t >= 0 && cur_t <= 1000
    requires absorb_milli >= 0 && absorb_milli <= 1000
    ensures result >= 0 && result <= cur_t
{
    if absorb_milli >= cur_t { return 0; }
    return cur_t - absorb_milli;
}

fn clamp_scatter_g_pct(g: i64) -> i64
    ensures result >= -90 && result <= 90
{
    if g < -90 { return -90; }
    if g > 90 { return 90; }
    return g;
}

// Distance-adaptive raymarch step budget for heterogeneous volumes under 4K 120 FPS budget.
fn volumetric_ray_steps(dist_m: i64, max_steps: i64) -> i64
    requires max_steps >= 8 && max_steps <= 64
    ensures result >= 4 && result <= max_steps
{
    if dist_m < 15 { return max_steps; }
    if dist_m < 40 {
        let half = max_steps / 2;
        if half < 4 { return 4; }
        return half;
    }
    let quarter = max_steps / 4;
    if quarter < 4 { return 4; }
    return quarter;
}

struct HetVolumeSpec {
    center:    float3 = float3 { 0.0, 2.0, -2.5 },
    radius:    f32    = 0.0, // 0.0 = off
    density:   f32    = 1.2,
    fire_temp: f32    = 1.0,
    scatter_g: f32    = 0.45,
}

struct VoxelVolume {
    density: f32[512] = [0.0; 512],
    temp_k:  f32[512] = [300.0; 512],
    center:  float3   = float3 { 0.0, 2.0, -2.5 },
    radius:  f32      = 2.0,
}

fn inject_fire_emitter(v: VoxelVolume&, gx: i64, gy: i64, gz: i64, dens: f32, temp_k_in: f32) -> bool {
    if !valid_voxel_coord(gx) || !valid_voxel_coord(gy) || !valid_voxel_coord(gz) { return false; }
    let idx = voxel_linear_idx(gx, gy, gz);
    let dm = clamp_density_milli(round(dens * 1000.0) as i64);
    let tk = clamp_temp_k(round(temp_k_in) as i64);
    let df: f32 = dm;
    let tf: f32 = tk;
    v.density[idx] = df * 0.001;
    v.temp_k[idx] = tf;
    return true;
}

// Advect hot plume upward by buoyancy while cooling & dissipating density.
fn step_buoyancy_advect(v: VoxelVolume&, dt_in: f32) -> f32 {
    let dt = clamp(dt_in, 0.005, 0.1);
    var next_d: f32[512] = [0.0; 512];
    var next_t: f32[512] = [300.0; 512];
    var total_d: f32 = 0.0;
    for z in VOX_DIM {
        for y in VOX_DIM {
            for x in VOX_DIM {
                let dst = voxel_linear_idx(x, y, z);
                let src_y = max(0, y - 1);
                let src = voxel_linear_idx(x, src_y, z);
                let rise = clamp(dt * 3.5, 0.0, 0.85);
                let d_val = (v.density[dst] * (1.0 - rise) + v.density[src] * rise) * (1.0 - dt * 0.45);
                let t_raw = v.temp_k[dst] * (1.0 - rise) + v.temp_k[src] * rise;
                let t_val = max(300.0, 300.0 + (t_raw - 300.0) * (1.0 - dt * 0.8));
                next_d[dst] = clamp(d_val, 0.0, 1.0);
                next_t[dst] = clamp(t_val, 300.0, 4000.0);
                total_d += next_d[dst];
            }
        }
    }
    v.density = next_d;
    v.temp_k = next_t;
    return total_d;
}

// Approximate Planckian blackbody emission color for physical fire temperature [300K..4000K].
fn blackbody_rgb(temp_k: f32) -> float3 {
    let t = clamp((temp_k - 700.0) / 2300.0, 0.0, 1.0);
    if t <= 0.001 { return float3 { 0.0, 0.0, 0.0 }; }
    let r = clamp(t * 2.2, 0.0, 1.0) * 3.2;
    let g = clamp((t - 0.18) * 1.6, 0.0, 1.0) * 2.1;
    let b = clamp((t - 0.55) * 1.8, 0.0, 1.0) * 1.4;
    return float3 { r, g, b } * float3 { t, t, t };
}

// CPU reference Beer-Lambert raymarch through `VoxelVolume` returning (transmittance [0..1], emission_rgb).
fn march_ray_cpu(v: const VoxelVolume&, ro: float3, rd_in: float3, steps: i64) -> f32, float3 {
    let rd = normalize(rd_in);
    let oc = ro - v.center;
    let b = dot(oc, rd);
    let c = dot(oc, oc) - v.radius * v.radius;
    let disc = b * b - c;
    if disc <= 0.0 { return 1.0, float3 { 0.0, 0.0, 0.0 }; }
    let sq = sqrt(disc);
    let t0 = max(0.0, -b - sq);
    let t1 = -b + sq;
    if t1 <= t0 { return 1.0, float3 { 0.0, 0.0, 0.0 }; }

    let n = clamp(steps, 2, 32);
    let nf: f32 = n;
    let dt = (t1 - t0) / nf;
    var trans_m: i64 = 1000;
    var rad = float3 { 0.0, 0.0, 0.0 };
    let inv_diam = 1.0 / max(0.01, v.radius * 2.0);
    for i in n {
        let fi: f32 = i;
        let p = ro + rd * float3 { t0 + (fi + 0.5) * dt, t0 + (fi + 0.5) * dt, t0 + (fi + 0.5) * dt };
        let uvw = (p - v.center) * float3 { inv_diam, inv_diam, inv_diam } + float3 { 0.5, 0.5, 0.5 };
        let gx = clamp(floor(uvw.x * 8.0) as i64, 0, VOX_DIM - 1);
        let gy = clamp(floor(uvw.y * 8.0) as i64, 0, VOX_DIM - 1);
        let gz = clamp(floor(uvw.z * 8.0) as i64, 0, VOX_DIM - 1);
        let idx = voxel_linear_idx(gx, gy, gz);
        let dens = v.density[idx];
        let emit = blackbody_rgb(v.temp_k[idx]);
        let tf: f32 = trans_m;
        let tr = tf * 0.001;
        rad = rad + emit * float3 { tr * dt, tr * dt, tr * dt };
        let att_f = exp(-dens * dt * 2.2);
        let next_t_m = clamp(round(tr * att_f * 1000.0) as i64, 0, trans_m);
        let absorb_m = clamp(trans_m - next_t_m, 0, 1000);
        trans_m = beer_transmittance_bounded(trans_m, absorb_m);
        if trans_m <= 5 { break; }
    }
    let out_tf: f32 = trans_m;
    return out_tf * 0.001, rad;
}
