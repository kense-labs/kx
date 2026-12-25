// Real Box3D Articulated Humanoid Ragdoll Builder & Zero-Leak Lifecycle Manager.
// Creates an 11-limb capsule rig joined by 6 cone/twist SphericalJoints + 4 hinged RevoluteJoints.
namespace ragdoll;

import std;
import vec;
import math;
import physics;
import engine.application.physics3d;

let LIMB_COUNT:  i64 = 11;
let JOINT_COUNT: i64 = 10;

let LIMB_PELVIS:     i64 = 0;
let LIMB_CHEST:      i64 = 1;
let LIMB_HEAD:       i64 = 2;
let LIMB_UPPER_ARM_L: i64 = 3;
let LIMB_FOREARM_L:  i64 = 4;
let LIMB_UPPER_ARM_R: i64 = 5;
let LIMB_FOREARM_R:  i64 = 6;
let LIMB_THIGH_L:    i64 = 7;
let LIMB_SHIN_L:     i64 = 8;
let LIMB_THIGH_R:    i64 = 9;
let LIMB_SHIN_R:     i64 = 10;

struct HumanoidRagdoll {
    active: bool             = false,
    bodies: physics::Body[11]  = [physics::Body { 0 }; 11],
    joints: physics::Joint[10] = [physics::Joint { 0 }; 10],
}

fn live_handles(rd: const HumanoidRagdoll&) -> i64 {
    var n: i64 = 0;
    for i in LIMB_COUNT {
        if rd.bodies[i].id != 0 && physics::is_valid(rd.bodies[i]) { n += 1; }
    }
    for j in JOINT_COUNT {
        if rd.joints[j].id != 0 && physics::is_valid(rd.joints[j]) { n += 1; }
    }
    return n;
}

fn destroy(rd: HumanoidRagdoll&) {
    for j in JOINT_COUNT {
        if rd.joints[j].id != 0 && physics::is_valid(rd.joints[j]) {
            physics::destroy(rd.joints[j], false);
        }
        rd.joints[j] = physics::Joint { 0 };
    }
    for i in LIMB_COUNT {
        if rd.bodies[i].id != 0 && physics::is_valid(rd.bodies[i]) {
            physics::destroy(rd.bodies[i]);
        }
        rd.bodies[i] = physics::Body { 0 };
    }
    rd.active = false;
}

fn spawn_limb(w: physics::World, pos: float3, radius: f32, half_h: f32, density: f32) -> physics::Body {
    var bd = physics::BodyDef {
        body_type: physics::DYNAMIC,
        position: pos,
        linear_damping: 0.25,
        angular_damping: 0.45,
        ..
    };
    let b = physics::create_body(w, bd);
    var sd = physics::ShapeDef { density: density, .. };
    sd.material.friction = 0.65;
    sd.material.restitution = 0.08;
    let cap = physics::Capsule {
        center1: float3 { 0.0, -half_h, 0.0 },
        center2: float3 { 0.0,  half_h, 0.0 },
        radius: radius,
    };
    let _ = physics::create_capsule_shape(b, sd, cap);
    return b;
}

fn link_spherical(w: physics::World, a: physics::Body, b: physics::Body,
                  anchor: float3, cone_rad: f32, twist_rad: f32) -> physics::Joint {
    var jdef = physics::SphericalJointDef {
        base: physics::joint_def(a, b, anchor),
        enable_cone_limit: true,
        cone_angle: cone_rad,
        enable_twist_limit: true,
        lower_twist_angle: -twist_rad,
        upper_twist_angle:  twist_rad,
        ..
    };
    jdef.base.collide_connected = false;
    let sj = physics::create_spherical_joint(w, jdef);
    return sj.joint;
}

fn link_hinge(w: physics::World, a: physics::Body, b: physics::Body,
              anchor: float3, lo_rad: f32, hi_rad: f32) -> physics::Joint {
    var jdef = physics::RevoluteJointDef {
        base: physics::joint_def(a, b, anchor),
        enable_limit: true,
        lower_angle: lo_rad,
        upper_angle: hi_rad,
        ..
    };
    jdef.base.collide_connected = false;
    let rj = physics::create_revolute_joint(w, jdef);
    return rj.joint;
}

