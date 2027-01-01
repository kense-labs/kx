// Pure-K UE5 Volumetric Lightmap — 3D L2 9-Band Spherical Harmonics (`SH9`) Irradiance Probe Grid (Wave 10 U4).
// 4x2x4 = 32 3D probes with analytical directional/ambient projection, Ramamoorthi-Hanrahan cosine-lobe
// irradiance reconstruction, and O(1) 3D trilinear probe interpolation for dynamic characters & props!
namespace irradiance_probe;

import std;
import vec;
import math;

let SH_BANDS: i64      = 9;
let PROBE_NX: i64      = 4;
let PROBE_NY: i64      = 2;
let PROBE_NZ: i64      = 4;
let MAX_PROBES: i64    = 32; // 4 * 2 * 4

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_sh_band(band: i64) -> bool
    ensures result == (band >= 0 && band < SH_BANDS)
{
    return band >= 0 && band < SH_BANDS;
}

fn valid_probe_coord(x: i64, y: i64, z: i64) -> bool
    ensures result == (x >= 0 && x < PROBE_NX && y >= 0 && y < PROBE_NY && z >= 0 && z < PROBE_NZ)
{
    return x >= 0 && x < PROBE_NX && y >= 0 && y < PROBE_NY && z >= 0 && z < PROBE_NZ;
}

fn probe_linear_idx(x: i64, y: i64, z: i64) -> i64
    requires x >= 0 && x < PROBE_NX && y >= 0 && y < PROBE_NY && z >= 0 && z < PROBE_NZ
    ensures result >= 0 && result < MAX_PROBES
{
    return (z * PROBE_NY + y) * PROBE_NX + x;
}

fn valid_probe_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_PROBES)
{
    return idx >= 0 && idx < MAX_PROBES;
}

fn clamp_sh_luma_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if pct < 0 { return 0; }
    if pct > 1000 { return 1000; }
    return pct;
}

// Per-frame SH9 volumetric lightmap probe relight budget during time-of-day updates.
fn probe_relight_budget(dirty_probes: i64, max_per_frame: i64) -> i64
    ensures result >= 0 && result <= MAX_PROBES
{
    if dirty_probes <= 0 || max_per_frame <= 0 { return 0; }
    let d = if dirty_probes > MAX_PROBES { MAX_PROBES } else { dirty_probes };
    let m = if max_per_frame > MAX_PROBES { MAX_PROBES } else { max_per_frame };
    if d <= m { return d; }
    return m;
}

// L2 9-coefficient RGB Spherical Harmonics Probe
struct Sh9Probe {
    r: f32[9] = [0.0; 9],
    g: f32[9] = [0.0; 9],
    b: f32[9] = [0.0; 9],
}

struct IrradianceGrid {
    probes:   Sh9Probe[32] = [Sh9Probe { .. }; 32],
    grid_min: float3       = float3 { -12.0, 0.5, -12.0 },
    grid_max: float3       = float3 {  12.0, 6.5,  12.0 },
    baked:    bool         = false,
}

fn clear_grid(g: IrradianceGrid&) {
    for i in MAX_PROBES { g.probes[i] = Sh9Probe { .. }; }
    g.baked = false;
}

// Evaluate real L2 Spherical Harmonic basis functions Y_0..Y_8 for unit direction `d`.
fn sh9_basis(d: float3, out_y: f32[9]&) {
    out_y[0] = 0.28209479;
    out_y[1] = 0.48860251 * d.y;
    out_y[2] = 0.48860251 * d.z;
    out_y[3] = 0.48860251 * d.x;
    out_y[4] = 1.09254843 * d.x * d.y;
    out_y[5] = 1.09254843 * d.y * d.z;
    out_y[6] = 0.31539157 * (3.0 * d.z * d.z - 1.0);
    out_y[7] = 1.09254843 * d.x * d.z;
    out_y[8] = 0.54627421 * (d.x * d.x - d.y * d.y);
}

// Project a directional or local light contribution `(dir, radiance)` into an SH9 probe.
fn sh9_add_directional(p: Sh9Probe&, dir_in: float3, radiance: float3) {
    let d = normalize(dir_in);
    var y: f32[9] = [0.0; 9];
    sh9_basis(d, y);
    for i in SH_BANDS {
        p.r[i] += radiance.x * y[i];
        p.g[i] += radiance.y * y[i];
        p.b[i] += radiance.z * y[i];
    }
}

// Project uniform hemisphere ambient sky/ground fill into L0 + L1 bands.
fn sh9_add_hemisphere_sky(p: Sh9Probe&, sky_col: float3, ground_col: float3) {
    sh9_add_directional(p, float3 { 0.0,  1.0, 0.0 }, sky_col * float3 { 1.5, 1.5, 1.5 });
    sh9_add_directional(p, float3 { 0.0, -1.0, 0.0 }, ground_col * float3 { 1.2, 1.2, 1.2 });
}

