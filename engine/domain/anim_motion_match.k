// Pure-K UE5 Motion Matching Pose Database + Trajectory Feature Search + Inertialization Blend (KRun-safe).
// Eliminates state-machine transition spaghetti by continuously matching future trajectory + foot/hip velocity
// against normalized pose frames and smoothly closing deltas via critically-damped spring inertialization!
namespace anim_motion_match;

import std;
import vec;
import math;

let MAX_POSE_FRAMES: i64 = 1024;
let FEATURE_DIM:     i64 = 8; // [fut02_x, fut02_z, fut05_x, fut05_z, lfoot_x, lfoot_z, rfoot_x, rfoot_z]

// Formal frame index validator (native K SMT target).
fn valid_frame_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 1024
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

// Formal inertialization spring damping weight in [0..1000] permille (native K SMT target).
fn inertial_decay_pm(remaining_ms: i64, half_life_ms: i64) -> i64
    requires remaining_ms >= 0 && half_life_ms > 0 && half_life_ms <= 2000
    ensures result >= 0 && result <= 1000
{
    if remaining_ms >= half_life_ms * 4 { return 0; }
    let kept = 1000 - (remaining_ms * 250) / half_life_ms;
    return if kept < 0 { 0 } else if kept > 1000 { 1000 } else { kept };
}

struct PoseFeature {
    clip_id:      i32    = 0,
    frame_in_clip: i32   = 0,
    fut02_pos:    float2 = float2 { 0.0, 0.0 }, // predicted character-local XZ at +0.2s
    fut05_pos:    float2 = float2 { 0.0, 0.0 }, // predicted character-local XZ at +0.5s
    lfoot_pos:    float2 = float2 { -0.12, 0.0 },
    rfoot_pos:    float2 = float2 {  0.12, 0.0 },
    hip_speed:    f32    = 0.0,
    root_yaw:     f32    = 0.0,
}

root struct Database {
    frames:      PoseFeature[>..] = [],
    w_traj:      f32              = 2.2,
    w_foot:      f32              = 1.0,
    w_speed:     f32              = 0.8,
    stay_bias:   f32              = 0.08, // hysteresis discount for continuing current clip smoothly
}

struct MatcherState {
    cur_frame:        i64    = 0,
    blend_offset_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    blend_offset_vel: float3 = float3 { 0.0, 0.0, 0.0 },
    blend_elapsed_ms: i64    = 1000,
    switches:         i64    = 0,
    last_cost:        f32    = 0.0,
}

fn add_frame(db: Database&, f: PoseFeature) -> i64 {
    if db.frames.len >= MAX_POSE_FRAMES { return -1; }
    let idx = db.frames.len;
    db.frames.push(f);
    return idx;
}

fn feature_cost(db: const Database&, a: PoseFeature, b: PoseFeature) -> f32 {
    let d02 = a.fut02_pos - b.fut02_pos;
    let d05 = a.fut05_pos - b.fut05_pos;
    let dlf = a.lfoot_pos - b.lfoot_pos;
    let drf = a.rfoot_pos - b.rfoot_pos;
    let dsp = a.hip_speed - b.hip_speed;
    return db.w_traj * (dot(d02, d02) + dot(d05, d05))
         + db.w_foot * (dot(dlf, dlf) + dot(drf, drf))
         + db.w_speed * (dsp * dsp);
}

// Search database for lowest-cost matching pose frame and trigger inertialization spring blend on switch!
fn update(db: const Database&, st: MatcherState&, query: PoseFeature, dt_sec: f32) -> i64 {
    if db.frames.len <= 0 { return -1; }
    let next_seq = if valid_frame_idx(st.cur_frame + 1, db.frames.len)
                      && db.frames[st.cur_frame + 1].clip_id == db.frames[st.cur_frame].clip_id {
        st.cur_frame + 1
    } else { st.cur_frame };

    var best_idx: i64 = next_seq;
    var best_cost: f32 = 1e18;
    for i in db.frames.len {
        var c = feature_cost(db, query, db.frames[i]);
        if i == next_seq { c = max(0.0, c - db.stay_bias); }
        if c < best_cost {
            best_cost = c;
            best_idx = i;
        }
    }

    if best_idx != next_seq && valid_frame_idx(st.cur_frame, db.frames.len) {
        let old_f = db.frames[st.cur_frame];
        let new_f = db.frames[best_idx];
        // Record foot/hip delta into critically-damped inertialization spring (zero snap!)
        st.blend_offset_pos = float3 {
            old_f.lfoot_pos.x - new_f.lfoot_pos.x,
            0.0,
            old_f.lfoot_pos.y - new_f.lfoot_pos.y,
        };
        st.blend_elapsed_ms = 0;
        st.switches += 1;
    } else {
        st.blend_elapsed_ms += max(1, (dt_sec * 1000.0) as i64);
    }

    let decay = (inertial_decay_pm(st.blend_elapsed_ms, 80) as f32) * 0.001;
    st.blend_offset_pos = st.blend_offset_pos * float3 { decay, decay, decay };
    st.cur_frame = best_idx;
    st.last_cost = best_cost;
    return best_idx;
}

