// Pure-K Real-Time FIR Spatial Impulse-Response Convolution Reverb DSP (Wave 14 Z5).
namespace audio_convolve;

import std;
import math;

const MAX_IR_TAPS: i64 = 64;

fn valid_ir_len(len: i64) -> bool
    ensures result == (len >= 1 && len <= MAX_IR_TAPS)
{
    return len >= 1 && len <= MAX_IR_TAPS;
}

fn valid_tap_idx(idx: i64, len: i64) -> bool
    requires len >= 1 && len <= MAX_IR_TAPS
    ensures result == (idx >= 0 && idx < len)
{
    return idx >= 0 && idx < len;
}

fn clamp_wet_pct(w: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if w < 0 { return 0; }
    if w > 100 { return 100; }
    return w;
}

fn clamp_pcm_milli(v: i64) -> i64
    ensures result >= -1000 && result <= 1000
{
    if v < -1000 { return -1000; }
    if v > 1000 { return 1000; }
    return v;
}

fn ir_energy_nonneg(sum_milli: i64) -> i64
    ensures result >= 0
{
    if sum_milli < 0 { return 0; }
    return sum_milli;
}

// Distance-adaptive FIR convolution reverb tap budget [4..base_taps].
fn ir_lod_taps(dist_m: i64, base_taps: i64) -> i64
    requires base_taps >= 4 && base_taps <= MAX_IR_TAPS
    ensures result >= 4 && result <= base_taps
{
    if dist_m < 15 { return base_taps; }
    if dist_m < 40 {
        let half = base_taps / 2;
        if half < 4 { return 4; }
        return half;
    }
    let quarter = base_taps / 4;
    if quarter < 4 { return 4; }
    return quarter;
}

struct IrKernel {
    taps: f32[64] = [0.0; 64],
    len:  i64     = 16,
}

struct ConvolveState {
    hist:   f32[64] = [0.0; 64],
    cursor: i64     = 0,
}

// Build a normalized room/hall impulse response kernel with early reflection peak + exponential reverb tail!
fn build_room_ir(ir: IrKernel&, len_in: i64, decay_rate: f32, early_ref_tap: i64) {
    let n = clamp(len_in, 1, MAX_IR_TAPS);
    ir.len = n;
    let dec = clamp(decay_rate, 0.02, 0.9);
    var sum_abs: f32 = 0.0;
    for i in n {
        let fi: f32 = i;
        var g = exp(-fi * dec);
        if i == early_ref_tap { g += 0.65; }
        if (i & 1) != 0 && i > 0 { g = -g * 0.75; }
        ir.taps[i] = g;
        sum_abs += abs(g);
    }
    let _ = ir_energy_nonneg(round(sum_abs * 1000.0) as i64);
    let inv = 1.0 / max(0.001, sum_abs);
    for i in n { ir.taps[i] *= inv; }
}

// Process a dry PCM block through the FIR convolution reverb, returning peak output amplitude <= 1.0!
fn convolve_block(ir: const IrKernel&, st: ConvolveState&, dry_in: const f32[:],
                  wet_mix: f32, out_pcm: f32[:]) -> f32 {
    let n = min(dry_in.len, out_pcm.len);
    let taps = clamp(ir.len, 1, MAX_IR_TAPS);
    if !valid_ir_len(taps) { return 0.0; }
    let wp = clamp_wet_pct(round(wet_mix * 100.0) as i64);
    let wf: f32 = wp;
    let wet = wf * 0.01;
    let dry = 1.0 - wet;

    var peak: f32 = 0.0;
    for i in n {
        let x = dry_in[i];
        st.hist[st.cursor] = x;
        var acc: f32 = 0.0;
        for k in taps {
            if !valid_tap_idx(k, taps) { continue; }
            let idx = (st.cursor - k + MAX_IR_TAPS) % MAX_IR_TAPS;
            acc += st.hist[idx] * ir.taps[k];
        }
        st.cursor = (st.cursor + 1) % MAX_IR_TAPS;
        let mixed = dry * x + wet * acc;
        let cm = clamp_pcm_milli(round(clamp(mixed, -1.0, 1.0) * 1000.0) as i64);
        let cf: f32 = cm;
        let out_s = cf * 0.001;
        out_pcm[i] = out_s;
        if abs(out_s) > peak { peak = abs(out_s); }
    }
    return peak;
}
