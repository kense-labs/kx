// Pure-K Godot-faithful Tween (12 TransitionTypes x 4 EaseTypes, Parallel/Chain/Loop/Delay),
// Multi-Track Keyframe AnimationPlayer (Step/Linear/Cubic), and AnimationTree Cross-Fade State Machine (KRun-safe).
namespace tween;

import std;
import vec;
import math;

let PI_F: f32 = 3.14159265;

// Godot Tween::TransitionType (12 curves!)
let TRANS_LINEAR:  i32 = 0;
let TRANS_SINE:    i32 = 1;
let TRANS_QUINT:   i32 = 2;
let TRANS_QUART:   i32 = 3;
let TRANS_QUAD:    i32 = 4;
let TRANS_EXPO:    i32 = 5;
let TRANS_ELASTIC: i32 = 6;
let TRANS_CUBIC:   i32 = 7;
let TRANS_CIRC:    i32 = 8;
let TRANS_BOUNCE:  i32 = 9;
let TRANS_BACK:    i32 = 10;
let TRANS_SPRING:  i32 = 11;

// Godot Tween::EaseType
let EASE_IN:     i32 = 0;
let EASE_OUT:    i32 = 1;
let EASE_IN_OUT: i32 = 2;
let EASE_OUT_IN: i32 = 3;

// Property targets for declarative node tweens
let PROP_POS:   i32 = 0;
let PROP_ROT:   i32 = 1; // Euler degrees
let PROP_SCALE: i32 = 2;
let PROP_VALUE: i32 = 3; // Scalar in .x

// Keyframe interpolation modes (AnimationPlayer)
let INTERP_STEP:   i32 = 0;
let INTERP_LINEAR: i32 = 1;
let INTERP_CUBIC:  i32 = 2;

fn trans_from_name(s: const u8[:]) -> i32 {
    if s == "sine"    { return TRANS_SINE; }
    if s == "quint"   { return TRANS_QUINT; }
    if s == "quart"   { return TRANS_QUART; }
    if s == "quad"    { return TRANS_QUAD; }
    if s == "expo"    { return TRANS_EXPO; }
    if s == "elastic" { return TRANS_ELASTIC; }
    if s == "cubic"   { return TRANS_CUBIC; }
    if s == "circ"    { return TRANS_CIRC; }
    if s == "bounce"  { return TRANS_BOUNCE; }
    if s == "back"    { return TRANS_BACK; }
    if s == "spring"  { return TRANS_SPRING; }
    return TRANS_LINEAR;
}

fn ease_from_name(s: const u8[:]) -> i32 {
    if s == "in"     { return EASE_IN; }
    if s == "in_out" { return EASE_IN_OUT; }
    if s == "out_in" { return EASE_OUT_IN; }
    return EASE_OUT;
}

fn prop_from_name(s: const u8[:]) -> i32 {
    if s == "rot" || s == "rotation" { return PROP_ROT; }
    if s == "scale"                  { return PROP_SCALE; }
    if s == "value"                  { return PROP_VALUE; }
    return PROP_POS;
}

fn bounce_out_unit(u_in: f32) -> f32 {
    var u = u_in;
    if u < (1.0 / 2.75) {
        return 7.5625 * u * u;
    } else if u < (2.0 / 2.75) {
        u -= 1.5 / 2.75;
        return 7.5625 * u * u + 0.75;
    } else if u < (2.5 / 2.75) {
        u -= 2.25 / 2.75;
        return 7.5625 * u * u + 0.9375;
    }
    u -= 2.625 / 2.75;
    return 7.5625 * u * u + 0.984375;
}

