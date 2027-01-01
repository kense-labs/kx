// Pure-K UE5-Class Procedural Content Generation (PCG) Graph Framework (KRun-safe, Deterministic).
// Executes composable open-world biome scatter DAGs:
//   SurfaceSampler -> DensityNoise -> SlopeAltitudeFilter -> SplineExclude -> SelfPrune -> TransformJitter
// Guarantees zero self-overlapping bounds, road/river spline exclusion, and deterministic seed reproducibility.
namespace pcg_graph;

import std;
import vec;
import math;

let MAX_PCG_POINTS:  i64 = 2048;
let MAX_PCG_SPLINES: i64 = 64;

// Formal PCG point index bounds guard (native K SMT target).
fn valid_pcg_point_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 2048
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal PCG surface sampling grid bounds proof: 45*45 = 2025 <= 2048 strictly in LIA (native K SMT target).
fn valid_pcg_grid(nx: i64, nz: i64) -> bool
    ensures result == (nx > 0 && nx <= 45 && nz > 0 && nz <= 45)
{
    return nx > 0 && nx <= 45 && nz > 0 && nz <= 45;
}

// Formal PCG spline index guard (native K SMT target).
fn valid_pcg_spline_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 64
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal PCG biome ID guard (0..15) (native K SMT target).
fn valid_biome_id(id: i64) -> bool
    ensures result == (id >= 0 && id < 16)
{
    return id >= 0 && id < 16;
}

// Formal PCG self-pruning radius bounds guard in millimeters [50mm .. 50000mm] (native K SMT target).
fn valid_prune_radius_mm(r_mm: i64) -> bool
    ensures result == (r_mm >= 50 && r_mm <= 50000)
{
    return r_mm >= 50 && r_mm <= 50000;
}

// Formal altitude band filter predicate in centimeters (native K SMT target).
fn passes_altitude_cm(y_cm: i64, min_cm: i64, max_cm: i64) -> bool
    requires min_cm <= max_cm
    ensures result == (y_cm >= min_cm && y_cm <= max_cm)
{
    return y_cm >= min_cm && y_cm <= max_cm;
}

// Formal self-pruning non-overlap predicate (squared distance >= squared combined radius) (native K SMT target).
fn self_prune_disjoint_sq(dist_sq_cm: i64, min_dist_sq_cm: i64) -> bool
    requires dist_sq_cm >= 0 && min_dist_sq_cm >= 0
    ensures result == (dist_sq_cm >= min_dist_sq_cm)
{
    return dist_sq_cm >= min_dist_sq_cm;
}

// Formal PCG cell jitter percentage guard [0..48%] so points stay inside cell bounds (native K SMT target).
fn valid_pcg_jitter_pct(pct: i64) -> bool
    ensures result == (pct >= 0 && pct <= 48)
{
    return pct >= 0 && pct <= 48;
}

// Per-frame PCG instance spawn budget clamp (prevents open-world tile streaming spikes).
fn clamp_pcg_spawn_budget(candidate_pts: i64, max_per_frame: i64) -> i64
    ensures result >= 0 && result <= MAX_PCG_POINTS
{
    if candidate_pts <= 0 || max_per_frame <= 0 { return 0; }
    let c = if candidate_pts > MAX_PCG_POINTS { MAX_PCG_POINTS } else { candidate_pts };
    let m = if max_per_frame > MAX_PCG_POINTS { MAX_PCG_POINTS } else { max_per_frame };
    if c <= m { return c; }
    return m;
}

struct Point {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    normal:   float3 = float3 { 0.0, 1.0, 0.0 },
    scale:    f32    = 1.0,
    yaw:      f32    = 0.0,
    density:  f32    = 1.0,
    bounds_r: f32    = 0.5,
    biome_id: i32    = 0,
    alive:    bool   = true,
}

struct SplineSeg {
    a:          float3 = float3 { 0.0, 0.0, 0.0 },
    b:          float3 = float3 { 0.0, 0.0, 10.0 },
    half_width: f32    = 3.0,
}

