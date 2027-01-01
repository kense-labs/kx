// Box3D-backed 3D rigid-body destruction, deformable HeightField crater terrain,
// pre-fractured convex hull debris, JOINT_WHEEL armored vehicle, FPS capsule
// mover, audio occlusion probe, and deterministic physics recording/replay.
namespace physics3d;

import std;
import vec;
import math;
import physics;
import engine.domain.destruction;
import engine.domain.terrain;
import engine.domain.geometry;
import engine.domain.fracture;
import engine.domain.char_body;
import engine.domain.semantic_layers;
import engine.domain.debris_sleep;

struct BlockMeta {
    body:         physics::Body = physics::Body { 0 },
    half:         float3        = float3 { 0.5, 0.5, 0.5 },
    mat:          i64           = 0,
    dynamic:      bool          = true,
    load_bearing: bool          = false,
    fragmented:   bool          = false,
    color_tint:   u8[4]         = [255, 255, 255, 255],
}

struct WeldRec {
    joint: physics::Joint = physics::Joint { 0 },
    id:    i64            = -1,
    alive: bool           = false,
}

struct ImpactEvent {
    point:  float3 = float3 { 0.0, 0.0, 0.0 },
    normal: float3 = float3 { 0.0, 1.0, 0.0 },
    speed:  f32    = 0.0,
}

struct FractureEvent {
    point: float3 = float3 { 0.0, 0.0, 0.0 },
}

struct BlastEvent {
    point: float3 = float3 { 0.0, 0.0, 0.0 },
    power: f32    = 100.0,
    projectile: bool = false,
}

struct C4Charge {
    body:   physics::Body = physics::Body { 0 },
    local:  float3        = float3 { 0.0, 0.0, 0.0 },
    normal: float3        = float3 { 0.0, 1.0, 0.0 },
    active: bool          = false,
}

struct Projectile {
    pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    vel:    float3 = float3 { 0.0, 0.0, 0.0 },
    power:  f32    = 100.0,
    radius: f32    = 6.5,
    age:    f32    = 0.0,
    active: bool   = false,
}

struct HullShard {
    body:  physics::Body = physics::Body { 0 },
    source: i64          = -1,
    node:   i64          = 0,
    mat:    i64          = 0,
    scale: float3        = float3 { 0.3, 0.25, 0.3 },
    color: u8[4]         = [148, 144, 138, 255],
    age:   f32           = 0.0,
}

let TICK_HZ: i64 = 60;
let TICK_DT: f32 = 1.0 / 60.0;
let TIRE_RADIUS: f32 = 0.56;

// One sample per wheel, after the solver has advanced to this instant.
// Clearance is measured along the surface normal. It is not a tire force.
struct WheelSample {
    index:       i64,
    wheel:       i64,
    center:      float3,
    hit:         bool,
    surface_id:  i64,
    surface_y:   f32,
    clearance:   f32,
    compression: f32,
    grounded:    bool,
}

struct Vehicle {
    active:     bool                  = false,
    chassis:    physics::Body         = physics::Body { 0 },
    wheels:     physics::Body[4]      = [physics::Body { 0 }; 4],
    joints:     physics::WheelJoint[4] = [physics::WheelJoint { joint: physics::Joint { 0 } }; 4],
    turret_yaw: f32                   = 0.0,
    throttle:   f32                   = 0.0,
    steer:      f32                   = 0.0,
    brake:      bool                  = false,
    samples:    i64                   = 0,
    seat:       f32                   = 0.0,
    seat_vel:   f32                   = 0.0,
    mount:      f32                   = 0.0,
    mount_vel:  f32                   = 0.0,
    pitch:      f32                   = 0.0,
    chassis_tf: physics::Transform    = physics::Transform { p: float3 { 0.0, 0.0, 0.0 }, q: physics::Quat { 0.0, 0.0, 0.0, 1.0 } },
    wheel_tfs:  physics::Transform[4] = [physics::Transform { p: float3 { 0.0, 0.0, 0.0 }, q: physics::Quat { 0.0, 0.0, 0.0, 1.0 } }; 4],
}

root struct World3D {
    world:         physics::World          = physics::World { 0 },
    terrain_body:  physics::Body           = physics::Body { 0 },
    terrain_shape: physics::Shape          = physics::Shape { 0 },
    terrain_hf:    physics::HeightField    = physics::HeightField { 0 },
    shard_hull:    physics::Hull           = physics::Hull { 0 },
    blocks:        BlockMeta[>..]          = [],
    bodies:        physics::Body[>..]      = [],
    transforms:    physics::Transform[>..] = [],
    shards:        HullShard[>..]          = [],
    welds:         WeldRec[>..]            = [],
    c4s:           C4Charge[>..]           = [],
    projectiles:   Projectile[>..]         = [],
    fractures:     FractureEvent[>..]      = [],
    impacts:       ImpactEvent[>..]        = [],
    blasts:        BlastEvent[>..]         = [],
    pending_blasts: BlastEvent[>..]        = [],
    pending_fractures: FractureEvent[>..]   = [],
    ticks:         i64                     = 0,
    tick_fraction: f64                     = 0.0,
    wheel_hz:      i64                     = 60,
    wheel_trace:   WheelSample[>..]        = [],
    vehicle:       Vehicle                 = Vehicle { .. },
    workers:       i64                     = 4,
    last_step_ms:  f32                     = 0.0,
    terrain_ver:   i64                     = -1,
    debris_pool:   debris_sleep::DebrisPool = debris_sleep::DebrisPool { .. },
}

fn debris_awake_count(pw: const World3D&) -> i64 {
    return pw.debris_pool.awake_count;
}

fn debris_sleeping_count(pw: const World3D&) -> i64 {
    return pw.debris_pool.sleep_count;
}

fn init(pw: World3D&, max_bodies: i32 = 4096, workers: i32 = 4) {
    shutdown(pw);
    let threads = clamp(workers as i64, 1, 8) as i32;
    pw.workers = threads;
    pw.world = physics::create_world(physics::WorldDef {
        gravity: float3 { 0.0, -14.0, 0.0 },
        restitution_threshold: 1.2,
        hit_event_threshold: 3.2,
        workers: threads,
        capacity: physics::Capacity {
            static_bodies: 64,
            static_shapes: 128,
            dynamic_bodies: max_bodies,
            dynamic_shapes: max_bodies,
            contacts: max_bodies * 4,
        },
    });
    // Pre-build a faceted irregular concrete shard convex hull for destruction debris.
    let pts: float3[10] = [
        float3 { -0.35, -0.22, -0.28 }, float3 {  0.38, -0.18, -0.24 },
        float3 {  0.30, -0.25,  0.34 }, float3 { -0.32, -0.20,  0.30 },
        float3 { -0.24,  0.26, -0.20 }, float3 {  0.28,  0.22, -0.18 },
        float3 {  0.22,  0.28,  0.25 }, float3 { -0.26,  0.24,  0.22 },
        float3 {  0.00,  0.36,  0.02 }, float3 {  0.04, -0.32, -0.04 },
    ];
    pw.shard_hull = physics::create_hull(pts[..]);
    pw.terrain_ver = -1;
}

fn shutdown(pw: World3D&) {
    if pw.terrain_hf.id != 0 {
        physics::destroy(pw.terrain_hf);
        pw.terrain_hf = physics::HeightField { 0 };
    }
    if pw.shard_hull.id != 0 {
        physics::destroy(pw.shard_hull);
        pw.shard_hull = physics::Hull { 0 };
    }
    if pw.world.id != 0 {
        physics::destroy(pw.world);
        pw.world = physics::World { 0 };
    }
    pw.terrain_body = physics::Body { 0 };
    pw.terrain_shape = physics::Shape { 0 };
    pw.vehicle = Vehicle { .. };
    pw.debris_pool = debris_sleep::DebrisPool { .. };
    pw.blocks.clear();
    pw.bodies.clear();
    pw.transforms.clear();
    pw.shards.clear();
    pw.welds.clear();
    pw.c4s.clear();
    pw.projectiles.clear();
    pw.fractures.clear();
    pw.impacts.clear();
    pw.blasts.clear();
    pw.pending_blasts.clear();
    pw.pending_fractures.clear();
    pw.wheel_trace.clear();
    pw.ticks = 0;
    pw.tick_fraction = 0.0;
    pw.last_step_ms = 0.0;
}