// Spawn a full 11-limb articulated Box3D ragdoll standing at `root_pos` (pelvis ~0.95m above ground).
fn spawn_humanoid(pw: const physics3d::World3D&, rd: HumanoidRagdoll&, root_pos: float3) -> bool {
    if pw.world.id == 0 { return false; }
    if rd.active { destroy(rd); }
    let w = pw.world;

    rd.bodies[LIMB_PELVIS]      = spawn_limb(w, root_pos + float3 {  0.00, 0.95, 0.0 }, 0.14, 0.08, 980.0);
    rd.bodies[LIMB_CHEST]       = spawn_limb(w, root_pos + float3 {  0.00, 1.32, 0.0 }, 0.16, 0.14, 980.0);
    rd.bodies[LIMB_HEAD]        = spawn_limb(w, root_pos + float3 {  0.00, 1.68, 0.0 }, 0.11, 0.04, 950.0);
    rd.bodies[LIMB_UPPER_ARM_L] = spawn_limb(w, root_pos + float3 { -0.26, 1.34, 0.0 }, 0.06, 0.12, 920.0);
    rd.bodies[LIMB_FOREARM_L]   = spawn_limb(w, root_pos + float3 { -0.26, 1.04, 0.0 }, 0.05, 0.11, 900.0);
    rd.bodies[LIMB_UPPER_ARM_R] = spawn_limb(w, root_pos + float3 {  0.26, 1.34, 0.0 }, 0.06, 0.12, 920.0);
    rd.bodies[LIMB_FOREARM_R]   = spawn_limb(w, root_pos + float3 {  0.26, 1.04, 0.0 }, 0.05, 0.11, 900.0);
    rd.bodies[LIMB_THIGH_L]     = spawn_limb(w, root_pos + float3 { -0.11, 0.68, 0.0 }, 0.08, 0.16, 980.0);
    rd.bodies[LIMB_SHIN_L]      = spawn_limb(w, root_pos + float3 { -0.11, 0.28, 0.0 }, 0.06, 0.16, 950.0);
    rd.bodies[LIMB_THIGH_R]     = spawn_limb(w, root_pos + float3 {  0.11, 0.68, 0.0 }, 0.08, 0.16, 980.0);
    rd.bodies[LIMB_SHIN_R]      = spawn_limb(w, root_pos + float3 {  0.11, 0.28, 0.0 }, 0.06, 0.16, 950.0);

    // 6 Spherical cone/twist joints (spine, neck, shoulders, hips)
    rd.joints[0] = link_spherical(w, rd.bodies[LIMB_PELVIS], rd.bodies[LIMB_CHEST],       root_pos + float3 {  0.00, 1.10, 0.0 }, 0.55, 0.40);
    rd.joints[1] = link_spherical(w, rd.bodies[LIMB_CHEST],  rd.bodies[LIMB_HEAD],        root_pos + float3 {  0.00, 1.54, 0.0 }, 0.65, 0.60);
    rd.joints[2] = link_spherical(w, rd.bodies[LIMB_CHEST],  rd.bodies[LIMB_UPPER_ARM_L], root_pos + float3 { -0.22, 1.46, 0.0 }, 1.35, 0.70);
    rd.joints[3] = link_spherical(w, rd.bodies[LIMB_CHEST],  rd.bodies[LIMB_UPPER_ARM_R], root_pos + float3 {  0.22, 1.46, 0.0 }, 1.35, 0.70);
    rd.joints[4] = link_spherical(w, rd.bodies[LIMB_PELVIS], rd.bodies[LIMB_THIGH_L],     root_pos + float3 { -0.11, 0.88, 0.0 }, 1.10, 0.45);
    rd.joints[5] = link_spherical(w, rd.bodies[LIMB_PELVIS], rd.bodies[LIMB_THIGH_R],     root_pos + float3 {  0.11, 0.88, 0.0 }, 1.10, 0.45);

    // 4 Hinged revolute joints (elbows, knees)
    rd.joints[6] = link_hinge(w, rd.bodies[LIMB_UPPER_ARM_L], rd.bodies[LIMB_FOREARM_L], root_pos + float3 { -0.26, 1.19, 0.0 }, -2.2, 0.05);
    rd.joints[7] = link_hinge(w, rd.bodies[LIMB_UPPER_ARM_R], rd.bodies[LIMB_FOREARM_R], root_pos + float3 {  0.26, 1.19, 0.0 }, -2.2, 0.05);
    rd.joints[8] = link_hinge(w, rd.bodies[LIMB_THIGH_L],     rd.bodies[LIMB_SHIN_L],    root_pos + float3 { -0.11, 0.48, 0.0 },  0.0, 2.25);
    rd.joints[9] = link_hinge(w, rd.bodies[LIMB_THIGH_R],     rd.bodies[LIMB_SHIN_R],    root_pos + float3 {  0.11, 0.48, 0.0 },  0.0, 2.25);

    rd.active = true;
    return true;
}

fn apply_hit_impulse(rd: const HumanoidRagdoll&, limb_idx: i64, impulse: float3) {
    if !rd.active || limb_idx < 0 || limb_idx >= LIMB_COUNT { return; }
    let b = rd.bodies[limb_idx];
    if b.id != 0 && physics::is_valid(b) {
        physics::apply_linear_impulse_to_center(b, impulse, true);
    }
}

// Active Ragdoll PD Posture Motor: applies bounded spring-damper forces on torso/head
// toward an upright animated target posture while still yielding physically to explosions!
fn drive_pd_upright(rd: const HumanoidRagdoll&, target_pelvis: float3, stiffness: f32, damping: f32, dt: f32) {
    if !rd.active { return; }
    let kp = clamp(stiffness, 0.0, 4000.0);
    let kd = clamp(damping, 0.0, 400.0);
    let step = clamp(dt, 0.001, 0.05);
    let targets: float3[3] = [
        target_pelvis,
        target_pelvis + float3 { 0.0, 0.34, 0.0 },
        target_pelvis + float3 { 0.0, 0.72, 0.0 },
    ];
    let limbs: i64[3] = [LIMB_PELVIS, LIMB_CHEST, LIMB_HEAD];
    for k in 3 {
        let b = rd.bodies[limbs[k]];
        if b.id == 0 || !physics::is_valid(b) { continue; }
        let p = physics::position(b);
        let v = physics::linear_velocity(b);
        let err = targets[k] - p;
        let force = err * float3 { kp, kp, kp } - v * float3 { kd, kd, kd };
        let imp = force * float3 { step, step, step };
        let mag = length(imp);
        let clamped = if mag > 150.0 { imp * float3 { 150.0 / mag, 150.0 / mag, 150.0 / mag } } else { imp };
        physics::apply_linear_impulse_to_center(b, clamped, true);
    }
}

fn read_limb_positions(rd: const HumanoidRagdoll&, out_pos: float3[11]&) {
    for i in LIMB_COUNT {
        let b = rd.bodies[i];
        if b.id != 0 && physics::is_valid(b) {
            out_pos[i] = physics::position(b);
        } else {
            out_pos[i] = float3 { 0.0, 0.0, 0.0 };
        }
    }
}