struct GraphSpec {
    area_min:      float2 = float2 { -24.0, -24.0 },
    area_max:      float2 = float2 {  24.0,  24.0 },
    cell_spacing:  f32    = 2.0,
    seed:          u32    = 1337,
    noise_freq:    f32    = 0.08,
    noise_thresh:  f32    = 0.30,
    min_altitude:  f32    = -2.0,
    max_altitude:  f32    = 40.0,
    max_slope_cos: f32    = 0.65,  // Keep points with normal.y >= max_slope_cos
    prune_radius:  f32    = 1.1,   // Minimum center-to-center spacing (zero overlapping bounds!)
    scale_min:     f32    = 0.75,
    scale_max:     f32    = 1.35,
    jitter_ratio:  f32    = 0.42,
    hill_amp:      f32    = 0.0,
    hill_freq:     f32    = 0.08,
    biome_id:      i32    = 0,
}

fn hash_u32(x_in: u32) -> u32 {
    var x = x_in ^ 2747636419;
    x *= 2654435769;
    x ^= x >> 16;
    x *= 2654435769;
    x ^= x >> 16;
    return x;
}

fn hash01(seed: u32) -> f32 {
    return ((hash_u32(seed) >> 8) & 16777215) as f32 / 16777216.0;
}

fn value_noise_2d(x: f32, z: f32, seed: u32) -> f32 {
    let ix = floor(x) as i64;
    let iz = floor(z) as i64;
    let fx = x - floor(x);
    let fz = z - floor(z);
    let ux = fx * fx * (3.0 - 2.0 * fx);
    let uz = fz * fz * (3.0 - 2.0 * fz);
    let ux0 = (ix & 0x7FFFFFFF) as u32;
    let ux1 = ((ix + 1) & 0x7FFFFFFF) as u32;
    let uz0 = (iz & 0x7FFFFFFF) as u32;
    let uz1 = ((iz + 1) & 0x7FFFFFFF) as u32;
    let a = hash01(seed ^ (ux0 * 374761393) ^ (uz0 * 668265263));
    let b = hash01(seed ^ (ux1 * 374761393) ^ (uz0 * 668265263));
    let c = hash01(seed ^ (ux0 * 374761393) ^ (uz1 * 668265263));
    let d = hash01(seed ^ (ux1 * 374761393) ^ (uz1 * 668265263));
    let m0 = a + (b - a) * ux;
    let m1 = c + (d - c) * ux;
    return m0 + (m1 - m0) * uz;
}

fn dist_sq_point_seg_xz(p: float3, a: float3, b: float3) -> f32 {
    let vx = b.x - a.x;
    let vz = b.z - a.z;
    let l2 = vx * vx + vz * vz;
    let t: f32 = if l2 > 0.0001 {
        clamp(((p.x - a.x) * vx + (p.z - a.z) * vz) / l2, 0.0, 1.0)
    } else {
        0.0
    };
    let dx = p.x - (a.x + vx * t);
    let dz = p.z - (a.z + vz * t);
    return dx * dx + dz * dz;
}

fn eval_surface_y_normal(x: f32, z: f32, amp: f32, freq: f32) -> f32, float3 {
    if amp <= 0.001 { return 0.0, float3 { 0.0, 1.0, 0.0 }; }
    let y = sin(x * freq) * cos(z * freq) * amp;
    let dx = cos(x * freq) * cos(z * freq) * amp * freq;
    let dz = -sin(x * freq) * sin(z * freq) * amp * freq;
    return y, normalize(float3 { -dx, 1.0, -dz });
}

