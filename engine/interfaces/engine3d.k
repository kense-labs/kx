// Public 3D Frostbite-aligned AAA composition root: coordinates Box3D destruction,
// deformable HeightField crater terrain, detailed 28-part JOINT_WHEEL armored IFV,
// first-person 3D weapon viewmodel, battlefield environment dressing, 16k GPU compute
// particles, atmospheric sky+clouds, triplanar PBR+IBL+CSM+SSAO+ACES, and HDR audio.
namespace engine3d;

import std;
import vec;
import math;
import gfx;
import physics;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.skeleton;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.scenery;
import engine.domain.world_stream;
import engine.application.audio_mix;

struct Config {
    time_sec:              f32    = 0.0,
    time_scale:            f32    = 1.0,
    sun_elev:              f32    = 0.42, // Dramatic golden-hour Frostbite sunlight
    weather:               i32    = 0,    // 0=Golden Hour, 1=Overcast Storm, 2=Dusk Combat
    lightning:             f32    = 0.0,
    debug_mode:            i32    = 0,
    taa_enabled:           bool   = true,
    quality_tier:          i32    = 3,    // 0=Low, 1=Med, 2=High, 3=Ultra
    show_viewmodel:        bool   = false,
    cockpit:               bool   = false,
    battlefield_props:     bool   = true,
    weapon_id:             i64    = 1,
    recoil:                f32    = 0.0,
    walk_bob:              f32    = 0.0,
    strafe_tilt:           f32    = 0.0,
    c4_armed:              i64    = 0,
    peer_visible:          bool   = false,
    peer_pos:              float3 = float3 { 0.0, 0.0, 0.0 },
    editor_preview_active: bool   = false,
    editor_preview_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    editor_preview_half:   float3 = float3 { 0.75, 0.75, 0.75 },
    crater_fires:          float4[4] = [float4 { 0.0, 0.0, 0.0, 0.0 }; 4],
    fire_cursor:           i64       = 0,
}

fn init(dest: destruction::State&, tf: terrain::Field&, phys: physics3d::World3D&,
        vfx: particles::Pool&, gfx3d: render3d::Renderer3D&, mix: audio_mix::Mixer&,
        enable_gpu: bool = true, enable_audio: bool = true,
        audio_offline: bool = false, workers: i32 = 4) {
    terrain::init(tf);
    physics3d::init(phys, 4096, workers);
    physics3d::sync_terrain_collider(phys, tf);
    destruction::clear(dest);
    particles::reset(vfx);
    if enable_gpu { render3d::init(gfx3d); }
    if enable_audio { let _ = audio_mix::init(mix, audio_offline); }
}

fn reset_world(dest: destruction::State&, tf: terrain::Field&, phys: physics3d::World3D&,
               vfx: particles::Pool&, max_bodies: i32 = 4096, workers: i32 = 4, seed: u64 = 20261220) {
    terrain::init(tf);
    physics3d::init(phys, max_bodies, workers);
    physics3d::sync_terrain_collider(phys, tf);
    destruction::clear(dest);
    particles::reset(vfx, seed);
}

fn shutdown(phys: physics3d::World3D&, gfx3d: render3d::Renderer3D&, mix: audio_mix::Mixer&) {
    audio_mix::close(mix);
    render3d::shutdown(gfx3d);
    physics3d::shutdown(phys);
}

fn live_handles(phys: const physics3d::World3D&, gfx3d: const render3d::Renderer3D&,
                mix: const audio_mix::Mixer&) -> i64 {
    return physics3d::live_handles(phys) + render3d::live_handles(gfx3d) + audio_mix::live_handles(mix);
}

fn step(cfg: Config&, dest: destruction::State&, tf: terrain::Field&,
        phys: physics3d::World3D&, vfx: particles::Pool&,
        gfx3d: render3d::Renderer3D&, mix: audio_mix::Mixer&,
        raw_dt: f32, listener_pos: float3, listener_right: float3) {
    let elapsed = clamp(raw_dt, 0.0, 0.05) * clamp(cfg.time_scale, 0.05, 2.0);
    let ticks = physics3d::begin_frame(phys, elapsed);
    if phys.ticks == 0 {
        cfg.time_sec = 0.0;
        cfg.lightning = 0.0;
        cfg.fire_cursor = 0;
        for i in 4 { cfg.crater_fires[i].w = 0.0; }
    }
    cfg.recoil = max(0.0, cfg.recoil - raw_dt * 4.5);
    for tick in ticks {
        step_tick(cfg, dest, tf, phys, vfx, gfx3d, mix, listener_pos);
    }
    audio_mix::update(mix, raw_dt, listener_pos, listener_right);
}

fn glass_point(veh: const physics3d::Vehicle&, x: f32, y: f32) -> float3 {
    return veh.chassis_tf.p + physics3d::rotate_quat(veh.chassis_tf.q, float3 { x - 0.48, y + 1.06, -2.38 });
}

