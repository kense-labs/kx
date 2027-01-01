// Pure-K UE5.5 GameplayCueManager Semantic VFX/Audio Presentation Router (KRun-safe).
// Decouples GAS abilities/status effects from rendering & audio via cooldown-throttled Instant Bursts,
// spatial distance culling, and leak-free reference-counted WhileActive persistent cues.
namespace gameplay_cues;

import std;
import vec;

let MAX_CUE_SLOTS: i64 = 64;

let CUE_EV_NONE:   i64 = 0;
let CUE_EV_BURST:  i64 = 1;
let CUE_EV_ACTIVE: i64 = 2; // Fired strictly on 0 -> 1 transition
let CUE_EV_REMOVE: i64 = 3; // Fired strictly on 1 -> 0 transition

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_cue_slot(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_CUE_SLOTS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn cue_ref_inc_bounded(cur: i64) -> i64
    requires cur >= 0 && cur < 1000
    ensures result == cur + 1 && result > 0
{
    return cur + 1;
}

fn cue_ref_dec_nonneg(cur: i64) -> i64
    requires cur >= 0 && cur <= 1000
    ensures result >= 0 && result <= cur
{
    if cur == 0 { return 0; }
    return cur - 1;
}

fn cue_active_iff_pos(rc: i64) -> bool
    requires rc >= 0
    ensures result == (rc > 0)
{
    return rc > 0;
}

fn burst_within_budget(used: i64, budget: i64) -> bool
    requires used >= 0 && budget >= 0 && budget <= 1000
    ensures result == (used < budget)
{
    return used < budget;
}

fn cooldown_elapsed(now_ms: i64, last_ms: i64, cd_ms: i64) -> bool
    requires now_ms >= 0 && now_ms <= 1000000000 && last_ms >= -1000000 && last_ms <= 1000000000 && cd_ms >= 0 && cd_ms <= 1000000
    ensures result == (now_ms - last_ms >= cd_ms)
{
    return now_ms - last_ms >= cd_ms;
}

// Per-frame GameplayCue instant burst VFX/audio spawn budget.
fn cue_burst_budget(queued: i64, max_bursts: i64) -> i64
    ensures result >= 0 && result <= MAX_CUE_SLOTS
{
    if queued <= 0 || max_bursts <= 0 { return 0; }
    let q = if queued > MAX_CUE_SLOTS { MAX_CUE_SLOTS } else { queued };
    let m = if max_bursts > MAX_CUE_SLOTS { MAX_CUE_SLOTS } else { max_bursts };
    if q <= m { return q; }
    return m;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct CueSlot {
    cue_tag:      i64  = 0,
    ref_count:    i64  = 0,
    active:       bool = false,
    cooldown_ms:  i64  = 50,
    last_fire_ms: i64  = -10000,
    burst_count:  i64  = 0,
}

struct CueManager {
    slots:          CueSlot[64] = [CueSlot { .. }; 64],
    slot_count:     i64         = 0,
    frame_bursts:   i64         = 0,
    burst_budget:   i64         = 8,
    max_dist_m:     f32         = 60.0,
    on_active_cnt:  i64         = 0,
    on_remove_cnt:  i64         = 0,
    culled_bursts:  i64         = 0,
}

fn begin_cue_frame(mgr: CueManager&) {
    mgr.frame_bursts = 0;
}

fn register_cue(mgr: CueManager&, cue_tag: i64, cooldown_ms: i64) -> i64 {
    if mgr.slot_count >= MAX_CUE_SLOTS { return -1; }
    let idx = mgr.slot_count;
    mgr.slots[idx] = CueSlot {
        cue_tag: cue_tag, cooldown_ms: clamp(cooldown_ms, 0, 1000000), last_fire_ms: -1000000, ..
    };
    mgr.slot_count += 1;
    return idx;
}

fn find_cue(mgr: const CueManager&, cue_tag: i64) -> i64 {
    let n = min(mgr.slot_count, MAX_CUE_SLOTS);
    for i in n {
        if mgr.slots[i].cue_tag == cue_tag { return i; }
    }
    return -1;
}

// Execute an Instant Burst cue with spatial culling, cooldown throttling & per-frame budget enforcement.
fn execute_burst_cue(mgr: CueManager&, cue_tag: i64, pos: float3, listener_pos: float3, now_ms: i64) -> i64 {
    let idx = find_cue(mgr, cue_tag);
    let n = min(mgr.slot_count, MAX_CUE_SLOTS);
    if !valid_cue_slot(idx, n) { return CUE_EV_NONE; }
    if length(pos - listener_pos) > mgr.max_dist_m {
        mgr.culled_bursts += 1;
        return CUE_EV_NONE;
    }
    let bud = clamp(mgr.burst_budget, 0, 1000);
    if !burst_within_budget(mgr.frame_bursts, bud) {
        mgr.culled_bursts += 1;
        return CUE_EV_NONE;
    }
    let now_c = clamp(now_ms, 0, 1000000000);
    let last_c = clamp(mgr.slots[idx].last_fire_ms, -1000000, 1000000000);
    let cd_c = clamp(mgr.slots[idx].cooldown_ms, 0, 1000000);
    if !cooldown_elapsed(now_c, last_c, cd_c) {
        mgr.culled_bursts += 1;
        return CUE_EV_NONE;
    }
    mgr.slots[idx].last_fire_ms = now_c;
    mgr.slots[idx].burst_count += 1;
    mgr.frame_bursts += 1;
    return CUE_EV_BURST;
}

// Add persistent WhileActive cue reference: fires CUE_EV_ACTIVE strictly on 0 -> 1 transition!
fn add_while_active_cue(mgr: CueManager&, cue_tag: i64) -> i64 {
    let idx = find_cue(mgr, cue_tag);
    let n = min(mgr.slot_count, MAX_CUE_SLOTS);
    if !valid_cue_slot(idx, n) { return CUE_EV_NONE; }
    let cur = clamp(mgr.slots[idx].ref_count, 0, 999);
    let nxt = cue_ref_inc_bounded(cur);
    mgr.slots[idx].ref_count = nxt;
    let was_active = mgr.slots[idx].active;
    mgr.slots[idx].active = cue_active_iff_pos(nxt);
    if !was_active && mgr.slots[idx].active {
        mgr.on_active_cnt += 1;
        return CUE_EV_ACTIVE;
    }
    return CUE_EV_NONE;
}

// Remove persistent WhileActive cue reference: fires CUE_EV_REMOVE strictly on 1 -> 0 transition!
fn remove_while_active_cue(mgr: CueManager&, cue_tag: i64) -> i64 {
    let idx = find_cue(mgr, cue_tag);
    let n = min(mgr.slot_count, MAX_CUE_SLOTS);
    if !valid_cue_slot(idx, n) { return CUE_EV_NONE; }
    let cur = clamp(mgr.slots[idx].ref_count, 0, 1000);
    let nxt = cue_ref_dec_nonneg(cur);
    mgr.slots[idx].ref_count = nxt;
    let was_active = mgr.slots[idx].active;
    mgr.slots[idx].active = cue_active_iff_pos(nxt);
    if was_active && !mgr.slots[idx].active {
        mgr.on_remove_cnt += 1;
        return CUE_EV_REMOVE;
    }
    return CUE_EV_NONE;
}
