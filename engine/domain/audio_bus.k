// Pure-K Godot-faithful AudioServer Hierarchical Bus Rack & DSP Effects (KRun-safe):
// Named bus routing (`Master` -> `SFX`, `Ambience`, `Music`, `UI`), per-bus dB gain, mute,
// solo, bypass, cycle-safe send evaluation, peak/RMS VU metering in dB, plus reusable
// Pure-K DSP processors (Biquad Low-Pass/High-Pass/Band-Pass, Soft Limiter, Schroeder Reverb).
namespace audio_bus;

import std;
import vec;
import math;

let MAX_BUSES:  i64 = 16;
let BUS_MASTER: i64 = 0;
let BUS_SFX:    i64 = 1;
let BUS_AMB:    i64 = 2;
let BUS_MUSIC:  i64 = 3;
let BUS_UI:     i64 = 4;

let FILTER_LP: i32 = 0;
let FILTER_HP: i32 = 1;
let FILTER_BP: i32 = 2;

struct Bus {
    active:         bool   = false,
    name:           u8[32] = [0; 32],
    name_len:       i64    = 0,
    send_idx:       i64    = 0,    // target parent bus (-1 on Master)
    volume_db:      f32    = 0.0,  // -80..+12 dB
    mute:           bool   = false,
    solo:           bool   = false,
    bypass_effects: bool   = false,
    reverb_wet:     f32    = 0.0,
    lp_cutoff_hz:   f32    = 18000.0,
    limiter_ceil:   f32    = 0.95,
    peak_db:        f32    = -80.0,
    rms_db:         f32    = -80.0,
}

struct ReverbZone {
    active:       bool   = false,
    center:       float3 = float3 { 0.0, 0.0, 0.0 },
    radius:       f32    = 6.0,
    reverb_wet:   f32    = 0.45,
    lp_cutoff_hz: f32    = 4200.0,
}

struct Rack {
    buses:    Bus[16] = [Bus { .. }; 16],
    count:    i64     = 0,
    any_solo: bool    = false,
}

// Formal audio bus name-length, slot & acyclic parent DAG contracts (native K compiler + SMT verified).
fn clamp_bus_name_len(src_len: i64) -> i64
    requires src_len >= 0
    ensures result >= 0 && result <= 32 && result <= src_len
{
    if src_len > 32 { return 32; }
    return src_len;
}

fn checked_bus_slot(count: i64) -> i64
    requires count >= 0
    ensures result == -1 || (result >= 0 && result < MAX_BUSES)
{
    if count >= MAX_BUSES { return -1; }
    return count;
}

fn clamp_parent_bus(send_idx: i64, idx: i64) -> i64
    requires idx >= 0 && idx < MAX_BUSES
    ensures (idx == 0 && result == -1) || (idx > 0 && result >= 0 && result < idx)
{
    if idx == 0 { return -1; }
    if send_idx < 0 { return 0; }
    if send_idx >= idx { return idx - 1; }
    return send_idx;
}

