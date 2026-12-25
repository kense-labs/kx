// Pure-K, KRun-safe Real-Time Audio DSP Effects Chain:
// RBJ Biquad Filters (LPF/HPF/BPF), Schroeder/Freeverb Algorithmic Reverb,
// Soft-Knee Bus Compressor + Brickwall Limiter, and Physical Doppler Pitch Ratio.
namespace audio_dsp;

import std;
import vec;
import math;

let REVERB_OUTDOOR:   i32 = 0;
let REVERB_CORRIDOR:  i32 = 1;
let REVERB_BUNKER:    i32 = 2;
let REVERB_CATHEDRAL: i32 = 3;

// Overflow-free circular delay line cursor advance (native K formal verification target).
fn ring_advance(cursor: i64, size: i64) -> i64
    requires size >= 1 && size <= 4096
    requires cursor >= 0 && cursor < size
    ensures result >= 0 && result < size
{
    let nxt = cursor + 1;
    if nxt >= size { return 0; }
    return nxt;
}

// Bounds-checked acoustic reverb preset validator (native K formal verification target).
fn valid_reverb_preset(p: i32) -> bool
    ensures result == (p >= 0 && p <= 3)
{
    return p >= 0 && p <= 3;
}

// =========================================================================
// Direct Form II Transposed RBJ Biquad Filter (LPF / HPF / BPF)
// =========================================================================

struct Biquad {
    b0: f32 = 1.0,
    b1: f32 = 0.0,
    b2: f32 = 0.0,
    a1: f32 = 0.0,
    a2: f32 = 0.0,
    z1: f32 = 0.0,
    z2: f32 = 0.0,
}

fn biquad_lowpass(cutoff_hz: f32, q: f32, sample_rate: i64) -> Biquad {
    let sr = max(8000.0, sample_rate as f32);
    let fc = clamp(cutoff_hz, 40.0, sr * 0.45);
    let qv = clamp(q, 0.25, 12.0);
    let w0 = 6.2831853 * fc / sr;
    let cw = cos(w0);
    let sw = sin(w0);
    let alpha = sw / (2.0 * qv);
    let a0 = 1.0 + alpha;
    let inv = 1.0 / max(0.0001, a0);
    return Biquad {
        b0: ((1.0 - cw) * 0.5) * inv,
        b1: (1.0 - cw) * inv,
        b2: ((1.0 - cw) * 0.5) * inv,
        a1: (-2.0 * cw) * inv,
        a2: (1.0 - alpha) * inv,
        ..
    };
}

fn biquad_highpass(cutoff_hz: f32, q: f32, sample_rate: i64) -> Biquad {
    let sr = max(8000.0, sample_rate as f32);
    let fc = clamp(cutoff_hz, 40.0, sr * 0.45);
    let qv = clamp(q, 0.25, 12.0);
    let w0 = 6.2831853 * fc / sr;
    let cw = cos(w0);
    let sw = sin(w0);
    let alpha = sw / (2.0 * qv);
    let a0 = 1.0 + alpha;
    let inv = 1.0 / max(0.0001, a0);
    return Biquad {
        b0: ((1.0 + cw) * 0.5) * inv,
        b1: -(1.0 + cw) * inv,
        b2: ((1.0 + cw) * 0.5) * inv,
        a1: (-2.0 * cw) * inv,
        a2: (1.0 - alpha) * inv,
        ..
    };
}

fn biquad_bandpass(center_hz: f32, q: f32, sample_rate: i64) -> Biquad {
    let sr = max(8000.0, sample_rate as f32);
    let fc = clamp(center_hz, 60.0, sr * 0.45);
    let qv = clamp(q, 0.25, 16.0);
    let w0 = 6.2831853 * fc / sr;
    let cw = cos(w0);
    let sw = sin(w0);
    let alpha = sw / (2.0 * qv);
    let a0 = 1.0 + alpha;
    let inv = 1.0 / max(0.0001, a0);
    return Biquad {
        b0: alpha * inv,
        b1: 0.0,
        b2: -alpha * inv,
        a1: (-2.0 * cw) * inv,
        a2: (1.0 - alpha) * inv,
        ..
    };
}

fn biquad_step(bq: Biquad&, x: f32) -> f32 {
    let y = bq.b0 * x + bq.z1;
    bq.z1 = bq.b1 * x - bq.a1 * y + bq.z2;
    bq.z2 = bq.b2 * x - bq.a2 * y;
    return clamp(y, -4.0, 4.0);
}

fn biquad_process_buffer(bq: Biquad&, pcm: f32[:]) {
    for i in pcm.len {
        pcm[i] = biquad_step(bq, pcm[i]);
    }
}

// Map occlusion attenuation in dB (0..36 dB) to physical wall low-pass cutoff Hz.
fn occlusion_to_cutoff_hz(occlusion_db: f32) -> f32 {
    let db = clamp(occlusion_db, 0.0, 36.0);
    let t = db / 36.0;
    // Exponential glide from 18 kHz (open air) down to 520 Hz (thick concrete wall)
    return 18000.0 * exp(-t * 3.54);
}

// =========================================================================
// Schroeder / Freeverb Algorithmic Reverb (4 Comb + 2 Allpass, Zero-Alloc)
// =========================================================================

