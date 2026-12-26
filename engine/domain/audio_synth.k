// Pure-K Procedural MetaSounds FM / ADSR / Granular Audio Synthesizer (Wave 11 V6).
// Generates real-time clipping-safe float PCM buffers (Sine, Saw, Square, 2-Operator FM,
// Hann-Windowed Granular Synthesis + ADSR Envelope) with zero external .wav dependency!
namespace audio_synth;

import std;
import math;

let WAVE_SINE:     i64 = 0;
let WAVE_SAW:      i64 = 1;
let WAVE_SQUARE:   i64 = 2;
let WAVE_FM_2OP:   i64 = 3;
let WAVE_GRANULAR: i64 = 4;
let WAVE_MAX:      i64 = 4;

let ADSR_IDLE:    i64 = 0;
let ADSR_ATTACK:  i64 = 1;
let ADSR_DECAY:   i64 = 2;
let ADSR_SUSTAIN: i64 = 3;
let ADSR_RELEASE: i64 = 4;
let ADSR_MAX:     i64 = 4;

let MIN_SAMPLE_RATE: i64 = 8000;
let MAX_SAMPLE_RATE: i64 = 96000;
let MAX_PCM_FRAMES:  i64 = 4096;

// --- Native K Formal Verification Contracts (5 LIA SMT obligations) ---

fn valid_wave_kind(kind: i64) -> bool
    ensures result == (kind >= WAVE_SINE && kind <= WAVE_MAX)
{
    return kind >= WAVE_SINE && kind <= WAVE_MAX;
}

fn valid_adsr_stage(stage: i64) -> bool
    ensures result == (stage >= ADSR_IDLE && stage <= ADSR_MAX)
{
    return stage >= ADSR_IDLE && stage <= ADSR_MAX;
}

fn clamp_sample_rate(sr: i64) -> i64
    ensures result >= MIN_SAMPLE_RATE && result <= MAX_SAMPLE_RATE
{
    if sr < MIN_SAMPLE_RATE { return MIN_SAMPLE_RATE; }
    if sr > MAX_SAMPLE_RATE { return MAX_SAMPLE_RATE; }
    return sr;
}

fn valid_pcm_frames(n: i64) -> bool
    ensures result == (n >= 0 && n <= MAX_PCM_FRAMES)
{
    return n >= 0 && n <= MAX_PCM_FRAMES;
}

fn clamp_fm_index_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if pct < 0 { return 0; }
    if pct > 1000 { return 1000; }
    return pct;
}

struct SynthVoice {
    wave_kind:    i64 = WAVE_FM_2OP,
    freq_hz:      f32 = 220.0,
    mod_ratio:    f32 = 2.0,   // FM modulator frequency multiplier
    fm_index:     f32 = 2.5,   // FM modulation depth (radians)
    grain_hz:     f32 = 24.0,  // Granular Hann window trigger frequency
    gain:         f32 = 0.75,
    attack_s:     f32 = 0.015,
    decay_s:      f32 = 0.08,
    sustain_lvl:  f32 = 0.65,
    release_s:    f32 = 0.12,
    stage:        i64 = ADSR_IDLE,
    env:          f32 = 0.0,
    phase:        f32 = 0.0,
    mod_phase:    f32 = 0.0,
    grain_phase:  f32 = 0.0,
    noise_seed:   u32 = 2463534242,
}

fn note_on(v: SynthVoice&, freq_hz: f32) {
    v.freq_hz = clamp(freq_hz, 20.0, 14000.0);
    v.stage = ADSR_ATTACK;
}

fn note_off(v: SynthVoice&) {
    if v.stage != ADSR_IDLE { v.stage = ADSR_RELEASE; }
}

fn next_noise(seed: u32&) -> f32 {
    var x = seed;
    x = x ^ (x << 13);
    x = x ^ (x >> 17);
    x = x ^ (x << 5);
    seed = x;
    let m: u32 = x & 65535;
    let mf: f32 = m;
    return (mf / 32767.5) - 1.0;
}

fn step_adsr(v: SynthVoice&, dt: f32) -> f32 {
    if v.stage == ADSR_IDLE { v.env = 0.0; return 0.0; }
    if v.stage == ADSR_ATTACK {
        v.env += dt / max(0.001, v.attack_s);
        if v.env >= 1.0 { v.env = 1.0; v.stage = ADSR_DECAY; }
    } else if v.stage == ADSR_DECAY {
        let sus = clamp(v.sustain_lvl, 0.0, 1.0);
        v.env -= (1.0 - sus) * (dt / max(0.001, v.decay_s));
        if v.env <= sus { v.env = sus; v.stage = ADSR_SUSTAIN; }
    } else if v.stage == ADSR_RELEASE {
        v.env -= dt / max(0.001, v.release_s);
        if v.env <= 0.0 { v.env = 0.0; v.stage = ADSR_IDLE; }
    }
    return clamp(v.env, 0.0, 1.0);
}

// Render real-time clipping-safe mono float PCM block (`[-1.0..1.0]`), returns `(peak_abs, rms)`.
fn render_pcm_block(v: SynthVoice&, sample_rate: i64, out_pcm: f32[:]) -> f32, f32 {
    let n = min(out_pcm.len, MAX_PCM_FRAMES);
    if n <= 0 || !valid_wave_kind(v.wave_kind) { return 0.0, 0.0; }
    let sr_i = clamp_sample_rate(sample_rate);
    let sr_f: f32 = sr_i;
    let dt = 1.0 / sr_f;
    let tau: f32 = 6.2831853;
    let fm_pct: f32 = clamp_fm_index_pct(round(v.fm_index * 100.0) as i64);
    let fm_idx = fm_pct * 0.01;

    var peak: f32 = 0.0;
    var sum_sq: f64 = 0.0;
    for i in n {
        let env = step_adsr(v, dt);
        v.phase += v.freq_hz * dt;
        if v.phase >= 1.0 { v.phase -= floor(v.phase); }
        v.mod_phase += (v.freq_hz * max(0.25, v.mod_ratio)) * dt;
        if v.mod_phase >= 1.0 { v.mod_phase -= floor(v.mod_phase); }
        v.grain_phase += max(1.0, v.grain_hz) * dt;
        if v.grain_phase >= 1.0 { v.grain_phase -= floor(v.grain_phase); }

        var osc: f32 = 0.0;
        if v.wave_kind == WAVE_SINE {
            osc = sin(v.phase * tau);
        } else if v.wave_kind == WAVE_SAW {
            osc = v.phase * 2.0 - 1.0;
        } else if v.wave_kind == WAVE_SQUARE {
            osc = if v.phase < 0.5 { 1.0 } else { -1.0 };
        } else if v.wave_kind == WAVE_FM_2OP {
            let mod_s = sin(v.mod_phase * tau) * fm_idx;
            osc = sin(v.phase * tau + mod_s);
        } else {
            // Hann-windowed granular synthesis (blended resonant carrier + filtered burst)
            let hann = 0.5 * (1.0 - cos(v.grain_phase * tau));
            let nz = next_noise(v.noise_seed);
            osc = (sin(v.phase * tau) * 0.65 + nz * 0.35) * hann;
        }

        let s = clamp(osc * env * clamp(v.gain, 0.0, 1.0), -1.0, 1.0);
        out_pcm[i] = s;
        let a = abs(s);
        if a > peak { peak = a; }
        let sd: f64 = s;
        sum_sq += sd * sd;
    }
    let nf: f64 = n;
    let rms = sqrt(sum_sq / nf) as f32;
    return peak, rms;
}
