// Pure-K 3D Acoustic Ray-Tracing & Room Reverb Estimator (Project Acoustics / Sabine RT60, S4).
// 24 Fibonacci-sphere 3D acoustic rays + direct occlusion + Early Reflections + Sabine RT60.
namespace audio_acoustics;

import std;
import vec;
import math;

let ACOUSTIC_RAY_COUNT: i64 = 24;
let MAX_ACOUSTIC_BOXES: i64 = 256;
let MAX_REFL_TAPS: i64      = 8;
let MIN_RT60_MS: i64        = 50;
let MAX_RT60_MS: i64        = 6000;
let MIN_LPF_HZ: i64         = 400;
let MAX_LPF_HZ: i64         = 20000;
let MAX_ACOUSTIC_PROBES_FRAME: i64 = 64;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_acoustic_ray(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < ACOUSTIC_RAY_COUNT)
{
    return idx >= 0 && idx < ACOUSTIC_RAY_COUNT;
}

fn valid_acoustic_box(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_ACOUSTIC_BOXES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn clamp_absorption_pct(pct: i64) -> i64
    ensures result >= 2 && result <= 98
{
    if pct < 2 { return 2; }
    if pct > 98 { return 98; }
    return pct;
}

fn clamp_rt60_ms(ms: i64) -> i64
    ensures result >= MIN_RT60_MS && result <= MAX_RT60_MS
{
    if ms < MIN_RT60_MS { return MIN_RT60_MS; }
    if ms > MAX_RT60_MS { return MAX_RT60_MS; }
    return ms;
}

fn clamp_lpf_hz(hz: i64) -> i64
    ensures result >= MIN_LPF_HZ && result <= MAX_LPF_HZ
{
    if hz < MIN_LPF_HZ { return MIN_LPF_HZ; }
    if hz > MAX_LPF_HZ { return MAX_LPF_HZ; }
    return hz;
}

fn valid_refl_tap(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_REFL_TAPS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Per-frame 3D acoustic ray-trace probe budget across active emitters.
fn acoustic_probe_budget(active_sources: i64, max_probes: i64) -> i64
    ensures result >= 0 && result <= MAX_ACOUSTIC_PROBES_FRAME
{
    if active_sources <= 0 || max_probes <= 0 { return 0; }
    let s = if active_sources > MAX_ACOUSTIC_PROBES_FRAME { MAX_ACOUSTIC_PROBES_FRAME } else { active_sources };
    let m = if max_probes > MAX_ACOUSTIC_PROBES_FRAME { MAX_ACOUSTIC_PROBES_FRAME } else { max_probes };
    if s <= m { return s; }
    return m;
}

struct AcousticBox {
    bmin:       float3 = float3 { 0.0, 0.0, 0.0 },
    bmax:       float3 = float3 { 0.0, 0.0, 0.0 },
    absorption: f32    = 0.25, // 0.02 = hard concrete/marble, 0.85 = heavy drapes/foliage
}

struct ReflTap {
    delay_ms:   f32 = 0.0,
    gain:       f32 = 0.0,
    distance_m: f32 = 0.0,
}

struct AcousticProbeResult {
    occluded_walls:   i64        = 0,
    direct_gain:      f32        = 1.0,
    lpf_cutoff_hz:    f32        = 20000.0,
    hit_rays:         i64        = 0,
    enclosure_ratio:  f32        = 0.0,
    mean_free_path_m: f32        = 0.0,
    room_volume_m3:   f32        = 0.0,
    rt60_sec:         f32        = 0.05,
    early_refl_ms:    f32        = 0.0,
    early_refl_gain:  f32        = 0.0,
    tap_count:        i64        = 0,
    taps:             ReflTap[8] = [ReflTap { .. }; 8],
}

fn ray_aabb_hit(ro: float3, rd: float3, bmin: float3, bmax: float3, max_t: f32) -> bool, f32 {
    let inv_x = if abs(rd.x) > 1.0e-6 { 1.0 / rd.x } else { 1.0e6 };
    let inv_y = if abs(rd.y) > 1.0e-6 { 1.0 / rd.y } else { 1.0e6 };
    let inv_z = if abs(rd.z) > 1.0e-6 { 1.0 / rd.z } else { 1.0e6 };
    let tx1 = (bmin.x - ro.x) * inv_x;
    let tx2 = (bmax.x - ro.x) * inv_x;
    var tmin = min(tx1, tx2);
    var tmax = max(tx1, tx2);
    let ty1 = (bmin.y - ro.y) * inv_y;
    let ty2 = (bmax.y - ro.y) * inv_y;
    tmin = max(tmin, min(ty1, ty2));
    tmax = min(tmax, max(ty1, ty2));
    let tz1 = (bmin.z - ro.z) * inv_z;
    let tz2 = (bmax.z - ro.z) * inv_z;
    tmin = max(tmin, min(tz1, tz2));
    tmax = min(tmax, max(tz1, tz2));
    if tmax >= max(0.01, tmin) && tmin < max_t {
        let th = if tmin > 0.01 { tmin } else { tmax };
        if th > 0.01 && th < max_t { return true, th; }
    }
    return false, max_t;
}

// Deterministic Fibonacci-sphere unit ray direction for ray index 0..23
fn fibonacci_ray_dir(idx: i64) -> float3 {
    let fi: f32 = idx;
    let n: f32  = ACOUSTIC_RAY_COUNT;
    let y  = 1.0 - (2.0 * (fi + 0.5)) / n;
    let r  = sqrt(max(0.0, 1.0 - y * y));
    let phi = fi * 2.39996323; // golden angle in radians
    return normalize(float3 { cos(phi) * r, y, sin(phi) * r });
}

fn trace_acoustics(boxes: const AcousticBox[:], listener: float3, source: float3,
                   max_dist: f32 = 40.0) -> AcousticProbeResult {
    var res = AcousticProbeResult { .. };
    let bcount = min(boxes.len, MAX_ACOUSTIC_BOXES);

    // 1. Direct path occlusion & low-pass cutoff (source -> listener)
    let to_src = source - listener;
    let src_dist = length(to_src);
    var walls: i64 = 0;
    var wall_abs_sum: f32 = 0.0;
    if src_dist > 0.05 {
        let dir = to_src / src_dist;
        for bi in bcount {
            if !valid_acoustic_box(bi, bcount) { continue; }
            let hit, _ = ray_aabb_hit(listener, dir, boxes[bi].bmin, boxes[bi].bmax, src_dist - 0.02);
            if hit {
                walls += 1;
                wall_abs_sum += clamp(boxes[bi].absorption, 0.05, 0.95);
            }
        }
    }
    res.occluded_walls = walls;
    var atten_wall: f32 = 1.0;
    var lpf_scale: f32 = 1.0;
    for _ in walls {
        atten_wall *= 0.45;
        lpf_scale *= 0.38;
    }
    let dist_atten = 1.0 / (1.0 + src_dist * src_dist * 0.015);
    res.direct_gain = clamp(atten_wall * dist_atten, 0.0, 1.0);
    let raw_lpf = round(20000.0 * lpf_scale - wall_abs_sum * 1200.0) as i64;
    res.lpf_cutoff_hz = clamp_lpf_hz(raw_lpf);

    // 2. 24-Ray 3D Hemisphere/Sphere Early Reflections & Sabine RT60 Estimation
    var hit_cnt: i64 = 0;
    var dist_sum: f32 = 0.0;
    var abs_sum: f32 = 0.0;
    var refl_gain_sum: f32 = 0.0;
    var refl_ms_sum: f32 = 0.0;

    for ri in ACOUSTIC_RAY_COUNT {
        if !valid_acoustic_ray(ri) { continue; }
        let rd = fibonacci_ray_dir(ri);
        var best_t = max_dist;
        var best_abs: f32 = 0.25;
        var hit_any = false;
        for bi in bcount {
            if !valid_acoustic_box(bi, bcount) { continue; }
            let h, td = ray_aabb_hit(listener, rd, boxes[bi].bmin, boxes[bi].bmax, best_t);
            if h {
                best_t = td;
                best_abs = clamp(boxes[bi].absorption, 0.02, 0.98);
                hit_any = true;
            }
        }
        if hit_any {
            hit_cnt += 1;
            dist_sum += best_t;
            abs_sum += best_abs;
            // Round-trip early reflection delay (speed of sound = 343 m/s)
            let d_ms = (2.0 * best_t / 343.0) * 1000.0;
            let refl_g = (1.0 - best_abs) / (1.0 + best_t * 0.35);
            refl_gain_sum += refl_g;
            refl_ms_sum += d_ms;

            // Keep up to MAX_REFL_TAPS earliest reflections (insertion sort by delay_ms)
            let tap = ReflTap { delay_ms: d_ms, gain: refl_g, distance_m: best_t };
            if res.tap_count < MAX_REFL_TAPS {
                res.taps[res.tap_count] = tap;
                res.tap_count += 1;
            } else {
                var worst_i: i64 = 0;
                for ti in 1..MAX_REFL_TAPS {
                    if res.taps[ti].delay_ms > res.taps[worst_i].delay_ms { worst_i = ti; }
                }
                if tap.delay_ms < res.taps[worst_i].delay_ms {
                    res.taps[worst_i] = tap;
                }
            }
        }
    }

    res.hit_rays = hit_cnt;
    let hit_f: f32 = hit_cnt;
    let ray_f: f32 = ACOUSTIC_RAY_COUNT;
    res.enclosure_ratio = hit_f / ray_f;
    if hit_cnt > 0 {
        let r_mean = dist_sum / hit_f;
        let alpha_pct = clamp_absorption_pct(round((abs_sum / hit_f) * 100.0) as i64);
        let alpha_f: f32 = alpha_pct;
        let mean_alpha = alpha_f * 0.01;
        res.mean_free_path_m = r_mean;
        // Equivalent enclosed spherical volume V = 4/3 * pi * r^3, surface S = 4 * pi * r^2
        let vol = 4.1887902 * r_mean * r_mean * r_mean;
        let area = 12.5663706 * r_mean * r_mean;
        res.room_volume_m3 = vol * res.enclosure_ratio;
        // Sabine RT60 = 0.161 * V / (S * alpha) weighted by enclosure factor
        let raw_rt60_s = (0.161 * vol / max(0.25, area * mean_alpha)) * (0.25 + 0.75 * res.enclosure_ratio);
        let rt60_ms: f32 = clamp_rt60_ms(round(raw_rt60_s * 1000.0) as i64);
        res.rt60_sec = rt60_ms * 0.001;
        res.early_refl_ms = refl_ms_sum / hit_f;
        res.early_refl_gain = clamp(refl_gain_sum / ray_f, 0.0, 1.0);
    } else {
        let min_ms: f32 = MIN_RT60_MS;
        res.rt60_sec = min_ms * 0.001;
    }
    return res;
}
