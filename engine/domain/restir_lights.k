// UE5.5 MegaLights / ReSTIR DI Weighted Reservoir Importance Sampling for 512+ Dynamic Lights (Wave 15 AA2).
namespace restir_lights;

import std;
import math;
import vec;

const MAX_POOL_LIGHTS: i64 = 512;
const MAX_CANDIDATES:  i64 = 64;
const MAX_HIST_M:      i64 = 32;

fn valid_light_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_POOL_LIGHTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn clamp_candidate_m(k: i64) -> i64
    ensures result >= 1 && result <= MAX_CANDIDATES
{
    if k < 1 { return 1; }
    if k > MAX_CANDIDATES { return MAX_CANDIDATES; }
    return k;
}

fn reservoir_m_monotone(prev_m: i64, add_m: i64) -> i64
    requires prev_m >= 0 && prev_m <= 10000 && add_m >= 0 && add_m <= 10000
    ensures result >= prev_m
{
    return prev_m + add_m;
}

fn clamp_weight_cap(w_milli: i64, cap_milli: i64) -> i64
    requires cap_milli >= 1 && cap_milli <= 1000000
    ensures result >= 0 && result <= cap_milli
{
    if w_milli < 0 { return 0; }
    if w_milli > cap_milli { return cap_milli; }
    return w_milli;
}

fn reservoir_valid_selection(selected: i64, m: i64, light_count: i64) -> bool
    requires m >= 0 && light_count >= 0 && light_count <= MAX_POOL_LIGHTS
    ensures result == ((m == 0 && selected == -1) || (m > 0 && selected >= 0 && selected < light_count))
{
    if m == 0 { return selected == -1; }
    return selected >= 0 && selected < light_count;
}

fn temporal_m_clamped(hist_m: i64) -> i64
    requires hist_m >= 0
    ensures result >= 0 && result <= MAX_HIST_M
{
    if hist_m > MAX_HIST_M { return MAX_HIST_M; }
    return hist_m;
}

struct PointLight {
    pos:       float3 = float3 { 0.0, 2.0, 0.0 },
    color:     float3 = float3 { 1.0, 0.9, 0.8 },
    intensity: f32    = 10.0,
    radius:    f32    = 12.0,
}

struct LightPool {
    lights: PointLight[512] = [PointLight { .. }; 512],
    count:  i64             = 0,
}

struct Reservoir {
    selected:   i64 = -1,
    weight_sum: f32 = 0.0,
    target_pdf: f32 = 0.0,
    m:          i64 = 0,
    unbiased_w: f32 = 0.0,
}

fn add_light(pool: LightPool&, lt: PointLight) -> i64 {
    if pool.count >= MAX_POOL_LIGHTS { return -1; }
    let idx = pool.count;
    pool.lights[idx] = lt;
    pool.count += 1;
    return idx;
}

fn rng_u01(seed: u32&) -> f32 {
    var x = seed ^ 0x9E3779B9;
    x = (x ^ (x >> 16)) * 2246822519;
    x = (x ^ (x >> 13)) * 3266489917;
    seed = x ^ (x >> 16);
    let m: u32 = seed & 65535;
    let mf: f32 = m;
    return mf / 65536.0;
}

// Target shading luminance contribution p_hat(x, light) for Lambertian + smooth radius falloff.
fn eval_target_pdf(lt: const PointLight&, surf_pos: float3, surf_n: float3) -> f32 {
    let to_l = lt.pos - surf_pos;
    let d2 = dot(to_l, to_l);
    let r2 = max(0.01, lt.radius * lt.radius);
    if d2 >= r2 { return 0.0; }
    let d = sqrt(max(1.0e-4, d2));
    let ldir = to_l / float3 { d, d, d };
    let ndl = max(0.0, dot(surf_n, ldir));
    if ndl <= 0.0 { return 0.0; }
    let att = (1.0 - d2 / r2) * (1.0 - d2 / r2) / (1.0 + d2);
    let lum = (lt.color.x * 0.2126 + lt.color.y * 0.7152 + lt.color.z * 0.0722) * max(0.0, lt.intensity);
    return lum * ndl * att;
}