// Build or rebuild Box3D static HeightField collider to match deformable terrain craters.
fn sync_terrain_collider(pw: World3D&, tf: const terrain::Field&) {
    if pw.world.id == 0 || tf.heights.len != terrain::CELLS { return; }
    if pw.terrain_ver == tf.crater_count && pw.terrain_shape.id != 0 { return; }
    if pw.terrain_shape.id != 0 {
        physics::destroy(pw.terrain_shape, false);
        pw.terrain_shape = physics::Shape { 0 };
    }
    if pw.terrain_hf.id != 0 {
        physics::destroy(pw.terrain_hf);
        pw.terrain_hf = physics::HeightField { 0 };
    }
    if pw.terrain_body.id == 0 {
        pw.terrain_body = physics::create_body(pw.world, physics::BodyDef {
            body_type: physics::STATIC,
            position: float3 { -terrain::HALF_SPAN, 0.0, -terrain::HALF_SPAN },
        });
    }
    let no_mats: u8[>..] = [];
    pw.terrain_hf = physics::create_height_field(tf.heights, no_mats, physics::HeightFieldDef {
        scale: float3 { terrain::CELL_SIZE, 1.0, terrain::CELL_SIZE },
        count_x: terrain::GRID as i32,
        count_z: terrain::GRID as i32,
        min_height: terrain::MIN_H,
        max_height: terrain::MAX_H,
        clockwise: false,
    });
    var sdef = physics::ShapeDef { density: 0.0, enable_hit_events: false };
    sdef.material.friction = 0.85;
    sdef.material.restitution = 0.06;
    pw.terrain_shape = physics::create_height_field_shape(pw.terrain_body, sdef, pw.terrain_hf);
    pw.terrain_ver = tf.crater_count;
}

let MAX_BLOCKS:      i64 = 3800;
let MAX_C4:          i64 = 64;
let MAX_PROJECTILES: i64 = 64;
let MAX_SHARDS: i64 = 96;

fn live_handles(pw: const World3D&) -> i64 {
    var n: i64 = 0;
    if pw.world.id != 0 { n += 1; }
    if pw.shard_hull.id != 0 { n += 1; }
    if pw.terrain_hf.id != 0 { n += 1; }
    if pw.terrain_shape.id != 0 { n += 1; }
    return n;
}

// Match the 32-sided drum mesh. Box3D copies transformed hull data into the
// shape, so neither the parent nor a child needs a permanent extra hull.
fn structural_shape(body: physics::Body, def: physics::ShapeDef, half: float3, mat: i64) {
    if mat == destruction::MAT_EXPLOSIVE {
        // The native hull extends from yOffset to yOffset + height.
        let drum = physics::create_cylinder_hull(2.0, 1.0, -1.0, 32);
        defer physics::destroy(drum);
        let _ = physics::create_transformed_hull_shape(body, def, drum, physics::transform_identity, half);
    } else {
        let _ = physics::create_box_shape(body, def, half);
    }
}

fn spawn_block(pw: World3D&, ds: destruction::State&, pos: float3, half: float3,
               mat_kind: i64, dynamic: bool, load_bearing: bool = false,
               tint: u8[4] = [255, 255, 255, 255]) -> i64 {
    if pw.world.id == 0 || pw.blocks.len >= MAX_BLOCKS { return -1; }
    let m = destruction::material(mat_kind);
    let id = destruction::register_block(ds, mat_kind, load_bearing);
    let b = physics::create_body(pw.world, physics::BodyDef {
        body_type: if dynamic { physics::DYNAMIC } else { physics::STATIC },
        position: pos,
        linear_damping: 0.05,
        angular_damping: 0.08,
        user_data: (id + 1) as u64,
    });
    var sdef = physics::ShapeDef {
        density: if dynamic { m.density } else { 0.0 },
        enable_hit_events: dynamic,
        explosion_scale: m.explosion_scale,
        user_data: (id + 1) as u64,
    };
    sdef.material.friction = m.friction;
    sdef.material.restitution = m.restitution;
    // Keep the static weld anchor and block id. Only the heightfield can
    // support bodies here, or an invisible flat box would bridge every crater.
    if !dynamic && mat_kind == destruction::MAT_GROUND && pw.terrain_shape.id != 0 {
        physics::set_user_data(pw.terrain_body, (id + 1) as u64);
    } else {
        structural_shape(b, sdef, half, mat_kind);
    }
    pw.blocks.push(BlockMeta {
        body: b, half: half, mat: mat_kind, dynamic: dynamic,
        load_bearing: load_bearing, color_tint: tint, ..
    });
    pw.bodies.push(b);
    pw.transforms.push(physics::Transform { p: pos, q: physics::quat_identity });
    return id;
}

// Spawn a pre-fractured convex hull debris shard (Box3D Hull).
fn spawn_hull_shard(pw: World3D&, pos: float3, vel: float3, scale: f32, color: u8[4]) {
    if pw.world.id == 0 || pw.shard_hull.id == 0 { return; }
    if pw.shards.len >= MAX_SHARDS {
        physics::destroy(pw.shards[0].body);
        for i in 1..pw.shards.len { pw.shards[i - 1] = pw.shards[i]; }
        pw.shards.resize(pw.shards.len - 1, HullShard { .. });
    }
    let b = physics::create_body(pw.world, physics::BodyDef {
        body_type: physics::DYNAMIC,
        position: pos,
        linear_velocity: vel,
        angular_velocity: float3 { vel.z * 0.6, vel.x * 0.8, -vel.y * 0.5 },
        linear_damping: 0.08,
        angular_damping: 0.12,
    });
    var sdef = physics::ShapeDef { density: 2.1, enable_hit_events: false, explosion_scale: 0.8 };
    sdef.material.friction = 0.72;
    let sc = clamp(scale, 0.35, 1.3);
    let _ = physics::create_transformed_hull_shape(b, sdef, pw.shard_hull, physics::transform_identity,
                                                   float3 { sc, sc * 0.85, sc });
    pw.shards.push(HullShard {
        body: b,
        scale: float3 { 0.35 * sc, 0.28 * sc, 0.32 * sc },
        color: color,
        age: 0.0, ..
    });
    let _ = debris_sleep::spawn_debris(pw.debris_pool, pos, vel);
}

