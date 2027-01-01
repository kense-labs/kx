// 52-Channel FACS Facial Rig, Audio-to-Viseme Lip-Sync & Physical Animation Softening (Wave 15 AA5).
namespace facial_rig;

import std;
import math;
import vec;

const MAX_FACS_CH:  i64 = 52;
const CH_JAW_OPEN:  i64 = 0;
const CH_BLINK_L:   i64 = 1;
const CH_BLINK_R:   i64 = 2;
const CH_EYE_WIDE_L: i64 = 3;
const CH_EYE_WIDE_R: i64 = 4;
const CH_SMILE_L:   i64 = 5;
const CH_SMILE_R:   i64 = 6;
const CH_BROW_UP:   i64 = 7;
const CH_BROW_DOWN: i64 = 8;
const CH_VISEME_AA: i64 = 10;
const CH_VISEME_EE: i64 = 11;
const CH_VISEME_OO: i64 = 12;
const CH_VISEME_MM: i64 = 13;

const EMO_NEUTRAL:   i64 = 0;
const EMO_HAPPY:     i64 = 1;
const EMO_ANGRY:     i64 = 2;
const EMO_SURPRISED: i64 = 3;

fn valid_facs_ch(ch: i64) -> bool
    ensures result == (ch >= 0 && ch < MAX_FACS_CH)
{
    return ch >= 0 && ch < MAX_FACS_CH;
}

fn clamp_facs_milli(w: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if w < 0 { return 0; }
    if w > 1000 { return 1000; }
    return w;
}

fn mutual_excl_sum_bounded(primary_m: i64, rival_m: i64) -> i64
    requires primary_m >= 0 && primary_m <= 1000 && rival_m >= 0 && rival_m <= 1000
    ensures result >= 0 && result <= 1000 && (primary_m + result <= 1000)
{
    let room = 1000 - primary_m;
    if rival_m > room { return room; }
    return rival_m;
}

fn valid_viseme_idx(v: i64) -> bool
    ensures result == (v >= 0 && v <= 4)
{
    return v >= 0 && v <= 4;
}

fn clamp_pd_stiffness_pct(s: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if s < 0 { return 0; }
    if s > 100 { return 100; }
    return s;
}

fn blend_lerp_bounded(cur_m: i64, tgt_m: i64, max_step_m: i64) -> i64
    requires cur_m >= 0 && cur_m <= 1000 && tgt_m >= 0 && tgt_m <= 1000 && max_step_m >= 0 && max_step_m <= 1000
    ensures result >= 0 && result <= 1000
{
    if tgt_m > cur_m {
        let nxt = cur_m + max_step_m;
        return if nxt > tgt_m { tgt_m } else { nxt };
    }
    let nxt = cur_m - max_step_m;
    return if nxt < tgt_m { tgt_m } else { nxt };
}

// Distance-based FACS facial rig channel LOD budget (culls completely at >= 40m).
fn facs_lod_channels(dist_m: i64) -> i64
    ensures result >= 0 && result <= MAX_FACS_CH
{
    if dist_m >= 40 { return 0; }
    if dist_m >= 20 { return 4; }
    if dist_m >= 8 { return 16; }
    return MAX_FACS_CH;
}

struct FacialRigState {
    weights:       f32[52] = [0.0; 52],
    active_viseme: i64     = 0, // 0=silent, 1=AA, 2=EE, 3=OO, 4=MM
    emotion:       i64     = EMO_NEUTRAL,
}

fn enforce_mutual_exclusion(rig: FacialRigState&) {
    let bl = clamp_facs_milli(round(rig.weights[CH_BLINK_L] * 1000.0) as i64);
    let wl = mutual_excl_sum_bounded(bl, clamp_facs_milli(round(rig.weights[CH_EYE_WIDE_L] * 1000.0) as i64));
    let br = clamp_facs_milli(round(rig.weights[CH_BLINK_R] * 1000.0) as i64);
    let wr = mutual_excl_sum_bounded(br, clamp_facs_milli(round(rig.weights[CH_EYE_WIDE_R] * 1000.0) as i64));
    let wlf: f32 = wl; let wrf: f32 = wr;
    rig.weights[CH_EYE_WIDE_L] = wlf * 0.001;
    rig.weights[CH_EYE_WIDE_R] = wrf * 0.001;
}