fn step_tick(cfg: Config&, dest: destruction::State&, tf: terrain::Field&,
             phys: physics3d::World3D&, vfx: particles::Pool&,
             gfx3d: render3d::Renderer3D&, mix: audio_mix::Mixer&, listener_pos: float3) {
    let dt = physics3d::TICK_DT;
    cfg.time_sec = (phys.ticks + 1) * dt;
    cfg.lightning = max(0.0, cfg.lightning - dt * 3.8);
    if cfg.weather == render3d::WEATHER_STORM {
        if particles::weather_random(vfx) < dt * 0.25 {
            cfg.lightning = 1.0;
        }
    } else {
        cfg.lightning = 0.0;
    }
    // Consume just this tick's events, preserving the whole frame for the host.
    let blast_start = phys.blasts.len;
    let fracture_start = phys.fractures.len;
    let impact_start = phys.impacts.len;
    physics3d::step_tick(phys, dest);
    particles::step(vfx, dt);
    let wet = cfg.cockpit && phys.vehicle.active && cfg.weather == render3d::WEATHER_STORM;
    let drop = particles::step_glass(vfx.glass, dt, wet);
    if drop.z > 0.0 {
        let point = glass_point(phys.vehicle, drop.x, drop.y);
        let size = clamp(drop.z / 0.0072, 0.0, 1.0);
        audio_mix::trigger(mix, audio_mix::SFX_DROP, point, 48.0 + 12.0 * size, 1.0, 1.52 - 0.8 * size);
    }
    if vfx.glass.reversing {
        audio_mix::trigger(mix, audio_mix::SFX_WIPER, glass_point(phys.vehicle, 0.0, particles::WIPER_BASE), 59.0, 1.0);
    }

    // Emit glowing rocket exhaust smoke & incandescent plume along flying RPG trajectories.
    for pr in phys.projectiles {
        if !pr.active { continue; }
        particles::spawn(vfx, particles::Particle {
            pos: pr.pos,
            vel: float3 { particles::randf(vfx, -0.7, 0.7), particles::randf(vfx, 0.2, 1.2), particles::randf(vfx, -0.7, 0.7) },
            size: 0.34, grow: 1.25, age: 0.0, life: 0.65,
            color: float4 { 0.028, 0.025, 0.022, 0.44 },
            kind: particles::KIND_SMOKE,
        });
        particles::spawn(vfx, particles::Particle {
            pos: pr.pos,
            vel: pr.vel * float3 { -0.06, -0.06, -0.06 },
            size: 0.28, grow: -0.25, age: 0.0, life: 0.14,
            color: float4 { 5.2, 2.4, 0.55, 0.96 },
            kind: particles::KIND_FIRE,
        });
    }

    // Bridge physics events -> crater deformation, GPU compute burst, persistent blast decals, VFX & occluded HDR audio.
    for bl in phys.blasts[blast_start..] {
        particles::emit_explosion(vfx, bl.point, bl.power);
        render3d::queue_gpu_burst(gfx3d, bl.point, bl.power);
        // Project persistent charred blast scorch craters directly onto terrain pad, helipad apron & adjacent bunker walls!
        let sc_rad = clamp(5.2 + bl.power * 0.028, 4.5, 8.8);
        let gy = terrain::sample_height(tf, bl.point.x, bl.point.z);
        render3d::add_decal(gfx3d, float3 { bl.point.x, gy + 0.08, bl.point.z }, float3 { 0.0, 1.0, 0.0 }, sc_rad, 1);
        render3d::add_decal(gfx3d, float3 { bl.point.x * 0.5, gy + 0.08, bl.point.z + 2.4 }, float3 { 0.0, 1.0, 0.0 }, sc_rad * 0.72, 1);
        render3d::add_decal(gfx3d, bl.point, float3 { 0.0, 0.0, 1.0 }, sc_rad * 0.85, 1);
        render3d::add_decal(gfx3d, bl.point, float3 { 1.0, 0.0, 0.0 }, sc_rad * 0.85, 1);
        if bl.point.y < 4.2 {
            let r = clamp(2.8 + bl.power * 0.018, 2.5, 6.5);
            let d = clamp(bl.power * 0.0085, 0.45, 1.55);
            let _ = terrain::deform_crater(tf, bl.point.x, bl.point.z, r, d);
            // Ignite a lingering smoldering crater fire patch (embers + warm flickering light on rubble & puddles!)
            let fi = cfg.fire_cursor % 4;
            cfg.fire_cursor += 1;
            let cy = terrain::sample_height(tf, bl.point.x, bl.point.z) + 0.35;
            cfg.crater_fires[fi] = float4 { bl.point.x, cy, bl.point.z, 16.0 };
        }
        let occ = physics3d::measure_occlusion_db(phys, bl.point, listener_pos);
        audio_mix::trigger(mix, audio_mix::SFX_EXPLOSION, bl.point, 116.0, 5.5,
                           0.92 + particles::audio_random(vfx) * 0.16, true, occ * 0.5);
    }
    if tf.dirty { physics3d::sync_terrain_collider(phys, tf); }

    // Step lingering crater fire patches: rising incandescent embers + curling dark smoke wisps
    for i in 4 {
        let cf = cfg.crater_fires[i];
        if cf.w <= 0.0 { continue; }
        cfg.crater_fires[i].w = max(0.0, cf.w - dt);
        let fp = float3 { cf.x, cf.y, cf.z };
        if particles::randf(vfx, 0.0, 1.0) < dt * 14.0 {
            particles::spawn(vfx, particles::Particle {
                pos: fp + float3 { particles::randf(vfx, -0.9, 0.9), 0.1, particles::randf(vfx, -0.9, 0.9) },
                vel: float3 { particles::randf(vfx, -0.8, 0.8), particles::randf(vfx, 2.2, 4.8), particles::randf(vfx, -0.8, 0.8) },
                size: 0.09, grow: -0.04, age: 0.0, life: 1.15,
                color: float4 { 9.0, 3.8, 0.65, 0.95 },
                kind: particles::KIND_SPARK,
            });
        }
        if particles::randf(vfx, 0.0, 1.0) < dt * 9.0 {
            particles::spawn(vfx, particles::Particle {
                pos: fp + float3 { particles::randf(vfx, -0.8, 0.8), 0.25, particles::randf(vfx, -0.8, 0.8) },
                vel: float3 { particles::randf(vfx, -0.45, 0.45), particles::randf(vfx, 1.8, 3.6), particles::randf(vfx, -0.45, 0.45) },
                size: 0.95, grow: 1.15, age: 0.0, life: 3.0,
                color: float4 { 0.007, 0.006, 0.006, 0.88 },
                kind: particles::KIND_SMOKE,
            });
        }
        if particles::randf(vfx, 0.0, 1.0) < dt * 6.0 {
            particles::spawn(vfx, particles::Particle {
                pos: fp + float3 { particles::randf(vfx, -0.5, 0.5), 0.05, particles::randf(vfx, -0.5, 0.5) },
                vel: float3 { particles::randf(vfx, -0.2, 0.2), particles::randf(vfx, 0.6, 1.4), particles::randf(vfx, -0.2, 0.2) },
                size: 0.42, grow: -0.22, age: 0.0, life: 0.48,
                color: float4 { 3.6, 1.35, 0.25, 0.72 },
                kind: particles::KIND_FIRE,
            });
        }
    }

    var snaps: i64 = 0;
    for fr in phys.fractures[fracture_start..] {
        if snaps < 12 { particles::emit_collapse_dust(vfx, fr.point, 2.2); }
        if snaps < 4 {
            let occ = physics3d::measure_occlusion_db(phys, fr.point, listener_pos);
            audio_mix::trigger(mix, audio_mix::SFX_SNAP, fr.point, 91.0, 3.5,
                               0.88 + particles::audio_random(vfx) * 0.25, true, occ);
        }
        snaps += 1;
    }
    var rumbles: i64 = 0;
    for imp in phys.impacts[impact_start..] {
        if imp.speed > 3.2 { particles::emit_collapse_dust(vfx, imp.point, imp.speed * 0.42); }
        if rumbles < 3 {
            let db = clamp(66.0 + imp.speed * 2.2, 68.0, 94.0);
            let occ = physics3d::measure_occlusion_db(phys, imp.point, listener_pos);
            audio_mix::trigger(mix, audio_mix::SFX_RUBBLE, imp.point, db, 3.0,
                               0.75 + particles::audio_random(vfx) * 0.4, true, occ);
            rumbles += 1;
        }
    }
}

fn tint_channel(base: u8, tint: u8) -> u8 {
    return ((base as i64 * tint) / 255) as u8;
}

fn mat_tag_for(mat_kind: i64) -> u8 {
    match mat_kind {
        1 => render3d::MAT_TAG_BRICK,
        2 => render3d::MAT_TAG_STEEL,
        3 => render3d::MAT_TAG_WOOD,
        4 => render3d::MAT_TAG_EXPLOSIVE,
        _ => render3d::MAT_TAG_CONCRETE,
    }
}