// Evaluate unit ease-IN curve f(t) on t in [0, 1].
fn eval_in(trans: i32, t: f32) -> f32 {
    if t <= 0.0 { return 0.0; }
    if t >= 1.0 { return 1.0; }
    if trans == TRANS_LINEAR { return t; }
    if trans == TRANS_SINE   { return 1.0 - cos(t * PI_F * 0.5); }
    if trans == TRANS_QUAD   { return t * t; }
    if trans == TRANS_CUBIC  { return t * t * t; }
    if trans == TRANS_QUART  { let t2 = t * t; return t2 * t2; }
    if trans == TRANS_QUINT  { let t2 = t * t; return t2 * t2 * t; }
    let two: f32 = 2.0;
    if trans == TRANS_EXPO   { let e: f32 = 10.0 * (t - 1.0); return pow(two, e); }
    if trans == TRANS_CIRC   { return 1.0 - sqrt(max(0.0, 1.0 - t * t)); }
    if trans == TRANS_BACK {
        let s: f32 = 1.70158;
        return t * t * ((s + 1.0) * t - s);
    }
    if trans == TRANS_ELASTIC {
        let e: f32 = 10.0 * (t - 1.0);
        return -pow(two, e) * sin(((t - 1.075) * 2.0 * PI_F) / 0.3);
    }
    if trans == TRANS_BOUNCE {
        return 1.0 - bounce_out_unit(1.0 - t);
    }
    if trans == TRANS_SPRING {
        let decay = exp(-6.0 * (1.0 - t));
        return 1.0 - decay * cos((1.0 - t) * PI_F * 3.5);
    }
    return t;
}

// Formal transition & ease enum clamps (native K compiler + SMT verified).
fn clamp_trans_type(trans: i32) -> i32
    ensures result >= TRANS_LINEAR && result <= TRANS_SPRING
{
    if trans < TRANS_LINEAR || trans > TRANS_SPRING { return TRANS_LINEAR; }
    return trans;
}

fn clamp_ease_type(ease: i32) -> i32
    ensures result >= EASE_IN && result <= EASE_OUT_IN
{
    if ease < EASE_IN || ease > EASE_OUT_IN { return EASE_OUT; }
    return ease;
}

// Exact Godot `Tween::run_equation` combining TransitionType x EaseType!
fn sample_curve(trans_in: i32, ease_in: i32, t_raw: f32) -> f32 {
    let trans = clamp_trans_type(trans_in);
    let ease = clamp_ease_type(ease_in);
    let t = clamp(t_raw, 0.0, 1.0);
    if trans == TRANS_LINEAR { return t; }
    if ease == EASE_IN {
        return eval_in(trans, t);
    }
    if ease == EASE_OUT {
        return 1.0 - eval_in(trans, 1.0 - t);
    }
    if ease == EASE_IN_OUT {
        if t < 0.5 { return 0.5 * eval_in(trans, t * 2.0); }
        return 1.0 - 0.5 * eval_in(trans, (1.0 - t) * 2.0);
    }
    // EASE_OUT_IN
    if t < 0.5 { return 0.5 * (1.0 - eval_in(trans, 1.0 - t * 2.0)); }
    return 0.5 + 0.5 * eval_in(trans, (t - 0.5) * 2.0);
}

struct Tweener {
    active:     bool   = true,
    target_id:  u8[32] = [0; 32],
    target_len: i64    = 0,
    prop:       i32    = PROP_POS,
    from_v:     float3 = float3 { 0.0, 0.0, 0.0 },
    to_v:       float3 = float3 { 0.0, 0.0, 0.0 },
    current_v:  float3 = float3 { 0.0, 0.0, 0.0 },
    duration:   f32    = 1.0,
    delay:      f32    = 0.0,
    elapsed:    f32    = 0.0,
    trans:      i32    = TRANS_CUBIC,
    ease:       i32    = EASE_IN_OUT,
    step_group: i32    = 0,    // identical step_group runs in parallel; next group waits!
    loops:      i32    = 1,    // <= 0 means infinite loop
    ping_pong:  bool   = false,
    loop_done:  i32    = 0,
    finished:   bool   = false,
    seeded:     bool   = false,
}

root struct Runner {
    items:       Tweener[>..] = [],
    cur_group:   i32          = 0,
    paused:      bool         = false,
    finished_ct: i64          = 0,
}

