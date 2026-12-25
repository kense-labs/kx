// Pure-K UE5 IK Retargeter: Canonical Humanoid Skeleton Chain Mapper & Ground-Locked Foot Compensation.
namespace anim_retarget;

import std;
import vec;
import math;
import engine.domain.skeleton;

let CHAIN_COUNT:   i64 = 16;
let SLOT_PELVIS:   i64 = 0;
let SLOT_SPINE:    i64 = 1;
let SLOT_CHEST:    i64 = 2;
let SLOT_HEAD:     i64 = 3;
let SLOT_L_UP_ARM: i64 = 4;
let SLOT_L_LO_ARM: i64 = 5;
let SLOT_L_HAND:   i64 = 6;
let SLOT_R_UP_ARM: i64 = 7;
let SLOT_R_LO_ARM: i64 = 8;
let SLOT_R_HAND:   i64 = 9;
let SLOT_L_THIGH:  i64 = 10;
let SLOT_L_SHIN:   i64 = 11;
let SLOT_L_FOOT:   i64 = 12;
let SLOT_R_THIGH:  i64 = 13;
let SLOT_R_SHIN:   i64 = 14;
let SLOT_R_FOOT:   i64 = 15;

// Formal canonical slot mapping guard (native K SMT target).
fn valid_slot_pair(slot: i64, src_bone: i64, src_len: i64, dst_bone: i64, dst_len: i64) -> bool
    requires src_len >= 0 && src_len <= 128 && dst_len >= 0 && dst_len <= 128
    ensures result == (slot >= 0 && slot < 16 && src_bone >= 0 && src_bone < src_len && dst_bone >= 0 && dst_bone < dst_len)
{
    return slot >= 0 && slot < 16 && src_bone >= 0 && src_bone < src_len && dst_bone >= 0 && dst_bone < dst_len;
}

struct RetargetProfile {
    src_map:      i32[16] = [-1; 16],
    dst_map:      i32[16] = [-1; 16],
    height_scale: f32     = 1.0, // dst_hip_height / src_hip_height
    stride_scale: f32     = 1.0,
}

fn bind_slot(p: RetargetProfile&, slot: i64, src_bone: i64, dst_bone: i64) -> bool {
    if slot < 0 || slot >= CHAIN_COUNT || src_bone < 0 || dst_bone < 0 { return false; }
    p.src_map[slot] = src_bone as i32;
    p.dst_map[slot] = dst_bone as i32;
    return true;
}

// Retargets normalized local rotations and height-scaled pelvis translation from source Rig onto target Rig!
fn apply_retarget(p: const RetargetProfile&, src: const skeleton::Rig&, dst: skeleton::Rig&) -> i64 {
    var mapped: i64 = 0;
    let hs = clamp(p.height_scale, 0.25, 4.0);
    for slot in CHAIN_COUNT {
        let sb = p.src_map[slot] as i64;
        let db = p.dst_map[slot] as i64;
        if !valid_slot_pair(slot, sb, src.bones.len, db, dst.bones.len) { continue; }
        if sb >= src.local_pose.len || db >= dst.local_pose.len { continue; }
        dst.local_pose[db].rot = skeleton::quat_norm(src.local_pose[sb].rot);
        if slot == SLOT_PELVIS {
            let sp = src.local_pose[sb].pos;
            let sr = src.bones[sb].rest.pos;
            let dr = dst.bones[db].rest.pos;
            let delta = sp - sr;
            dst.local_pose[db].pos = dr + float3 { delta.x * hs, delta.y * hs, delta.z * hs };
        }
        mapped += 1;
    }
    return mapped;
}