fn mul_quat(a: physics::Quat, b: physics::Quat) -> physics::Quat {
    return physics::Quat {
        x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

fn push_rel_box(boxes: render3d::BoxInstance[>..]&, base_p: float3, base_q: physics::Quat,
                off: float3, half: float3, local_q: physics::Quat,
                col: u8[4], mat: float4) {
    let q = mul_quat(base_q, local_q);
    boxes.push(render3d::BoxInstance {
        position: base_p + physics3d::rotate_quat(base_q, off),
        half: half,
        rotation: float4 { q.x, q.y, q.z, q.w },
        color: col,
        material: mat,
    });
}

fn push_rel_cyl(cyls: render3d::BoxInstance[>..]&, base_p: float3, base_q: physics::Quat,
                off: float3, half: float3, local_q: physics::Quat,
                col: u8[4], mat: float4) {
    let q = mul_quat(base_q, local_q);
    cyls.push(render3d::BoxInstance {
        position: base_p + physics3d::rotate_quat(base_q, off),
        half: half,
        rotation: float4 { q.x, q.y, q.z, q.w },
        color: col,
        material: mat,
    });
}

// Interior geometry stays on the chassis while the camera moves on its mount.
fn emit_cockpit(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                veh: const physics3d::Vehicle&, glass: const particles::Windshield&) {
    let q = veh.chassis_tf.q;
    let base = veh.chassis_tf.p + physics3d::rotate_quat(q, float3 { -0.48, 1.06, -1.61 });
    let id = physics::quat_identity;
    let axis = float3 { 0.0, 0.0, 1.0 };
    let face = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
    let paint: u8[4] = [63, 76, 66, render3d::MAT_TAG_ARMOR];
    let trim: u8[4] = [24, 27, 29, render3d::MAT_TAG_TIRE];
    let green: u8[4] = [76, 212, 167, render3d::MAT_TAG_GLASS];
    let amber: u8[4] = [255, 152, 44, render3d::MAT_TAG_GLASS];
    let metal = float4 { 0.52, 0.4, 0.0, 0.0 };
    let rubber = float4 { 0.8, 0.03, 0.0, 0.0 };
    let lit = float4 { 0.2, 0.1, 0.0, 1.1 };
    // The pivot, swept radii and angle come from the same plane that receives drops.
    let pivot = glass_point(veh, 0.0, particles::WIPER_BASE);
    let blade = mul_quat(q, physics::quat_axis_angle(axis, -glass.angle));
    let mid = 0.5 * (particles::WIPER_INNER + particles::WIPER_OUTER);
    let span = 0.5 * (particles::WIPER_OUTER - particles::WIPER_INNER);
    push_rel_box(boxes, pivot, blade, float3 { 0.0, mid, 0.006 },
                 float3 { particles::WIPER_HALF, span, 0.004 }, id, trim, rubber);
    push_rel_box(boxes, pivot, blade, float3 { 0.0, mid * 0.5, 0.015 },
                 float3 { 0.004, mid * 0.5, 0.004 }, id, paint, metal);
    push_rel_cyl(cyls, pivot, q, float3 { 0.0, 0.0, 0.012 }, float3 { 0.021, 0.013, 0.021 }, face, trim, rubber);
    push_rel_box(boxes, base, q, float3 { 0.0, 0.39, -0.77 }, float3 { 1.25, 0.075, 0.06 }, id, paint, metal);
    push_rel_box(boxes, base, q, float3 { 0.0, -0.39, -0.74 }, float3 { 1.25, 0.15, 0.09 }, id, paint, metal);
    push_rel_box(boxes, base, q, float3 { 0.0, -0.235, -0.74 }, float3 { 1.25, 0.012, 0.10 }, id, trim, rubber);
    for side in 2 {
        let sx: f32 = if side == 0 { -1.0 } else { 1.0 };
        let tilt = physics::quat_axis_angle(axis, sx * 0.16);
        push_rel_box(boxes, base, q, float3 { sx * 0.62, 0.0, -0.77 }, float3 { 0.054, 0.49, 0.06 }, tilt, paint, metal);
        push_rel_box(boxes, base, q, float3 { sx * 0.565, 0.0, -0.77 }, float3 { 0.009, 0.49, 0.06 }, tilt, trim, rubber);
        // A pair of instruments shows opposite wheel speeds.
        let dial = base + physics3d::rotate_quat(q, float3 { sx * 0.20, -0.308, -0.64 });
        push_rel_cyl(cyls, dial, q, float3 { 0.0, 0.0, 0.0 }, float3 { 0.075, 0.018, 0.075 }, face, trim, rubber);
        for j in 11 {
            let a: f32 = 3.66 - j * 0.4189;
            push_rel_box(boxes, dial, q, float3 { 0.058 * cos(a), 0.058 * sin(a), 0.021 },
                         float3 { 0.006, 0.0018, 0.002 }, physics::quat_axis_angle(axis, a), green, lit);
        }
        let needle = 3.66 - 4.189 * clamp(abs(physics::spin_speed(veh.joints[side])) / 35.0, 0.0, 1.0);
        push_rel_box(boxes, dial, q, float3 { 0.026 * cos(needle), 0.026 * sin(needle), 0.024 },
                     float3 { 0.030, 0.002, 0.002 }, physics::quat_axis_angle(axis, needle), amber, lit);
    }
    let hub = base + physics3d::rotate_quat(q, float3 { 0.0, -0.273, -0.48 });
    let steer = physics::steering_angle(veh.joints[0]) * 2.8;
    for i in 24 {
        let a: f32 = steer + i * 0.2617994;
        push_rel_box(boxes, hub, q, float3 { 0.145 * cos(a), 0.145 * sin(a), 0.0 },
                     float3 { 0.012, 0.021, 0.014 }, physics::quat_axis_angle(axis, a),
                     if i == 6 { amber } else { trim }, rubber);
    }
    push_rel_box(boxes, hub, q, float3 { 0.0, 0.0, 0.0 }, float3 { 0.14, 0.014, 0.012 },
                 physics::quat_axis_angle(axis, steer), paint, metal);
    push_rel_cyl(cyls, hub, q, float3 { 0.0, 0.0, 0.0 }, float3 { 0.048, 0.025, 0.048 }, face, trim, rubber);
}

// Render detailed 28-part NATO armored IFV / battle tank from Box3D chassis & wheel transforms.
fn emit_armored_vehicle(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                        veh: const physics3d::Vehicle&) {
    let cp = veh.chassis_tf.p;
    let cq = veh.chassis_tf.q;
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let armor_col: u8[4] = [74, 86, 68, render3d::MAT_TAG_ARMOR];
    let armor_dk:  u8[4] = [56, 66, 54, render3d::MAT_TAG_ARMOR];
    let steel_col: u8[4] = [62, 68, 70, render3d::MAT_TAG_STEEL];
    let armor_mat = float4 { 0.78, 0.08, 0.0, 0.0 };
    let steel_mat = float4 { 0.36, 0.82, 0.0, 0.0 };

    // Main armored lower hull + sloped upper deck + sloped front glacis plate (front = -Z!)
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.04, 0.0 }, float3 { 1.24, 0.44, 2.28 }, id_q, armor_col, armor_mat);
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.48,  0.20 }, float3 { 1.08, 0.14, 1.85 }, id_q, armor_dk, armor_mat);
    let glacis_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, -0.48);
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.24, -2.15 }, float3 { 1.20, 0.18, 0.62 }, glacis_q, armor_col, armor_mat);

    // Armored side skirts + ERA reactive armor blocks along both flanks
    for side in 2 {
        let sx: f32 = if side == 0 { -1.34 } else { 1.34 };
        push_rel_box(boxes, cp, cq, float3 { sx, 0.12, 0.0 }, float3 { 0.08, 0.28, 2.22 }, id_q, armor_dk, armor_mat);
        for k in 3 {
            let ez = -1.15 + k * 1.15;
            push_rel_box(boxes, cp, cq, float3 { sx * 1.04, 0.28, ez }, float3 { 0.07, 0.16, 0.44 }, id_q, armor_col, armor_mat);
        }
    }

    // Rear engine louver grilles (+Z) + front steel tow shackles (-Z)
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.58,  1.55 }, float3 { 0.82, 0.06, 0.48 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 { -0.78, -0.05, -2.48 }, float3 { 0.12, 0.12, 0.16 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 {  0.78, -0.05, -2.48 }, float3 { 0.12, 0.12, 0.16 }, id_q, steel_col, steel_mat);

    // Bright recessed tactical LED headlights (front -Z) & red tail lights (rear +Z)
    let hl_col: u8[4] = [255, 244, 212, render3d::MAT_TAG_GLASS];
    let tl_col: u8[4] = [255, 42, 28, render3d::MAT_TAG_GLASS];
    push_rel_box(boxes, cp, cq, float3 { -0.92, 0.26, -2.40 }, float3 { 0.20, 0.12, 0.06 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 {  0.92, 0.26, -2.40 }, float3 { 0.20, 0.12, 0.06 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 { -0.92, 0.26, -2.45 }, float3 { 0.15, 0.08, 0.05 }, id_q, hl_col, float4 { 0.1, 0.1, 0.0, 3.8 });
    push_rel_box(boxes, cp, cq, float3 {  0.92, 0.26, -2.45 }, float3 { 0.15, 0.08, 0.05 }, id_q, hl_col, float4 { 0.1, 0.1, 0.0, 3.8 });
    push_rel_box(boxes, cp, cq, float3 { -0.96, 0.22,  2.31 }, float3 { 0.13, 0.07, 0.04 }, id_q, tl_col, float4 { 0.1, 0.1, 0.0, 1.8 });
    push_rel_box(boxes, cp, cq, float3 {  0.96, 0.22,  2.31 }, float3 { 0.13, 0.07, 0.04 }, id_q, tl_col, float4 { 0.1, 0.1, 0.0, 1.8 });

    // 4 heavy armored wheels with 3D matte CARC olive beadlock rims + planetary steel hubs!
    let wheel_align = physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, 1.5707963);
    for i in 4 {
        let wtf = veh.wheel_tfs[i];
        let wq = mul_quat(wtf.q, wheel_align);
        let q4 = float4 { wq.x, wq.y, wq.z, wq.w };
        cyls.push(render3d::BoxInstance {
            position: wtf.p,
            half: float3 { 0.58, 0.34, 0.58 },
            rotation: q4,
            color: [36, 38, 40, render3d::MAT_TAG_TIRE],
            material: float4 { 0.88, 0.04, 0.0, 0.0 },
        });
        // Matte olive beadlock wheel rim ring + armored steel planetary axle hub
        cyls.push(render3d::BoxInstance {
            position: wtf.p,
            half: float3 { 0.33, 0.356, 0.33 },
            rotation: q4,
            color: armor_col,
            material: armor_mat,
        });
        cyls.push(render3d::BoxInstance {
            position: wtf.p,
            half: float3 { 0.16, 0.378, 0.16 },
            rotation: q4,
            color: steel_col,
            material: steel_mat,
        });
    }

    // Sloped turret + gun mantlet + commander cupola + whip antenna + stowage rack
    let tur_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -veh.turret_yaw + 1.5707963);
    let tur_p = cp + physics3d::rotate_quat(cq, float3 { 0.0, 0.92, -0.10 });
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.0, 0.0 }, float3 { 0.92, 0.34, 1.12 }, id_q, armor_col, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.05, 1.12 }, float3 { 0.56, 0.24, 0.22 }, id_q, armor_dk, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.18, -1.16 }, float3 { 0.78, 0.18, 0.28 }, id_q, steel_col, steel_mat);
    // Commander cupola + periscope glass + roof .50 cal HMG pintle + 2x4 smoke launchers + spare wheel
    let glass_col: u8[4] = [24, 38, 46, render3d::MAT_TAG_GLASS];
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.36, 0.42, -0.20 }, float3 { 0.30, 0.14, 0.30 }, id_q, armor_dk, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.34, 0.40, 0.15 }, float3 { 0.18, 0.10, 0.20 }, id_q, glass_col, float4 { 0.06, 0.2, 0.0, 0.0 });
    // Sloped turret side cheek armor plates
    let chk_l = physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, -0.26);
    let chk_r = physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 },  0.26);
    push_rel_box(boxes, tur_p, tur_q, float3 { -0.96, 0.0, 0.08 }, float3 { 0.08, 0.28, 0.92 }, chk_l, armor_dk, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 {  0.96, 0.0, 0.08 }, float3 { 0.08, 0.28, 0.92 }, chk_r, armor_dk, armor_mat);
    // 2x4 angled smoke-grenade dischargers on turret flanks
    for side in 2 {
        let sx: f32 = if side == 0 { -1.02 } else { 1.02 };
        let sq = mul_quat(physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, if side == 0 { 0.48 } else { -0.48 }),
                          physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.65));
        for k in 3 {
            push_rel_cyl(cyls, tur_p, tur_q, float3 { sx, 0.18, 0.36 + k * 0.16 }, float3 { 0.042, 0.14, 0.042 }, sq, steel_col, steel_mat);
        }
    }
    // Roof-mounted .50 cal pintle HMG + ammo box
    let barrel_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.36, 0.64, 0.06 }, float3 { 0.032, 0.16, 0.032 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { -0.36, 0.78, 0.18 }, float3 { 0.07, 0.07, 0.24 }, id_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.36, 0.79, 0.68 }, float3 { 0.024, 0.34, 0.024 }, barrel_q, steel_col, steel_mat);
    // Whip radio antennas + rear bustle spare tire
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.70, 1.32, -0.82 }, float3 { 0.022, 1.15, 0.022 }, id_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 {  0.70, 1.08, -0.82 }, float3 { 0.018, 0.85, 0.018 }, id_q, steel_col, steel_mat);
    let tire_col: u8[4] = [30, 32, 34, render3d::MAT_TAG_TIRE];
    push_rel_cyl(cyls, tur_p, tur_q, float3 {  0.0,  0.18, -1.48 }, float3 { 0.36, 0.14, 0.36 }, barrel_q,
                 tire_col, float4 { 0.90, 0.06, 0.0, 0.0 });

    // 120mm rifled cannon barrel + bore evacuator + slotted muzzle brake + coaxial MG
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 2.55 }, float3 { 0.115, 1.55, 0.115 }, barrel_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 2.25 }, float3 { 0.175, 0.32, 0.175 }, barrel_q, armor_dk, armor_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 4.05 }, float3 { 0.16, 0.18, 0.16 }, barrel_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.28, 0.06, 1.52 }, float3 { 0.035, 0.42, 0.035 }, barrel_q, steel_col, steel_mat);
}

