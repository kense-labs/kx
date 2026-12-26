// Pure-K Godot-faithful InputMap Action System (KRun-safe):
// Named actions, multi-key bindings, deadzones, circularly-clamped `get_vector()`
// (preventing 1.414x diagonal speed exploits), `get_axis()`, and input buffering.
namespace input_map;

import std;
import vec;
import math;

let MAX_ACTIONS:  i64 = 32;
let MAX_BINDINGS: i64 = 4;

struct Action {
    active:         bool   = false,
    name:           u8[32] = [0; 32],
    name_len:       i64    = 0,
    deadzone:       f32    = 0.15,
    strength:       f32    = 0.0,
    prev_strength:  f32    = 0.0,
    buffer_sec:     f32    = 0.0, // > 0 while recently pressed (jump/fire buffer!)
    bind_codes:     i32[4] = [-1; 4],
    bind_count:     i32    = 0,
}

struct Map {
    actions: Action[32] = [Action { .. }; 32],
    count:   i64        = 0,
}

// Formal action-slot, binding-slot & name-length bounds (native K compiler + SMT verified).
fn clamp_action_name_len(src_len: i64) -> i64
    requires src_len >= 0
    ensures result >= 0 && result <= 32 && result <= src_len
{
    if src_len > 32 { return 32; }
    return src_len;
}

fn checked_action_slot(count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < MAX_ACTIONS)
{
    if count >= MAX_ACTIONS { return -1; }
    return count;
}

fn checked_bind_slot(bc: i32) -> i32
    requires bc >= 0
    ensures result == -1 || (result >= 0 && result < 4)
{
    if bc >= 4 { return -1; }
    return bc;
}