fn copy_id(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = min(src.len, 32);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn clear(r: Runner&) {
    r.items.clear();
    r.cur_group = 0;
    r.finished_ct = 0;
}

fn add_tweener(r: Runner&, target: const u8[:], prop: i32, from_v: float3, to_v: float3,
               duration: f32, trans: i32 = TRANS_CUBIC, ease: i32 = EASE_IN_OUT,
               delay: f32 = 0.0, parallel: bool = true, loops: i32 = 1,
               ping_pong: bool = false, seeded: bool = true) -> i64 {
    var grp: i32 = 0;
    if r.items.len > 0 {
        let last_g = r.items[r.items.len - 1].step_group;
        grp = if parallel { last_g } else { last_g + 1 };
    }
    var tw = Tweener {
        active: true,
        prop: prop,
        from_v: from_v,
        to_v: to_v,
        current_v: from_v,
        duration: max(0.001, duration),
        delay: max(0.0, delay),
        elapsed: 0.0,
        trans: trans,
        ease: ease,
        step_group: grp,
        loops: loops,
        ping_pong: ping_pong,
        seeded: seeded,
        ..
    };
    tw.target_len = copy_id(target, tw.target_id);
    let idx = r.items.len;
    r.items.push(tw);
    return idx;
}

// Advance all active tweeners in the current step group; advance group when all finish.
fn step(r: Runner&, dt: f32) -> i64 {
    if r.paused || dt <= 0.0 || r.items.len == 0 { return 0; }
    var newly_finished: i64 = 0;
    var any_in_group = false;
    var all_done_in_group = true;

    for i in r.items.len {
        if !r.items[i].active || r.items[i].step_group != r.cur_group { continue; }
        any_in_group = true;
        if r.items[i].finished { continue; }
        r.items[i].elapsed += dt;
        let active_t = r.items[i].elapsed - r.items[i].delay;
        if active_t <= 0.0 {
            all_done_in_group = false;
            continue;
        }
        let dur = r.items[i].duration;
        let raw_cycles = active_t / dur;
        let cyc = floor(raw_cycles) as i32;
        if r.items[i].loops > 0 && cyc >= r.items[i].loops {
            let end_k: f32 = if r.items[i].ping_pong && (r.items[i].loops % 2 == 0) { 0.0 } else { 1.0 };
            r.items[i].current_v = r.items[i].from_v + (r.items[i].to_v - r.items[i].from_v) * float3 { end_k, end_k, end_k };
            r.items[i].finished = true;
            r.items[i].loop_done = r.items[i].loops;
            r.finished_ct += 1;
            newly_finished += 1;
            continue;
        }
        all_done_in_group = false;
        r.items[i].loop_done = cyc;
        var u = raw_cycles - cyc;
        if r.items[i].ping_pong && (cyc % 2 == 1) { u = 1.0 - u; }
        let k = sample_curve(r.items[i].trans, r.items[i].ease, u);
        r.items[i].current_v = r.items[i].from_v + (r.items[i].to_v - r.items[i].from_v) * float3 { k, k, k };
    }
    if any_in_group && all_done_in_group {
        r.cur_group += 1;
    }
    return newly_finished;
}

// --- Godot AnimationPlayer Multi-Track Keyframe Clips & AnimationTree Cross-Fade State Machine ---

let MAX_TRACK_KEYS:   i64 = 32;
let MAX_CLIP_TRACKS:  i64 = 8;
let MAX_CLIP_EVENTS:  i64 = 16;
let MAX_BLEND_PTS:    i64 = 8;

struct Keyframe {
    time:  f32    = 0.0,
    value: float3 = float3 { 0.0, 0.0, 0.0 },
}

struct EventKey {
    time:     f32 = 0.0,
    event_id: i32 = 0,
}

struct Track {
    target_id:  u8[32]       = [0; 32],
    target_len: i64          = 0,
    prop:       i32          = PROP_POS,
    interp:     i32          = INTERP_LINEAR,
    keys:       Keyframe[32] = [Keyframe { .. }; 32],
    key_count:  i64          = 0,
}

struct AnimClip {
    name:        u8[32]       = [0; 32],
    name_len:    i64          = 0,
    length:      f32          = 1.0,
    looping:     bool         = true,
    tracks:      Track[8]     = [Track { .. }; 8],
    track_count: i64          = 0,
    events:      EventKey[16] = [EventKey { .. }; 16],
    event_count: i64          = 0,
}

fn push_key(tr: Track&, time: f32, value: float3) -> bool {
    if tr.key_count >= MAX_TRACK_KEYS { return false; }
    tr.keys[tr.key_count] = Keyframe { time: time, value: value };
    tr.key_count += 1;
    return true;
}

fn push_track(clip: AnimClip&, tr: Track) -> bool {
    if clip.track_count >= MAX_CLIP_TRACKS { return false; }
    clip.tracks[clip.track_count] = tr;
    clip.track_count += 1;
    return true;
}

fn push_event(clip: AnimClip&, time: f32, event_id: i32) -> bool {
    if clip.event_count >= MAX_CLIP_EVENTS { return false; }
    clip.events[clip.event_count] = EventKey { time: time, event_id: event_id };
    clip.event_count += 1;
    return true;
}

// Poll keyframe event/footstep triggers crossed in interval (prev_t, cur_t] (handles loop wrap!).
fn poll_clip_events(clip: const AnimClip&, prev_t: f32, cur_t: f32, out_ids: i32[>..]&) -> i64 {
    out_ids.clear();
    for i in clip.event_count {
        let et = clip.events[i].time;
        let hit = if cur_t >= prev_t {
            et > prev_t && et <= cur_t
        } else {
            et > prev_t || et <= cur_t
        };
        if hit { out_ids.push(clip.events[i].event_id); }
    }
    return out_ids.len;
}

fn eval_track(tr: const Track&, t_in: f32) -> float3 {
    let n = tr.key_count;
    if n == 0 { return float3 { 0.0, 0.0, 0.0 }; }
    if n == 1 || t_in <= tr.keys[0].time { return tr.keys[0].value; }
    if t_in >= tr.keys[n - 1].time { return tr.keys[n - 1].value; }
    var hi: i64 = 1;
    while hi < n && tr.keys[hi].time < t_in { hi += 1; }
    let lo = hi - 1;
    let k0 = tr.keys[lo];
    let k1 = tr.keys[hi];
    if tr.interp == INTERP_STEP { return k0.value; }
    let span = max(0.0001, k1.time - k0.time);
    let u = clamp((t_in - k0.time) / span, 0.0, 1.0);
    if tr.interp == INTERP_CUBIC {
        // Catmull-Rom / Hermite smooth C1 spline through keyframes
        let p0 = tr.keys[max(0, lo - 1)].value;
        let p1 = k0.value;
        let p2 = k1.value;
        let p3 = tr.keys[min(n - 1, hi + 1)].value;
        let u2 = u * u;
        let u3 = u2 * u;
        let c0 = (-0.5 * u3 + u2 - 0.5 * u);
        let c1 = ( 1.5 * u3 - 2.5 * u2 + 1.0);
        let c2 = (-1.5 * u3 + 2.0 * u2 + 0.5 * u);
        let c3 = ( 0.5 * u3 - 0.5 * u2);
        return p0 * float3 { c0, c0, c0 } + p1 * float3 { c1, c1, c1 }
             + p2 * float3 { c2, c2, c2 } + p3 * float3 { c3, c3, c3 };
    }
    return k0.value + (k1.value - k0.value) * float3 { u, u, u };
}

// Godot AnimationNodeStateMachine cross-fading smoothly between two active AnimClips!
root struct StateMachine {
    clips:       AnimClip[>..] = [],
    cur_clip:    i64           = -1,
    prev_clip:   i64           = -1,
    cur_time:    f32           = 0.0,
    prev_time:   f32           = 0.0,
    blend_dur:   f32           = 0.25,
    blend_t:     f32           = 1.0,
    speed_scale: f32           = 1.0,
}

fn add_clip(sm: StateMachine&, clip: AnimClip) -> i64 {
    let idx = sm.clips.len;
    sm.clips.push(clip);
    if sm.cur_clip < 0 { sm.cur_clip = idx; }
    return idx;
}

fn travel(sm: StateMachine&, clip_idx: i64, blend_sec: f32 = 0.25) -> bool {
    if clip_idx < 0 || clip_idx >= sm.clips.len { return false; }
    if clip_idx == sm.cur_clip { return true; }
    sm.prev_clip = sm.cur_clip;
    sm.prev_time = sm.cur_time;
    sm.cur_clip  = clip_idx;
    sm.cur_time  = 0.0;
    sm.blend_dur = max(0.001, blend_sec);
    sm.blend_t   = if blend_sec <= 0.001 { 1.0 } else { 0.0 };
    return true;
}

fn advance_time(t: f32, len: f32, looping: bool) -> f32 {
    if len <= 0.0001 { return 0.0; }
    if looping {
        var r = t - floor(t / len) * len;
        if r < 0.0 { r += len; }
        return r;
    }
    return clamp(t, 0.0, len);
}

fn step_state_machine(sm: StateMachine&, dt: f32) {
    if sm.cur_clip < 0 || sm.cur_clip >= sm.clips.len || dt <= 0.0 { return; }
    let d = dt * sm.speed_scale;
    sm.cur_time = advance_time(sm.cur_time + d, sm.clips[sm.cur_clip].length, sm.clips[sm.cur_clip].looping);
    if sm.prev_clip >= 0 && sm.prev_clip < sm.clips.len && sm.blend_t < 1.0 {
        sm.prev_time = advance_time(sm.prev_time + d, sm.clips[sm.prev_clip].length, sm.clips[sm.prev_clip].looping);
        sm.blend_t = min(1.0, sm.blend_t + dt / sm.blend_dur);
        if sm.blend_t >= 1.0 { sm.prev_clip = -1; }
    }
}

fn sample_state_machine(sm: const StateMachine&, track_idx: i64) -> float3 {
    if sm.cur_clip < 0 || sm.cur_clip >= sm.clips.len { return float3 { 0.0, 0.0, 0.0 }; }
    let cclip = sm.clips[sm.cur_clip];
    if track_idx < 0 || track_idx >= cclip.track_count { return float3 { 0.0, 0.0, 0.0 }; }
    let cur_v = eval_track(cclip.tracks[track_idx], sm.cur_time);
    if sm.prev_clip >= 0 && sm.prev_clip < sm.clips.len && sm.blend_t < 1.0 {
        let pclip = sm.clips[sm.prev_clip];
        if track_idx < pclip.track_count {
            let prev_v = eval_track(pclip.tracks[track_idx], sm.prev_time);
            let w = sample_curve(TRANS_CUBIC, EASE_IN_OUT, sm.blend_t);
            return prev_v + (cur_v - prev_v) * float3 { w, w, w };
        }
    }
    return cur_v;
}

// --- Godot AnimationNodeBlendSpace1D & BlendSpace2D ---

struct BlendPoint1D {
    pos:      f32 = 0.0,
    clip_idx: i64 = 0,
}

struct BlendSpace1D {
    pts:   BlendPoint1D[8] = [BlendPoint1D { .. }; 8],
    count: i64             = 0,
}

fn add_blend_point_1d(bs: BlendSpace1D&, pos: f32, clip_idx: i64) -> bool {
    if bs.count >= MAX_BLEND_PTS { return false; }
    var ins = bs.count;
    while ins > 0 && bs.pts[ins - 1].pos > pos {
        bs.pts[ins] = bs.pts[ins - 1];
        ins -= 1;
    }
    bs.pts[ins] = BlendPoint1D { pos: pos, clip_idx: clip_idx };
    bs.count += 1;
    return true;
}

fn sample_blend_1d(bs: const BlendSpace1D&, sm: const StateMachine&, param: f32, track_idx: i64, sample_t: f32) -> float3 {
    if bs.count <= 0 || sm.clips.len == 0 { return float3 { 0.0, 0.0, 0.0 }; }
    if bs.count == 1 || param <= bs.pts[0].pos {
        let ci = clamp(bs.pts[0].clip_idx, 0, sm.clips.len - 1);
        let c = sm.clips[ci];
        if track_idx < 0 || track_idx >= c.track_count { return float3 { 0.0, 0.0, 0.0 }; }
        return eval_track(c.tracks[track_idx], advance_time(sample_t, c.length, c.looping));
    }
    if param >= bs.pts[bs.count - 1].pos {
        let ci = clamp(bs.pts[bs.count - 1].clip_idx, 0, sm.clips.len - 1);
        let c = sm.clips[ci];
        if track_idx < 0 || track_idx >= c.track_count { return float3 { 0.0, 0.0, 0.0 }; }
        return eval_track(c.tracks[track_idx], advance_time(sample_t, c.length, c.looping));
    }
    var hi: i64 = 1;
    while hi < bs.count && bs.pts[hi].pos < param { hi += 1; }
    let lo = hi - 1;
    let span = max(0.0001, bs.pts[hi].pos - bs.pts[lo].pos);
    let w = clamp((param - bs.pts[lo].pos) / span, 0.0, 1.0);
    let c0 = sm.clips[clamp(bs.pts[lo].clip_idx, 0, sm.clips.len - 1)];
    let c1 = sm.clips[clamp(bs.pts[hi].clip_idx, 0, sm.clips.len - 1)];
    if track_idx < 0 || track_idx >= c0.track_count || track_idx >= c1.track_count { return float3 { 0.0, 0.0, 0.0 }; }
    let v0 = eval_track(c0.tracks[track_idx], advance_time(sample_t, c0.length, c0.looping));
    let v1 = eval_track(c1.tracks[track_idx], advance_time(sample_t, c1.length, c1.looping));
    return v0 + (v1 - v0) * float3 { w, w, w };
}

struct BlendPoint2D {
    pos:      float2 = float2 { 0.0, 0.0 },
    clip_idx: i64    = 0,
}

struct BlendSpace2D {
    pts:   BlendPoint2D[8] = [BlendPoint2D { .. }; 8],
    count: i64             = 0,
}

fn add_blend_point_2d(bs: BlendSpace2D&, pos: float2, clip_idx: i64) -> bool {
    if bs.count >= MAX_BLEND_PTS { return false; }
    bs.pts[bs.count] = BlendPoint2D { pos: pos, clip_idx: clip_idx };
    bs.count += 1;
    return true;
}

// Smooth inverse-distance-weighted 2D directional locomotion blend (exact at every sample point!).
fn sample_blend_2d(bs: const BlendSpace2D&, sm: const StateMachine&, param: float2, track_idx: i64, sample_t: f32) -> float3 {
    if bs.count <= 0 || sm.clips.len == 0 { return float3 { 0.0, 0.0, 0.0 }; }
    var acc = float3 { 0.0, 0.0, 0.0 };
    var wsum: f32 = 0.0;
    for i in bs.count {
        let ci = clamp(bs.pts[i].clip_idx, 0, sm.clips.len - 1);
        let c = sm.clips[ci];
        if track_idx < 0 || track_idx >= c.track_count { continue; }
        let v = eval_track(c.tracks[track_idx], advance_time(sample_t, c.length, c.looping));
        let d = length(param - bs.pts[i].pos);
        if d < 0.0005 { return v; }
        let w = 1.0 / (d * d);
        acc = acc + v * float3 { w, w, w };
        wsum += w;
    }
    if wsum <= 0.0001 { return float3 { 0.0, 0.0, 0.0 }; }
    return acc * float3 { 1.0 / wsum, 1.0 / wsum, 1.0 / wsum };
}