// Spawn a drivable 4-wheel armored vehicle built on Box3D JOINT_WHEEL suspension.
fn spawn_vehicle(pw: World3D&, pos: float3, yaw: f32 = 0.0) {
    if pw.world.id == 0 { return; }
    if pw.vehicle.active {
        for i in 4 {
            if physics::is_valid(pw.vehicle.joints[i].joint) { physics::destroy(pw.vehicle.joints[i].joint, true); }
            physics::destroy(pw.vehicle.wheels[i]);
        }
        physics::destroy(pw.vehicle.chassis);
        pw.vehicle = Vehicle { .. };
    }
    let yaw_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw);
    let ch = physics::create_body(pw.world, physics::BodyDef {
        body_type: physics::DYNAMIC,
        position: pos + float3 { 0.0, 1.15, 0.0 },
        rotation: yaw_q,
        linear_damping: 0.18,
        angular_damping: 0.35,
    });
    var cshape = physics::ShapeDef { density: 2.8, enable_hit_events: true, explosion_scale: 0.35 };
    cshape.filter.category_bits = 2;
    cshape.material.friction = 0.45;
    let _ = physics::create_box_shape(ch, cshape, float3 { 1.32, 0.52, 2.35 });

    let wheel_offsets: float3[4] = [
        float3 { -1.42, -0.58, -1.65 }, // Front-Left
        float3 {  1.42, -0.58, -1.65 }, // Front-Right
        float3 { -1.42, -0.58,  1.65 }, // Rear-Left
        float3 {  1.42, -0.58,  1.65 }, // Rear-Right
    ];
    // Rotate joint frame so spin axle aligns with chassis +X (rolling along chassis -Z)
    // and suspension/steering axis aligns with world +Y.
    let susp_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw + 1.5707963);
    var v = Vehicle { active: true, chassis: ch, turret_yaw: -1.15, .. };
    for i in 4 {
        let wp = pos + float3 { 0.0, 1.15, 0.0 } + rotate_quat(yaw_q, wheel_offsets[i]);
        let wb = physics::create_body(pw.world, physics::BodyDef {
            body_type: physics::DYNAMIC,
            position: wp,
            rotation: yaw_q,
            linear_damping: 0.05,
            angular_damping: 0.12,
        });
        var wshape = physics::ShapeDef { density: 2.2, enable_hit_events: false, explosion_scale: 0.25 };
        wshape.filter.category_bits = 2;
        wshape.material.friction = 1.45;
        wshape.material.restitution = 0.05;
        let _ = physics::create_sphere_shape(wb, wshape, physics::Sphere { center: float3 { 0.0, 0.0, 0.0 }, radius: TIRE_RADIUS });

        let is_front = i < 2;
        var jdef = physics::joint_def(ch, wb, physics::Transform { p: wp, q: susp_q });
        jdef.collide_connected = false;
        let wj = physics::create_wheel_joint(pw.world, physics::WheelJointDef {
            base: jdef,
            enable_suspension_spring: true,
            suspension_hertz: 5.5,
            suspension_damping_ratio: 0.72,
            enable_suspension_limit: true,
            lower_suspension_limit: -0.28,
            upper_suspension_limit: 0.32,
            enable_spin_motor: true,
            max_spin_torque: 950.0,
            spin_speed: 0.0,
            enable_steering: is_front,
            steering_hertz: 8.0,
            steering_damping_ratio: 0.9,
            target_steering_angle: 0.0,
            max_steering_torque: 650.0,
            enable_steering_limit: is_front,
            lower_steering_limit: -0.55,
            upper_steering_limit: 0.55,
        });
        v.wheels[i] = wb;
        v.joints[i] = wj;
        v.wheel_tfs[i] = physics::Transform { p: wp, q: physics::quat_identity };
    }
    v.chassis_tf = physics::transform(ch);
    pw.vehicle = v;
}

fn drive_vehicle(pw: World3D&, throttle: f32, steer: f32, brake: bool) {
    if !pw.vehicle.active || pw.world.id == 0 { return; }
    pw.vehicle.throttle = clamp(throttle, -1.0, 1.0);
    pw.vehicle.steer = clamp(steer, -1.0, 1.0);
    pw.vehicle.brake = brake;
}

fn apply_drive(pw: World3D&) {
    let speed = if pw.vehicle.brake { 0.0 } else { pw.vehicle.throttle * -28.0 };
    let torque: f32 = if pw.vehicle.brake { 1800.0 } else { 1150.0 };
    let angle = pw.vehicle.steer * -0.45;
    physics::set_awake(pw.vehicle.chassis, true);
    for i in 4 {
        let wj = pw.vehicle.joints[i];
        physics::set_spin_motor_speed(wj, speed);
        physics::set_max_spin_torque(wj, torque);
        if i < 2 { physics::set_target_steering_angle(wj, angle); }
    }
}

fn valid_wheel_hz(hz: i64) -> bool {
    return hz == 60 || hz == 120 || hz == 240 || hz == 480;
}

fn sample_vehicle(pw: World3D&, dt: f32) {
    let chassis = physics::transform(pw.vehicle.chassis);
    pw.vehicle.chassis_tf = chassis;
    pw.vehicle.samples += 1;
    let up = rotate_quat(chassis.q, float3 { 0.0, 1.0, 0.0 });
    var heave: f32 = 0.0;
    var pitch: f32 = 0.0;
    for i in 4 {
        let wheel = physics::transform(pw.vehicle.wheels[i]);
        pw.vehicle.wheel_tfs[i] = wheel;
        // Vehicle shapes use category 2. The road and loose rubble include 1.
        let hit = physics::cast_ray_closest(pw.world, wheel.p, float3 { 0.0, -2.0, 0.0 },
                                            physics::QueryFilter { mask_bits: 1 });
        let gap = if hit.hit { dot(wheel.p - hit.point, hit.normal) - TIRE_RADIUS } else { 2.0 };
        let contact = hit.hit && hit.normal.y > 0.35 && gap <= 0.035;
        let travel = dot(wheel.p - chassis.p, up) + 0.58;
        pw.wheel_trace.push(WheelSample {
            index: pw.vehicle.samples, wheel: i, center: wheel.p,
            hit: hit.hit,
            surface_id: if hit.hit { (physics::user_data(physics::body(hit.shape)) as i64) - 1 } else { -1 },
            surface_y: hit.point.y, clearance: gap,
            compression: travel, grounded: contact,
        });
        if contact {
            heave += travel * 0.25;
            pitch += travel * (if i < 2 { 0.5 } else { -0.5 }) / 3.3;
        }
    }
    // Two damped springs in series, driven by the wheels, not wall time.
    pw.vehicle.seat_vel += ((heave - pw.vehicle.seat) * 256.0 - 24.0 * pw.vehicle.seat_vel) * dt;
    pw.vehicle.seat += pw.vehicle.seat_vel * dt;
    pw.vehicle.mount_vel += ((pw.vehicle.seat - pw.vehicle.mount) * 576.0 - 32.0 * pw.vehicle.mount_vel) * dt;
    pw.vehicle.mount += pw.vehicle.mount_vel * dt;
    pw.vehicle.pitch += (pitch - pw.vehicle.pitch) * min(1.0, dt * 14.0);
}

// The driver looks forward along chassis -Z from the front hatch.
fn cockpit_pose(v: const Vehicle&) -> float3, float3 {
    let eye = v.chassis_tf.p + rotate_quat(v.chassis_tf.q, float3 { -0.48, 1.06 + v.mount, -1.61 });
    let forward = rotate_quat(v.chassis_tf.q, normalize(float3 { 0.0, v.pitch - 0.06, -1.0 }));
    return eye, forward;
}

fn vehicle_muzzle(pw: const World3D&) -> float3, float3 {
    let tf = pw.vehicle.chassis_tf;
    let base = tf.p + rotate_quat(tf.q, float3 { 0.0, 1.15, 0.0 });
    let fwd = normalize(float3 { cos(pw.vehicle.turret_yaw), 0.04, sin(pw.vehicle.turret_yaw) });
    return base + fwd * float3 { 2.4, 2.4, 2.4 }, fwd;
}