// Chunk-AABB Accelerated Motion Matching Search (16-frame pose blocks): skips entire blocks whose
// trajectory-box lower bound exceeds `best_cost`, guaranteeing exact bit-identical winner to full scan!
struct FeatureChunkAabb {
    start_idx: i32    = 0,
    end_idx:   i32    = 0,
    f02_min:   float2 = float2 {  1e9,  1e9 },
    f02_max:   float2 = float2 { -1e9, -1e9 },
    f05_min:   float2 = float2 {  1e9,  1e9 },
    f05_max:   float2 = float2 { -1e9, -1e9 },
}

root struct AccelIndex {
    chunks:       FeatureChunkAabb[>..] = [],
    last_pruned:  i64                   = 0,
    last_visited: i64                   = 0,
}

fn build_aabb_index(db: const Database&, acc: AccelIndex&) {
    acc.chunks.clear();
    var i: i64 = 0;
    while i < db.frames.len {
        let end = min(db.frames.len, i + 16);
        var b = FeatureChunkAabb { start_idx: i as i32, end_idx: end as i32, .. };
        for k in i..end {
            let f = db.frames[k];
            if f.fut02_pos.x < b.f02_min.x { b.f02_min.x = f.fut02_pos.x; }
            if f.fut02_pos.y < b.f02_min.y { b.f02_min.y = f.fut02_pos.y; }
            if f.fut02_pos.x > b.f02_max.x { b.f02_max.x = f.fut02_pos.x; }
            if f.fut02_pos.y > b.f02_max.y { b.f02_max.y = f.fut02_pos.y; }
            if f.fut05_pos.x < b.f05_min.x { b.f05_min.x = f.fut05_pos.x; }
            if f.fut05_pos.y < b.f05_min.y { b.f05_min.y = f.fut05_pos.y; }
            if f.fut05_pos.x > b.f05_max.x { b.f05_max.x = f.fut05_pos.x; }
            if f.fut05_pos.y > b.f05_max.y { b.f05_max.y = f.fut05_pos.y; }
        }
        acc.chunks.push(b);
        i = end;
    }
}

fn aabb_dist2_2d(p: float2, lo: float2, hi: float2) -> f32 {
    let dx = max(0.0, max(lo.x - p.x, p.x - hi.x));
    let dy = max(0.0, max(lo.y - p.y, p.y - hi.y));
    return dx * dx + dy * dy;
}

fn update_accelerated(db: const Database&, acc: AccelIndex&, st: MatcherState&,
                      query: PoseFeature, dt_sec: f32) -> i64 {
    if db.frames.len <= 0 { return -1; }
    if acc.chunks.len == 0 { build_aabb_index(db, acc); }
    let next_seq = if valid_frame_idx(st.cur_frame + 1, db.frames.len)
                      && db.frames[st.cur_frame + 1].clip_id == db.frames[st.cur_frame].clip_id {
        st.cur_frame + 1
    } else { st.cur_frame };

    var best_idx: i64 = next_seq;
    var best_cost: f32 = max(0.0, feature_cost(db, query, db.frames[next_seq]) - db.stay_bias);
    acc.last_pruned = 0;
    acc.last_visited = 1;

    // Seed with the minimum lower-bound chunk first so `best_cost` tightens immediately before sweeping all chunks.
    var seed_ci: i64 = -1;
    var seed_lb: f32 = 1e30;
    for ci in acc.chunks.len {
        let ch = acc.chunks[ci];
        let lb = db.w_traj * (aabb_dist2_2d(query.fut02_pos, ch.f02_min, ch.f02_max)
                            + aabb_dist2_2d(query.fut05_pos, ch.f05_min, ch.f05_max));
        if lb < seed_lb { seed_lb = lb; seed_ci = ci; }
    }
    if seed_ci >= 0 {
        let ch = acc.chunks[seed_ci];
        for i in (ch.start_idx as i64)..(ch.end_idx as i64) {
            acc.last_visited += 1;
            var c = feature_cost(db, query, db.frames[i]);
            if i == next_seq { c = max(0.0, c - db.stay_bias); }
            if c < best_cost || (c == best_cost && i < best_idx) {
                best_cost = c;
                best_idx = i;
            }
        }
    }

    for ci in acc.chunks.len {
        if ci == seed_ci { continue; }
        let ch = acc.chunks[ci];
        let lb = db.w_traj * (aabb_dist2_2d(query.fut02_pos, ch.f02_min, ch.f02_max)
                            + aabb_dist2_2d(query.fut05_pos, ch.f05_min, ch.f05_max));
        if lb > best_cost {
            acc.last_pruned += (ch.end_idx - ch.start_idx);
            continue;
        }
        for i in (ch.start_idx as i64)..(ch.end_idx as i64) {
            acc.last_visited += 1;
            var c = feature_cost(db, query, db.frames[i]);
            if i == next_seq { c = max(0.0, c - db.stay_bias); }
            if c < best_cost || (c == best_cost && i < best_idx) {
                best_cost = c;
                best_idx = i;
            }
        }
    }

    if best_idx != next_seq && valid_frame_idx(st.cur_frame, db.frames.len) {
        let old_f = db.frames[st.cur_frame];
        let new_f = db.frames[best_idx];
        st.blend_offset_pos = float3 {
            old_f.lfoot_pos.x - new_f.lfoot_pos.x,
            0.0,
            old_f.lfoot_pos.y - new_f.lfoot_pos.y,
        };
        st.blend_elapsed_ms = 0;
        st.switches += 1;
    } else {
        st.blend_elapsed_ms += max(1, (dt_sec * 1000.0) as i64);
    }
    let decay = (inertial_decay_pm(st.blend_elapsed_ms, 80) as f32) * 0.001;
    st.blend_offset_pos = st.blend_offset_pos * float3 { decay, decay, decay };
    st.cur_frame = best_idx;
    st.last_cost = best_cost;
    return best_idx;
}

