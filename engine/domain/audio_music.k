// Pure-K, KRun-safe Interactive Adaptive Music Sequencer (Vertical Stems + Beat-Quantized Transitions).
namespace audio_music;

import std;
import math;

let MAX_STEMS:    i64 = 8;
let MAX_SECTIONS: i64 = 16;

let QUANT_IMMEDIATE: i32 = 0;
let QUANT_NEXT_BEAT: i32 = 1;
let QUANT_NEXT_BAR:  i32 = 2;

// Formal stem index validator (native K verification target).
fn valid_stem_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < 8)
{
    return idx >= 0 && idx < 8;
}

// Formal music section index validator (native K verification target).
fn valid_section_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 16
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct Section {
    bpm:           f32     = 120.0,
    beats_per_bar: i32     = 4,
    length_bars:   i32     = 8,
    stem_targets:  f32[8]  = [0.0; 8],
}

struct Sequencer {
    sections:        Section[16] = [Section { .. }; 16],
    section_count:   i64         = 0,
    active_section:  i64         = 0,
    pending_section: i64         = -1,
    pending_quant:   i32         = QUANT_NEXT_BAR,
    stem_gains:      f32[8]      = [0.0; 8],
    fade_speed:      f32         = 1.8, // gain units per second
    beat_pos:        f32         = 0.0,
    bar_index:       i64         = 0,
    beat_index:      i64         = 0,
    transitions_done: i64        = 0,
}

fn add_section(seq: Sequencer&, sec: Section) -> i32 {
    if seq.section_count >= MAX_SECTIONS { return -1; }
    let idx = seq.section_count;
    seq.sections[idx] = sec;
    if idx == 0 {
        for s in MAX_STEMS { seq.stem_gains[s] = clamp(sec.stem_targets[s], 0.0, 1.0); }
    }
    seq.section_count += 1;
    return idx as i32;
}

fn queue_section(seq: Sequencer&, target_sec: i64, quant: i32 = QUANT_NEXT_BAR) -> bool {
    if !valid_section_idx(target_sec, seq.section_count) { return false; }
    if quant == QUANT_IMMEDIATE {
        seq.active_section = target_sec;
        seq.pending_section = -1;
        seq.transitions_done += 1;
        return true;
    }
    seq.pending_section = target_sec;
    seq.pending_quant = quant;
    return true;
}

// Equal-power crossfade gains (ga^2 + gb^2 == 1.0).
fn equal_power_gains(t: f32) -> f32, f32 {
    let u = clamp(t, 0.0, 1.0) * 1.5707963;
    return cos(u), sin(u);
}

// Advance musical clock, trigger beat/bar-quantized section switches, and smoothly slew vertical stems.
fn step(seq: Sequencer&, dt: f32) -> bool {
    if seq.section_count <= 0 || !valid_section_idx(seq.active_section, seq.section_count) { return false; }
    let sec = seq.sections[seq.active_section];
    let bpm = clamp(sec.bpm, 40.0, 240.0);
    let bpb = max(1, sec.beats_per_bar) as i64;
    let total_beats = max(1, sec.length_bars) * bpb;

    let prev_beat = floor(seq.beat_pos) as i64;
    let prev_bar = prev_beat / bpb;

    seq.beat_pos += max(0.0, dt) * (bpm / 60.0);
    var switched = false;
    let new_beat = floor(seq.beat_pos) as i64;
    let new_bar = new_beat / bpb;

    if seq.pending_section >= 0 && valid_section_idx(seq.pending_section, seq.section_count) {
        let hit_beat = new_beat > prev_beat;
        let hit_bar  = new_bar > prev_bar;
        if (seq.pending_quant == QUANT_NEXT_BEAT && hit_beat)
           || (seq.pending_quant == QUANT_NEXT_BAR && hit_bar) {
            seq.active_section = seq.pending_section;
            seq.pending_section = -1;
            seq.transitions_done += 1;
            switched = true;
        }
    }

    let tb_f = total_beats as f32;
    while seq.beat_pos >= tb_f { seq.beat_pos -= tb_f; }
    let cur_b = floor(seq.beat_pos) as i64;
    seq.bar_index = cur_b / bpb;
    seq.beat_index = cur_b % bpb;

    // Smooth vertical stem remixing toward active section's target mix
    let cur_sec = seq.sections[seq.active_section];
    let max_delta = max(0.0, dt) * max(0.1, seq.fade_speed);
    for s in MAX_STEMS {
        let tgt = clamp(cur_sec.stem_targets[s], 0.0, 1.0);
        let diff = tgt - seq.stem_gains[s];
        if abs(diff) <= max_delta {
            seq.stem_gains[s] = tgt;
        } else if diff > 0.0 {
            seq.stem_gains[s] += max_delta;
        } else {
            seq.stem_gains[s] -= max_delta;
        }
    }
    return switched;
}