// Godot CharacterBody3D-style multi-slide Box3D capsule controller:
// Performs up to 4 tangential wall-slide iterations, low-curb stair auto-stepping,
// `floor_max_angle` classification, downhill floor snap, and coyote-time jumping!
fn step_character_body(pw: const World3D&, tf: const terrain::Field&, cb: char_body::Body&,
                       wish_horiz_vel: float3, jump: bool, dt: f32) {
    if pw.world.id == 0 || dt <= 0.0 { return; }
    let was_on_floor = cb.on_floor;
    let _ = char_body::apply_jump_and_gravity(cb, wish_horiz_vel, jump, dt);
    cb.on_floor = false;
    cb.on_wall = false;
    cb.on_ceiling = false;
    cb.wall_normal = float3 { 0.0, 0.0, 0.0 };
    cb.slide_count = 0;

    let cap = physics::Capsule {
        center1: float3 { 0.0, -0.55, 0.0 },
        center2: float3 { 0.0,  0.55, 0.0 },
        radius: cb.radius,
    };
    var rem = float3 { cb.velocity.x * dt, 0.0, cb.velocity.z * dt };
    for _sl in char_body::MAX_SLIDES {
        let rlen = length(rem);
        if rlen < 0.0002 { break; }
        let frac = physics::cast_mover(pw.world, cb.pos, cap, rem, physics::QueryFilter {});
        if frac >= 0.995 {
            cb.pos = cb.pos + rem;
            break;
        }
        // Auto-step over low rubble/curbs when grounded!
        if was_on_floor && cb.step_height > 0.02 {
            let lifted = cb.pos + float3 { 0.0, cb.step_height, 0.0 };
            let f_hi = physics::cast_mover(pw.world, lifted, cap, rem, physics::QueryFilter {});
            if f_hi >= 0.95 {
                cb.pos = lifted + rem * float3 { max(0.0, f_hi - 0.02), 0.0, max(0.0, f_hi - 0.02) };
                cb.on_floor = true;
                cb.coyote_timer = cb.coyote_max;
                break;
            }
        }
        let safe = max(0.0, frac - 0.015);
        cb.pos = cb.pos + rem * float3 { safe, safe, safe };
        let dir = rem * float3 { 1.0 / rlen, 0.0, 1.0 / rlen };
        let probe = physics::cast_ray_closest(pw.world, cb.pos - float3 { 0.0, 0.25, 0.0 },
                                              dir * float3 { cb.radius + rlen + 0.35, 0.0, cb.radius + rlen + 0.35 },
                                              physics::QueryFilter {});
        let nrm = if probe.hit { probe.normal } else { float3 { -dir.x, 0.0, -dir.z } };
        rem = rem * float3 { 1.0 - safe, 0.0, 1.0 - safe };
        char_body::classify_and_slide(cb, nrm, rem);
        cb.slide_count += 1;
    }

    cb.pos.y += cb.velocity.y * dt;
    let ground_y = terrain::sample_height(tf, cb.pos.x, cb.pos.z) + cb.eye_height;
    if cb.pos.y <= ground_y + 0.004 {
        cb.pos.y = ground_y;
        if cb.velocity.y < 0.0 { cb.velocity.y = 0.0; }
        cb.on_floor = true;
        cb.floor_normal = cb.up_dir;
        cb.coyote_timer = cb.coyote_max;
    } else if was_on_floor && cb.velocity.y <= 0.0 && (cb.pos.y - ground_y) <= cb.floor_snap_length {
        cb.pos.y = ground_y;
        cb.velocity.y = 0.0;
        cb.on_floor = true;
        cb.floor_normal = cb.up_dir;
        cb.coyote_timer = cb.coyote_max;
    }
}

// Backward-compatible FPS capsule mover delegating to the Godot CharacterBody3D solver.
fn step_character(pw: const World3D&, tf: const terrain::Field&, pos: float3&,
                  wish_move: float3, vel_y: f32&, jump: bool, dt: f32) {
    if dt <= 0.0 { return; }
    var cb = char_body::Body {
        pos: pos,
        velocity: float3 { 0.0, vel_y, 0.0 },
        on_floor: pos.y <= terrain::sample_height(tf, pos.x, pos.z) + 1.73,
        ..
    };
    let inv_dt = 1.0 / max(dt, 0.001);
    step_character_body(pw, tf, cb, float3 { wish_move.x * inv_dt, 0.0, wish_move.z * inv_dt }, jump, dt);
    pos = cb.pos;
    vel_y = cb.velocity.y;
}

// Raycast acoustic occlusion probe: returns 11.0 dB when solid geometry blocks LOS.
fn measure_occlusion_db(pw: const World3D&, src_pos: float3, listener_pos: float3) -> f32 {
    if pw.world.id == 0 { return 0.0; }
    let delta = listener_pos - src_pos;
    let dist = length(delta);
    if dist < 2.0 { return 0.0; }
    let start = src_pos + delta * float3 { 0.6 / dist, 0.6 / dist, 0.6 / dist };
    let span = delta * float3 { (dist - 1.2) / dist, (dist - 1.2) / dist, (dist - 1.2) / dist };
    let hit = physics::cast_ray_closest(pw.world, start, span, physics::QueryFilter {});
    if hit.hit { return 11.0; }
    return 0.0;
}

fn weld_blocks(pw: World3D&, ds: destruction::State&, a: i64, b: i64,
               strength_scale: f32 = 1.0) -> i64 {
    if a < 0 || b < 0 || a >= pw.blocks.len || b >= pw.blocks.len || a == b { return -1; }
    if pw.blocks[a].fragmented || pw.blocks[b].fragmented { return -1; }
    let ba = pw.blocks[a].body;
    let bb = pw.blocks[b].body;
    let pa = physics::position(ba);
    let pb = physics::position(bb);
    let mid = (pa + pb) * float3 { 0.5, 0.5, 0.5 };
    let ma = destruction::material(pw.blocks[a].mat);
    let mb = destruction::material(pw.blocks[b].mat);
    let base_f = min(ma.force_threshold, mb.force_threshold);
    let base_t = min(ma.torque_threshold, mb.torque_threshold);
    let mult = if pw.blocks[a].load_bearing && pw.blocks[b].load_bearing { 1.45 } else { 1.0 };
    let f_thresh = max(40.0, base_f * mult * strength_scale);
    let t_thresh = max(30.0, base_t * mult * strength_scale);

    let wid = destruction::register_weld(ds, a, b);
    var jdef = physics::joint_def(ba, bb, mid);
    jdef.collide_connected = false;
    jdef.force_threshold = f_thresh;
    jdef.torque_threshold = t_thresh;
    jdef.user_data = (wid + 1) as u64;
    let wj = physics::create_weld_joint(pw.world, physics::WeldJointDef {
        base: jdef,
        linear_hertz: 0.0,
        angular_hertz: 0.0,
    });
    pw.welds.push(WeldRec { joint: wj.joint, id: wid, alive: true });
    return wid;
}

fn break_weld_internal(pw: World3D&, ds: destruction::State&, wid: i64) {
    if wid < 0 || wid >= pw.welds.len || !pw.welds[wid].alive { return; }
    let j = pw.welds[wid].joint;
    pw.welds[wid].alive = false;
    var mid = float3 { 0.0, 0.0, 0.0 };
    if physics::is_valid(j) {
        let ba = physics::body_a(j);
        let bb = physics::body_b(j);
        mid = (physics::position(ba) + physics::position(bb)) * float3 { 0.5, 0.5, 0.5 };
        physics::destroy(j, true);
    }
    if destruction::mark_weld_broken(ds, wid) {
        pw.pending_fractures.push(FractureEvent { point: mid });
    }
}

fn raycast(pw: const World3D&, origin: float3, dir: float3, max_dist: f32) -> physics::RayHit {
    let n = length(dir);
    if n < 0.0001 || pw.world.id == 0 { return default<physics::RayHit>(); }
    let tr = dir * float3 { max_dist / n, max_dist / n, max_dist / n };
    return physics::cast_ray_closest(pw.world, origin, tr, physics::QueryFilter {});
}

// Semantic-layer-filtered raycast (Godot RayCast3D Layer x Mask semantics).
fn raycast_masked(pw: const World3D&, origin: float3, dir: float3, max_dist: f32,
                  query_mask: u32, query_category: u32 = semantic_layers::MASK_ALL) -> physics::RayHit {
    let n = length(dir);
    if n < 0.0001 || pw.world.id == 0 { return default<physics::RayHit>(); }
    let tr = dir * float3 { max_dist / n, max_dist / n, max_dist / n };
    let flt = physics::QueryFilter {
        category_bits: query_category,
        mask_bits: query_mask,
    };
    return physics::cast_ray_closest(pw.world, origin, tr, flt);
}

// Godot ShapeCast3D sphere sweep with semantic layer filtering (uses Box3D native cast_shape).
fn shape_cast_sphere(pw: const World3D&, origin: float3, radius: f32, dir: float3, max_dist: f32,
                     query_mask: u32 = semantic_layers::MASK_ALL) -> physics::RayHit {
    let n = length(dir);
    if n < 0.0001 || radius <= 0.001 || pw.world.id == 0 { return default<physics::RayHit>(); }
    let tr = dir * float3 { max_dist / n, max_dist / n, max_dist / n };
    let pts: float3[1] = [float3 { 0.0, 0.0, 0.0 }];
    let flt = physics::QueryFilter {
        category_bits: semantic_layers::MASK_ALL,
        mask_bits: query_mask,
    };
    let hits = physics::cast_shape(pw.world, origin, pts, radius, tr, flt);
    var best = default<physics::RayHit>();
    var best_f: f32 = 2.0;
    for h in hits {
        if h.hit && h.fraction < best_f {
            best = h;
            best_f = h.fraction;
        }
    }
    return best;
}