fn copy_name(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = clamp_bus_name_len(src.len);
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn eq_name(buf: const u8[32]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn db_to_linear(db: f32) -> f32 {
    if db <= -79.5 { return 0.0; }
    return exp(db * 0.11512925465); // ln(10)/20
}

fn linear_to_db(lin: f32) -> f32 {
    if lin <= 0.0001 { return -80.0; }
    return clamp(8.685889638 * log(lin), -80.0, 24.0);
}

fn refresh_solo(r: Rack&) {
    r.any_solo = false;
    for i in r.count {
        if r.buses[i].active && r.buses[i].solo {
            r.any_solo = true;
            break;
        }
    }
}

fn add_bus(r: Rack&, name: const u8[:], send_idx: i64 = 0, volume_db: f32 = 0.0) -> i64 {
    let idx = if r.count >= 0 { checked_bus_slot(r.count) } else { -1 };
    if idx < 0 { return -1; }
    var b = Bus {
        active: true,
        send_idx: clamp_parent_bus(send_idx, idx),
        volume_db: clamp(volume_db, -80.0, 12.0),
        ..
    };
    b.name_len = copy_name(name, b.name);
    r.buses[idx] = b;
    r.count += 1;
    return idx;
}

fn init_defaults(r: Rack&) {
    for i in MAX_BUSES { r.buses[i] = Bus { .. }; }
    r.count = 0;
    r.any_solo = false;
    let _ = add_bus(r, "Master",   -1, 0.0);
    let _ = add_bus(r, "SFX",       0, 0.0);
    let _ = add_bus(r, "Ambience",  0, -3.0);
    let _ = add_bus(r, "Music",     0, -4.0);
    let _ = add_bus(r, "UI",        0, -2.0);
}

fn get_bus_index(r: const Rack&, name: const u8[:]) -> i64 {
    for i in r.count {
        if r.buses[i].active && eq_name(r.buses[i].name, r.buses[i].name_len, name) { return i; }
    }
    return -1;
}

fn set_bus_volume_db(r: Rack&, idx: i64, db: f32) {
    if idx < 0 || idx >= r.count { return; }
    r.buses[idx].volume_db = clamp(db, -80.0, 12.0);
}

fn set_bus_mute(r: Rack&, idx: i64, mute: bool) {
    if idx < 0 || idx >= r.count { return; }
    r.buses[idx].mute = mute;
}

fn set_bus_solo(r: Rack&, idx: i64, solo: bool) {
    if idx < 0 || idx >= r.count { return; }
    r.buses[idx].solo = solo;
    refresh_solo(r);
}

// Pure cycle-free send-graph validator (CBMC Rule R11 target & TLA+ AudioBusRouting anchor).
// Guarantees bus 0 (Master) stays the unique root sink, bounds stay safe, and idx -> target creates no cycle.
fn can_route_bus(send_table: const i64[:], count: i64, idx: i64, target: i64) -> bool {
    if count <= 0 || count > MAX_BUSES || count > send_table.len { return false; }
    if idx <= 0 || idx >= count || target < 0 || target >= count || target == idx { return false; }
    var walk = target;
    for _step in MAX_BUSES {
        if walk == idx { return false; }
        if walk <= 0 { return true; }
        if walk >= count { return false; }
        walk = send_table[walk];
    }
    return false;
}

// Cycle-safe send routing (prevents bus A -> B -> A feedback loops!).
fn set_bus_send(r: Rack&, idx: i64, target_idx: i64) -> bool {
    var table: i64[16] = [-1; 16];
    let c = clamp(r.count, 0, MAX_BUSES);
    for i in c { table[i] = r.buses[i].send_idx; }
    if !can_route_bus(table[..], c, idx, target_idx) { return false; }
    r.buses[idx].send_idx = target_idx;
    return true;
}

fn set_bus_dsp(r: Rack&, idx: i64, reverb_wet: f32, lp_cutoff_hz: f32, limiter_ceil: f32 = 0.95) {
    if idx < 0 || idx >= r.count { return; }
    r.buses[idx].reverb_wet   = clamp(reverb_wet, 0.0, 1.0);
    r.buses[idx].lp_cutoff_hz = clamp(lp_cutoff_hz, 200.0, 20000.0);
    r.buses[idx].limiter_ceil = clamp(limiter_ceil, 0.1, 1.0);
}

// Evaluate spatial acoustic ReverbZones at listener position (returns strongest interior wet mix & LP cutoff).
fn eval_reverb_zone(zones: const ReverbZone[:], count: i64, listener_pos: float3) -> f32, f32 {
    var best_wet: f32 = 0.0;
    var best_lp: f32 = 18000.0;
    let n = min(count, zones.len);
    for i in n {
        let z = zones[i];
        if !z.active || z.radius <= 0.05 { continue; }
        let d = length(listener_pos - z.center);
        if d < z.radius {
            let k = clamp(1.0 - d / z.radius, 0.0, 1.0);
            let w = z.reverb_wet * (0.45 + 0.55 * k);
            if w > best_wet {
                best_wet = w;
                best_lp = 18000.0 + (z.lp_cutoff_hz - 18000.0) * (0.45 + 0.55 * k);
            }
        }
    }
    return best_wet, best_lp;
}

// Compute effective linear gain of bus `idx` traversing its send chain to Master, honoring Mute & Solo!
fn effective_gain(r: const Rack&, idx: i64) -> f32 {
    if idx < 0 || idx >= r.count || !r.buses[idx].active { return 0.0; }
    // Check if any bus in this chain is soloed when global solo is active
    var chain_solo = false;
    var walk = idx;
    var db_sum: f32 = 0.0;
    for _step in MAX_BUSES {
        if walk < 0 || walk >= r.count || !r.buses[walk].active { break; }
        let b = r.buses[walk];
        if b.mute { return 0.0; }
        if b.solo { chain_solo = true; }
        db_sum += b.volume_db;
        if b.send_idx < 0 { break; }
        walk = b.send_idx;
    }
    if r.any_solo && !chain_solo { return 0.0; }
    return db_to_linear(clamp(db_sum, -80.0, 18.0));
}

fn update_meter(r: Rack&, idx: i64, samples: const f32[:]) {
    if idx < 0 || idx >= r.count || samples.len == 0 { return; }
    var pk: f32 = 0.0;
    var sq: f32 = 0.0;
    for s in samples {
        let a = abs(s);
        if a > pk { pk = a; }
        sq += s * s;
    }
    let rms = sqrt(sq / samples.len);
    r.buses[idx].peak_db = linear_to_db(pk);
    r.buses[idx].rms_db  = linear_to_db(rms);
}

// --- Pure-K Reusable Audio DSP Effects (Biquad Filter, Soft Brickwall Limiter, Schroeder Reverb) ---

struct Biquad {
    b0: f32 = 1.0, b1: f32 = 0.0, b2: f32 = 0.0,
    a1: f32 = 0.0, a2: f32 = 0.0,
    x1: f32 = 0.0, x2: f32 = 0.0,
    y1: f32 = 0.0, y2: f32 = 0.0,
}

fn biquad_design(kind: i32, sample_rate: f32, cutoff_hz: f32, q_in: f32 = 0.7071) -> Biquad {
    let sr = max(8000.0, sample_rate);
    let fc = clamp(cutoff_hz, 20.0, sr * 0.45);
    let q = clamp(q_in, 0.25, 12.0);
    let w0 = 6.2831853 * fc / sr;
    let cw = cos(w0);
    let sw = sin(w0);
    let alpha = sw / (2.0 * q);
    var b0: f32 = 1.0; var b1: f32 = 0.0; var b2: f32 = 0.0;
    if kind == FILTER_HP {
        b0 =  (1.0 + cw) * 0.5;
        b1 = -(1.0 + cw);
        b2 =  (1.0 + cw) * 0.5;
    } else if kind == FILTER_BP {
        b0 =  alpha;
        b1 =  0.0;
        b2 = -alpha;
    } else {
        b0 = (1.0 - cw) * 0.5;
        b1 =  1.0 - cw;
        b2 = (1.0 - cw) * 0.5;
    }
    let a0 = max(0.0001, 1.0 + alpha);
    let a1 = -2.0 * cw;
    let a2 =  1.0 - alpha;
    return Biquad {
        b0: b0 / a0, b1: b1 / a0, b2: b2 / a0,
        a1: a1 / a0, a2: a2 / a0,
        ..
    };
}

fn biquad_process(f: Biquad&, buf: f32[:]) {
    for i in buf.len {
        let x0 = buf[i];
        let y0 = f.b0 * x0 + f.b1 * f.x1 + f.b2 * f.x2 - f.a1 * f.y1 - f.a2 * f.y2;
        f.x2 = f.x1; f.x1 = x0;
        f.y2 = f.y1; f.y1 = y0;
        buf[i] = y0;
    }
}

// Smooth tanh-knee brickwall limiter (prevents harsh digital clipping on loud explosion sums!).
fn soft_limit(buf: f32[:], ceiling: f32 = 0.95) {
    let c = clamp(ceiling, 0.1, 1.0);
    for i in buf.len {
        let x = buf[i];
        let ax = abs(x);
        if ax > c * 0.7 {
            let ex = exp(-2.0 * ax / c);
            let th = (1.0 - ex) / (1.0 + ex);
            buf[i] = (if x < 0.0 { -c } else { c }) * th;
        }
    }
}

// Lightweight 4-comb Schroeder room/canyon reverb pass (in-place wet/dry blend).
fn apply_reverb(buf: f32[:], sample_rate: i64, room_size: f32 = 0.55, wet: f32 = 0.25) {
    if buf.len < 64 || wet <= 0.001 { return; }
    let w = clamp(wet, 0.0, 1.0);
    let fb = clamp(room_size * 0.72, 0.1, 0.75);
    let sr_sc = max(1, sample_rate) as f32 / 48000.0;
    let d0 = max(16, round(1557.0 * sr_sc) as i64);
    let d1 = max(16, round(1617.0 * sr_sc) as i64);
    let d2 = max(16, round(1491.0 * sr_sc) as i64);
    let d3 = max(16, round(1422.0 * sr_sc) as i64);
    var acc: f32[>..] = [];
    acc.resize(buf.len, 0.0);
    let delays: i64[4] = [d0, d1, d2, d3];
    for di in 4 {
        let d = delays[di];
        var comb: f32[>..] = [];
        comb.resize(buf.len, 0.0);
        var lp: f32 = 0.0;
        for i in buf.len {
            var delayed: f32 = 0.0;
            if i >= d {
                lp = lp * 0.35 + comb[i - d] * 0.65;
                delayed = lp;
            }
            comb[i] = buf[i] + delayed * fb;
            acc[i] += comb[i] * 0.25;
        }
    }
    for i in buf.len {
        buf[i] = clamp(buf[i] * (1.0 - w) + acc[i] * w, -1.0, 1.0);
    }
}