fn copy_name(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = clamp_action_name_len(src.len);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn eq_name(buf: const u8[32]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn clear(m: Map&) {
    for i in MAX_ACTIONS { m.actions[i] = Action { .. }; }
    m.count = 0;
}

fn find_action(m: const Map&, name: const u8[:]) -> i64 {
    for i in m.count {
        if m.actions[i].active && eq_name(m.actions[i].name, m.actions[i].name_len, name) {
            return i;
        }
    }
    return -1;
}

fn add_action(m: Map&, name: const u8[:], deadzone: f32 = 0.15) -> i64 {
    let ex = find_action(m, name);
    if ex >= 0 {
        m.actions[ex].deadzone = clamp(deadzone, 0.0, 0.95);
        return ex;
    }
    let idx = if m.count >= 0 { checked_action_slot(m.count) } else { -1 };
    if idx < 0 { return -1; }
    var a = Action { active: true, deadzone: clamp(deadzone, 0.0, 0.95), .. };
    a.name_len = copy_name(name, a.name);
    m.actions[idx] = a;
    m.count = idx + 1;
    return idx;
}

fn bind_code(m: Map&, name: const u8[:], code: i32) -> bool {
    let idx = find_action(m, name);
    if idx < 0 { return false; }
    let bc = m.actions[idx].bind_count;
    for i in bc {
        if m.actions[idx].bind_codes[i] == code { return true; }
    }
    let slot = if bc >= 0 { checked_bind_slot(bc) } else { -1 };
    if slot < 0 { return false; }
    m.actions[idx].bind_codes[slot] = code;
    m.actions[idx].bind_count = slot + 1;
    return true;
}

// Call once at start of frame before feeding physical key/pad samples.
fn begin_frame(m: Map&, dt: f32) {
    for i in m.count {
        if !m.actions[i].active { continue; }
        m.actions[i].prev_strength = m.actions[i].strength;
        m.actions[i].strength = 0.0;
        if m.actions[i].buffer_sec > 0.0 {
            m.actions[i].buffer_sec = max(0.0, m.actions[i].buffer_sec - max(0.0, dt));
        }
    }
}

// Feed raw analog/digital strength (0..1) for an action directly or by bound key code.
fn set_action_raw(m: Map&, name: const u8[:], raw_val: f32, buffer_window: f32 = 0.12) {
    let idx = find_action(m, name);
    if idx < 0 { return; }
    let dz = m.actions[idx].deadzone;
    let v = clamp(raw_val, 0.0, 1.0);
    let mapped = if v <= dz { 0.0 } else { (v - dz) / max(0.001, 1.0 - dz) };
    if mapped > m.actions[idx].strength { m.actions[idx].strength = mapped; }
    if m.actions[idx].strength > 0.0 && m.actions[idx].prev_strength <= 0.0 {
        m.actions[idx].buffer_sec = max(m.actions[idx].buffer_sec, buffer_window);
    }
}

fn feed_code(m: Map&, code: i32, raw_val: f32, buffer_window: f32 = 0.12) {
    let v = clamp(raw_val, 0.0, 1.0);
    if v <= 0.0 { return; }
    for i in m.count {
        if !m.actions[i].active { continue; }
        for b in m.actions[i].bind_count {
            if m.actions[i].bind_codes[b] == code {
                let dz = m.actions[i].deadzone;
                let mapped = if v <= dz { 0.0 } else { (v - dz) / max(0.001, 1.0 - dz) };
                if mapped > m.actions[i].strength { m.actions[i].strength = mapped; }
                if m.actions[i].strength > 0.0 && m.actions[i].prev_strength <= 0.0 {
                    m.actions[i].buffer_sec = max(m.actions[i].buffer_sec, buffer_window);
                }
            }
        }
    }
}

fn get_action_strength(m: const Map&, name: const u8[:]) -> f32 {
    let idx = find_action(m, name);
    if idx < 0 { return 0.0; }
    return m.actions[idx].strength;
}

fn is_action_pressed(m: const Map&, name: const u8[:]) -> bool {
    return get_action_strength(m, name) > 0.0;
}

fn is_action_just_pressed(m: const Map&, name: const u8[:]) -> bool {
    let idx = find_action(m, name);
    if idx < 0 { return false; }
    return m.actions[idx].strength > 0.0 && m.actions[idx].prev_strength <= 0.0;
}

fn is_action_just_released(m: const Map&, name: const u8[:]) -> bool {
    let idx = find_action(m, name);
    if idx < 0 { return false; }
    return m.actions[idx].strength <= 0.0 && m.actions[idx].prev_strength > 0.0;
}

// Consume buffered press (e.g. jump pressed 80ms before touching floor triggers smoothly on landing!).
fn consume_buffered(m: Map&, name: const u8[:]) -> bool {
    let idx = find_action(m, name);
    if idx < 0 { return false; }
    if m.actions[idx].buffer_sec > 0.0 {
        m.actions[idx].buffer_sec = 0.0;
        return true;
    }
    return false;
}

fn get_axis(m: const Map&, neg: const u8[:], pos: const u8[:]) -> f32 {
    return get_action_strength(m, pos) - get_action_strength(m, neg);
}

// Godot `Input.get_vector()`: circularly clamped & deadzone-rescaled 2D vector (length <= 1.0!).
fn get_vector(m: const Map&, neg_x: const u8[:], pos_x: const u8[:],
              neg_y: const u8[:], pos_y: const u8[:], deadzone: f32 = 0.15) -> float2 {
    let v = float2 {
        get_action_strength(m, pos_x) - get_action_strength(m, neg_x),
        get_action_strength(m, pos_y) - get_action_strength(m, neg_y),
    };
    let l = length(v);
    if l <= deadzone { return float2 { 0.0, 0.0 }; }
    if l > 1.0 { return float2 { v.x / l, v.y / l }; }
    let s = (l - deadzone) / max(0.001, 1.0 - deadzone);
    return float2 { (v.x / l) * s, (v.y / l) * s };
}

// Mobile Touch Virtual Joystick: circularly clamped normalized 2D stick with radial deadzone!
struct VirtualStick {
    origin:    float2 = float2 { 0.0, 0.0 },
    current:   float2 = float2 { 0.0, 0.0 },
    radius_px: f32    = 80.0,
    deadzone:  f32    = 0.12,
    active:    bool   = false,
}

fn touch_stick_begin(st: VirtualStick&, px: f32, py: f32) {
    st.origin = float2 { px, py };
    st.current = float2 { px, py };
    st.active = true;
}

fn touch_stick_move(st: VirtualStick&, px: f32, py: f32) {
    if !st.active { return; }
    st.current = float2 { px, py };
}

fn touch_stick_end(st: VirtualStick&) {
    st.active = false;
    st.current = st.origin;
}

fn touch_stick_vector(st: const VirtualStick&) -> float2 {
    if !st.active { return float2 { 0.0, 0.0 }; }
    let rad = max(1.0, st.radius_px);
    let raw = (st.current - st.origin) / float2 { rad, rad };
    let l = length(raw);
    let dz = clamp(st.deadzone, 0.0, 0.9);
    if l <= dz { return float2 { 0.0, 0.0 }; }
    let clamped = min(1.0, l);
    let scaled = (clamped - dz) / max(0.001, 1.0 - dz);
    return (raw / float2 { l, l }) * float2 { scaled, scaled };
}