// Godot ShapeCast3D capsule sweep with semantic layer filtering.
fn shape_cast_capsule(pw: const World3D&, origin: float3, half_height: f32, radius: f32,
                      dir: float3, max_dist: f32,
                      query_mask: u32 = semantic_layers::MASK_ALL) -> physics::RayHit {
    let n = length(dir);
    if n < 0.0001 || radius <= 0.001 || pw.world.id == 0 { return default<physics::RayHit>(); }
    let tr = dir * float3 { max_dist / n, max_dist / n, max_dist / n };
    let hh = max(0.0, half_height);
    let pts: float3[2] = [float3 { 0.0, -hh, 0.0 }, float3 { 0.0, hh, 0.0 }];
    let flt = physics::QueryFilter {
        category_bits: semantic_layers::MASK_ALL,
        mask_bits: query_mask,
    };
    let hits = physics::cast_shape(pw.world, origin, pts, radius, tr, flt);
    var best = default<physics::RayHit>();
    var best_f: f32 = 2.0;
    for h in hits {
        if h.hit && h.fraction < best_f {
            best = h;
            best_f = h.fraction;
        }
    }
    return best;
}

// Generic batched raycast query for high-throughput AI perception, EQS, and visibility sweeps.
struct RayQuery {
    origin:   float3 = float3 { 0.0, 0.0, 0.0 },
    dir:      float3 = float3 { 0.0, 0.0, 1.0 },
    max_dist: f32    = 100.0,
    user_id:  i64    = 0,
}

fn raycast_batch(pw: const World3D&, queries: const RayQuery[:], out_hits: physics::RayHit[>..]&) -> i64 {
    out_hits.clear();
    if pw.world.id == 0 { return 0; }
    var hit_cnt: i64 = 0;
    for q in queries {
        let h = raycast(pw, q.origin, q.dir, q.max_dist);
        out_hits.push(h);
        if h.hit { hit_cnt += 1; }
    }
    return hit_cnt;
}

// Lightweight game-agnostic CCD kinematic projectile/sweep pool (up to 4096 active without Box3D rigid-body overhead).
let MAX_SWEEP_ITEMS: i64 = 4096;

struct SweepItem {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    vel:      float3 = float3 { 0.0, 0.0, 0.0 },
    gravity:  f32    = 9.81,
    drag:     f32    = 0.0,
    life:     f32    = 4.0,
    age:      f32    = 0.0,
    bounces:  i32    = 0,
    owner_id: i64    = 0,
    tag:      i64    = 0,
    active:   bool   = false,
}

struct SweepHitEvent {
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    normal:   float3 = float3 { 0.0, 1.0, 0.0 },
    owner_id: i64    = 0,
    tag:      i64    = 0,
}

root struct KinematicSweepPool {
    items: SweepItem[>..]     = [],
    hits:  SweepHitEvent[>..] = [],
}

fn sweep_spawn(sp: KinematicSweepPool&, item: SweepItem) -> bool {
    for i in sp.items.len {
        if !sp.items[i].active {
            sp.items[i] = item;
            sp.items[i].active = true;
            return true;
        }
    }
    if sp.items.len >= MAX_SWEEP_ITEMS { return false; }
    var copy = item;
    copy.active = true;
    sp.items.push(copy);
    return true;
}

fn sweep_step(pw: const World3D&, sp: KinematicSweepPool&, dt: f32) -> i64 {
    sp.hits.clear();
    if dt <= 0.0 { return 0; }
    for i in sp.items.len {
        if !sp.items[i].active { continue; }
        sp.items[i].age += dt;
        if sp.items[i].age >= sp.items[i].life {
            sp.items[i].active = false;
            continue;
        }
        let damp = max(0.0, 1.0 - sp.items[i].drag * dt);
        sp.items[i].vel = float3 {
            sp.items[i].vel.x * damp,
            sp.items[i].vel.y * damp - sp.items[i].gravity * dt,
            sp.items[i].vel.z * damp,
        };
        let step_v = sp.items[i].vel * float3 { dt, dt, dt };
        let step_d = length(step_v);
        if step_d > 0.0001 && pw.world.id != 0 {
            let h = raycast(pw, sp.items[i].pos, step_v, step_d);
            if h.hit {
                sp.hits.push(SweepHitEvent {
                    pos: h.point, normal: h.normal,
                    owner_id: sp.items[i].owner_id, tag: sp.items[i].tag,
                });
                if sp.items[i].bounces > 0 {
                    let vn = dot(sp.items[i].vel, h.normal);
                    sp.items[i].vel = (sp.items[i].vel - h.normal * float3 { 2.0 * vn, 2.0 * vn, 2.0 * vn }) * float3 { 0.65, 0.65, 0.65 };
                    sp.items[i].pos = h.point + h.normal * float3 { 0.02, 0.02, 0.02 };
                    sp.items[i].bounces -= 1;
                } else {
                    sp.items[i].active = false;
                }
                continue;
            }
        }
        sp.items[i].pos = sp.items[i].pos + step_v;
    }
    return sp.hits.len;
}

// Generic Multi-Vehicle Articulation Pool (up to 32 simultaneous JOINT_WHEEL vehicles, zero game coupling).
let MAX_MULTI_VEHICLES: i64 = 32;

root struct MultiVehiclePool {
    items: Vehicle[>..] = [],
}

fn spawn_multi_vehicle(pw: const World3D&, mv: MultiVehiclePool&, pos: float3, yaw: f32 = 0.0,
                       half_extents: float3 = float3 { 1.32, 0.52, 2.35 },
                       wheel_radius: f32 = 0.56) -> i64 {
    if pw.world.id == 0 || mv.items.len >= MAX_MULTI_VEHICLES { return -1; }
    let yaw_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw);
    let ch = physics::create_body(pw.world, physics::BodyDef {
        body_type: physics::DYNAMIC,
        position: pos + float3 { 0.0, half_extents.y + wheel_radius + 0.08, 0.0 },
        rotation: yaw_q,
        linear_damping: 0.18,
        angular_damping: 0.35,
    });
    var cshape = physics::ShapeDef { density: 2.8, enable_hit_events: true, explosion_scale: 0.35 };
    cshape.material.friction = 0.45;
    let _ = physics::create_box_shape(ch, cshape, half_extents);
    let ox = half_extents.x + 0.10;
    let oy = -half_extents.y - 0.06;
    let oz = half_extents.z * 0.70;
    let offsets: float3[4] = [
        float3 { -ox, oy, -oz }, float3 { ox, oy, -oz },
        float3 { -ox, oy,  oz }, float3 { ox, oy,  oz },
    ];
    let susp_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw + 1.5707963);
    var v = Vehicle { active: true, chassis: ch, turret_yaw: 0.0, .. };
    for i in 4 {
        let wp = pos + float3 { 0.0, half_extents.y + wheel_radius + 0.08, 0.0 } + rotate_quat(yaw_q, offsets[i]);
        let wb = physics::create_body(pw.world, physics::BodyDef {
            body_type: physics::DYNAMIC, position: wp, rotation: yaw_q,
            linear_damping: 0.05, angular_damping: 0.12,
        });
        var wshape = physics::ShapeDef { density: 2.2, enable_hit_events: false, explosion_scale: 0.25 };
        wshape.material.friction = 1.45;
        wshape.material.restitution = 0.05;
        let _ = physics::create_sphere_shape(wb, wshape, physics::Sphere { center: float3 { 0.0, 0.0, 0.0 }, radius: wheel_radius });
        let is_front = i < 2;
        var jdef = physics::joint_def(ch, wb, physics::Transform { p: wp, q: susp_q });
        jdef.collide_connected = false;
        let wj = physics::create_wheel_joint(pw.world, physics::WheelJointDef {
            base: jdef, enable_suspension_spring: true, suspension_hertz: 5.5, suspension_damping_ratio: 0.72,
            enable_suspension_limit: true, lower_suspension_limit: -0.28, upper_suspension_limit: 0.32,
            enable_spin_motor: true, max_spin_torque: 950.0, spin_speed: 0.0,
            enable_steering: is_front, steering_hertz: 8.0, steering_damping_ratio: 0.9,
            target_steering_angle: 0.0, max_steering_torque: 650.0,
            enable_steering_limit: is_front, lower_steering_limit: -0.55, upper_steering_limit: 0.55,
        });
        v.wheels[i] = wb;
        v.joints[i] = wj;
        v.wheel_tfs[i] = physics::Transform { p: wp, q: physics::quat_identity };
    }
    v.chassis_tf = physics::transform(ch);
    let idx = mv.items.len;
    mv.items.push(v);
    return idx;
}

