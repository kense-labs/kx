// Pure-K, KRun-safe Multi-Modal AI Sensory Perception & Threat Memory (UE5 AIPerception-aligned).
// Combines Vision (distance + FOV cone + VisibilityGrid LOS), Hearing (sound stimulus attenuation),
// Damage awareness, and exponential memory decay with threat ranking.
namespace ai_perception;

import std;
import vec;
import math;
import engine.domain.ai_grid;

let MAX_MEMORIES: i64 = 32;

let SENSE_SIGHT:  i32 = 1;
let SENSE_SOUND:  i32 = 2;
let SENSE_DAMAGE: i32 = 3;

// Formal memory slot bounds validator (native K formal verification target).
fn valid_memory_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal sense enum validator (native K formal verification target).
fn valid_sense_kind(kind: i32) -> bool
    ensures result == (kind >= 1 && kind <= 3)
{
    return kind >= 1 && kind <= 3;
}

struct SightConfig {
    max_range:     f32 = 45.0,
    cos_half_fov:  f32 = 0.5,  // 60 deg half-angle (120 deg full FOV)
    eye_height:    f32 = 1.6,
    gain_rate:     f32 = 1.8,  // awareness/sec when visible
    decay_rate:    f32 = 0.25, // confidence decay/sec when unseen
    hearing_range: f32 = 35.0,
}

struct TargetMemory {
    active:          bool   = false,
    target_id:       i64    = -1,
    last_known_pos:  float3 = float3 { 0.0, 0.0, 0.0 },
    last_known_vel:  float3 = float3 { 0.0, 0.0, 0.0 },
    awareness:       f32    = 0.0, // [0..1]: >=1.0 = full alert/spotted
    age_sec:         f32    = 0.0,
    last_sense:      i32    = SENSE_SIGHT,
    currently_seen:  bool   = false,
}

struct MemoryBank {
    entries: TargetMemory[32] = [TargetMemory { .. }; 32],
    count:   i64              = 0,
}

fn find_or_alloc(mb: MemoryBank&, target_id: i64) -> i64 {
    var oldest_i: i64 = -1;
    var oldest_age: f32 = -1.0;
    for i in mb.count {
        if mb.entries[i].active && mb.entries[i].target_id == target_id { return i; }
        if !mb.entries[i].active { return i; }
        if mb.entries[i].age_sec > oldest_age { oldest_age = mb.entries[i].age_sec; oldest_i = i; }
    }
    if mb.count < MAX_MEMORIES {
        let idx = mb.count;
        mb.count += 1;
        return idx;
    }
    return oldest_i;
}

// Evaluate sight against a target using range, FOV cone, and `ai_grid::VisibilityGrid` LOS occlusion.
fn sense_sight(mb: MemoryBank&, cfg: SightConfig, vis: const ai_grid::VisibilityGrid&,
               obs_pos: float3, obs_fwd: float3,
               target_id: i64, tgt_pos: float3, tgt_vel: float3, dt: f32) -> bool {
    let delta = tgt_pos - obs_pos;
    let dist = length(delta);
    if dist > cfg.max_range || dist < 0.001 { return false; }
    let dir = float3 { delta.x / dist, delta.y / dist, delta.z / dist };
    let fwd_l = max(0.0001, length(obs_fwd));
    let fwd = float3 { obs_fwd.x / fwd_l, obs_fwd.y / fwd_l, obs_fwd.z / fwd_l };
    if dot(fwd, dir) < cfg.cos_half_fov { return false; }
    if !ai_grid::vis_has_los(vis, obs_pos + float3 { 0.0, cfg.eye_height, 0.0 }, tgt_pos + float3 { 0.0, 1.0, 0.0 }) { return false; }

    let slot = find_or_alloc(mb, target_id);
    if slot < 0 { return false; }
    let dist_scale = clamp(1.3 - (dist / max(1.0, cfg.max_range)), 0.35, 1.3);
    let prev_aw = if mb.entries[slot].active && mb.entries[slot].target_id == target_id { mb.entries[slot].awareness } else { 0.0 };
    mb.entries[slot] = TargetMemory {
        active: true,
        target_id: target_id,
        last_known_pos: tgt_pos,
        last_known_vel: tgt_vel,
        awareness: clamp(prev_aw + cfg.gain_rate * dist_scale * max(0.0, dt), 0.0, 1.0),
        age_sec: 0.0,
        last_sense: SENSE_SIGHT,
        currently_seen: true,
    };
    return true;
}

// Register an acoustic stimulus (gunshot, footsteps, explosion) with distance attenuation.
fn report_sound(mb: MemoryBank&, cfg: SightConfig, obs_pos: float3,
                source_id: i64, sound_pos: float3, loudness: f32) -> bool {
    let dist = length(sound_pos - obs_pos);
    let eff_range = cfg.hearing_range * clamp(loudness, 0.1, 4.0);
    if dist > eff_range { return false; }
    let slot = find_or_alloc(mb, source_id);
    if slot < 0 { return false; }
    let strength = clamp(1.0 - (dist / max(1.0, eff_range)), 0.15, 1.0);
    let prev_aw = if mb.entries[slot].active && mb.entries[slot].target_id == source_id { mb.entries[slot].awareness } else { 0.0 };
    mb.entries[slot] = TargetMemory {
        active: true,
        target_id: source_id,
        last_known_pos: sound_pos,
        last_known_vel: float3 { 0.0, 0.0, 0.0 },
        awareness: max(prev_aw, strength * 0.85),
        age_sec: 0.0,
        last_sense: SENSE_SOUND,
        currently_seen: false,
    };
    return true;
}

// Register immediate damage awareness from attacker position.
fn report_damage(mb: MemoryBank&, attacker_id: i64, attacker_pos: float3) -> bool {
    let slot = find_or_alloc(mb, attacker_id);
    if slot < 0 { return false; }
    mb.entries[slot] = TargetMemory {
        active: true,
        target_id: attacker_id,
        last_known_pos: attacker_pos,
        last_known_vel: float3 { 0.0, 0.0, 0.0 },
        awareness: 1.0,
        age_sec: 0.0,
        last_sense: SENSE_DAMAGE,
        currently_seen: false,
    };
    return true;
}

// Age memories and decay awareness for targets not currently seen; forgets expired memories.
fn tick_decay(mb: MemoryBank&, cfg: SightConfig, dt: f32, max_memory_sec: f32 = 15.0) {
    let d = max(0.0, dt);
    for i in mb.count {
        if !mb.entries[i].active { continue; }
        if !mb.entries[i].currently_seen {
            mb.entries[i].age_sec += d;
            mb.entries[i].awareness = max(0.0, mb.entries[i].awareness - cfg.decay_rate * d);
            if mb.entries[i].age_sec > max_memory_sec || mb.entries[i].awareness <= 0.001 {
                mb.entries[i].active = false;
            }
        }
        mb.entries[i].currently_seen = false;
    }
}

// Return highest-threat active memory slot index (or -1 if no threats known).
fn highest_threat_slot(mb: const MemoryBank&, obs_pos: float3) -> i64 {
    var best: i64 = -1;
    var best_score: f32 = -1.0;
    for i in mb.count {
        let e = mb.entries[i];
        if !e.active || e.awareness <= 0.01 { continue; }
        let dist = length(e.last_known_pos - obs_pos);
        let score = e.awareness * (1.0 / (1.0 + dist * 0.04)) * (if e.last_sense == SENSE_DAMAGE { 1.35 } else { 1.0 });
        if score > best_score { best_score = score; best = i; }
    }
    return best;
}