fn apply_emotion_preset(rig: FacialRigState&, emotion: i64, intensity: f32) {
    let k = clamp(intensity, 0.0, 1.0);
    rig.emotion = emotion;
    rig.weights[CH_SMILE_L] = 0.0; rig.weights[CH_SMILE_R] = 0.0;
    rig.weights[CH_BROW_UP] = 0.0; rig.weights[CH_BROW_DOWN] = 0.0;
    rig.weights[CH_EYE_WIDE_L] = 0.0; rig.weights[CH_EYE_WIDE_R] = 0.0;
    if emotion == EMO_HAPPY {
        rig.weights[CH_SMILE_L] = 0.85 * k;
        rig.weights[CH_SMILE_R] = 0.85 * k;
    } else if emotion == EMO_ANGRY {
        rig.weights[CH_BROW_DOWN] = 0.90 * k;
    } else if emotion == EMO_SURPRISED {
        rig.weights[CH_BROW_UP] = 0.90 * k;
        rig.weights[CH_EYE_WIDE_L] = 0.80 * k;
        rig.weights[CH_EYE_WIDE_R] = 0.80 * k;
    }
    enforce_mutual_exclusion(rig);
}

// Drive real-time Audio-to-Viseme Lip-Sync from PCM energy (RMS) and spectral zero-crossing rate (ZCR)!
fn drive_audio_lipsync(rig: FacialRigState&, pcm: const f32[:], smooth_alpha: f32 = 0.5) -> i64 {
    var sum_sq: f64 = 0.0;
    var zc: i64 = 0;
    for i in pcm.len {
        let s: f64 = pcm[i];
        sum_sq += s * s;
        if i > 0 && ((pcm[i - 1] >= 0.0 && pcm[i] < 0.0) || (pcm[i - 1] < 0.0 && pcm[i] >= 0.0)) {
            zc += 1;
        }
    }
    let nf: f64 = max(1, pcm.len);
    let rms = sqrt(sum_sq / nf) as f32;
    let zcf: f64 = zc;
    let zcr: f32 = (zcf / nf) as f32;

    var vis: i64 = 0;
    if rms > 0.03 {
        if zcr > 0.25 { vis = 2; }      // high-freq sibilant/EE
        else if rms > 0.18 { vis = 1; } // open loud AA
        else { vis = 3; }               // rounded OO
    } else {
        vis = 4; // closed MM
    }
    if valid_viseme_idx(vis) { rig.active_viseme = vis; }

    let am = clamp_facs_milli(round(smooth_alpha * 1000.0) as i64);
    let jaw_tgt = clamp_facs_milli(round(clamp(rms * 3.0, 0.0, 1.0) * 1000.0) as i64);
    let jaw_cur = clamp_facs_milli(round(rig.weights[CH_JAW_OPEN] * 1000.0) as i64);
    let jaw_next: f32 = blend_lerp_bounded(jaw_cur, jaw_tgt, am);
    rig.weights[CH_JAW_OPEN] = jaw_next * 0.001;

    rig.weights[CH_VISEME_AA] = if vis == 1 { clamp(rms * 2.5, 0.0, 1.0) } else { 0.0 };
    rig.weights[CH_VISEME_EE] = if vis == 2 { clamp(rms * 2.5, 0.0, 1.0) } else { 0.0 };
    rig.weights[CH_VISEME_OO] = if vis == 3 { clamp(rms * 2.5, 0.0, 1.0) } else { 0.0 };
    rig.weights[CH_VISEME_MM] = if vis == 4 { 0.85 } else { 0.0 };
    enforce_mutual_exclusion(rig);
    return rig.active_viseme;
}

// Physical Animation bidirectional bone blend with hit-reaction local softening.
fn eval_phys_anim_blend(anim_pos: float3, sim_pos: float3, stiffness: f32, hit_soften: f32) -> float3 {
    let sp = clamp_pd_stiffness_pct(round(clamp(stiffness * (1.0 - clamp(hit_soften, 0.0, 0.9)), 0.0, 1.0) * 100.0) as i64);
    let sf: f32 = sp;
    let w = sf * 0.01;
    let iw = 1.0 - w;
    return anim_pos * float3 { w, w, w } + sim_pos * float3 { iw, iw, iw };
}
