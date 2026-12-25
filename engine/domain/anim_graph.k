// Pure-K, KRun-safe Universal Skeletal Animation Graph & GPU Instanced Palette Packer.
// Supports arbitrary glTF/procedural skeletal rigs, TRS clip sampling, masked layered pose
// blending, BlendSpace1D/2D pose mixing, and flat multi-instance GPU bone SSBO packing.
namespace anim_graph;

import std;
import vec;
import math;
import engine.domain.skeleton;

let MAX_BONES:     i64 = 64;
let MAX_PALETTE:   i64 = 4096;
let TRACK_POS:     i64 = 0;
let TRACK_ROT:     i64 = 1;
let TRACK_SCALE:   i64 = 2;

// Bounds-checked flat 32-bone instanced palette slot (matches SKIN_PBR_VS stride 32; native K prover target).
fn palette_slot_32(inst_idx: i64, bone_idx: i64) -> i64
    requires inst_idx >= 0 && inst_idx < 1024
    requires bone_idx >= 0 && bone_idx < 64
    ensures result == -1 || (result >= 0 && result < 4096)
{
    if bone_idx >= 32 { return -1; }
    let slot = inst_idx * 32 + bone_idx;
    if slot >= 4096 { return -1; }
    return slot;
}

fn palette_slot(inst_idx: i64, bone_idx: i64, bones_per_inst: i64, max_palette: i64) -> i64 {
    if inst_idx < 0 || bone_idx < 0 || bones_per_inst <= 0 || max_palette <= 0 { return -1; }
    if bone_idx >= bones_per_inst { return -1; }
    let slot = inst_idx * bones_per_inst + bone_idx;
    if slot < 0 || slot >= max_palette { return -1; }
    return slot;
}

struct BoneTrs {
    pos:   float3 = float3 { 0.0, 0.0, 0.0 },
    rot:   float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale: float3 = float3 { 1.0, 1.0, 1.0 },
}