fn drive_multi_vehicle(pw: const World3D&, mv: MultiVehiclePool&, idx: i64,
                       throttle: f32, steer: f32, brake: bool) {
    if pw.world.id == 0 || idx < 0 || idx >= mv.items.len || !mv.items[idx].active { return; }
    let speed = if brake { 0.0 } else { clamp(throttle, -1.0, 1.0) * -28.0 };
    let torque: f32 = if brake { 1800.0 } else { 1150.0 };
    let angle = clamp(steer, -1.0, 1.0) * -0.45;
    physics::set_awake(mv.items[idx].chassis, true);
    for i in 4 {
        let wj = mv.items[idx].joints[i];
        physics::set_spin_motor_speed(wj, speed);
        physics::set_max_spin_torque(wj, torque);
        if i < 2 { physics::set_target_steering_angle(wj, angle); }
    }
}

fn sync_multi_vehicles(mv: MultiVehiclePool&) {
    for i in mv.items.len {
        if !mv.items[i].active { continue; }
        mv.items[i].chassis_tf = physics::transform(mv.items[i].chassis);
        for w in 4 { mv.items[i].wheel_tfs[w] = physics::transform(mv.items[i].wheels[w]); }
    }
}

fn destroy_multi_vehicles(pw: const World3D&, mv: MultiVehiclePool&) {
    if pw.world.id != 0 {
        for i in mv.items.len {
            if !mv.items[i].active { continue; }
            for w in 4 {
                if physics::is_valid(mv.items[i].joints[w].joint) { physics::destroy(mv.items[i].joints[w].joint, true); }
                physics::destroy(mv.items[i].wheels[w]);
            }
            physics::destroy(mv.items[i].chassis);
        }
    }
    mv.items.clear();
}

// Godot PhysicsDirectSpaceState3D.intersect_shape: 3D sphere overlap against all live Box3D blocks!
fn overlap_sphere(pw: const World3D&, center: float3, radius: f32, out_ids: i64[>..]&) -> i64 {
    out_ids.clear();
    let r = max(0.01, radius);
    let r2 = r * r;
    for i in pw.blocks.len {
        let pos = if i < pw.transforms.len { pw.transforms[i].p } else { physics::position(pw.blocks[i].body) };
        let h = pw.blocks[i].half;
        let dx = max(0.0, abs(center.x - pos.x) - h.x);
        let dy = max(0.0, abs(center.y - pos.y) - h.y);
        let dz = max(0.0, abs(center.z - pos.z) - h.z);
        if dx * dx + dy * dy + dz * dz <= r2 {
            out_ids.push(i);
        }
    }
    return out_ids.len;
}

// Godot PhysicsDirectSpaceState3D.intersect_shape: 3D AABB box overlap against all live Box3D blocks!
fn overlap_box(pw: const World3D&, center: float3, half: float3, out_ids: i64[>..]&) -> i64 {
    out_ids.clear();
    let hx = abs(half.x); let hy = abs(half.y); let hz = abs(half.z);
    for i in pw.blocks.len {
        let pos = if i < pw.transforms.len { pw.transforms[i].p } else { physics::position(pw.blocks[i].body) };
        let h = pw.blocks[i].half;
        if abs(center.x - pos.x) <= (hx + h.x) &&
           abs(center.y - pos.y) <= (hy + h.y) &&
           abs(center.z - pos.z) <= (hz + h.z) {
            out_ids.push(i);
        }
    }
    return out_ids.len;
}

// Generic game-agnostic raycast impulse helper (breach's `fire_rifle` delegates here).
fn apply_ray_impulse(pw: World3D&, ds: destruction::State&, origin: float3, dir: float3) -> bool, float3, float3 {
    return fire_rifle(pw, ds, origin, dir);
}

// Generic game-agnostic explosive projectile spawner (breach's `spawn_rpg` delegates here).
fn spawn_explosive_projectile(pw: World3D&, origin: float3, dir: float3, power: f32, speed: f32 = 42.0) {
    spawn_rpg(pw, origin, dir, power, speed);
}

// Generic game-agnostic surface-attached charge helper (breach's `plant_c4` delegates here).
fn attach_surface_charge(pw: World3D&, origin: float3, dir: float3) -> bool, float3 {
    return plant_c4(pw, origin, dir);
}

fn fire_rifle(pw: World3D&, ds: destruction::State&, origin: float3, dir: float3) -> bool, float3, float3 {
    let hit = raycast(pw, origin, dir, 140.0);
    if !hit.hit { return false, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }; }
    let b = physics::body(hit.shape);
    let ud = physics::user_data(b) as i64;
    let bid = ud - 1;
    let n = length(dir);
    let ndir = if n > 0.0001 { dir * float3 { 1.0 / n, 1.0 / n, 1.0 / n } } else { float3 { 0.0, 0.0, -1.0 } };
    if bid >= 0 && bid < pw.blocks.len && pw.blocks[bid].dynamic {
        physics::apply_linear_impulse(b, ndir * float3 { 42.0, 42.0, 42.0 }, hit.point, true);
        let _ = destruction::apply_damage(ds, bid, 24.0, 0.03);
        if ds.blocks[bid].hp <= ds.blocks[bid].max_hp * 0.4 {
            for i in pw.welds.len {
                if !pw.welds[i].alive { continue; }
                let w = ds.welds[i];
                if w.a == bid || w.b == bid { break_weld_internal(pw, ds, i); }
            }
        }
        if ds.blocks[bid].hp == 0.0 { split_block(pw, ds, bid, hit.point, 0.8); }
    }
    return true, hit.point, hit.normal;
}

fn spawn_rpg(pw: World3D&, origin: float3, dir: float3, power: f32, speed: f32 = 42.0) {
    let n = length(dir);
    if n < 0.0001 { return; }
    if pw.projectiles.len >= MAX_PROJECTILES {
        for i in 1..pw.projectiles.len { pw.projectiles[i - 1] = pw.projectiles[i]; }
        pw.projectiles.resize(pw.projectiles.len - 1, Projectile { .. });
    }
    let nd = dir * float3 { 1.0 / n, 1.0 / n, 1.0 / n };
    pw.projectiles.push(Projectile {
        pos: origin + nd * float3 { 1.2, 1.2, 1.2 },
        vel: nd * float3 { speed, speed, speed },
        power: power,
        radius: clamp(4.8 + power * 0.024, 4.0, 13.0),
        age: 0.0,
        active: true,
    });
}

fn plant_c4(pw: World3D&, origin: float3, dir: float3) -> bool, float3 {
    let hit = raycast(pw, origin, dir, 40.0);
    if !hit.hit { return false, float3 { 0.0, 0.0, 0.0 }; }
    if pw.c4s.len >= MAX_C4 {
        for i in 1..pw.c4s.len { pw.c4s[i - 1] = pw.c4s[i]; }
        pw.c4s.resize(pw.c4s.len - 1, C4Charge { .. });
    }
    let b = physics::body(hit.shape);
    let tf = physics::transform(b);
    let rel = hit.point - tf.p;
    let inv_q = physics::Quat { x: -tf.q.x, y: -tf.q.y, z: -tf.q.z, w: tf.q.w };
    let local = rotate_quat(inv_q, rel);
    pw.c4s.push(C4Charge { body: b, local: local, normal: hit.normal, active: true });
    return true, hit.point;
}

