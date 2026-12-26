// Pure-K Frostbite-style HDR Audio dynamic loudness mixer.
// Tracks an instantaneous loudness ceiling (dB) with smooth release; quieter
// sounds below (ceiling - window_db) duck automatically during loud blasts.
namespace audio_hdr;

import std;
import vec;
import math;

let FLOOR_DB:   f32 = 42.0;
let WINDOW_DB:  f32 = 36.0;
let RELEASE_DB: f32 = 28.0; // dB per second ceiling recovery

struct Source {
    pos:          float3 = float3 { 0.0, 0.0, 0.0 },
    loudness_db:  f32    = 75.0,
    ref_dist:     f32    = 3.0,
    occlusion_db: f32    = 0.0,
    spatial:      bool   = true,
    active:       bool   = false,
}

struct MixResult {
    gain:         f32 = 0.0,
    pan:          f32 = 0.0,
    effective_db: f32 = 0.0,
}

struct Engine {
    ceiling_db: f32 = 52.0,
    window_db:  f32 = 36.0,
    floor_db:   f32 = 42.0,
    release_db: f32 = 28.0,
}

fn reset(e: Engine&) {
    e.ceiling_db = e.floor_db + 10.0;
}

fn effective_loudness(src: Source, listener_pos: float3) -> f32 {
    if !src.active { return -100.0; }
    let occ = max(0.0, src.occlusion_db);
    if !src.spatial { return src.loudness_db - occ; }
    let d = length(src.pos - listener_pos);
    let r = max(0.5, src.ref_dist);
    if d <= r { return src.loudness_db - occ; }
    // Inverse-distance rolloff: -6 dB per doubling of distance (20 * log10(d/r)).
    let ratio = d / r;
    let atten = 8.6858896 * log(ratio);
    return src.loudness_db - atten - occ;
}

fn stereo_pan(src: Source, listener_pos: float3, listener_right: float3) -> f32 {
    if !src.spatial { return 0.0; }
    let delta = src.pos - listener_pos;
    let d = length(delta);
    if d < 0.05 { return 0.0; }
    let dir = delta * float3 { 1.0 / d, 1.0 / d, 1.0 / d };
    return clamp(dot(dir, listener_right), -1.0, 1.0);
}

fn db_to_gain(delta_db: f32, window_db: f32) -> f32 {
    if delta_db >= 0.0 { return 1.0; }
    if delta_db <= -window_db { return 0.0; }
    // Map [-window_db, 0] smoothly to [0, 1] with perceptual exponential curve.
    let lin = exp(delta_db * 0.11512925);
    let edge = clamp((delta_db + window_db) / 6.0, 0.0, 1.0);
    return clamp(lin * edge, 0.0, 1.0);
}

// Formal source-count & index guard (native K compiler + SMT verified).
fn checked_source_count(n: i64, out_len: i64) -> i64
    requires n >= 0 && out_len >= 0
    ensures result == -1 || (result >= 0 && result == n && result == out_len)
{
    if n != out_len { return -1; }
    return n;
}

// Evaluate all active sources, update the HDR ceiling, and compute per-source
// ducked gain + stereo pan.
fn mix(e: Engine&, dt: f32, listener_pos: float3, listener_right: float3,
       sources: const Source[:], out: MixResult[:]) {
    assert(checked_source_count(sources.len, out.len) >= 0);
    var peak_db = e.floor_db;
    for i in sources.len {
        let eff = effective_loudness(sources[i], listener_pos);
        out[i] = MixResult { gain: 0.0, pan: 0.0, effective_db: eff };
        if sources[i].active && eff > peak_db { peak_db = eff; }
    }
    if peak_db >= e.ceiling_db {
        e.ceiling_db = peak_db;
    } else if dt > 0.0 {
        e.ceiling_db = max(peak_db, e.ceiling_db - e.release_db * dt);
    }
    for i in sources.len {
        if !sources[i].active { continue; }
        let delta = out[i].effective_db - e.ceiling_db;
        out[i].gain = db_to_gain(delta, e.window_db);
        out[i].pan = stereo_pan(sources[i], listener_pos, listener_right);
    }
}
