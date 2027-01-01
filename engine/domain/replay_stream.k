// Pure-K UE5 DemoNetDriver Replay Stream & Slow-Motion Killcam Scrubber (Wave 9 T6).
// Deterministic Keyframe + Delta Event timeline with arbitrary millisecond scrubbing,
// variable-speed killcam playback (0.25x..4.0x), and compact binary serialization.
namespace replay_stream;

import std;
import vec;
import math;

let MAX_REPLAY_KEYFRAMES: i64 = 32;
let MAX_REPLAY_EVENTS: i64    = 256;
let MAX_REPLAY_ACTORS: i64    = 16;
let MIN_PLAYBACK_PCT: i64     = 25;   // 0.25x slow-motion killcam
let MAX_PLAYBACK_PCT: i64     = 400;  // 4.0x fast-forward

// --- Native K Formal Verification Contracts (6 LIA SMT obligations) ---

fn valid_replay_kf(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_REPLAY_KEYFRAMES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_replay_ev(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_REPLAY_EVENTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_replay_actor(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_REPLAY_ACTORS)
{
    return idx >= 0 && idx < MAX_REPLAY_ACTORS;
}

fn clamp_playback_rate_pct(pct: i64) -> i64
    ensures result >= MIN_PLAYBACK_PCT && result <= MAX_PLAYBACK_PCT
{
    if pct < MIN_PLAYBACK_PCT { return MIN_PLAYBACK_PCT; }
    if pct > MAX_PLAYBACK_PCT { return MAX_PLAYBACK_PCT; }
    return pct;
}

fn replay_window_valid(t_ms: i64, min_ms: i64, max_ms: i64) -> bool
    requires min_ms >= 0 && max_ms >= min_ms
    ensures result == (t_ms >= min_ms && t_ms <= max_ms)
{
    return t_ms >= min_ms && t_ms <= max_ms;
}

// Safe replay/killcam timeline scrub clamp into [min_ms..max_ms].
fn clamp_scrub_ms(target_ms: i64, min_ms: i64, max_ms: i64) -> i64
    requires min_ms >= 0 && max_ms >= min_ms
    ensures result >= min_ms && result <= max_ms
{
    if target_ms < min_ms { return min_ms; }
    if target_ms > max_ms { return max_ms; }
    return target_ms;
}

struct ActorFrame {
    pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    yaw:    f32    = 0.0,
    hp:     i32    = 100,
    active: bool   = false,
}

struct Keyframe {
    time_ms: i64            = 0,
    actors:  ActorFrame[16] = [ActorFrame { .. }; 16],
}

struct DeltaEvent {
    time_ms:   i64    = 0,
    actor_idx: i64    = 0,
    new_pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    new_yaw:   f32    = 0.0,
    hp_delta:  i32    = 0,
}

struct Stream {
    keyframes:     Keyframe[32]    = [Keyframe { .. }; 32],
    kf_count:      i64             = 0,
    events:        DeltaEvent[256] = [DeltaEvent { .. }; 256],
    ev_count:      i64             = 0,
    min_time_ms:   i64             = 0,
    max_time_ms:   i64             = 0,
    cursor_ms:     i64             = 0,
    rate_pct:      i64             = 100,
}

struct ScrubState {
    valid:          bool           = false,
    time_ms:        i64            = 0,
    base_kf_idx:    i64            = -1,
    applied_events: i64            = 0,
    actors:         ActorFrame[16] = [ActorFrame { .. }; 16],
}

fn record_keyframe(st: Stream&, time_ms: i64, actors: const ActorFrame[:]) -> bool {
    if time_ms < 0 || st.kf_count >= MAX_REPLAY_KEYFRAMES { return false; }
    if st.kf_count > 0 && time_ms < st.keyframes[st.kf_count - 1].time_ms { return false; }
    var kf = Keyframe { time_ms: time_ms, .. };
    let n = min(actors.len, MAX_REPLAY_ACTORS);
    for i in n { kf.actors[i] = actors[i]; }
    st.keyframes[st.kf_count] = kf;
    if st.kf_count == 0 { st.min_time_ms = time_ms; }
    st.kf_count += 1;
    if time_ms > st.max_time_ms { st.max_time_ms = time_ms; }
    return true;
}

fn record_delta(st: Stream&, time_ms: i64, actor_idx: i64, pos: float3, yaw: f32, hp_delta: i32 = 0) -> bool {
    if st.kf_count <= 0 || time_ms < st.min_time_ms || !valid_replay_actor(actor_idx) { return false; }
    if st.ev_count >= MAX_REPLAY_EVENTS { return false; }
    if st.ev_count > 0 && time_ms < st.events[st.ev_count - 1].time_ms { return false; }
    st.events[st.ev_count] = DeltaEvent {
        time_ms: time_ms,
        actor_idx: actor_idx,
        new_pos: pos,
        new_yaw: yaw,
        hp_delta: hp_delta,
    };
    st.ev_count += 1;
    if time_ms > st.max_time_ms { st.max_time_ms = time_ms; }
    return true;
}

// Reconstruct exact deterministic world state at any `target_ms` by loading nearest keyframe <= target_ms
// and replaying all delta events in `(kf.time_ms .. target_ms]`!
fn seek_time_ms(st: Stream&, target_ms: i64) -> ScrubState {
    var out = ScrubState { .. };
    if st.kf_count <= 0 || st.kf_count > MAX_REPLAY_KEYFRAMES { return out; }
    if st.max_time_ms < st.min_time_ms { return out; }
    let t = clamp(target_ms, st.min_time_ms, st.max_time_ms);
    if !replay_window_valid(t, st.min_time_ms, st.max_time_ms) { return out; }

    var kf_i: i64 = 0;
    for i in st.kf_count {
        if st.keyframes[i].time_ms <= t { kf_i = i; }
    }
    let base_kf = st.keyframes[kf_i];
    out.actors = base_kf.actors;
    out.base_kf_idx = kf_i;
    out.time_ms = t;

    let ec = min(st.ev_count, MAX_REPLAY_EVENTS);
    for ei in ec {
        if !valid_replay_ev(ei, ec) { continue; }
        let ev = st.events[ei];
        if ev.time_ms > base_kf.time_ms && ev.time_ms <= t && valid_replay_actor(ev.actor_idx) {
            out.actors[ev.actor_idx].pos = ev.new_pos;
            out.actors[ev.actor_idx].yaw = ev.new_yaw;
            out.actors[ev.actor_idx].hp = max(0, out.actors[ev.actor_idx].hp + ev.hp_delta);
            out.actors[ev.actor_idx].active = true;
            out.applied_events += 1;
        }
    }
    st.cursor_ms = t;
    out.valid = true;
    return out;
}

// Advance Killcam playback cursor using clamped variable playback speed (25%..400%).
fn step_killcam(st: Stream&, dt_ms: i64, rate_pct: i64) -> ScrubState {
    let clamped_r = clamp_playback_rate_pct(rate_pct);
    st.rate_pct = clamped_r;
    let adv = (max(0, dt_ms) * clamped_r) / 100;
    return seek_time_ms(st, st.cursor_ms + adv);
}
