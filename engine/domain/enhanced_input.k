// Pure-K, KRun-safe UE5 Enhanced Input Mapping Context Stack (R4).
// Priority-layered contexts (Menu > Vehicle > OnFoot) with automatic lower-context conflict consumption,
// Pressed / Hold-duration / Dual-Key Chord triggers, and deterministic frame evaluation!
namespace enhanced_input;

import std;
import math;

let MAX_CONTEXTS: i64 = 8;
let MAX_BINDINGS: i64 = 32;

let TRIG_PRESSED: i32 = 0;
let TRIG_HOLD:    i32 = 1;
let TRIG_CHORD:   i32 = 2;

// --- Native K Formal Verification Contracts (5/5 LIA SMT-Verified) ---

fn valid_ctx_id(id: i64) -> bool
    ensures result == (id >= 0 && id < 8)
{
    return id >= 0 && id < 8;
}

fn valid_ctx_priority(pri: i64) -> bool
    ensures result == (pri >= 0 && pri <= 100)
{
    return pri >= 0 && pri <= 100;
}

fn valid_bind_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_trigger_kind(kind: i32) -> bool
    ensures result == (kind >= 0 && kind <= 2)
{
    return kind >= 0 && kind <= 2;
}

fn hold_time_reached_ms(held_ms: i64, thresh_ms: i64) -> bool
    requires held_ms >= 0 && thresh_ms >= 1
    ensures result == (held_ms >= thresh_ms)
{
    return held_ms >= thresh_ms;
}

struct Binding {
    ctx_id:       i64 = 0,
    action_id:    i32 = 0,
    key_code:     i32 = 0,
    chord_key:    i32 = -1, // Secondary key required for TRIG_CHORD
    trigger_kind: i32 = TRIG_PRESSED,
    hold_ms:      i64 = 350,
    scale:        f32 = 1.0,
    held_acc_ms:  i64 = 0,
    triggered:    bool = false,
}

struct Context {
    active:   bool = false,
    priority: i64  = 0,
}

struct Subsystem {
    ctxs:                 Context[8]  = [Context { .. }; 8],
    binds:                Binding[32] = [Binding { .. }; 32],
    bind_count:           i64         = 0,
    key_down:             bool[128]   = [false; 128],
    controller_connected: bool        = true,
    controller_epoch:     i64         = 1,
    remap_count:          i64         = 0,
}

fn set_context(s: Subsystem&, ctx_id: i64, active: bool, priority: i64) -> bool {
    if !valid_ctx_id(ctx_id) || !valid_ctx_priority(priority) { return false; }
    s.ctxs[ctx_id] = Context { active: active, priority: priority };
    return true;
}

fn add_binding(s: Subsystem&, ctx_id: i64, action_id: i32, key_code: i32,
               trigger_kind: i32 = TRIG_PRESSED, hold_ms: i64 = 350, chord_key: i32 = -1) -> i64 {
    if s.bind_count >= MAX_BINDINGS || !valid_ctx_id(ctx_id) || !valid_trigger_kind(trigger_kind) { return -1; }
    if key_code < 0 || key_code >= 128 { return -1; }
    let idx = s.bind_count;
    s.binds[idx] = Binding {
        ctx_id: ctx_id, action_id: action_id, key_code: key_code, chord_key: chord_key,
        trigger_kind: trigger_kind, hold_ms: max(1, hold_ms), scale: 1.0,
        held_acc_ms: 0, triggered: false,
    };
    s.bind_count += 1;
    return idx;
}

fn set_key(s: Subsystem&, key_code: i32, down: bool) {
    if key_code >= 0 && key_code < 128 { s.key_down[key_code] = down; }
}

// Evaluate all contexts strictly in descending priority order: higher active context consumes key_code!
fn evaluate(s: Subsystem&, dt_ms: i64) -> i64 {
    let step_ms = clamp(dt_ms, 0, 1000);
    var consumed: bool[128] = [false; 128];
    for bi in s.bind_count { s.binds[bi].triggered = false; }

    // Sort active context indices by priority descending (8 contexts -> tiny selection loop)
    var visited: bool[8] = [false; 8];
    var fired_total: i64 = 0;
    for _pass in MAX_CONTEXTS {
        var best_c: i64 = -1;
        var best_p: i64 = -1;
        for ci in MAX_CONTEXTS {
            if visited[ci] || !s.ctxs[ci].active { continue; }
            if s.ctxs[ci].priority > best_p { best_p = s.ctxs[ci].priority; best_c = ci; }
        }
        if best_c < 0 { break; }
        visited[best_c] = true;

        for bi in s.bind_count {
            let b = s.binds[bi];
            if b.ctx_id != best_c || b.key_code < 0 || b.key_code >= 128 { continue; }
            if consumed[b.key_code] {
                s.binds[bi].held_acc_ms = 0;
                continue;
            }
            let down = s.key_down[b.key_code];
            if down { consumed[b.key_code] = true; }
            if b.trigger_kind == TRIG_PRESSED {
                s.binds[bi].triggered = down;
            } else if b.trigger_kind == TRIG_HOLD {
                if down {
                    s.binds[bi].held_acc_ms = min(60000, s.binds[bi].held_acc_ms + step_ms);
                    s.binds[bi].triggered = hold_time_reached_ms(s.binds[bi].held_acc_ms, b.hold_ms);
                } else {
                    s.binds[bi].held_acc_ms = 0;
                }
            } else if b.trigger_kind == TRIG_CHORD {
                let c_ok = b.chord_key >= 0 && b.chord_key < 128 && s.key_down[b.chord_key];
                s.binds[bi].triggered = down && c_ok;
            }
            if s.binds[bi].triggered { fired_total += 1; }
        }
    }
    return fired_total;
}

fn is_action_triggered(s: const Subsystem&, action_id: i32) -> bool {
    for bi in s.bind_count {
        if s.binds[bi].action_id == action_id && s.binds[bi].triggered { return true; }
    }
    return false;
}

// --- Controller Hotplug Recovery & Runtime Key Remapping ---

fn valid_key_code(key: i64) -> bool
    ensures result == (key >= 0 && key < 128)
{
    return key >= 0 && key < 128;
}

// Clear all transient input state on controller disconnect to prevent stuck keys;
// bump `controller_epoch` on reconnect.
fn on_controller_hotplug(s: Subsystem&, connected: bool) -> i64 {
    if !connected {
        for k in 128 { s.key_down[k] = false; }
        for bi in min(s.bind_count, MAX_BINDINGS) {
            s.binds[bi].held_acc_ms = 0;
            s.binds[bi].triggered = false;
        }
        s.controller_connected = false;
        return s.controller_epoch;
    }
    if !s.controller_connected {
        s.controller_epoch += 1;
    }
    s.controller_connected = true;
    return s.controller_epoch;
}

fn remap_binding_key(s: Subsystem&, bind_idx: i64, new_key: i32) -> bool {
    let nk: i64 = new_key;
    if !valid_bind_idx(bind_idx, min(s.bind_count, MAX_BINDINGS)) || !valid_key_code(nk) {
        return false;
    }
    s.binds[bind_idx].key_code = new_key;
    s.binds[bind_idx].held_acc_ms = 0;
    s.binds[bind_idx].triggered = false;
    s.remap_count += 1;
    return true;
}
