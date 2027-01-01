// Voice Chat VAD (Voice Activity Detection), Jitter Buffer & 3D Proximity Routing (Wave 13 Y4).
namespace voice_chat;

import std;
import math;
import vec;

const JITTER_CAP:          i64 = 16;
const MAX_ACTIVE_SPEAKERS: i64 = 16;
const CHAN_PROXIMITY:   i64 = 0;
const CHAN_SQUAD:       i64 = 1;
const CHAN_GLOBAL:      i64 = 2;

const POP_FRAME_OK:     i64 = 1;
const POP_PLC_CONCEAL:  i64 = 2;
const POP_SILENT:       i64 = 0;

fn valid_jitter_slot(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < JITTER_CAP)
{
    return idx >= 0 && idx < JITTER_CAP;
}

fn valid_voice_channel(ch: i64) -> bool
    ensures result == (ch >= CHAN_PROXIMITY && ch <= CHAN_GLOBAL)
{
    return ch >= CHAN_PROXIMITY && ch <= CHAN_GLOBAL;
}

fn clamp_vad_hold_ms(ms: i64) -> i64
    ensures result >= 20 && result <= 2000
{
    if ms < 20 { return 20; }
    if ms > 2000 { return 2000; }
    return ms;
}

fn is_seq_acceptable(seq: i64, play_seq: i64) -> bool
    requires seq >= 0 && play_seq >= 0 && play_seq <= 100000000
    ensures result == (seq >= play_seq && seq < play_seq + JITTER_CAP)
{
    return seq >= play_seq && seq < play_seq + JITTER_CAP;
}

fn clamp_gain_milli(g: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if g < 0 { return 0; }
    if g > 1000 { return 1000; }
    return g;
}

// Per-frame active decoded/mixed spatial voice speaker cap (protects 64p audio thread).
fn active_speaker_cap(talking_cnt: i64, max_mix: i64) -> i64
    ensures result >= 0 && result <= MAX_ACTIVE_SPEAKERS
{
    if talking_cnt <= 0 || max_mix <= 0 { return 0; }
    let t = if talking_cnt > MAX_ACTIVE_SPEAKERS { MAX_ACTIVE_SPEAKERS } else { talking_cnt };
    let m = if max_mix > MAX_ACTIVE_SPEAKERS { MAX_ACTIVE_SPEAKERS } else { max_mix };
    if t <= m { return t; }
    return m;
}

struct VadState {
    rms_threshold: f32  = 0.03,
    holdover_ms:   i64  = 240,
    remain_ms:     i64  = 0,
    speaking:      bool = false,
}

// Evaluate RMS voice energy with hysteresis holdover timer to prevent syllable clipping.
fn eval_vad(vad: VadState&, pcm: const f32[:], frame_ms: i64) -> bool {
    let dt = max(1, frame_ms);
    var sum_sq: f64 = 0.0;
    for i in pcm.len {
        let s: f64 = pcm[i];
        sum_sq += s * s;
    }
    let nf: f64 = max(1, pcm.len);
    let rms = sqrt(sum_sq / nf) as f32;
    let hold = clamp_vad_hold_ms(vad.holdover_ms);
    if rms >= vad.rms_threshold {
        vad.remain_ms = hold;
        vad.speaking = true;
    } else if vad.remain_ms > 0 {
        vad.remain_ms = max(0, vad.remain_ms - dt);
        vad.speaking = vad.remain_ms > 0;
    } else {
        vad.speaking = false;
    }
    return vad.speaking;
}

struct JitterSlot {
    occupied: bool = false,
    seq:      i64  = 0,
    energy:   f32  = 0.0,
}

struct JitterBuffer {
    slots:        JitterSlot[16] = [JitterSlot { .. }; 16],
    play_seq:     i64            = 0,
    last_energy:  f32            = 0.0,
    buffered:     i64            = 0,
    dropped_late: i64            = 0,
    plc_frames:   i64            = 0,
}

// Push an incoming voice packet by sequence number; reorders out-of-order arrivals & drops late/duplicate frames!
fn jitter_push(jb: JitterBuffer&, seq: i64, energy: f32) -> bool {
    if seq < 0 || jb.play_seq < 0 || jb.play_seq > 100000000 { return false; }
    if !is_seq_acceptable(seq, jb.play_seq) {
        if seq < jb.play_seq { jb.dropped_late += 1; }
        return false;
    }
    let slot = seq % JITTER_CAP;
    if !valid_jitter_slot(slot) { return false; }
    if jb.slots[slot].occupied && jb.slots[slot].seq == seq { return false; } // duplicate
    jb.slots[slot] = JitterSlot { occupied: true, seq: seq, energy: clamp(energy, 0.0, 1.0) };
    jb.buffered += 1;
    return true;
}

// Pop next strictly ordered frame `play_seq`; if missing, synthesize decaying PLC (Packet Loss Concealment)!
fn jitter_pop(jb: JitterBuffer&, out_energy: f32&) -> i64 {
    let slot = jb.play_seq % JITTER_CAP;
    if !valid_jitter_slot(slot) { out_energy = 0.0; return POP_SILENT; }
    if jb.slots[slot].occupied && jb.slots[slot].seq == jb.play_seq {
        let e = jb.slots[slot].energy;
        jb.slots[slot] = JitterSlot { .. };
        jb.buffered = max(0, jb.buffered - 1);
        jb.last_energy = e;
        jb.play_seq += 1;
        out_energy = e;
        return POP_FRAME_OK;
    }
    jb.play_seq += 1;
    if jb.last_energy > 0.01 {
        jb.last_energy *= 0.70;
        jb.plc_frames += 1;
        out_energy = jb.last_energy;
        return POP_PLC_CONCEAL;
    }
    jb.last_energy = 0.0;
    out_energy = 0.0;
    return POP_SILENT;
}

// Route voice gain [0..1] based on channel isolation & 3D inverse-square distance attenuation!
fn route_proximity_gain(speaker_pos: float3, listener_pos: float3, max_dist: f32,
                        same_squad: bool, channel: i64) -> f32 {
    if !valid_voice_channel(channel) { return 0.0; }
    if channel == CHAN_GLOBAL { return 1.0; }
    if channel == CHAN_SQUAD { return if same_squad { 1.0 } else { 0.0 }; }
    let d = length(speaker_pos - listener_pos);
    let md = max(1.0, max_dist);
    if d >= md { return 0.0; }
    let t = clamp(1.0 - d / md, 0.0, 1.0);
    let gm = clamp_gain_milli(round((t * t) * 1000.0) as i64);
    let gf: f32 = gm;
    return gf * 0.001;
}