// Helper: build authentic staggered rounded burlap sandbag wall from cylindrical sacks.
fn push_sandbag_wall(cyls: render3d::BoxInstance[>..]&, center: float3, yaw: f32, cols: i64, rows: i64) {
    let sand: u8[4] = [176, 154, 118, render3d::MAT_TAG_FABRIC];
    let sand_dk: u8[4] = [154, 134, 102, render3d::MAT_TAG_FABRIC];
    let q_base = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw);
    let q_sack = mul_quat(q_base, physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, 1.5707963));
    let sack_len: f32 = 0.44;
    let sack_rad: f32 = 0.20;
    for r in rows {
        let count = cols - (r % 2);
        let y = sack_rad * 0.85 + r * (sack_rad * 1.52);
        for c in count {
            let x = (c - (count - 1) * 0.5) * (sack_len * 1.94);
            let off = physics3d::rotate_quat(q_base, float3 { x, y, 0.0 });
            let col = if (r + c) % 2 == 0 { sand } else { sand_dk };
            cyls.push(render3d::BoxInstance {
                position: center + off,
                half: float3 { sack_rad * 0.88, sack_len, sack_rad * 1.35 },
                rotation: float4 { q_sack.x, q_sack.y, q_sack.z, q_sack.w },
                color: col,
                material: float4 { 0.95, 0.0, 0.0, 0.0 },
            });
        }
    }
}

// Helper: build detailed 20ft ISO corrugated military shipping container with 8 corner castings & doors.
fn push_iso_container(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                      pos: float3, yaw: f32, body_col: u8[4]) {
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw);
    let steel: u8[4] = [74, 80, 88, render3d::MAT_TAG_STEEL];
    let steel_dk: u8[4] = [44, 48, 54, render3d::MAT_TAG_STEEL];
    push_rel_box(boxes, pos, q, float3 { 0.0, 0.0, 0.0 }, float3 { 1.24, 1.32, 3.05 }, id_q, body_col, float4 { 0.78, 0.08, 0.0, 0.0 });
    push_rel_box(boxes, pos, q, float3 { 0.0, 1.32, 0.0 }, float3 { 1.29, 0.08, 3.10 }, id_q, steel_dk, float4 { 0.74, 0.28, 0.0, 0.0 });
    push_rel_box(boxes, pos, q, float3 { 0.0, -1.26, 0.0 }, float3 { 1.29, 0.08, 3.10 }, id_q, steel_dk, float4 { 0.74, 0.28, 0.0, 0.0 });
    // 4 vertical steel corner posts + 8 corner castings
    let corners: float2[4] = [
        float2 { -1.24, -3.04 }, float2 {  1.24, -3.04 },
        float2 {  1.24,  3.04 }, float2 { -1.24,  3.04 },
    ];
    for c in corners {
        push_rel_box(boxes, pos, q, float3 { c.x, 0.0, c.y }, float3 { 0.09, 1.34, 0.09 }, id_q, steel_dk, float4 { 0.72, 0.30, 0.0, 0.0 });
    }
    // Double-door vertical locking bars on +Z face
    for b in 4 {
        let bx = -0.78 + b * 0.52;
        push_rel_cyl(cyls, pos, q, float3 { bx, 0.0, 3.09 }, float3 { 0.034, 1.22, 0.034 }, id_q, steel, float4 { 0.30, 0.90, 0.0, 0.0 });
    }
}

