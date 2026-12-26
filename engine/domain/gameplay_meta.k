// Player Achievement Tracker, Stat Counters & Fighting/Platformer Input Buffer + Coyote Time (Wave 13 Y6).
namespace gameplay_meta;

import std;

const MAX_STATS:     i64 = 32;
const MAX_ACHS:      i64 = 32;
const MAX_BUF_SLOTS: i64 = 16;

fn valid_stat_idx(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_STATS)
{
    return idx >= 0 && idx < MAX_STATS;
}

fn valid_ach_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_ACHS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn ach_unlock_monotonic(was_unlocked: bool, stat_val: i64, threshold: i64) -> bool
    requires threshold >= 0
    ensures result == (was_unlocked || stat_val >= threshold)
{
    if was_unlocked { return true; }
    return stat_val >= threshold;
}

fn clamp_completion_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

fn valid_buf_slot(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_BUF_SLOTS)
{
    return idx >= 0 && idx < MAX_BUF_SLOTS;
}

fn coyote_window_active(grounded: bool, airborne_ms: i64, coyote_max_ms: i64, jumped: bool) -> bool
    requires airborne_ms >= 0 && coyote_max_ms >= 0 && coyote_max_ms <= 500
    ensures result == (!jumped && (grounded || airborne_ms <= coyote_max_ms))
{
    if jumped { return false; }
    return grounded || airborne_ms <= coyote_max_ms;
}

// --- 1. Achievement & Stat Progress Tracker ---

struct AchievementDef {
    ach_id:        i64  = 0,
    stat_idx:      i64  = 0,
    threshold:     i64  = 1,
    unlocked:      bool = false,
    unlocked_ms:   i64  = 0,
}

struct AchievementTracker {
    stats:         i64[32]            = [0; 32],
    achs:          AchievementDef[32] = [AchievementDef { .. }; 32],
    ach_count:     i64                = 0,
    unlocked_cnt:  i64                = 0,
}

fn register_achievement(tr: AchievementTracker&, ach_id: i64, stat_idx: i64, threshold: i64) -> i64 {
    if tr.ach_count >= MAX_ACHS || !valid_stat_idx(stat_idx) || threshold < 0 { return -1; }
    let idx = tr.ach_count;
    tr.achs[idx] = AchievementDef { ach_id: ach_id, stat_idx: stat_idx, threshold: threshold, unlocked: false, unlocked_ms: 0 };
    tr.ach_count += 1;
    return idx;
}

fn evaluate_achievements(tr: AchievementTracker&, now_ms: i64) -> i64 {
    let n = min(tr.ach_count, MAX_ACHS);
    var newly: i64 = 0;
    for i in n {
        if !valid_ach_idx(i, n) { continue; }
        let a = tr.achs[i];
        if !valid_stat_idx(a.stat_idx) { continue; }
        let next_u = ach_unlock_monotonic(a.unlocked, tr.stats[a.stat_idx], max(0, a.threshold));
        if next_u && !a.unlocked {
            tr.achs[i].unlocked = true;
            tr.achs[i].unlocked_ms = now_ms;
            tr.unlocked_cnt += 1;
            newly += 1;
        }
    }
    return newly;
}

fn add_stat(tr: AchievementTracker&, stat_idx: i64, delta: i64, now_ms: i64) -> i64 {
    if !valid_stat_idx(stat_idx) || delta <= 0 { return 0; }
    tr.stats[stat_idx] += delta;
    return evaluate_achievements(tr, now_ms);
}

fn set_stat_max(tr: AchievementTracker&, stat_idx: i64, val: i64, now_ms: i64) -> i64 {
    if !valid_stat_idx(stat_idx) { return 0; }
    if val > tr.stats[stat_idx] { tr.stats[stat_idx] = val; }
    return evaluate_achievements(tr, now_ms);
}

fn completion_pct(tr: const AchievementTracker&) -> i64 {
    if tr.ach_count <= 0 { return 0; }
    return clamp_completion_pct((tr.unlocked_cnt * 100) / tr.ach_count);
}

// --- 2. Action Pre-Input Buffer & Coyote Time Jump Forgiveness ---

struct BufferedInput {
    valid:      bool = false,
    consumed:   bool = false,
    action_id:  i64  = 0,
    pressed_ms: i64  = 0,
}

struct ActionInputBuffer {
    slots:          BufferedInput[16] = [BufferedInput { .. }; 16],
    write_cursor:   i64               = 0,
    grounded:       bool              = true,
    airborne_ms:    i64               = 0,
    coyote_max_ms:  i64               = 120,
    jumped_in_air:  bool              = false,
}

fn push_action(buf: ActionInputBuffer&, action_id: i64, now_ms: i64) -> bool {
    let slot = buf.write_cursor % MAX_BUF_SLOTS;
    if !valid_buf_slot(slot) { return false; }
    buf.slots[slot] = BufferedInput { valid: true, consumed: false, action_id: action_id, pressed_ms: now_ms };
    buf.write_cursor = (buf.write_cursor + 1) % MAX_BUF_SLOTS;
    return true;
}

// Consume the newest unconsumed matching action within `[now_ms - window_ms .. now_ms]` strictly ONCE!
fn consume_buffered_action(buf: ActionInputBuffer&, action_id: i64, now_ms: i64, window_ms: i64) -> bool {
    var best_slot: i64 = -1;
    var best_time: i64 = -1;
    for i in MAX_BUF_SLOTS {
        let s = buf.slots[i];
        if s.valid && !s.consumed && s.action_id == action_id {
            let age = now_ms - s.pressed_ms;
            if age >= 0 && age <= window_ms && s.pressed_ms > best_time {
                best_time = s.pressed_ms;
                best_slot = i;
            }
        }
    }
    if !valid_buf_slot(best_slot) { return false; }
    buf.slots[best_slot].consumed = true;
    return true;
}

fn step_ground_state(buf: ActionInputBuffer&, grounded: bool, dt_ms: i64) {
    buf.grounded = grounded;
    if grounded {
        buf.airborne_ms = 0;
        buf.jumped_in_air = false;
    } else {
        buf.airborne_ms += max(0, dt_ms);
    }
}

fn try_coyote_jump(buf: ActionInputBuffer&, jump_action_id: i64, now_ms: i64, buffer_window_ms: i64) -> bool {
    let cmax = min(500, max(0, buf.coyote_max_ms));
    if !coyote_window_active(buf.grounded, max(0, buf.airborne_ms), cmax, buf.jumped_in_air) {
        return false;
    }
    if !consume_buffered_action(buf, jump_action_id, now_ms, buffer_window_ms) {
        return false;
    }
    buf.jumped_in_air = true;
    buf.grounded = false;
    return true;
}
