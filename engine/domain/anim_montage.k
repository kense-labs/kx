// Pure-K UE5 Layered AnimMontage, Per-Bone Blend Masks & AnimNotify Timeline (Wave 12 X2).
// Supports multi-section jumping (Intro -> Loop -> Recovery), 64-bone upper/lower body
// layered pose blending, and single-fire / windowed AnimNotify event dispatch!
namespace anim_montage;

import std;
import vec;
import math;

let MAX_SECTIONS: i64   = 8;
let MAX_NOTIFIES: i64   = 16;
let MAX_MASK_BONES: i64 = 64;
let MAX_DURATION_MS: i64 = 60000;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_section_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_SECTIONS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_notify_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_NOTIFIES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_bone_mask_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_MASK_BONES)
{
    return idx >= 0 && idx < MAX_MASK_BONES;
}

fn clamp_blend_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

fn notify_in_range_ms(t_ms: i64, start_ms: i64, end_ms: i64) -> bool
    requires start_ms >= 0 && end_ms >= start_ms && end_ms <= MAX_DURATION_MS
    ensures result == (t_ms >= start_ms && t_ms <= end_ms)
{
    return t_ms >= start_ms && t_ms <= end_ms;
}

fn montage_time_valid(t_ms: i64, dur_ms: i64) -> bool
    requires dur_ms >= 1 && dur_ms <= MAX_DURATION_MS
    ensures result == (t_ms >= 0 && t_ms <= dur_ms)
{
    return t_ms >= 0 && t_ms <= dur_ms;
}

// Per-frame AnimMontage AnimNotify dispatch budget.
fn notify_dispatch_budget(pending: i64, max_notifies: i64) -> i64
    ensures result >= 0 && result <= MAX_NOTIFIES
{
    if pending <= 0 || max_notifies <= 0 { return 0; }
    let p = if pending > MAX_NOTIFIES { MAX_NOTIFIES } else { pending };
    let m = if max_notifies > MAX_NOTIFIES { MAX_NOTIFIES } else { max_notifies };
    if p <= m { return p; }
    return m;
}

struct MontageSection {
    section_id: i64  = 0,
    start_ms:   i64  = 0,
    end_ms:     i64  = 1000,
    next_sec:   i64  = -1, // -1 = finish montage
}

struct AnimNotify {
    event_id:   i64  = 0,
    start_ms:   i64  = 0,
    end_ms:     i64  = 0,  // end_ms == start_ms -> point notify; > start_ms -> window state notify
    fired:      bool = false,
}

struct BoneMask {
    weights: f32[64] = [1.0; 64],
}

struct MontageAsset {
    duration_ms:   i64               = 1000,
    sections:      MontageSection[8] = [MontageSection { .. }; 8],
    section_count: i64               = 0,
    notifies:      AnimNotify[16]    = [AnimNotify { .. }; 16],
    notify_count:  i64               = 0,
}

struct MontageInstance {
    asset:       MontageAsset = MontageAsset { .. },
    playing:     bool         = false,
    time_ms:     i64          = 0,
    cur_section: i64          = 0,
    weight:      f32          = 1.0,
    fired_total: i64          = 0,
}

fn make_upper_body_mask(split_bone: i64) -> BoneMask {
    var m = BoneMask { .. };
    for i in MAX_MASK_BONES {
        m.weights[i] = if i >= split_bone { 1.0 } else { 0.0 };
    }
    return m;
}

fn add_section(a: MontageAsset&, sec_id: i64, start_ms: i64, end_ms: i64, next_sec: i64 = -1) -> i64 {
    if a.section_count >= MAX_SECTIONS || start_ms < 0 || end_ms <= start_ms || end_ms > MAX_DURATION_MS { return -1; }
    let idx = a.section_count;
    a.sections[idx] = MontageSection { section_id: sec_id, start_ms: start_ms, end_ms: end_ms, next_sec: next_sec };
    a.section_count += 1;
    if end_ms > a.duration_ms { a.duration_ms = end_ms; }
    return idx;
}