// Always-resident battlefield fixtures. The forest, boulders and grass
// are populated separately when their streaming cells become resident.
fn emit_battlefield_props(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                          time_sec: f32, weather: i32) {
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let steel: u8[4] = [70, 76, 84, render3d::MAT_TAG_STEEL];
    let steel_dk: u8[4] = [44, 48, 54, render3d::MAT_TAG_STEEL];
    let conc:  u8[4] = [148, 146, 140, render3d::MAT_TAG_CONCRETE];
    let lamp:  u8[4] = [255, 232, 185, render3d::MAT_TAG_GLASS];
    let lamp_em: f32 = if weather == render3d::WEATHER_DUSK { 4.2 } else if weather == render3d::WEATHER_STORM { 2.8 } else { 0.55 };
    let strobe_on: f32 = if sin(time_sec * 4.5) > 0.35 { 4.2 } else { 0.15 };

    // 4 Corner Steel Lattice Floodlight Towers (4-legged truss frame + transformer + triple halogen head)
    let towers: float2[4] = [
        float2 { -24.0, -22.0 }, float2 {  24.0, -22.0 },
        float2 { -24.0,  22.0 }, float2 {  24.0,  22.0 },
    ];
    for t in towers {
        boxes.push(render3d::BoxInstance {
            position: float3 { t.x, 0.55, t.y }, half: float3 { 0.92, 0.55, 0.92 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.88, 0.04, 0.0, 0.0 },
        });
        // Base electrical transformer box
        boxes.push(render3d::BoxInstance {
            position: float3 { t.x + 0.95, 1.15, t.y }, half: float3 { 0.32, 0.55, 0.42 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel_dk, material: float4 { 0.45, 0.78, 0.0, 0.0 },
        });
        // 4 corner vertical lattice posts + horizontal collar braces
        let legs: float2[4] = [
            float2 { -0.34, -0.34 }, float2 {  0.34, -0.34 },
            float2 {  0.34,  0.34 }, float2 { -0.34,  0.34 },
        ];
        for lg in legs {
            cyls.push(render3d::BoxInstance {
                position: float3 { t.x + lg.x, 8.1, t.y + lg.y }, half: float3 { 0.065, 7.1, 0.065 },
                rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.36, 0.86, 0.0, 0.0 },
            });
        }
        for lv in 5 {
            let ly = 2.8 + lv * 2.8;
            boxes.push(render3d::BoxInstance {
                position: float3 { t.x, ly, t.y }, half: float3 { 0.40, 0.055, 0.40 },
                rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel_dk, material: float4 { 0.38, 0.84, 0.0, 0.0 },
            });
        }
        let ang = atan2(-t.y, -t.x) + 1.5707963;
        let q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -ang);
        let top = float3 { t.x, 15.3, t.y };
        push_rel_box(boxes, top, q, float3 { 0.0, 0.0, 0.0 }, float3 { 1.65, 0.16, 0.24 }, id_q, steel, float4 { 0.34, 0.85, 0.0, 0.0 });
        for lh in 3 {
            let lx = (lh - 1) * 0.92;
            push_rel_box(boxes, top, q, float3 { lx, -0.05, 0.22 }, float3 { 0.32, 0.20, 0.08 }, id_q, lamp, float4 { 0.1, 0.1, 0.0, lamp_em });
        }
        boxes.push(render3d::BoxInstance {
            position: float3 { t.x, 15.9, t.y }, half: float3 { 0.14, 0.14, 0.14 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [255, 36, 24, render3d::MAT_TAG_GLASS],
            material: float4 { 0.1, 0.1, 0.0, strobe_on },
        });
    }

    // Two detailed corrugated 20ft military ISO shipping containers (weathered olive + slate naval blue)
    let olive_iso: u8[4] = [84, 102, 78, render3d::MAT_TAG_CORRUGATED];
    let blue_iso:  u8[4] = [70, 106, 138, render3d::MAT_TAG_CORRUGATED];
    push_iso_container(boxes, cyls, float3 { -16.8, 1.32, -3.5 },  0.22, olive_iso);
    push_iso_container(boxes, cyls, float3 {  18.2, 1.32, -3.0 }, -1.25, blue_iso);

    // Perimeter industrial fence stanchions + steel cross-rails along back wall (-28m)
    var fx: f32 = -28.0;
    while fx <= 28.0 {
        cyls.push(render3d::BoxInstance {
            position: float3 { fx, 2.3, -28.0 }, half: float3 { 0.07, 1.3, 0.07 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.42, 0.80, 0.0, 0.0 },
        });
        fx += 8.0;
    }
    boxes.push(render3d::BoxInstance {
        position: float3 { 0.0, 2.8, -28.0 }, half: float3 { 28.0, 0.05, 0.05 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.42, 0.80, 0.0, 0.0 },
    });
    boxes.push(render3d::BoxInstance {
        position: float3 { 0.0, 2.0, -28.0 }, half: float3 { 28.0, 0.05, 0.05 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.42, 0.80, 0.0, 0.0 },
    });

    // Flanking concrete command pillboxes with heavy MG barrels, rooftop vents & authentic rounded sandbag walls
    let mg_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
    let bunkers: float2[2] = [float2 { -19.0, -14.0 }, float2 { 19.0, -14.0 }];
    for b in bunkers {
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 1.4, b.y }, half: float3 { 2.8, 1.4, 2.2 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.88, 0.04, 0.0, 0.0 },
        });
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 2.95, b.y }, half: float3 { 3.15, 0.24, 2.55 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.86, 0.04, 0.0, 0.0 },
        });
        // Steel exhaust vent stack + armored firing slit + mounted MG barrel
        cyls.push(render3d::BoxInstance {
            position: float3 { b.x + 1.8, 3.65, b.y - 1.2 }, half: float3 { 0.16, 0.55, 0.16 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel_dk, material: float4 { 0.45, 0.82, 0.0, 0.0 },
        });
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 1.85, b.y + 2.18 }, half: float3 { 1.75, 0.24, 0.08 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [14, 16, 18, render3d::MAT_TAG_GLASS], material: float4 { 0.25, 0.1, 0.0, 0.0 },
        });
        cyls.push(render3d::BoxInstance {
            position: float3 { b.x, 1.84, b.y + 2.72 }, half: float3 { 0.042, 0.52, 0.042 },
            rotation: float4 { mg_q.x, mg_q.y, mg_q.z, mg_q.w }, color: steel_dk, material: float4 { 0.30, 0.88, 0.0, 0.0 },
        });
        push_sandbag_wall(cyls, float3 { b.x, 0.0, b.y + 3.45 }, 0.0, 6, 3);
    }
    // Foreground curved tactical sandbag emplacement on the right flank of the pad
    push_sandbag_wall(cyls, float3 { 10.6, 0.0, 6.2 }, -0.35, 5, 3);
    push_sandbag_wall(cyls, float3 { 12.6, 0.0, 3.6 }, -1.05, 4, 2);

    // Distant Northern Hilltop Military Lattice Radar Tower + Rotating Parabolic Dish (no giant "T"!)
    let rx: f32 = 12.0;
    let rz: f32 = -68.0;
    let ry = render3d::outer_terrain_h(rx, rz);
    boxes.push(render3d::BoxInstance {
        position: float3 { rx, ry + 1.0, rz }, half: float3 { 2.4, 1.2, 2.4 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.90, 0.04, 0.0, 0.0 },
    });
    let r_legs: float2[4] = [
        float2 { -1.1, -1.1 }, float2 {  1.1, -1.1 },
        float2 {  1.1,  1.1 }, float2 { -1.1,  1.1 },
    ];
    for lg in r_legs {
        cyls.push(render3d::BoxInstance {
            position: float3 { rx + lg.x, ry + 11.2, rz + lg.y }, half: float3 { 0.14, 9.2, 0.14 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.36, 0.86, 0.0, 0.0 },
        });
    }
    for lv in 5 {
        let ly = ry + 4.0 + lv * 3.6;
        boxes.push(render3d::BoxInstance {
            position: float3 { rx, ly, rz }, half: float3 { 1.22, 0.10, 1.22 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel_dk, material: float4 { 0.38, 0.84, 0.0, 0.0 },
        });
    }
    // Rotating circular parabolic radar dish tilted skyward + central feed horn
    let dish_yaw = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, time_sec * 0.55);
    let dish_q = mul_quat(dish_yaw, physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.18));
    let dish_col: u8[4] = [196, 202, 208, render3d::MAT_TAG_STEEL];
    let dish_p = float3 { rx, ry + 22.0, rz };
    push_rel_cyl(cyls, dish_p, dish_q, float3 { 0.0, 0.0, 0.0 }, float3 { 2.65, 0.18, 2.65 }, id_q, dish_col, float4 { 0.32, 0.82, 0.0, 0.0 });
    push_rel_cyl(cyls, dish_p, dish_q, float3 { 0.0, 0.95, 0.0 }, float3 { 0.10, 0.95, 0.10 }, id_q, steel_dk, float4 { 0.35, 0.86, 0.0, 0.0 });
    boxes.push(render3d::BoxInstance {
        position: float3 { rx, ry + 25.0, rz }, half: float3 { 0.22, 0.22, 0.22 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
        color: [255, 34, 22, render3d::MAT_TAG_GLASS], material: float4 { 0.1, 0.1, 0.0, strobe_on },
    });
}