fn c4_world_pos(c: const C4Charge&) -> float3 {
    if !physics::is_valid(c.body) { return float3 { 0.0, 0.0, 0.0 }; }
    let tf = physics::transform(c.body);
    return tf.p + rotate_quat(tf.q, c.local) + c.normal * float3 { 0.08, 0.08, 0.08 };
}

fn rotate_quat(q: physics::Quat, v: float3) -> float3 {
    let qv = float3 { q.x, q.y, q.z };
    let t = cross(qv, v) * float3 { 2.0, 2.0, 2.0 };
    return v + t * float3 { q.w, q.w, q.w } + cross(qv, t);
}

// Replace a destroyed block as one transaction. If its full partition will
// not fit, the damaged body remains whole. Never spawn a partial second mass.
fn split_block(pw: World3D&, ds: destruction::State&, id: i64, impact: float3, speed: f32) {
    if id < 0 || id >= pw.blocks.len || id >= ds.blocks.len { return; }
    let b = pw.blocks[id];
    if b.fragmented || !b.dynamic || ds.blocks[id].hp > 0.0 || pw.shards.len >= MAX_SHARDS { return; }
    let drum = b.mat == destruction::MAT_EXPLOSIVE;
    if drum && !ds.blocks[id].detonated { return; }
    let depth: i64 = if b.mat == destruction::MAT_CONCRETE { 3 }
                     else if b.mat == destruction::MAT_STEEL { 1 } else { 2 };
    let mat = destruction::material(b.mat);
    let tf = physics::transform(b.body);
    let omega = physics::angular_velocity(b.body);
    let zero = float3 { 0.0, 0.0, 0.0 };
    var cells: fracture::CellShard[>..] = [];
    fracture::subdivide_block(zero, b.half, physics::local_point(b.body, impact),
                              speed, (id * 131 + 7) as u32, cells, depth, drum);
    if cells.len < 2 || pw.shards.len + cells.len > MAX_SHARDS { return; }
    for i in pw.welds.len {
        if !pw.welds[i].alive { continue; }
        let w = ds.welds[i];
        if w.a == id || w.b == id { break_weld_internal(pw, ds, i); }
    }
    let first = pw.shards.len;
    var shape = physics::ShapeDef { density: mat.density, explosion_scale: mat.explosion_scale };
    shape.material.friction = mat.friction;
    shape.material.restitution = mat.restitution;
    for cell in cells {
        let pos = physics::world_point(b.body, cell.center);
        let vel = physics::local_point_velocity(b.body, cell.center) + rotate_quat(tf.q, cell.velocity);
        let body = physics::create_body(pw.world, physics::BodyDef {
            body_type: physics::DYNAMIC, position: pos, rotation: tf.q,
            linear_velocity: vel, angular_velocity: omega,
            linear_damping: 0.05, angular_damping: 0.08,
        });
        structural_shape(body, shape, cell.half, b.mat);
        pw.shards.push(HullShard {
            body: body, source: id, node: cell.node, mat: b.mat,
            scale: cell.half, color: b.color_tint, ..
        });
    }
    // Charges on the original surface follow the piece containing that point.
    for i in pw.c4s.len {
        if !pw.c4s[i].active || pw.c4s[i].body.id != b.body.id { continue; }
        for j in cells.len {
            let off = pw.c4s[i].local - cells[j].center;
            let h = cells[j].half;
            if abs(off.x) <= h.x + 0.001 && abs(off.y) <= h.y + 0.001 && abs(off.z) <= h.z + 0.001 {
                pw.c4s[i].body = pw.shards[first + j].body;
                pw.c4s[i].local = off;
                break;
            }
        }
    }
    // Retain the handle for stable block IDs and bulk transform reads only.
    physics::disable(b.body);
    pw.blocks[id].fragmented = true;
}

fn detonate(pw: World3D&, ds: destruction::State&, center: float3, power: f32, radius: f32,
            projectile: bool = false) {
    let r = max(2.0, radius);
    let _ = debris_sleep::wake_in_blast_radius(pw.debris_pool, center, r, max(1.0, power * 0.08));
    let core_r = r * 0.72;
    for i in pw.welds.len {
        if !pw.welds[i].alive { continue; }
        let wa = ds.welds[i].a;
        let wb = ds.welds[i].b;
        if wa < 0 || wb < 0 || wa >= pw.blocks.len || wb >= pw.blocks.len { continue; }
        let pa = physics::position(pw.blocks[wa].body);
        let pb = physics::position(pw.blocks[wb].body);
        let mid = (pa + pb) * float3 { 0.5, 0.5, 0.5 };
        let dist = length(mid - center);
        if dist < core_r {
            let dmg = destruction::blast_damage(dist, r, power * 1.45);
            let ma = destruction::material(pw.blocks[wa].mat);
            let mb = destruction::material(pw.blocks[wb].mat);
            let resist = min(ma.max_hp, mb.max_hp) * 0.45;
            if dmg >= resist { break_weld_internal(pw, ds, i); }
        }
    }
    // Apply external impulse once, to the intact mass, before assigning each
    // child its parent point velocity and a zero-mean separation velocity.
    physics::explode(pw.world, physics::ExplosionDef {
        position: center,
        radius: r,
        falloff: r * 0.55,
        impulse_per_area: power * 0.115,
    });
    for i in pw.blocks.len {
        if !pw.blocks[i].dynamic || pw.blocks[i].fragmented { continue; }
        let p = physics::position(pw.blocks[i].body);
        let dist = length(p - center);
        if dist < r {
            let dmg = destruction::blast_damage(dist, r, power);
            let _ = destruction::apply_damage(ds, i, dmg, 0.08 + dist * 0.02);
            if ds.blocks[i].hp == 0.0 { split_block(pw, ds, i, center, min(3.0, dmg * 0.025)); }
        }
    }
    pw.pending_blasts.push(BlastEvent { point: center, power: power, projectile: projectile });
}

fn detonate_all_c4(pw: World3D&, ds: destruction::State&, power: f32) -> i64 {
    var count: i64 = 0;
    for i in pw.c4s.len {
        if !pw.c4s[i].active { continue; }
        let p = c4_world_pos(pw.c4s[i]);
        pw.c4s[i].active = false;
        detonate(pw, ds, p, power * 1.35, 8.5);
        count += 1;
    }
    pw.c4s.clear();
    return count;
}

// Published events span this whole display frame. Commands issued before a
// tick (including on a frame with zero ticks) wait in the pending queues.
fn begin_frame(pw: World3D&, elapsed: f32) -> i64 {
    pw.fractures.clear();
    pw.impacts.clear();
    pw.blasts.clear();
    pw.wheel_trace.clear();
    pw.last_step_ms = 0.0;
    if elapsed <= 0.0 || pw.world.id == 0 { return 0; }
    // Bound catch-up to six ticks after a stall. Retain sub-tick time across
    // display frames, including in slow motion.
    pw.tick_fraction += (min(elapsed, 0.1) as f64) * TICK_HZ;
    let count = floor(pw.tick_fraction + 0.0000001) as i64;
    pw.tick_fraction -= count;
    return count;
}

fn step(pw: World3D&, ds: destruction::State&, elapsed: f32) {
    let count = begin_frame(pw, elapsed);
    for i in count { step_tick(pw, ds); }
}