// Execute full deterministic UE5 PCG DAG:
//   SurfaceSampler -> DensityNoise -> Slope/Altitude Filter -> Spline Exclude -> Greedy Density Self-Prune!
fn execute(spec: GraphSpec, splines: const SplineSeg[:], out_pts: Point[>..]&) -> i64 {
    out_pts.clear();
    let sp = max(0.35, spec.cell_spacing);
    let span_x = max(sp, spec.area_max.x - spec.area_min.x);
    let span_z = max(sp, spec.area_max.y - spec.area_min.y);
    let nx = clamp(floor(span_x / sp) as i64, 1, 45);
    let nz = clamp(floor(span_z / sp) as i64, 1, 45);
    if !valid_pcg_grid(nx, nz) { return 0; }

    let r_prune = max(0.10, spec.prune_radius);
    let jit = clamp(spec.jitter_ratio, 0.0, 0.48) * sp;
    let smin = max(0.1, spec.scale_min);
    let smax = max(smin, spec.scale_max);
    let min_cm = floor(spec.min_altitude * 100.0) as i64;
    let max_cm = max(min_cm, floor(spec.max_altitude * 100.0) as i64);

    // Stage 1-4: Surface Sampler + Density Noise + Slope/Altitude Filter + Spline Road/River Exclusion
    var cands: Point[>..] = [];
    for iz in nz {
        for ix in nx {
            if cands.len >= MAX_PCG_POINTS { break; }
            let h = hash_u32(spec.seed ^ ((ix as u32) * 73856093) ^ ((iz as u32) * 19349663));
            let jx = (hash01(h + 1) * 2.0 - 1.0) * jit;
            let jz = (hash01(h + 2) * 2.0 - 1.0) * jit;
            let px = spec.area_min.x + (ix + 0.5) * sp + jx;
            let pz = spec.area_min.y + (iz + 0.5) * sp + jz;

            let dens = value_noise_2d(px * spec.noise_freq, pz * spec.noise_freq, spec.seed + 97);
            if dens < spec.noise_thresh { continue; }

            let py, nrm = eval_surface_y_normal(px, pz, spec.hill_amp, spec.hill_freq);
            let y_cm = floor(py * 100.0) as i64;
            if !passes_altitude_cm(y_cm, min_cm, max_cm) { continue; }
            if nrm.y < spec.max_slope_cos { continue; }

            let pos = float3 { px, py, pz };
            var blocked = false;
            for si in min(splines.len, MAX_PCG_SPLINES) {
                let sg = splines[si];
                let hw = max(0.1, sg.half_width) + r_prune * 0.5;
                if dist_sq_point_seg_xz(pos, sg.a, sg.b) < hw * hw {
                    blocked = true;
                    break;
                }
            }
            if blocked { continue; }

            let sc = smin + hash01(h + 3) * (smax - smin);
            let yaw = hash01(h + 4) * 6.2831853;
            cands.push(Point {
                pos: pos, normal: nrm, scale: sc, yaw: yaw,
                density: dens, bounds_r: r_prune * 0.5 * (0.65 + 0.35 * sc),
                biome_id: spec.biome_id, alive: true,
            });
        }
    }

    // Stage 5: True Greedy Density-Priority Self-Pruning (matches PcgGraphDeterminism.tla 1-to-1!)
    // Repeatedly selects highest-density remaining candidate, accepts it, and prunes overlapping neighbors.
    let nc = cands.len;
    var accepted: bool[>..] = [];
    accepted.resize(nc, false);
    for _step in nc {
        var best_i: i64 = -1;
        var best_d: f32 = -1.0;
        for i in nc {
            if !cands[i].alive || accepted[i] { continue; }
            if best_i < 0 || cands[i].density > best_d {
                best_i = i;
                best_d = cands[i].density;
            }
        }
        if best_i < 0 { break; }
        accepted[best_i] = true;
        let pi = cands[best_i];
        out_pts.push(pi);
        for j in nc {
            if j == best_i || !cands[j].alive || accepted[j] { continue; }
            let pj = cands[j];
            let dx = pi.pos.x - pj.pos.x;
            let dz = pi.pos.z - pj.pos.z;
            let min_r = max(r_prune, pi.bounds_r + pj.bounds_r);
            if dx * dx + dz * dz < min_r * min_r {
                cands[j].alive = false;
            }
        }
    }
    return out_pts.len;
}
