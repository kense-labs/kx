// Pure-K, KRun-safe Deterministic Keyframe Timeline & Cutscene Sequencer (UE5 Sequencer / Godot AnimationPlayer).
// Evaluates Step, Linear, and Cubic Hermite property tracks + frame-exact event markers with forward/reverse/loop scrub.
namespace sequencer;

import std;
import math;

let MAX_TRACKS:  i64 = 16;
let MAX_KEYS:    i64 = 32;
let MAX_MARKERS: i64 = 32;

let INTERP_STEP:    i32 = 0;
let INTERP_LINEAR:  i32 = 1;
let INTERP_HERMITE: i32 = 2;

// Formal track index bounds validator (native K formal verification target).
fn valid_track_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 16
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal keyframe index validator (native K formal verification target).
fn valid_key_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct Keyframe {
    time:        f32 = 0.0,
    value:       f32 = 0.0,
    out_tangent: f32 = 0.0,
    in_tangent:  f32 = 0.0,
    interp:      i32 = INTERP_LINEAR,
}

struct Track {
    target_id: i64          = 0,
    prop_id:   i32          = 0,
    keys:      Keyframe[32] = [Keyframe { .. }; 32],
    key_count: i64          = 0,
}

struct EventMarker {
    time:     f32 = 0.0,
    event_id: i32 = 0,
    payload:  i64 = 0,
}

struct Timeline {
    duration:       f32             = 1.0,
    looping:        bool            = false,
    playing:        bool            = true,
    speed:          f32             = 1.0,
    cursor:         f32             = 0.0,
    tracks:         Track[16]       = [Track { .. }; 16],
    track_count:    i64             = 0,
    markers:        EventMarker[32] = [EventMarker { .. }; 32],
    marker_count:   i64             = 0,
    fired_events:   i32[32]         = [0; 32],
    fired_count:    i64             = 0,
}

fn add_track(tl: Timeline&, target_id: i64, prop_id: i32) -> i32 {
    if tl.track_count >= MAX_TRACKS { return -1; }
    let idx = tl.track_count;
    tl.tracks[idx] = Track { target_id: target_id, prop_id: prop_id, .. };
    tl.track_count += 1;
    return idx as i32;
}

// Insert keyframe keeping track sorted by ascending `time`.
fn add_key(tl: Timeline&, track_idx: i64, k: Keyframe) -> bool {
    if !valid_track_idx(track_idx, tl.track_count) { return false; }
    let kc = tl.tracks[track_idx].key_count;
    if kc >= MAX_KEYS { return false; }
    var pos = kc;
    while pos > 0 && tl.tracks[track_idx].keys[pos - 1].time > k.time {
        tl.tracks[track_idx].keys[pos] = tl.tracks[track_idx].keys[pos - 1];
        pos -= 1;
    }
    tl.tracks[track_idx].keys[pos] = k;
    tl.tracks[track_idx].key_count = kc + 1;
    if k.time > tl.duration { tl.duration = k.time; }
    return true;
}

fn add_marker(tl: Timeline&, time: f32, event_id: i32, payload: i64 = 0) -> bool {
    if tl.marker_count >= MAX_MARKERS { return false; }
    tl.markers[tl.marker_count] = EventMarker { time: max(0.0, time), event_id: event_id, payload: payload };
    tl.marker_count += 1;
    return true;
}

fn eval_track(tl: const Timeline&, track_idx: i64, time: f32) -> f32 {
    if !valid_track_idx(track_idx, tl.track_count) { return 0.0; }
    let tr = tl.tracks[track_idx];
    if tr.key_count <= 0 { return 0.0; }
    if tr.key_count == 1 || time <= tr.keys[0].time { return tr.keys[0].value; }
    let last = tr.key_count - 1;
    if time >= tr.keys[last].time { return tr.keys[last].value; }
    for i in 0..last {
        let a = tr.keys[i];
        let b = tr.keys[i + 1];
        if time >= a.time && time <= b.time {
            if a.interp == INTERP_STEP { return a.value; }
            let span = max(0.00001, b.time - a.time);
            let u = clamp((time - a.time) / span, 0.0, 1.0);
            if a.interp == INTERP_LINEAR {
                return a.value + (b.value - a.value) * u;
            }
            // Cubic Hermite spline: h00*p0 + h10*m0*span + h01*p1 + h11*m1*span
            let u2 = u * u;
            let u3 = u2 * u;
            let h00 = 2.0 * u3 - 3.0 * u2 + 1.0;
            let h10 = u3 - 2.0 * u2 + u;
            let h01 = -2.0 * u3 + 3.0 * u2;
            let h11 = u3 - u2;
            return h00 * a.value + h10 * a.out_tangent * span + h01 * b.value + h11 * b.in_tangent * span;
        }
    }
    return tr.keys[last].value;
}

// Advance timeline and emit exact markers crossed in (prev_t, next_t] (handles loop wrap!).
fn step(tl: Timeline&, dt: f32) -> i64 {
    tl.fired_count = 0;
    if !tl.playing || tl.duration <= 0.0001 { return 0; }
    let prev = tl.cursor;
    var next = prev + dt * tl.speed;
    var wrapped = false;
    if tl.looping {
        while next >= tl.duration { next -= tl.duration; wrapped = true; }
        while next < 0.0 { next += tl.duration; wrapped = true; }
    } else {
        if next >= tl.duration { next = tl.duration; tl.playing = false; }
        if next <= 0.0 { next = 0.0; tl.playing = false; }
    }
    tl.cursor = next;

    for i in tl.marker_count {
        let mt = tl.markers[i].time;
        let hit = if !wrapped {
            (tl.speed >= 0.0 && mt > prev && mt <= next) || (tl.speed < 0.0 && mt < prev && mt >= next)
        } else {
            (mt > prev && mt <= tl.duration) || (mt >= 0.0 && mt <= next)
        };
        if hit && tl.fired_count < MAX_MARKERS {
            tl.fired_events[tl.fired_count] = tl.markers[i].event_id;
            tl.fired_count += 1;
        }
    }
    return tl.fired_count;
}

// --- Audio-Visual Sample Synchronization & Deterministic Scrub Jump ---

let AUDIO_SAMPLE_RATE_48K: i64 = 48000;

fn valid_sample_rate(hz: i64) -> bool
    ensures result == (hz >= 8000 && hz <= 192000)
{
    return hz >= 8000 && hz <= 192000;
}

struct AudioSyncAnchor {
    sample_rate:      i64 = AUDIO_SAMPLE_RATE_48K,
    cursor_sec:       f32 = 0.0,
    audio_sample_pos: i64 = 0,
    scrub_jumps:      i64 = 0,
}

// Deterministically jump the timeline cursor, clear stale marker firings,
// and compute the exact synchronized audio sample offset (zero drift).
fn scrub_with_audio_sync(tl: Timeline&, target_sec: f32, sample_rate: i64,
                         anchor: AudioSyncAnchor&) -> i64 {
    let hz = if valid_sample_rate(sample_rate) { sample_rate } else { AUDIO_SAMPLE_RATE_48K };
    let clamped = clamp(target_sec, 0.0, max(0.0, tl.duration));
    tl.cursor = clamped;
    tl.fired_count = 0;
    let hz_f: f32 = hz;
    let sample_pos = round(clamped * hz_f) as i64;
    anchor.sample_rate = hz;
    anchor.cursor_sec = clamped;
    anchor.audio_sample_pos = max(0, sample_pos);
    anchor.scrub_jumps += 1;
    return anchor.audio_sample_pos;
}