struct CombFilter {
    buf:     f32[1536] = [0.0; 1536],
    size:    i64       = 1116,
    cursor:  i64       = 0,
    lp_prev: f32       = 0.0,
}

struct AllpassFilter {
    buf:    f32[640] = [0.0; 640],
    size:   i64      = 225,
    cursor: i64      = 0,
}

struct Freeverb {
    combs:     CombFilter[4]    = [CombFilter { .. }; 4],
    allpasses: AllpassFilter[2] = [AllpassFilter { .. }; 2],
    feedback:  f32              = 0.78,
    damping:   f32              = 0.25,
    wet:       f32              = 0.30,
    dry:       f32              = 0.85,
}

fn make_reverb_preset(preset: i32) -> Freeverb {
    var rv = Freeverb { .. };
    rv.combs[0].size = 1116;
    rv.combs[1].size = 1188;
    rv.combs[2].size = 1277;
    rv.combs[3].size = 1356;
    rv.allpasses[0].size = 225;
    rv.allpasses[1].size = 556;
    if preset == REVERB_CORRIDOR {
        rv.feedback = 0.72; rv.damping = 0.20; rv.wet = 0.32; rv.dry = 0.85;
    } else if preset == REVERB_BUNKER {
        rv.feedback = 0.84; rv.damping = 0.14; rv.wet = 0.48; rv.dry = 0.76;
    } else if preset == REVERB_CATHEDRAL {
        rv.feedback = 0.90; rv.damping = 0.28; rv.wet = 0.56; rv.dry = 0.70;
    } else {
        rv.feedback = 0.42; rv.damping = 0.45; rv.wet = 0.10; rv.dry = 0.95;
    }
    return rv;
}

fn reverb_step(rv: Freeverb&, x: f32) -> f32 {
    let damp1 = clamp(rv.damping, 0.01, 0.95);
    let damp2 = 1.0 - damp1;
    let fb = clamp(rv.feedback, 0.0, 0.95);
    var acc: f32 = 0.0;
    for i in 4 {
        let cur = rv.combs[i].cursor;
        let out = rv.combs[i].buf[cur];
        rv.combs[i].lp_prev = out * damp2 + rv.combs[i].lp_prev * damp1;
        rv.combs[i].buf[cur] = x + rv.combs[i].lp_prev * fb;
        rv.combs[i].cursor = ring_advance(cur, rv.combs[i].size);
        acc += out;
    }
    var y = acc * 0.25;
    for a in 2 {
        let cur = rv.allpasses[a].cursor;
        let buf_out = rv.allpasses[a].buf[cur];
        let ap_out = -y + buf_out;
        rv.allpasses[a].buf[cur] = y + buf_out * 0.5;
        rv.allpasses[a].cursor = ring_advance(cur, rv.allpasses[a].size);
        y = ap_out;
    }
    return clamp(x * rv.dry + y * rv.wet, -2.0, 2.0);
}

fn reverb_process_buffer(rv: Freeverb&, pcm: f32[:]) {
    for i in pcm.len {
        pcm[i] = reverb_step(rv, pcm[i]);
    }
}

// =========================================================================
// Soft-Knee Bus Compressor + Brickwall Limiter + Physical Doppler
// =========================================================================

struct Compressor {
    threshold: f32 = 0.65,
    ratio:     f32 = 4.0,
    attack:    f32 = 0.015,
    release:   f32 = 0.002,
    makeup:    f32 = 1.05,
    env:       f32 = 0.0,
}

fn compressor_process_buffer(c: Compressor&, pcm: f32[:]) {
    let thresh = clamp(c.threshold, 0.05, 0.98);
    let inv_ratio = 1.0 / max(1.0, c.ratio);
    for i in pcm.len {
        let x = pcm[i];
        let ax = abs(x);
        let coeff = if ax > c.env { c.attack } else { c.release };
        c.env = c.env + (ax - c.env) * clamp(coeff, 0.0001, 0.5);
        var gain: f32 = c.makeup;
        if c.env > thresh {
            let over = c.env - thresh;
            let comp_env = thresh + over * inv_ratio;
            gain *= comp_env / max(0.0001, c.env);
        }
        // Soft-saturation brickwall safety ceiling strictly inside [-1.0, 1.0]
        let y = x * gain;
        pcm[i] = y / (1.0 + abs(y) * 0.22);
        pcm[i] = clamp(pcm[i], -0.995, 0.995);
    }
}

// Physical clamped Doppler pitch ratio [0.5, 2.0] for moving sources/listeners (c = 343 m/s).
fn doppler_pitch_ratio(src_pos: float3, src_vel: float3,
                       lis_pos: float3, lis_vel: float3,
                       speed_of_sound: f32 = 343.0) -> f32 {
    let c = max(50.0, speed_of_sound);
    let delta = src_pos - lis_pos;
    let dist = length(delta);
    if dist < 0.001 { return 1.0; }
    let dir = float3 { delta.x / dist, delta.y / dist, delta.z / dist };
    let v_lis = clamp(dot(lis_vel, dir), -c * 0.45, c * 0.45);
    let v_src = clamp(dot(src_vel, dir), -c * 0.45, c * 0.45);
    return clamp((c + v_lis) / max(1.0, c + v_src), 0.5, 2.0);
}