struct Keyframe {
    time:  f32    = 0.0,
    value: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

struct BoneChannel {
    bone_idx:  i64 = 0,
    kind:      i64 = TRACK_POS,
    key_start: i64 = 0,
    key_count: i64 = 0,
}

root struct Clip {
    duration: f32              = 1.0,
    looping:  bool             = true,
    channels: BoneChannel[>..] = [],
    keys:     Keyframe[>..]    = [],
}

root struct Pose {
    bones: BoneTrs[>..] = [],
}

fn pose_init(p: Pose&, bone_count: i64) {
    p.bones.clear();
    let n = clamp(bone_count, 0, MAX_BONES);
    for _i in n { p.bones.push(BoneTrs { .. }); }
}

fn pose_from_rig(p: Pose&, rig: const skeleton::Rig&) {
    p.bones.clear();
    let n = min(rig.bones.len, MAX_BONES);
    for i in n {
        let b = rig.bones[i];
        p.bones.push(BoneTrs {
            pos: b.rest.pos,
            rot: b.rest.rot,
            scale: b.rest.scale,
        });
    }
}

fn clip_add_channel(c: Clip&, bone_idx: i64, kind: i64, times: const f32[:], values: const float4[:]) -> bool {
    let n = min(times.len, values.len);
    if bone_idx < 0 || bone_idx >= MAX_BONES || n <= 0 { return false; }
    let start = c.keys.len;
    for i in n {
        c.keys.push(Keyframe { time: times[i], value: values[i] });
        if times[i] > c.duration { c.duration = times[i]; }
    }
    c.channels.push(BoneChannel { bone_idx: bone_idx, kind: kind, key_start: start, key_count: n });
    return true;
}

fn wrap_time(t: f32, dur: f32, looping: bool) -> f32 {
    if dur <= 0.0001 { return 0.0; }
    if !looping { return clamp(t, 0.0, dur); }
    let m = t - floor(t / dur) * dur;
    return clamp(m, 0.0, dur);
}

fn sample_clip(c: const Clip&, time_sec: f32, out_pose: Pose&) {
    if out_pose.bones.len == 0 { return; }
    let t = wrap_time(time_sec, c.duration, c.looping);
    for ch in c.channels {
        if ch.bone_idx < 0 || ch.bone_idx >= out_pose.bones.len || ch.key_count <= 0 { continue; }
        let k0 = ch.key_start;
        let klast = ch.key_start + ch.key_count - 1;
        var val = c.keys[k0].value;
        if t >= c.keys[klast].time || ch.key_count == 1 {
            val = c.keys[klast].value;
        } else if t > c.keys[k0].time {
            for i in ch.key_count - 1 {
                let a = c.keys[k0 + i];
                let b = c.keys[k0 + i + 1];
                if t >= a.time && t <= b.time {
                    let span = max(0.0001, b.time - a.time);
                    let u = clamp((t - a.time) / span, 0.0, 1.0);
                    if ch.kind == TRACK_ROT {
                        val = skeleton::quat_slerp(a.value, b.value, u);
                    } else {
                        val = a.value + (b.value - a.value) * float4 { u, u, u, u };
                    }
                    break;
                }
            }
        }
        if ch.kind == TRACK_POS {
            out_pose.bones[ch.bone_idx].pos = float3 { val.x, val.y, val.z };
        } else if ch.kind == TRACK_ROT {
            out_pose.bones[ch.bone_idx].rot = skeleton::quat_norm(val);
        } else {
            out_pose.bones[ch.bone_idx].scale = float3 { val.x, val.y, val.z };
        }
    }
}

// Blend pose `b` over pose `a` with global weight `alpha` and optional per-bone `mask` (empty mask = 1.0 everywhere).
fn blend_poses(a: const Pose&, b: const Pose&, alpha: f32, mask: const f32[:], out_pose: Pose&) {
    let n = min(a.bones.len, b.bones.len);
    if out_pose.bones.len != n { pose_init(out_pose, n); }
    let w_base = clamp(alpha, 0.0, 1.0);
    for i in n {
        let mw = if i < mask.len { clamp(mask[i], 0.0, 1.0) } else { 1.0 };
        let w = clamp(w_base * mw, 0.0, 1.0);
        let ba = a.bones[i];
        let bb = b.bones[i];
        out_pose.bones[i] = BoneTrs {
            pos: ba.pos + (bb.pos - ba.pos) * float3 { w, w, w },
            rot: skeleton::quat_slerp(ba.rot, bb.rot, w),
            scale: ba.scale + (bb.scale - ba.scale) * float3 { w, w, w },
        };
    }
}

// Evaluate final skinning matrices (world * inv_bind) and pack directly into a flat GPU instanced palette.
fn pack_pose_into_palette(rig: const skeleton::Rig&, pose: const Pose&,
                          inv_binds: const skeleton::Mat4[:], root_world: skeleton::Mat4,
                          inst_idx: i64, bones_per_inst: i64, palette: skeleton::Mat4[>..]&) -> bool {
    if inst_idx < 0 || inst_idx >= 1024 || bones_per_inst <= 0 || bones_per_inst > MAX_BONES { return false; }
    let needed = (inst_idx + 1) * bones_per_inst;
    if needed > MAX_PALETTE { return false; }
    while palette.len < needed { palette.push(skeleton::mat4_identity()); }
    var globals: skeleton::Mat4[64] = [skeleton::mat4_identity(); 64];
    let n = min(min(rig.bones.len, pose.bones.len), bones_per_inst);
    for i in n {
        let trs = pose.bones[i];
        let lm = skeleton::mat4_from_trs(trs.pos, trs.rot, trs.scale);
        let p = rig.bones[i].parent;
        globals[i] = if p >= 0 && p < i { skeleton::mat4_mul(globals[p], lm) } else { skeleton::mat4_mul(root_world, lm) };
        let slot = palette_slot(inst_idx, i, bones_per_inst, MAX_PALETTE);
        if slot >= 0 && slot < palette.len {
            palette[slot] = if i < inv_binds.len { skeleton::mat4_mul(globals[i], inv_binds[i]) } else { globals[i] };
        }
    }
    return true;
}
