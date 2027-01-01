// Spatial Post-Process Volume Priority Blending & Filmic Color Grading (UE5 PostProcessVolume Parity — Wave 13 Y1).
namespace post_volume;

import std;
import math;
import vec;

const MAX_POST_VOLUMES: i64 = 16;

fn valid_volume_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_POST_VOLUMES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn clamp_temp_pct(t: i64) -> i64
    ensures result >= -100 && result <= 100
{
    if t < -100 { return -100; }
    if t > 100 { return 100; }
    return t;
}

fn clamp_tint_pct(t: i64) -> i64
    ensures result >= -100 && result <= 100
{
    if t < -100 { return -100; }
    if t > 100 { return 100; }
    return t;
}

fn clamp_sat_pct(s: i64) -> i64
    ensures result >= 0 && result <= 200
{
    if s < 0 { return 0; }
    if s > 200 { return 200; }
    return s;
}

fn clamp_contrast_pct(c: i64) -> i64
    ensures result >= 50 && result <= 200
{
    if c < 50 { return 50; }
    if c > 200 { return 200; }
    return c;
}

fn clamp_blend_milli(w: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if w < 0 { return 0; }
    if w > 1000 { return 1000; }
    return w;
}

// Per-frame spatial post-process volume blend evaluation cap.
fn post_volume_blend_budget(active_vols: i64, max_blends: i64) -> i64
    ensures result >= 0 && result <= MAX_POST_VOLUMES
{
    if active_vols <= 0 || max_blends <= 0 { return 0; }
    let a = if active_vols > MAX_POST_VOLUMES { MAX_POST_VOLUMES } else { active_vols };
    let m = if max_blends > MAX_POST_VOLUMES { MAX_POST_VOLUMES } else { max_blends };
    if a <= m { return a; }
    return m;
}

struct ColorGradeParams {
    enabled:          bool   = false,
    temperature:      f32    = 0.0, // -1.0 (cool) .. +1.0 (warm)
    tint:             f32    = 0.0, // -1.0 (green) .. +1.0 (magenta)
    saturation:       f32    = 1.0, //  0.0 (mono) .. 2.0 (vivid)
    contrast:         f32    = 1.0, //  0.5 .. 2.0 around 0.18 mid-gray pivot
    gain_rgb:         float3 = float3 { 1.0, 1.0, 1.0 },
    lens_flare_boost: f32    = 0.0,
}

struct PostVolume {
    enabled:      bool             = true,
    unbound:      bool             = false,
    priority:     i64              = 0,
    box_min:      float3           = float3 { -10.0, -10.0, -10.0 },
    box_max:      float3           = float3 {  10.0,  10.0,  10.0 },
    blend_radius: f32              = 2.0,
    blend_weight: f32              = 1.0,
    grade:        ColorGradeParams = ColorGradeParams { enabled: true, .. },
}

struct VolumeStack {
    volumes: PostVolume[16] = [PostVolume { .. }; 16],
    count:   i64            = 0,
}

fn add_volume(st: VolumeStack&, vol: PostVolume) -> i64 {
    if st.count >= MAX_POST_VOLUMES { return -1; }
    let idx = st.count;
    st.volumes[idx] = vol;
    st.count += 1;
    return idx;
}

// Compute smooth spatial blend weight [0..1] for camera position relative to a PostVolume AABB + blend_radius.
fn eval_volume_weight(v: const PostVolume&, cam_pos: float3) -> f32 {
    if !v.enabled || v.blend_weight <= 0.0 { return 0.0; }
    let bw_m = clamp_blend_milli(round(v.blend_weight * 1000.0) as i64);
    let bw: f32 = bw_m;
    let max_w = bw * 0.001;
    if v.unbound { return max_w; }

    let dx = max(0.0, max(v.box_min.x - cam_pos.x, cam_pos.x - v.box_max.x));
    let dy = max(0.0, max(v.box_min.y - cam_pos.y, cam_pos.y - v.box_max.y));
    let dz = max(0.0, max(v.box_min.z - cam_pos.z, cam_pos.z - v.box_max.z));
    let dist = sqrt(dx * dx + dy * dy + dz * dz);
    if dist <= 0.0001 { return max_w; }
    let br = max(0.001, v.blend_radius);
    if dist >= br { return 0.0; }
    let t = clamp(1.0 - dist / br, 0.0, 1.0);
    // Smoothstep S-curve for artifact-free camera transitions across volume boundaries
    return max_w * (t * t * (3.0 - 2.0 * t));
}

// Blend all active volumes sorted by ascending priority (higher priority overrides lower priority).
fn blend_volumes(st: const VolumeStack&, cam_pos: float3, out_grade: ColorGradeParams&) -> i64 {
    out_grade = ColorGradeParams { .. };
    let n = min(st.count, MAX_POST_VOLUMES);
    if n <= 0 { return 0; }

    var order: i64[16] = [0; 16];
    for i in n { order[i] = i; }
    // Deterministic insertion sort by ascending priority
    var i: i64 = 1;
    while i < n {
        let key = order[i];
        var j = i - 1;
        while j >= 0 && st.volumes[order[j]].priority > st.volumes[key].priority {
            order[j + 1] = order[j];
            j -= 1;
        }
        order[j + 1] = key;
        i += 1;
    }

    var active_cnt: i64 = 0;
    for k in n {
        let idx = order[k];
        if !valid_volume_idx(idx, n) { continue; }
        let w = eval_volume_weight(st.volumes[idx], cam_pos);
        if w <= 0.0001 { continue; }
        let g = st.volumes[idx].grade;
        let iw = 1.0 - w;
        out_grade.enabled = out_grade.enabled || g.enabled;
        out_grade.temperature = out_grade.temperature * iw + g.temperature * w;
        out_grade.tint = out_grade.tint * iw + g.tint * w;
        out_grade.saturation = out_grade.saturation * iw + g.saturation * w;
        out_grade.contrast = out_grade.contrast * iw + g.contrast * w;
        out_grade.gain_rgb = out_grade.gain_rgb * float3 { iw, iw, iw } + g.gain_rgb * float3 { w, w, w };
        out_grade.lens_flare_boost = out_grade.lens_flare_boost * iw + g.lens_flare_boost * w;
        active_cnt += 1;
    }

    if active_cnt > 0 {
        let tp: f32 = clamp_temp_pct(round(out_grade.temperature * 100.0) as i64);
        let tn: f32 = clamp_tint_pct(round(out_grade.tint * 100.0) as i64);
        let sa: f32 = clamp_sat_pct(round(out_grade.saturation * 100.0) as i64);
        let ct: f32 = clamp_contrast_pct(round(out_grade.contrast * 100.0) as i64);
        out_grade.temperature = tp * 0.01;
        out_grade.tint = tn * 0.01;
        out_grade.saturation = sa * 0.01;
        out_grade.contrast = ct * 0.01;
    }
    return active_cnt;
}
