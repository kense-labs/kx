// Pure-K UE5 MetaSounds-Class Procedural Sound Patch Graph & Spatial Acoustic Router (KRun-safe).
// Evaluates parameterized sound cues (variation pool, pitch jitter, RPM/impact modulation, occlusion + HRTF azimuth/elevation)
// and emits exact bus/filter/HRTF/reverb commands for `k-gfx v1.0`'s real-time 8-bus audio callback!
namespace audio_metasound;

import std;
import vec;
import math;

let MAX_PATCHES: i64 = 64;
let MAX_BUSES:   i64 = 8;

// Formal bus index validator (native K SMT target).
fn valid_bus_id(bus_id: i64) -> bool
    ensures result == (bus_id >= 0 && bus_id < 8)
{
    return bus_id >= 0 && bus_id < 8;
}

// Formal patch index validator (native K SMT target).
fn valid_patch_id(id: i64, count: i64) -> bool
    requires count >= 0 && count <= 64
    ensures result == (id >= 0 && id < count)
{
    return id >= 0 && id < count;
}

struct PatchDef {
    sfx_kind:      i64  = 0,
    bus_id:        i64  = 1,
    base_gain:     f32  = 0.85,
    base_pitch:    f32  = 1.0,
    pitch_jitter:  f32  = 0.08,
    rpm_pitch_mod: f32  = 0.0,  // scales pitch by parameter `mod_val` (e.g. engine RPM or impact speed)
    reverb_send:   f32  = 0.35,
    use_hrtf:      bool = true,
}

struct EvalCmd {
    valid:         bool = false,
    sfx_kind:      i64  = 0,
    bus_id:        i64  = 0,
    gain:          f32  = 0.0,
    pitch:         f32  = 1.0,
    reverb_send:   f32  = 0.0,
    cutoff_hz:     f32  = 0.0,
    hrtf_enabled:  bool = false,
    azimuth_rad:   f32  = 0.0,
    elevation_rad: f32  = 0.0,
    distance_m:    f32  = 0.0,
}

root struct Bank {
    patches: PatchDef[64] = [PatchDef { .. }; 64],
    count:   i64          = 0,
    rng:     u64          = 77112233,
}

fn register_patch(b: Bank&, def: PatchDef) -> i64 {
    if b.count >= MAX_PATCHES { return -1; }
    let idx = b.count;
    var p = def;
    if !valid_bus_id(p.bus_id) { p.bus_id = 0; }
    b.patches[idx] = p;
    b.count += 1;
    return idx;
}

fn next_jitter(b: Bank&) -> f32 {
    var x = b.rng;
    x ^= x >> 12; x ^= x << 25; x ^= x >> 27;
    b.rng = x;
    return ((((x * 2685821657736338717) >> 40) as f32) / 16777215.0) * 2.0 - 1.0;
}

// Evaluate a MetaSound patch in 3D listener space -> produces exact k-gfx v1.0 voice/HRTF/bus DSP command!
fn eval_patch(b: Bank&, patch_id: i64, src_pos: float3,
              listener_pos: float3, listener_fwd: float3, listener_right: float3, listener_up: float3,
              mod_val: f32, occlusion_db: f32) -> EvalCmd {
    if !valid_patch_id(patch_id, b.count) { return EvalCmd { .. }; }
    let p = b.patches[patch_id];
    let rel = src_pos - listener_pos;
    let dist = max(0.1, length(rel));
    let dir = rel * float3 { 1.0 / dist, 1.0 / dist, 1.0 / dist };
    let lx = dot(dir, listener_right);
    let ly = dot(dir, listener_up);
    let lz = dot(dir, listener_fwd);
    let az = atan2(lx, lz);
    let el = asin(clamp(ly, -1.0, 1.0));
    let atten = 1.0 / (1.0 + dist * dist * 0.04);
    let ten: f32 = 10.0;
    let base_occ: f32 = 0.84;
    let occ_gain = pow(ten, -clamp(occlusion_db, 0.0, 36.0) / 20.0);
    let gain = clamp(p.base_gain * atten * occ_gain, 0.0, 1.0);
    let pitch = clamp(p.base_pitch + p.rpm_pitch_mod * mod_val + next_jitter(b) * p.pitch_jitter, 0.25, 4.0);
    // Air absorption + wall occlusion combined cutoff
    var cutoff: f32 = 0.0;
    if occlusion_db > 0.25 {
        cutoff = clamp(18000.0 * pow(base_occ, occlusion_db), 320.0, 18000.0);
    } else if dist > 18.0 {
        cutoff = clamp(18000.0 - (dist - 18.0) * 180.0, 2200.0, 18000.0);
    }
    return EvalCmd {
        valid: true,
        sfx_kind: p.sfx_kind,
        bus_id: p.bus_id,
        gain: gain,
        pitch: pitch,
        reverb_send: clamp(p.reverb_send, 0.0, 1.0),
        cutoff_hz: cutoff,
        hrtf_enabled: p.use_hrtf,
        azimuth_rad: az,
        elevation_rad: el,
        distance_m: dist,
    };
}

// --- Audio Device Hotplug & Reconnect State Machine ---

let AUDIO_DEV_DISCONNECTED: i64 = 0;
let AUDIO_DEV_READY:        i64 = 1;
let AUDIO_DEV_RECONNECTING: i64 = 2;

fn valid_audio_dev_state(st: i64) -> bool
    ensures result == (st >= AUDIO_DEV_DISCONNECTED && st <= AUDIO_DEV_RECONNECTING)
{
    return st >= AUDIO_DEV_DISCONNECTED && st <= AUDIO_DEV_RECONNECTING;
}

fn can_emit_audio(st: i64, device_epoch: i64) -> bool
    ensures result == (st == AUDIO_DEV_READY && device_epoch > 0)
{
    return st == AUDIO_DEV_READY && device_epoch > 0;
}

struct DeviceSession {
    state:         i64 = AUDIO_DEV_READY,
    device_epoch:  i64 = 1,
    lost_count:    i64 = 0,
    reconnects:    i64 = 0,
    muted_drops:   i64 = 0,
}

fn mark_device_lost(dev: DeviceSession&) {
    dev.state = AUDIO_DEV_DISCONNECTED;
    dev.lost_count += 1;
}

fn begin_reconnect(dev: DeviceSession&) -> bool {
    if dev.state != AUDIO_DEV_DISCONNECTED { return false; }
    dev.state = AUDIO_DEV_RECONNECTING;
    return true;
}

fn complete_reconnect(dev: DeviceSession&) -> bool {
    if dev.state != AUDIO_DEV_RECONNECTING { return false; }
    dev.state = AUDIO_DEV_READY;
    dev.device_epoch += 1;
    dev.reconnects += 1;
    return true;
}

fn eval_patch_guarded(b: Bank&, dev: DeviceSession&, patch_id: i64, src_pos: float3,
                      listener_pos: float3, listener_fwd: float3, listener_right: float3, listener_up: float3,
                      mod_val: f32, occlusion_db: f32) -> EvalCmd {
    if !can_emit_audio(dev.state, dev.device_epoch) {
        dev.muted_drops += 1;
        return EvalCmd { .. };
    }
    return eval_patch(b, patch_id, src_pos, listener_pos, listener_fwd, listener_right, listener_up,
                      mod_val, occlusion_db);
}