// --- Compressed Pose Chunk Prefetch & Single-Tick Full-Body Physics Blend Ownership ---

let MAX_COMPRESSED_CHUNKS: i64 = 64;
let OWNER_ANIMATION:       i32 = 0;
let OWNER_BLEND:           i32 = 1;
let OWNER_PHYSICS_RAGDOLL: i32 = 2;

fn valid_chunk_resident_budget(resident: i64, budget: i64) -> bool
    requires resident >= 0 && budget >= 1 && budget <= MAX_COMPRESSED_CHUNKS
    ensures result == (resident <= budget)
{
    return resident <= budget;
}

fn valid_blend_weight_pm(weight_pm: i64) -> bool
    ensures result == (weight_pm >= 0 && weight_pm <= 1000)
{
    return weight_pm >= 0 && weight_pm <= 1000;
}

struct CompressedPoseChunk {
    chunk_id:         i32  = 0,
    frame_start:      i32  = 0,
    frame_count:      i32  = 0,
    compressed_bytes: i64  = 0,
    last_used_tick:   i64  = 0,
    resident:         bool = false,
}

struct ChunkPrefetchCache {
    chunks:          CompressedPoseChunk[64] = [CompressedPoseChunk { .. }; 64],
    count:           i64 = 0,
    resident_count:  i64 = 0,
    resident_budget: i64 = 8,
    prefetches:      i64 = 0,
    evictions:       i64 = 0,
}

fn prefetch_chunk(cache: ChunkPrefetchCache&, idx: i64, tick: i64) -> bool {
    if idx < 0 || idx >= cache.count || idx >= MAX_COMPRESSED_CHUNKS { return false; }
    let budget = clamp(cache.resident_budget, 1, MAX_COMPRESSED_CHUNKS);
    if cache.chunks[idx].resident {
        cache.chunks[idx].last_used_tick = tick;
        return true;
    }
    while !valid_chunk_resident_budget(cache.resident_count + 1, budget) {
        var victim: i64 = -1;
        var oldest_tick: i64 = tick + 1;
        for i in min(cache.count, MAX_COMPRESSED_CHUNKS) {
            if cache.chunks[i].resident && cache.chunks[i].last_used_tick < oldest_tick {
                oldest_tick = cache.chunks[i].last_used_tick;
                victim = i;
            }
        }
        if victim < 0 { return false; }
        cache.chunks[victim].resident = false;
        cache.resident_count = max(0, cache.resident_count - 1);
        cache.evictions += 1;
    }
    cache.chunks[idx].resident = true;
    cache.chunks[idx].last_used_tick = tick;
    cache.resident_count += 1;
    cache.prefetches += 1;
    return true;
}

struct PhysicsBlendOwnership {
    owner:            i32 = OWNER_ANIMATION,
    physics_weight_pm: i64 = 0,
    last_tick:        i64 = -1,
    transitions:      i64 = 0,
}

// Record and advance full-body animation/physics bone ownership inside a single animation tick.
fn step_physics_blend_ownership(own: PhysicsBlendOwnership&, tick: i64, target_weight_pm: i64) -> i32 {
    let w = clamp(target_weight_pm, 0, 1000);
    if !valid_blend_weight_pm(w) { return own.owner; }
    let next_owner = if w == 0 {
        OWNER_ANIMATION
    } else if w >= 1000 {
        OWNER_PHYSICS_RAGDOLL
    } else {
        OWNER_BLEND
    };
    if next_owner != own.owner {
        own.transitions += 1;
    }
    own.owner = next_owner;
    own.physics_weight_pm = w;
    own.last_tick = tick;
    return own.owner;
}
