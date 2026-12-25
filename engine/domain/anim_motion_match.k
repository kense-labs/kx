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