// Render tactile First-Person 3D Weapon Viewmodel + GPU-Skinned 2-Bone IK Operator Arms!
fn emit_viewmodel(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                  cones: render3d::BoxInstance[>..]&, gfx3d: render3d::Renderer3D&,
                  cfg: const Config&, eye: float3, target: float3) {
    let fwd = normalize(target - eye);
    let right = normalize(cross(fwd, float3 { 0.0, 1.0, 0.0 }));
    let up = cross(right, fwd);
    let yaw = atan2(fwd.x, fwd.z);
    let pitch = -asin(clamp(fwd.y, -0.98, 0.98));
    let base_q = mul_quat(physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw),
                          physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, pitch));
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let cyl_z = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);

    // Organic idle breathing + tactical walk bob + strafe roll + punchy recoil kickback
    let breath_x = sin(cfg.time_sec * 1.4) * 0.0028;
    let breath_y = sin(cfg.time_sec * 2.8) * 0.0032;
    let bob_x = sin(cfg.walk_bob) * 0.011 + breath_x;
    let bob_y = abs(cos(cfg.walk_bob)) * -0.013 + breath_y;
    let kick_z = -cfg.recoil * 0.095;
    let cant_q = mul_quat(physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, 0.14),
                          physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, clamp(0.06 + cfg.strafe_tilt * 0.06, -0.07, 0.12)));
    let kick_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, -cfg.recoil * 0.17);
    let wq = mul_quat(mul_quat(base_q, cant_q), kick_q);
    let wp = eye + right * float3 { 0.12 + bob_x, 0.12 + bob_x, 0.12 + bob_x }
                 + up    * float3 { -0.135 + bob_y, -0.135 + bob_y, -0.135 + bob_y }
                 + fwd   * float3 { 0.68 + kick_z, 0.68 + kick_z, 0.68 + kick_z };

    let gun_col:  u8[4] = [46, 50, 56, render3d::MAT_TAG_STEEL];
    let dark_col: u8[4] = [26, 28, 32, render3d::MAT_TAG_ARMOR];
    let olive:    u8[4] = [68, 82, 60, render3d::MAT_TAG_ARMOR];
    let walnut:   u8[4] = [112, 64, 34, render3d::MAT_TAG_GUNWOOD];
    let copper:   u8[4] = [188, 126, 76, render3d::MAT_TAG_STEEL];
    let gun_mat = float4 { 0.24, 0.90, 0.0, 0.0 };

    if cfg.weapon_id == 0 {
        // Tactical FDE/Matte SCAR-H Assault Rifle: contoured upper/lower, cheekrest stock, open EOTech hood, PEQ-15 & Suppressor
        let red_dot: u8[4] = [255, 35, 25, render3d::MAT_TAG_GLASS];
        let laser_g: u8[4] = [45, 255, 95, render3d::MAT_TAG_GLASS];
        let fde_col: u8[4] = [138, 122, 92, render3d::MAT_TAG_ARMOR];
        let fde_mat = float4 { 0.56, 0.28, 0.0, 0.0 };
        let matte_gun = float4 { 0.44, 0.62, 0.0, 0.0 };
        // Matte FDE upper receiver + dark lower receiver + beveled stock cheekrest
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.012, 0.02 }, float3 { 0.024, 0.024, 0.21 }, id_q, fde_col, fde_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.020, 0.00 }, float3 { 0.022, 0.018, 0.14 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.006, -0.22 }, float3 { 0.018, 0.026, 0.085 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, -0.08), fde_col, fde_mat);
        // Full-length top Picatinny rail + perforated handguard + matte suppressor
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.040, 0.08 }, float3 { 0.016, 0.007, 0.26 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.004, 0.25 }, float3 { 0.022, 0.024, 0.13 }, id_q, fde_col, fde_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.010, 0.48 }, float3 { 0.015, 0.145, 0.015 }, cyl_z, dark_col, matte_gun);
        // Curved STANAG magazine + angled foregrip + desert-tan PEQ-15 laser module
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.086, 0.06 }, float3 { 0.016, 0.068, 0.032 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.18), dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.042, 0.24 }, float3 { 0.014, 0.028, 0.024 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, -0.28), dark_col, float4 { 0.65, 0.15, 0.0, 0.0 });
        push_rel_box(boxes, wp, wq, float3 { 0.026, 0.022, 0.27 }, float3 { 0.015, 0.013, 0.046 }, id_q, fde_col, fde_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.026, 0.022, 0.318 }, float3 { 0.004, 0.004, 0.004 }, id_q, laser_g, float4 { 0.1, 0.1, 0.0, 3.0 });
        // Open hollow EOTech holographic sight frame (base + left/right protective arches + top hood + reticle dot!)
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.050, 0.03 }, float3 { 0.022, 0.006, 0.044 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.020, 0.072, 0.03 }, float3 { 0.004, 0.018, 0.038 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { -0.020, 0.072, 0.03 }, float3 { 0.004, 0.018, 0.038 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.088, 0.03 }, float3 { 0.022, 0.004, 0.038 }, id_q, dark_col, matte_gun);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.070, 0.03 }, float3 { 0.003, 0.003, 0.003 }, id_q,
                     red_dot, float4 { 0.1, 0.1, 0.0, 3.8 });
        // Rear rifle pistol grip (z = -0.09)
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.062, -0.09 }, float3 { 0.015, 0.048, 0.020 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.24), dark_col, matte_gun);
        // 2-bone IK GPU-skinned arms gripping AP Rifle foregrip (+Z=0.24) & rear pistol grip (-Z=0.09) squarely!
        let l_sh = eye - right * float3 { 0.18, 0.18, 0.18 } - up * float3 { 0.24, 0.24, 0.24 } + fwd * float3 { 0.22, 0.22, 0.22 };
        let l_pole = eye - right * float3 { 0.28, 0.28, 0.28 } - up * float3 { 0.28, 0.28, 0.28 } + fwd * float3 { 0.48, 0.48, 0.48 };
        let l_target = wp + physics3d::rotate_quat(wq, float3 { 0.056, -0.044, 0.18 });
        let l_elb, l_wri = skeleton::solve_two_bone_ik(l_sh, l_target, l_pole, 0.28, 0.30);
        let l_tip = wp + physics3d::rotate_quat(wq, float3 { 0.000, -0.034, 0.265 });

        let r_sh = eye + right * float3 { 0.28, 0.28, 0.28 } - up * float3 { 0.24, 0.24, 0.24 } + fwd * float3 { 0.34, 0.34, 0.34 };
        let r_pole = eye + right * float3 { 0.35, 0.35, 0.35 } - up * float3 { 0.27, 0.27, 0.27 } + fwd * float3 { 0.50, 0.50, 0.50 };
        let r_target = wp + physics3d::rotate_quat(wq, float3 { -0.056, -0.074, -0.115 });
        let r_elb, r_wri = skeleton::solve_two_bone_ik(r_sh, r_target, r_pole, 0.20, 0.22);
        let r_tip = wp + physics3d::rotate_quat(wq, float3 { 0.002, -0.056, -0.062 });

        let rifle_bones: skeleton::Mat4[6] = [
            skeleton::build_limb_bone(l_sh,  l_elb, up),
            skeleton::build_limb_bone(l_elb, l_wri, up),
            skeleton::build_limb_bone(l_wri, l_tip, up),
            skeleton::build_limb_bone(r_sh,  r_elb, up),
            skeleton::build_limb_bone(r_elb, r_wri, up),
            skeleton::build_limb_bone(r_wri, r_tip, up),
        ];
        render3d::upload_bones(gfx3d, rifle_bones[..]);
    } else if cfg.weapon_id == 1 {
        // Authentic RPG-7: olive steel tube, smooth oiled walnut heat-shield capped by brushed steel bands,
        // LEFT-side PGO-7 optical scope with matte rubber eyecup & dark recessed AR glass,
        // polished copper PG-7V piezo nosecone, stepped iron sight, and tactical gloved hands!
        let wh_col: u8[4] = [62, 76, 52, render3d::MAT_TAG_ARMOR];
        let scope_glass: u8[4] = [10, 22, 18, render3d::MAT_TAG_GLASS];
        let glove_col: u8[4] = [38, 42, 40, render3d::MAT_TAG_FABRIC];
        let sleeve_col: u8[4] = [66, 74, 58, render3d::MAT_TAG_FABRIC];
        let copper_hi: u8[4] = [218, 144, 82, render3d::MAT_TAG_STEEL];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.06 }, float3 { 0.034, 0.36, 0.034 }, cyl_z, olive, float4 { 0.50, 0.50, 0.0, 0.0 });
        // Flared steel venturi backblast exhaust nozzle + dark hollow inner bore
        let bore_col: u8[4] = [10, 11, 12, render3d::MAT_TAG_FABRIC];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, -0.305 }, float3 { 0.044, 0.022, 0.044 }, cyl_z, dark_col, float4 { 0.42, 0.72, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, -0.312 }, float3 { 0.034, 0.020, 0.034 }, cyl_z, bore_col, float4 { 0.96, 0.0, 0.0, 0.0 });
        // Oiled walnut heat-shield + full end-cap steel clamping collars (hides orange wood end-face)
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.04 }, float3 { 0.042, 0.138, 0.042 }, cyl_z, walnut, float4 { 0.46, 0.03, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, -0.105 }, float3 { 0.045, 0.018, 0.045 }, cyl_z, gun_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0,  0.185 }, float3 { 0.045, 0.018, 0.045 }, cyl_z, gun_col, gun_mat);
        // PG-7V booster ring + tapered warhead + polished copper piezo nosecone
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.44 }, float3 { 0.056, 0.046, 0.056 }, cyl_z, wh_col, float4 { 0.38, 0.66, 0.0, 0.0 });
        let band_gold: u8[4] = [196, 156, 42, render3d::MAT_TAG_STEEL];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.43 }, float3 { 0.058, 0.008, 0.058 }, cyl_z, band_gold, gun_mat);
        push_rel_cyl(cones, wp, wq, float3 { 0.0, 0.0, 0.55 }, float3 { 0.056, 0.092, 0.056 }, cyl_z, wh_col, float4 { 0.36, 0.68, 0.0, 0.0 });
        push_rel_cyl(cones, wp, wq, float3 { 0.0, 0.0, 0.65 }, float3 { 0.016, 0.024, 0.016 }, cyl_z, copper_hi, float4 { 0.22, 0.94, 0.0, 0.0 });
        // LEFT-side (+X) PGO-7 tactical optical scope: dovetail mount, matte rubber eyecup & dark glass lens
        push_rel_box(boxes, wp, wq, float3 { 0.040, 0.026, 0.06 }, float3 { 0.016, 0.018, 0.026 }, id_q, dark_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.056, 0.048, 0.08 }, float3 { 0.019, 0.064, 0.019 }, cyl_z, dark_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.056, 0.048, 0.005 }, float3 { 0.021, 0.016, 0.021 }, cyl_z, glove_col, float4 { 0.88, 0.02, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.056, 0.048, 0.004 }, float3 { 0.014, 0.017, 0.014 }, cyl_z, scope_glass, float4 { 0.04, 0.15, 0.0, 0.0 });
        // Front pistol grip + rear support grip + stepped folding iron sight
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.070, 0.14 }, float3 { 0.015, 0.056, 0.022 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.16), dark_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.062, -0.06 }, float3 { 0.015, 0.046, 0.020 }, id_q, dark_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.046, 0.32 }, float3 { 0.006, 0.024, 0.006 }, id_q, gun_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.066, 0.32 }, float3 { 0.016, 0.005, 0.006 }, id_q, gun_col, gun_mat);
        // Solve 2-bone analytical IK for BOTH articulated GPU-skinned operator arms & 5-digit gloved hands!
        // Note: in weapon-local space (wq), +X points screen-LEFT and -X points screen-RIGHT.
        // Left gloved hand wraps the front pistol grip (+Z=0.14); right gloved hand wraps the rear pistol grip (-Z=0.06) cleanly in front of exhaust!
        let l_sh = eye - right * float3 { 0.20, 0.20, 0.20 } - up * float3 { 0.26, 0.26, 0.26 } + fwd * float3 { 0.20, 0.20, 0.20 };
        let l_pole = eye - right * float3 { 0.28, 0.28, 0.28 } - up * float3 { 0.30, 0.30, 0.30 } + fwd * float3 { 0.46, 0.46, 0.46 };
        let l_target = wp + physics3d::rotate_quat(wq, float3 { 0.068, -0.072, 0.09 });
        let l_elb, l_wri = skeleton::solve_two_bone_ik(l_sh, l_target, l_pole, 0.28, 0.30);
        let l_tip = wp + physics3d::rotate_quat(wq, float3 { 0.002, -0.062, 0.165 });

        let r_sh = eye + right * float3 { 0.32, 0.32, 0.32 } - up * float3 { 0.27, 0.27, 0.27 } + fwd * float3 { 0.34, 0.34, 0.34 };
        let r_pole = eye + right * float3 { 0.36, 0.36, 0.36 } - up * float3 { 0.29, 0.29, 0.29 } + fwd * float3 { 0.50, 0.50, 0.50 };
        let r_target = wp + physics3d::rotate_quat(wq, float3 { -0.068, -0.088, -0.095 });
        let r_elb, r_wri = skeleton::solve_two_bone_ik(r_sh, r_target, r_pole, 0.20, 0.22);
        let r_tip = wp + physics3d::rotate_quat(wq, float3 { -0.004, -0.062, -0.035 });

        let arm_bones: skeleton::Mat4[6] = [
            skeleton::build_limb_bone(l_sh,  l_elb, up),
            skeleton::build_limb_bone(l_elb, l_wri, up),
            skeleton::build_limb_bone(l_wri, l_tip, up),
            skeleton::build_limb_bone(r_sh,  r_elb, up),
            skeleton::build_limb_bone(r_elb, r_wri, up),
            skeleton::build_limb_bone(r_wri, r_tip, up),
        ];
        render3d::upload_bones(gfx3d, arm_bones[..]);
    } else if cfg.weapon_id == 2 {
        // Tactical C4 Clacker Detonator with safety guard, antenna & armed status LED
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.02, -0.02 }, float3 { 0.044, 0.068, 0.026 }, id_q, olive, float4 { 0.52, 0.38, 0.0, 0.0 });
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.048, -0.02 }, float3 { 0.046, 0.014, 0.028 }, id_q, dark_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { -0.028, 0.082, -0.02 }, float3 { 0.006, 0.060, 0.006 }, id_q, gun_col, gun_mat);
        let led_col: u8[4] = if cfg.c4_armed > 0 { [255, 40, 28, render3d::MAT_TAG_GLASS] } else { [45, 240, 100, render3d::MAT_TAG_GLASS] };
        push_rel_box(boxes, wp, wq, float3 { 0.016, 0.030, -0.05 }, float3 { 0.010, 0.010, 0.006 }, id_q, led_col, float4 { 0.1, 0.1, 0.0, 3.0 });
        let r_sh = eye + right * float3 { 0.28, 0.28, 0.28 } - up * float3 { 0.25, 0.25, 0.25 } + fwd * float3 { 0.28, 0.28, 0.28 };
        let r_pole = eye + right * float3 { 0.34, 0.34, 0.34 } - up * float3 { 0.28, 0.28, 0.28 } + fwd * float3 { 0.46, 0.46, 0.46 };
        let r_target = wp + physics3d::rotate_quat(wq, float3 { -0.050, -0.055, -0.07 });
        let r_elb, r_wri = skeleton::solve_two_bone_ik(r_sh, r_target, r_pole, 0.22, 0.24);
        let r_tip = wp + physics3d::rotate_quat(wq, float3 { 0.0, -0.02, -0.01 });
        let hide = skeleton::mat4_from_trs(float3 { 0.0, -50.0, 0.0 }, float4 { 0.0, 0.0, 0.0, 1.0 }, float3 { 0.01, 0.01, 0.01 });
        let c4_bones: skeleton::Mat4[6] = [
            hide, hide, hide,
            skeleton::build_limb_bone(r_sh,  r_elb, up),
            skeleton::build_limb_bone(r_elb, r_wri, up),
            skeleton::build_limb_bone(r_wri, r_tip, up),
        ];
        render3d::upload_bones(gfx3d, c4_bones[..]);
    } else {
        // Shockwave Pulse Emitter with twin glowing cyan plasma rings
        let cyan_col: u8[4] = [55, 225, 255, render3d::MAT_TAG_GLASS];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.16 }, float3 { 0.040, 0.24, 0.040 }, cyl_z, gun_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.22 }, float3 { 0.048, 0.022, 0.048 }, cyl_z, cyan_col, float4 { 0.1, 0.1, 0.0, 3.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.30 }, float3 { 0.048, 0.022, 0.048 }, cyl_z, cyan_col, float4 { 0.1, 0.1, 0.0, 3.4 });
        let l_sh = eye - right * float3 { 0.20, 0.20, 0.20 } - up * float3 { 0.25, 0.25, 0.25 } + fwd * float3 { 0.20, 0.20, 0.20 };
        let l_pole = eye - right * float3 { 0.28, 0.28, 0.28 } - up * float3 { 0.29, 0.29, 0.29 } + fwd * float3 { 0.46, 0.46, 0.46 };
        let l_target = wp + physics3d::rotate_quat(wq, float3 { 0.058, -0.042, 0.14 });
        let l_elb, l_wri = skeleton::solve_two_bone_ik(l_sh, l_target, l_pole, 0.28, 0.30);
        let l_tip = wp + physics3d::rotate_quat(wq, float3 { 0.004, -0.028, 0.22 });
        let r_sh = eye + right * float3 { 0.30, 0.30, 0.30 } - up * float3 { 0.25, 0.25, 0.25 } + fwd * float3 { 0.30, 0.30, 0.30 };
        let r_pole = eye + right * float3 { 0.35, 0.35, 0.35 } - up * float3 { 0.28, 0.28, 0.28 } + fwd * float3 { 0.48, 0.48, 0.48 };
        let r_target = wp + physics3d::rotate_quat(wq, float3 { -0.058, -0.058, -0.04 });
        let r_elb, r_wri = skeleton::solve_two_bone_ik(r_sh, r_target, r_pole, 0.22, 0.24);
        let r_tip = wp + physics3d::rotate_quat(wq, float3 { -0.004, -0.036, 0.03 });
        let pulse_bones: skeleton::Mat4[6] = [
            skeleton::build_limb_bone(l_sh,  l_elb, up),
            skeleton::build_limb_bone(l_elb, l_wri, up),
            skeleton::build_limb_bone(l_wri, l_tip, up),
            skeleton::build_limb_bone(r_sh,  r_elb, up),
            skeleton::build_limb_bone(r_elb, r_wri, up),
            skeleton::build_limb_bone(r_wri, r_tip, up),
        ];
        render3d::upload_bones(gfx3d, pulse_bones[..]);
    }
}