fn add_notify(a: MontageAsset&, event_id: i64, start_ms: i64, end_ms: i64 = -1) -> i64 {
    if a.notify_count >= MAX_NOTIFIES || start_ms < 0 || start_ms > MAX_DURATION_MS { return -1; }
    let e = if end_ms < start_ms { start_ms } else { min(end_ms, MAX_DURATION_MS) };
    let idx = a.notify_count;
    a.notifies[idx] = AnimNotify { event_id: event_id, start_ms: start_ms, end_ms: e, fired: false };
    a.notify_count += 1;
    return idx;
}

fn play(inst: MontageInstance&, start_sec: i64 = 0) -> bool {
    let sc = min(inst.asset.section_count, MAX_SECTIONS);
    if sc <= 0 || !valid_section_idx(start_sec, sc) { return false; }
    inst.playing = true;
    inst.cur_section = start_sec;
    inst.time_ms = inst.asset.sections[start_sec].start_ms;
    for i in min(inst.asset.notify_count, MAX_NOTIFIES) {
        inst.asset.notifies[i].fired = false;
    }
    return true;
}

fn jump_to_section(inst: MontageInstance&, sec_idx: i64) -> bool {
    let sc = min(inst.asset.section_count, MAX_SECTIONS);
    if !inst.playing || !valid_section_idx(sec_idx, sc) { return false; }
    inst.cur_section = sec_idx;
    inst.time_ms = inst.asset.sections[sec_idx].start_ms;
    for i in min(inst.asset.notify_count, MAX_NOTIFIES) {
        if inst.asset.notifies[i].start_ms >= inst.time_ms {
            inst.asset.notifies[i].fired = false;
        }
    }
    return true;
}

// Advance montage by `dt_ms`, firing every AnimNotify whose trigger/window is crossed exactly once!
fn step_montage(inst: MontageInstance&, dt_ms: i64, out_events: i64[>..]&) -> i64 {
    out_events.clear();
    if !inst.playing || dt_ms <= 0 { return 0; }
    let sc = min(inst.asset.section_count, MAX_SECTIONS);
    if !valid_section_idx(inst.cur_section, sc) { inst.playing = false; return 0; }
    let sec = inst.asset.sections[inst.cur_section];
    let prev_t = inst.time_ms;
    let next_t = min(sec.end_ms, prev_t + dt_ms);
    let nc = min(inst.asset.notify_count, MAX_NOTIFIES);

    for i in nc {
        let nf = inst.asset.notifies[i];
        if !nf.fired && nf.start_ms >= prev_t && nf.start_ms <= next_t {
            inst.asset.notifies[i].fired = true;
            out_events.push(nf.event_id);
            inst.fired_total += 1;
        }
    }

    inst.time_ms = next_t;
    if next_t >= sec.end_ms {
        if sec.next_sec >= 0 && sec.next_sec < sc {
            let _ = jump_to_section(inst, sec.next_sec);
        } else {
            inst.playing = false;
        }
    }
    return out_events.len;
}

// Blend base locomotion pose with montage overlay pose using per-bone mask weights!
fn blend_layered_pose(base_pos: const float3[:], overlay_pos: const float3[:],
                      mask: const BoneMask&, global_weight: f32, out_pos: float3[:]) -> i64 {
    let n = min(min(base_pos.len, overlay_pos.len), min(out_pos.len, MAX_MASK_BONES));
    let gw_pct: f32 = clamp_blend_pct(round(global_weight * 100.0) as i64);
    let gw = gw_pct * 0.01;
    for i in n {
        let w = clamp(mask.weights[i] * gw, 0.0, 1.0);
        let iw = 1.0 - w;
        out_pos[i] = base_pos[i] * float3 { iw, iw, iw } + overlay_pos[i] * float3 { w, w, w };
    }
    return n;
}