fn update_reservoir(r: Reservoir&, cand_idx: i64, weight: f32, p_hat: f32, seed: u32&) {
    let w = max(0.0, weight);
    r.weight_sum += w;
    r.m = reservoir_m_monotone(min(r.m, 10000), 1);
    if r.weight_sum > 0.0 && (r.selected < 0 || rng_u01(seed) * r.weight_sum < w) {
        r.selected = cand_idx;
        r.target_pdf = p_hat;
    }
}

fn finalize_reservoir_weight(r: Reservoir&, weight_cap: f32 = 16.0) -> f32 {
    if r.m <= 0 || r.selected < 0 || r.target_pdf <= 1.0e-6 {
        r.unbiased_w = 0.0;
        return 0.0;
    }
    let mf: f32 = r.m;
    let raw_w = (r.weight_sum / mf) / r.target_pdf;
    let cap_m = clamp(round(weight_cap * 1000.0) as i64, 1, 1000000);
    let wm = clamp_weight_cap(round(clamp(raw_w, 0.0, 900.0) * 1000.0) as i64, cap_m);
    let wf: f32 = wm;
    r.unbiased_w = wf * 0.001;
    return r.unbiased_w;
}

// O(K) Weighted Reservoir Sampling over `pool` (e.g. K=16 candidates across 512 lights).
fn sample_candidates_wrs(pool: const LightPool&, surf_pos: float3, surf_n: float3,
                         k_in: i64, seed: u32&, out_r: Reservoir&) -> bool {
    out_r = Reservoir { .. };
    let lc = min(pool.count, MAX_POOL_LIGHTS);
    if lc <= 0 { return false; }
    let k = clamp_candidate_m(k_in);
    let inv_p: f32 = lc;
    for _ in k {
        let u = rng_u01(seed);
        let idx = clamp(floor(u * inv_p) as i64, 0, lc - 1);
        if !valid_light_idx(idx, lc) { continue; }
        let p_hat = eval_target_pdf(pool.lights[idx], surf_pos, surf_n);
        update_reservoir(out_r, idx, p_hat * inv_p, p_hat, seed);
    }
    let _ = finalize_reservoir_weight(out_r, 16.0);
    return reservoir_valid_selection(out_r.selected, out_r.m, lc);
}

// Spatiotemporal ReSTIR Reservoir Reuse (merges `src` into `dst` with clamped history M).
fn merge_reservoirs(pool: const LightPool&, dst: Reservoir&, src: const Reservoir&,
                    surf_pos: float3, surf_n: float3, seed: u32&) -> bool {
    let lc = min(pool.count, MAX_POOL_LIGHTS);
    if lc <= 0 || src.m <= 0 || !valid_light_idx(src.selected, lc) { return false; }
    let m_clamped = temporal_m_clamped(src.m);
    let m_f: f32 = m_clamped;
    let p_hat = eval_target_pdf(pool.lights[src.selected], surf_pos, surf_n);
    let w = p_hat * max(0.0, src.unbiased_w) * m_f;
    dst.weight_sum += w;
    dst.m = temporal_m_clamped(reservoir_m_monotone(min(dst.m, 10000), m_clamped));
    if dst.weight_sum > 0.0 && (dst.selected < 0 || rng_u01(seed) * dst.weight_sum < w) {
        dst.selected = src.selected;
        dst.target_pdf = p_hat;
    }
    let _ = finalize_reservoir_weight(dst, 16.0);
    return reservoir_valid_selection(dst.selected, dst.m, lc);
}

// --- Temporal Disocclusion & Moving-Light Reservoir Invalidation ---

fn valid_reservoir_m(m: i64) -> bool
    ensures result == (m >= 0 && m <= MAX_HIST_M)
{
    return m >= 0 && m <= MAX_HIST_M;
}

// Reset temporal reservoir when a pixel is disoccluded or its light moved,
// preventing multi-light GI/DI ghosting and firefly divergence.
fn invalidate_temporal_reservoir(r: Reservoir&, disoccluded: bool, light_moved: bool) -> bool {
    if !disoccluded && !light_moved { return false; }
    r.selected = -1;
    r.weight_sum = 0.0;
    r.target_pdf = 0.0;
    r.m = 0;
    r.unbiased_w = 0.0;
    return true;
}