fn render(cfg: const Config&, dest: const destruction::State&, tf: terrain::Field&,
          phys: const physics3d::World3D&, vfx: particles::Pool&,
          gfx3d: render3d::Renderer3D&, boxes: render3d::BoxInstance[>..]&,
          eye: float3, target: float3, dt: f32, landscape: const scenery::Cache? = null,
          replaced_block: i64 = -1, replaced_blocks: const i64[:] = []) {
    boxes.clear();
    var cylinders: render3d::BoxInstance[>..] = [];
    var cones: render3d::BoxInstance[>..] = [];
    var shards: render3d::BoxInstance[>..] = [];
    var pines: render3d::BoxInstance[>..] = [];
    var grass: render3d::BoxInstance[>..] = [];
    var rocks: render3d::BoxInstance[>..] = [];

    let n = phys.blocks.len;
    for i in n {
        let bm = phys.blocks[i];
        if bm.mat == destruction::MAT_GROUND || bm.fragmented || i == replaced_block { continue; }
        var replaced = false;
        for host in replaced_blocks { if host == i { replaced = true; break; } }
        if replaced { continue; }
        let tfb = phys.transforms[i];
        let mat = destruction::material(bm.mat);
        var dmg = destruction::damage_ratio(dest, i);
        // Falling/tilted fractured watchtower chunks & concrete bunkers show realistic spalling cracks & rebar!
        let tilted = abs(tfb.q.w) < 0.992;
        if tilted { dmg = max(dmg, 0.78); }
        else if bm.mat == destruction::MAT_CONCRETE { dmg = max(dmg, 0.22); }
        let col: u8[4] = [
            tint_channel(mat.albedo[0], bm.color_tint[0]),
            tint_channel(mat.albedo[1], bm.color_tint[1]),
            tint_channel(mat.albedo[2], bm.color_tint[2]),
            mat_tag_for(bm.mat),
        ];
        let inst = render3d::BoxInstance {
            position: tfb.p,
            half: bm.half,
            rotation: float4 { tfb.q.x, tfb.q.y, tfb.q.z, tfb.q.w },
            color: col,
            material: float4 { mat.roughness, mat.metallic, dmg, 0.0 },
        };
        if bm.mat == destruction::MAT_EXPLOSIVE {
            cylinders.push(inst);
        } else {
            let max_h = max(bm.half.x, max(bm.half.y, bm.half.z));
            let min_h = max(0.05, min(bm.half.x, min(bm.half.y, bm.half.z)));
            // Only convert compact blocks (aspect <= 2.2) into jagged fractured shards; keep long beams/slabs crisp with battle cracks & rebar!
            if tilted && (bm.mat == destruction::MAT_CONCRETE || bm.mat == destruction::MAT_BRICK) && max_h <= 0.95 && (max_h / min_h) <= 2.2 {
                shards.push(inst);
            } else {
                boxes.push(inst);
            }
        }
    }

    // Structural pieces use their own collider geometry, tint and material.
    // The OBJ mesh remains available for explicitly spawned loose rock.
    for sh in phys.shards {
        let stf = physics::transform(sh.body);
        if sh.source >= 0 {
            let mat = destruction::material(sh.mat);
            let inst = render3d::BoxInstance {
                position: stf.p,
                half: sh.scale,
                rotation: float4 { stf.q.x, stf.q.y, stf.q.z, stf.q.w },
                color: [tint_channel(mat.albedo[0], sh.color[0]),
                        tint_channel(mat.albedo[1], sh.color[1]),
                        tint_channel(mat.albedo[2], sh.color[2]), mat_tag_for(sh.mat)],
                material: float4 { mat.roughness, mat.metallic, 0.65, 0.0 },
            };
            if sh.mat == destruction::MAT_EXPLOSIVE { cylinders.push(inst); }
            else { boxes.push(inst); }
            continue;
        }
        shards.push(render3d::BoxInstance {
            position: stf.p,
            half: sh.scale,
            rotation: float4 { stf.q.x, stf.q.y, stf.q.z, stf.q.w },
            color: [sh.color[0], sh.color[1], sh.color[2], render3d::MAT_TAG_CONCRETE],
            material: float4 { 0.88, 0.05, 0.45, 0.0 },
        });
    }

    gfx3d.glass_origin.w = 0.0;
    if phys.vehicle.active && cfg.cockpit {
        emit_cockpit(boxes, cylinders, phys.vehicle, vfx.glass);
        let point = glass_point(phys.vehicle, 0.0, 0.0);
        let x = physics3d::rotate_quat(phys.vehicle.chassis_tf.q, float3 { 1.0, 0.0, 0.0 });
        let y = physics3d::rotate_quat(phys.vehicle.chassis_tf.q, float3 { 0.0, 1.0, 0.0 });
        gfx3d.glass_origin = float4 { point.x, point.y, point.z, 1.0 };
        gfx3d.glass_x = float4 { x.x, x.y, x.z, vfx.glass.count };
        gfx3d.glass_y = float4 { y.x, y.y, y.z, 0.0 };
    } else if phys.vehicle.active {
        emit_armored_vehicle(boxes, cylinders, phys.vehicle);
    }

    if cfg.battlefield_props { emit_battlefield_props(boxes, cylinders, cfg.time_sec, cfg.weather); }
    if cfg.peer_visible {
        // The remote observer is a visual marker only, with no local collider.
        boxes.push(render3d::BoxInstance {
            position: cfg.peer_pos,
            half: float3 { 0.18, 0.65, 0.18 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [64, 220, 255, render3d::MAT_TAG_GLASS],
            material: float4 { 0.2, 0.1, 0.0, 1.2 },
        });
    }
    if landscape {
        scenery::emit(landscape, cylinders, cones, pines, rocks, grass);
    } else {
        // Compatibility for callers that do not retain a streaming cache.
        var stream = world_stream::Streamer { .. };
        var local = scenery::Cache { .. };
        scenery::update(local, stream, eye);
        scenery::emit(local, cylinders, cones, pines, rocks, grass);
    }

    if cfg.show_viewmodel {
        emit_viewmodel(boxes, cylinders, cones, gfx3d, cfg, eye, target);
    } else {
        gfx3d.skin_draw_ready = false;
    }

    // FrostEd v2 3D cyan placement preview gizmo box
    if cfg.editor_preview_active {
        boxes.push(render3d::BoxInstance {
            position: cfg.editor_preview_pos,
            half: cfg.editor_preview_half,
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [56, 224, 255, render3d::MAT_TAG_GLASS],
            material: float4 { 0.1, 0.1, 0.0, 1.2 },
        });
    }

    // Build dynamic Many-Light SSBO extras: IFV dual headlight spotlights (pointing forward -Z!) + flying RPG glow lights!
    var extra_lights: render3d::GpuLight[>..] = [];
    if phys.vehicle.active {
        let cp = phys.vehicle.chassis_tf.p;
        let cq = phys.vehicle.chassis_tf.q;
        let vfwd = normalize(physics3d::rotate_quat(cq, float3 { 0.0, -0.15, -1.0 }));
        let hl_pwr: f32 = if cfg.weather == render3d::WEATHER_DUSK { 78.0 }
                          else if cfg.weather == render3d::WEATHER_STORM { 54.0 } else { 12.0 };
        let hl_l = cp + physics3d::rotate_quat(cq, float3 { -0.92, 0.36, -2.60 });
        let hl_r = cp + physics3d::rotate_quat(cq, float3 {  0.92, 0.36, -2.60 });
        extra_lights.push(render3d::GpuLight {
            pos_rad: float4 { hl_l.x, hl_l.y, hl_l.z, 38.0 },
            color_kind: float4 { 1.0 * hl_pwr, 0.94 * hl_pwr, 0.78 * hl_pwr, 2.0 },
            dir_cone: float4 { vfwd.x, vfwd.y, vfwd.z, 0.70 },
        });
        extra_lights.push(render3d::GpuLight {
            pos_rad: float4 { hl_r.x, hl_r.y, hl_r.z, 38.0 },
            color_kind: float4 { 1.0 * hl_pwr, 0.94 * hl_pwr, 0.78 * hl_pwr, 2.0 },
            dir_cone: float4 { vfwd.x, vfwd.y, vfwd.z, 0.70 },
        });
    }

    // Lingering smoldering crater fire lights (vivid flickering orange firelight washing across collapsed rubble, walls & pad!)
    for i in 4 {
        let cf = cfg.crater_fires[i];
        if cf.w <= 0.0 { continue; }
        let fade = clamp(cf.w / 4.0, 0.0, 1.0);
        let flk = 0.80 + 0.20 * sin(cfg.time_sec * 11.3 + i * 2.1) * cos(cfg.time_sec * 7.1);
        let fpwr = 44.0 * fade * flk;
        extra_lights.push(render3d::GpuLight {
            pos_rad: float4 { cf.x, cf.y + 0.75, cf.z, 16.5 },
            color_kind: float4 { 1.0 * fpwr, 0.36 * fpwr, 0.07 * fpwr, 1.0 },
            dir_cone: float4 { 0.0, -1.0, 0.0, 0.0 },
        });
    }

    let blink: f32 = if sin(cfg.time_sec * 16.0) > 0.0 { 2.6 } else { 0.15 };
    for c in phys.c4s {
        if !c.active { continue; }
        let p = physics3d::c4_world_pos(c);
        boxes.push(render3d::BoxInstance {
            position: p,
            half: float3 { 0.18, 0.12, 0.24 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [245, 42, 32, render3d::MAT_TAG_GLASS],
            material: float4 { 0.35, 0.2, 0.0, blink },
        });
    }
    let cyl_z = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
    for pr in phys.projectiles {
        if !pr.active { continue; }
        let dir = normalize(pr.vel);
        let pyaw = atan2(dir.x, dir.z);
        let ppitch = -asin(clamp(dir.y, -0.98, 0.98));
        let align_q = mul_quat(physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, pyaw),
                               physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, ppitch));
        let pr_q = mul_quat(align_q, cyl_z);
        cylinders.push(render3d::BoxInstance {
            position: pr.pos,
            half: float3 { 0.08, 0.34, 0.08 },
            rotation: float4 { pr_q.x, pr_q.y, pr_q.z, pr_q.w },
            color: [255, 195, 70, render3d::MAT_TAG_GLASS],
            material: float4 { 0.2, 0.4, 0.0, 3.2 },
        });
        extra_lights.push(render3d::GpuLight {
            pos_rad: float4 { pr.pos.x, pr.pos.y, pr.pos.z, 12.0 },
            color_kind: float4 { 18.0, 8.5, 2.2, 1.0 },
            dir_cone: float4 { 0.0, -1.0, 0.0, 0.0 },
        });
    }

    let shake = if cfg.cockpit { float3 { 0.0, 0.0, 0.0 } } else { particles::shake_offset(vfx, cfg.time_sec) };
    render3d::render(gfx3d, boxes, cylinders, cones, shards, pines, grass, rocks, tf, vfx,
                     eye + shake, target + shake * float3 { 0.4, 0.4, 0.4 },
                     cfg.sun_elev, cfg.debug_mode, cfg.time_sec, dt,
                     cfg.weather, cfg.lightning, extra_lights[..],
                     cfg.taa_enabled, cfg.quality_tier);
}