// Ramamoorthi-Hanrahan Cosine-Lobe Convolution Irradiance Reconstruction for surface normal `n`.
fn sh9_eval_irradiance(p: const Sh9Probe&, normal_in: float3) -> float3 {
    let n = normalize(normal_in);
    var y: f32[9] = [0.0; 9];
    sh9_basis(n, y);
    // Cosine convolution band weights: A0 = pi, A1 = 2*pi/3, A2 = pi/4 (normalized by 1/pi -> 1.0, 0.6667, 0.25)
    let w: f32[9] = [1.0, 0.6666667, 0.6666667, 0.6666667, 0.25, 0.25, 0.25, 0.25, 0.25];
    var rr: f32 = 0.0;
    var gg: f32 = 0.0;
    var bb: f32 = 0.0;
    for i in SH_BANDS {
        let wy = w[i] * y[i];
        rr += p.r[i] * wy;
        gg += p.g[i] * wy;
        bb += p.b[i] * wy;
    }
    return float3 { max(0.0, rr), max(0.0, gg), max(0.0, bb) };
}

fn grid_probe_pos(g: const IrradianceGrid&, x: i64, y: i64, z: i64) -> float3 {
    let fx: f32 = clamp(x, 0, PROBE_NX - 1);
    let fy: f32 = clamp(y, 0, PROBE_NY - 1);
    let fz: f32 = clamp(z, 0, PROBE_NZ - 1);
    let tx = fx / 3.0;
    let ty = fy / 1.0;
    let tz = fz / 3.0;
    return float3 {
        g.grid_min.x + (g.grid_max.x - g.grid_min.x) * tx,
        g.grid_min.y + (g.grid_max.y - g.grid_min.y) * ty,
        g.grid_min.z + (g.grid_max.z - g.grid_min.z) * tz,
    };
}

// 3D Trilinear Probe Interpolation across the 4x2x4 Volumetric Lightmap Grid!
fn sample_irradiance_grid(g: const IrradianceGrid&, world_pos: float3, normal: float3) -> float3 {
    let sx = max(0.01, g.grid_max.x - g.grid_min.x);
    let sy = max(0.01, g.grid_max.y - g.grid_min.y);
    let sz = max(0.01, g.grid_max.z - g.grid_min.z);
    let ux = clamp((world_pos.x - g.grid_min.x) / sx, 0.0, 1.0) * 3.0;
    let uy = clamp((world_pos.y - g.grid_min.y) / sy, 0.0, 1.0) * 1.0;
    let uz = clamp((world_pos.z - g.grid_min.z) / sz, 0.0, 1.0) * 3.0;

    let x0 = clamp(floor(ux) as i64, 0, PROBE_NX - 2);
    let y0 = clamp(floor(uy) as i64, 0, PROBE_NY - 2);
    let z0 = clamp(floor(uz) as i64, 0, PROBE_NZ - 2);
    let x0f: f32 = x0; let y0f: f32 = y0; let z0f: f32 = z0;
    let fx = clamp(ux - x0f, 0.0, 1.0);
    let fy = clamp(uy - y0f, 0.0, 1.0);
    let fz = clamp(uz - z0f, 0.0, 1.0);

    let c000 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0,     y0,     z0    )], normal);
    let c100 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0 + 1, y0,     z0    )], normal);
    let c010 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0,     y0 + 1, z0    )], normal);
    let c110 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0 + 1, y0 + 1, z0    )], normal);
    let c001 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0,     y0,     z0 + 1)], normal);
    let c101 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0 + 1, y0,     z0 + 1)], normal);
    let c011 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0,     y0 + 1, z0 + 1)], normal);
    let c111 = sh9_eval_irradiance(g.probes[probe_linear_idx(x0 + 1, y0 + 1, z0 + 1)], normal);

    let ox = 1.0 - fx; let oy = 1.0 - fy; let oz = 1.0 - fz;
    let c00 = c000 * float3 { ox, ox, ox } + c100 * float3 { fx, fx, fx };
    let c10 = c010 * float3 { ox, ox, ox } + c110 * float3 { fx, fx, fx };
    let c01 = c001 * float3 { ox, ox, ox } + c101 * float3 { fx, fx, fx };
    let c11 = c011 * float3 { ox, ox, ox } + c111 * float3 { fx, fx, fx };
    let c0  = c00  * float3 { oy, oy, oy } + c10  * float3 { fy, fy, fy };
    let c1  = c01  * float3 { oy, oy, oy } + c11  * float3 { fy, fy, fy };
    return c0 * float3 { oz, oz, oz } + c1 * float3 { fz, fz, fz };
}