fn step_tick(pw: World3D&, ds: destruction::State&) {
    let dt = TICK_DT;
    pw.ticks += 1;
    let _ = debris_sleep::step_debris_pool(pw.debris_pool, dt);

    var w_idx: i64 = 0;
    for i in pw.projectiles.len {
        var pr = pw.projectiles[i];
        if !pr.active { continue; }
        pr.age += dt;
        if pr.age > 6.0 { continue; }
        pr.vel.y -= 9.8 * dt;
        let move = pr.vel * float3 { dt, dt, dt };
        let dist = length(move);
        let hit = raycast(pw, pr.pos, move, dist + 0.35);
        if hit.hit {
            detonate(pw, ds, hit.point + hit.normal * float3 { 0.25, 0.25, 0.25 }, pr.power, pr.radius, true);
            continue;
        }
        pr.pos = pr.pos + move;
        pw.projectiles[w_idx] = pr;
        w_idx += 1;
    }
    pw.projectiles.resize(w_idx, Projectile { .. });

    var fired: i64[>..] = [];
    destruction::step_fuses(ds, dt, fired);
    for idx in fired {
        if idx >= 0 && idx < pw.blocks.len {
            let p = physics::position(pw.blocks[idx].body);
            detonate(pw, ds, p, 125.0, 8.2);
        }
    }

    if pw.vehicle.active { apply_drive(pw); }
    // At higher probe rates, actually advance the world between observations.
    // Drain native events before the next solve invalidates Box3D's buffers.
    let segments = if pw.vehicle.active && valid_wheel_hz(pw.wheel_hz) { pw.wheel_hz / TICK_HZ } else { 1 };
    for i in segments {
        physics::step(pw.world, dt / segments, max(1, 4 / segments));
        pw.last_step_ms += physics::profile(pw.world).step;
        collect_contacts(pw, ds);
        if pw.vehicle.active { sample_vehicle(pw, dt / segments); }
    }
    if pw.bodies.len > 0 {
        pw.transforms.resize(pw.bodies.len, physics::transform_identity);
        physics::transforms(pw.bodies, pw.transforms);
    }
    for i in pw.shards.len { pw.shards[i].age += dt; }
    pw.blasts.append(pw.pending_blasts);
    pw.fractures.append(pw.pending_fractures);
    pw.pending_blasts.clear();
    pw.pending_fractures.clear();
}

fn collect_contacts(pw: World3D&, ds: destruction::State&) {
    let jevents = physics::joint_events(pw.world);
    for ev in jevents {
        let wid = (ev.user_data as i64) - 1;
        break_weld_internal(pw, ds, wid);
    }

    let hits = physics::contact_hit_events(pw.world);
    var reported: i64 = 0;
    for h in hits {
        if h.approach_speed < 3.4 { continue; }
        pw.impacts.push(ImpactEvent { point: h.point, normal: h.normal, speed: h.approach_speed });
        reported += 1;
        if reported >= 16 { break; }
    }

}

fn awake_count(pw: const World3D&) -> i64 {
    if pw.world.id == 0 { return 0; }
    return physics::awake_body_count(pw.world);
}

// Record a short Box3D destruction simulation and validate bit-exact deterministic replay.
fn validate_deterministic_replay(steps: i64, workers: i64) -> bool {
    let w = physics::create_world(physics::WorldDef {
        gravity: float3 { 0.0, -12.0, 0.0 },
        workers: clamp(workers, 1, 4) as i32,
    });
    defer physics::destroy(w);
    let rec = physics::create_recording(1024 * 1024);
    defer physics::destroy(rec);
    physics::start_recording(w, rec);
    let floor = physics::create_body(w, physics::BodyDef { position: float3 { 0.0, -0.5, 0.0 } });
    let _ = physics::create_box_shape(floor, physics::ShapeDef {}, float3 { 12.0, 0.5, 12.0 });
    for i in 6 {
        let b = physics::create_body(w, physics::BodyDef {
            body_type: physics::DYNAMIC,
            position: float3 { 0.0, 0.6 + i * 1.05, 0.0 },
        });
        let _ = physics::create_box_shape(b, physics::ShapeDef { density: 2.0 }, float3 { 0.5, 0.5, 0.5 });
    }
    for s in steps {
        if s == 8 {
            physics::explode(w, physics::ExplosionDef {
                position: float3 { 1.0, 1.0, 0.0 }, radius: 6.0, falloff: 2.0, impulse_per_area: 45.0,
            });
        }
        physics::step(w, 1.0 / 60.0, 4);
    }
    physics::stop_recording(w);
    return physics::validate_replay(rec, clamp(workers, 1, 4));
}

// Spawn a real Box3D static triangle-mesh collider (`SHAPE_MESH`) from any `.glb`/`.pipe`/`.obj` MeshData.
fn spawn_mesh_collider(pw: World3D&, mesh: const geometry::MeshData&,
                       pos: float3, scale: float3 = float3 { 1.0, 1.0, 1.0 }) -> bool {
    if pw.world.id == 0 || mesh.verts.len < 3 || mesh.indices.len < 3 || (mesh.indices.len % 3) != 0 {
        return false;
    }
    var pts: float3[>..] = [];
    var idx: i32[>..] = [];
    for v in mesh.verts {
        pts.push(float3 { v.pos.x * scale.x, v.pos.y * scale.y, v.pos.z * scale.z });
    }
    for i in mesh.indices { idx.push(i as i32); }
    let pm = physics::create_mesh(pts[..], idx[..]);
    if pm.id == 0 { return false; }
    let b = physics::create_body(pw.world, physics::BodyDef {
        body_type: physics::STATIC,
        position: pos,
    });
    let s = physics::create_mesh_shape(b, physics::ShapeDef {}, pm);
    physics::destroy(pm); // Box3D shape retains internal ref -> zero handle leak!
    return s.id != 0;
}

// Spawn a real Box3D convex hull rigid body (`SHAPE_HULL`) directly from arbitrary MeshData.
// Uses 26-DOP extreme support vertices (<= 26 unique verts -> <= 144 half-edges, mathematically safe under Box3D's 256 limit).
fn spawn_convex_hull_from_mesh(pw: World3D&, mesh: const geometry::MeshData&,
                               pos: float3, vel: float3, scale: float3,
                               is_dynamic: bool = true) -> bool {
    if pw.world.id == 0 || mesh.verts.len < 4 { return false; }
    var pts: float3[>..] = [];
    for dx in 3 {
        for dy in 3 {
            for dz in 3 {
                if dx == 1 && dy == 1 && dz == 1 { continue; }
                let dir = float3 { dx - 1, dy - 1, dz - 1 };
                var best_d: f32 = -1e30;
                var best_p = mesh.verts[0].pos;
                for vi in mesh.verts.len {
                    let p = mesh.verts[vi].pos;
                    let d = dot(p, dir);
                    if d > best_d { best_d = d; best_p = p; }
                }
                var dup = false;
                for pi in pts.len {
                    if length(pts[pi] - best_p) < 0.001 { dup = true; break; }
                }
                if !dup { pts.push(best_p); }
            }
        }
    }
    if pts.len < 4 { return false; }
    let hull = physics::create_hull(pts[..]);
    if hull.id == 0 { return false; }
    let b = physics::create_body(pw.world, physics::BodyDef {
        body_type: if is_dynamic { physics::DYNAMIC } else { physics::STATIC },
        position: pos,
        linear_velocity: vel,
    });
    let s = physics::create_transformed_hull_shape(
        b, physics::ShapeDef { density: 2.2 },
        hull, physics::transform_identity, scale);
    physics::destroy(hull); // Shape owns transformed hull copy -> zero handle leak!
    return s.id != 0;
}

// Real-time Chaos structural stress-graph breakage: reads live Box3D WeldJoint constraint forces
// and fractures overloaded welds dynamically during physics simulation.
fn check_weld_stress_breakage(pw: World3D&, max_force_n: f32) -> i64 {
    if pw.world.id == 0 || max_force_n <= 0.0 { return 0; }
    var broken: i64 = 0;
    var i: i64 = 0;
    while i < pw.welds.len {
        let j = pw.welds[i].joint;
        if !physics::is_valid(j) {
            let last = pw.welds.len - 1;
            if i != last { pw.welds[i] = pw.welds[last]; }
            pw.welds.resize(last);
            continue;
        }
        let f = physics::constraint_force(j);
        if length(f) > max_force_n {
            physics::destroy(j, true);
            let last = pw.welds.len - 1;
            if i != last { pw.welds[i] = pw.welds[last]; }
            pw.welds.resize(last);
            broken += 1;
            continue;
        }
        i += 1;
    }
    return broken;
}
