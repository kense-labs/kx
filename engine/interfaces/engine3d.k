// Public 3D Frostbite-aligned composition root: coordinates Box3D destruction,
// deformable HeightField crater terrain, JOINT_WHEEL vehicle, 16k GPU compute
// particles, CSM+PBR+SSAO+Bloom/ACES renderer, and occluded HDR spatial audio.
namespace engine3d;

import std;
import vec;
import math;
import gfx;
import physics;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.audio_mix;

struct Config {
    time_sec:   f32 = 0.0,
    time_scale: f32 = 1.0,
    sun_elev:   f32 = 0.82,
    debug_mode: i32 = 0,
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
               vfx: particles::Pool&, max_bodies: i32 = 4096, workers: i32 = 4) {
    terrain::init(tf);
    physics3d::init(phys, max_bodies, workers);
    physics3d::sync_terrain_collider(phys, tf);
    destruction::clear(dest);
    particles::reset(vfx);
}

fn shutdown(phys: physics3d::World3D&, mix: audio_mix::Mixer&) {
    audio_mix::close(mix);
    physics3d::shutdown(phys);
}

fn step(cfg: Config&, dest: destruction::State&, tf: terrain::Field&,
        phys: physics3d::World3D&, vfx: particles::Pool&,
        gfx3d: render3d::Renderer3D&, mix: audio_mix::Mixer&,
        raw_dt: f32, listener_pos: float3, listener_right: float3) {
    let dt = clamp(raw_dt, 0.0, 0.05) * clamp(cfg.time_scale, 0.05, 2.0);
    cfg.time_sec += dt;
    physics3d::step(phys, dest, dt);
    particles::step(vfx, dt);

    // Emit glowing rocket exhaust smoke & embers along flying RPG trajectories.
    for pr in phys.projectiles {
        if !pr.active { continue; }
        particles::spawn(vfx, particles::Particle {
            pos: pr.pos,
            vel: float3 { particles::randf(vfx, -0.6, 0.6), particles::randf(vfx, 0.2, 1.0), particles::randf(vfx, -0.6, 0.6) },
            size: 0.26, grow: 0.9, age: 0.0, life: 0.45,
            color: float4 { 0.72, 0.70, 0.68, 0.36 },
            kind: particles::KIND_SMOKE,
        });
        particles::spawn(vfx, particles::Particle {
            pos: pr.pos,
            vel: pr.vel * float3 { -0.08, -0.08, -0.08 },
            size: 0.22, grow: -0.2, age: 0.0, life: 0.12,
            color: float4 { 4.2, 2.0, 0.45, 0.95 },
            kind: particles::KIND_FIRE,
        });
    }

    // Bridge physics events -> crater deformation, GPU compute burst, VFX & occluded HDR audio.
    for bl in phys.blasts {
        particles::emit_explosion(vfx, bl.point, bl.power);
        render3d::queue_gpu_burst(gfx3d, bl.point, bl.power);
        if bl.point.y < 4.2 {
            let r = clamp(2.8 + bl.power * 0.018, 2.5, 6.5);
            let d = clamp(bl.power * 0.0085, 0.45, 1.55);
            let _ = terrain::deform_crater(tf, bl.point.x, bl.point.z, r, d);
        }
        let occ = physics3d::measure_occlusion_db(phys, bl.point, listener_pos);
        audio_mix::trigger(mix, audio_mix::SFX_EXPLOSION, bl.point, 116.0, 5.5,
                           0.92 + particles::randf(vfx, 0.0, 0.16), true, occ * 0.5);
    }
    if tf.dirty { physics3d::sync_terrain_collider(phys, tf); }

    var snaps: i64 = 0;
    for fr in phys.fractures {
        if snaps < 6 { particles::emit_collapse_dust(vfx, fr.point, 1.2); }
        if snaps < 4 {
            let occ = physics3d::measure_occlusion_db(phys, fr.point, listener_pos);
            audio_mix::trigger(mix, audio_mix::SFX_SNAP, fr.point, 91.0, 3.5,
                               0.88 + particles::randf(vfx, 0.0, 0.25), true, occ);
        }
        snaps += 1;
    }
    var rumbles: i64 = 0;
    for imp in phys.impacts {
        if imp.speed > 4.5 { particles::emit_collapse_dust(vfx, imp.point, imp.speed * 0.25); }
        if rumbles < 3 {
            let db = clamp(66.0 + imp.speed * 2.2, 68.0, 94.0);
            let occ = physics3d::measure_occlusion_db(phys, imp.point, listener_pos);
            audio_mix::trigger(mix, audio_mix::SFX_RUBBLE, imp.point, db, 3.0,
                               0.75 + particles::randf(vfx, 0.0, 0.4), true, occ);
            rumbles += 1;
        }
    }
    audio_mix::update(mix, raw_dt, listener_pos, listener_right);
}

fn tint_channel(base: u8, tint: u8) -> u8 {
    return ((base as i64 * tint) / 255) as u8;
}

fn mul_quat(a: physics::Quat, b: physics::Quat) -> physics::Quat {
    return physics::Quat {
        x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    };
}

fn render(cfg: const Config&, dest: const destruction::State&, tf: terrain::Field&,
          phys: const physics3d::World3D&, vfx: particles::Pool&,
          gfx3d: render3d::Renderer3D&, boxes: render3d::BoxInstance[>..]&,
          eye: float3, target: float3, dt: f32) {
    boxes.clear();
    var cylinders: render3d::BoxInstance[>..] = [];
    var shards: render3d::BoxInstance[>..] = [];

    let n = phys.blocks.len;
    for i in n {
        let bm = phys.blocks[i];
        if bm.mat == destruction::MAT_GROUND { continue; }
        let tfb = phys.transforms[i];
        let mat = destruction::material(bm.mat);
        let dmg = destruction::damage_ratio(dest, i);
        let col: u8[4] = [
            tint_channel(mat.albedo[0], bm.color_tint[0]),
            tint_channel(mat.albedo[1], bm.color_tint[1]),
            tint_channel(mat.albedo[2], bm.color_tint[2]),
            255,
        ];
        let inst = render3d::BoxInstance {
            position: tfb.p,
            half: bm.half,
            rotation: float4 { tfb.q.x, tfb.q.y, tfb.q.z, tfb.q.w },
            color: col,
            material: float4 { mat.roughness, mat.metallic, dmg, 0.0 },
        };
        if bm.mat == destruction::MAT_EXPLOSIVE {
            cylinders.push(inst); // Render explosive fuel barrels as smooth 3D cylinders!
        } else {
            boxes.push(inst);
        }
    }

    // Render pre-fractured convex hull debris using the CBMC-verified OBJ shard mesh.
    for sh in phys.shards {
        let stf = physics::transform(sh.body);
        shards.push(render3d::BoxInstance {
            position: stf.p,
            half: sh.scale,
            rotation: float4 { stf.q.x, stf.q.y, stf.q.z, stf.q.w },
            color: sh.color,
            material: float4 { 0.88, 0.05, 0.45, 0.0 },
        });
    }

    // Render physics-driven armored vehicle (chassis + 4 round cylindrical wheels + turret & round barrel).
    if phys.vehicle.active {
        let ctf = phys.vehicle.chassis_tf;
        boxes.push(render3d::BoxInstance {
            position: ctf.p,
            half: float3 { 1.32, 0.52, 2.35 },
            rotation: float4 { ctf.q.x, ctf.q.y, ctf.q.z, ctf.q.w },
            color: [78, 92, 74, 255],
            material: float4 { 0.46, 0.65, 0.0, 0.0 },
        });
        // Rotate unit Y-cylinder 90 deg around Z so wheel axle aligns with local X.
        let wheel_align = physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, 1.5707963);
        for i in 4 {
            let wtf = phys.vehicle.wheel_tfs[i];
            let wq = mul_quat(wtf.q, wheel_align);
            cylinders.push(render3d::BoxInstance {
                position: wtf.p,
                half: float3 { 0.56, 0.34, 0.56 },
                rotation: float4 { wq.x, wq.y, wq.z, wq.w },
                color: [34, 36, 38, 255],
                material: float4 { 0.90, 0.08, 0.0, 0.0 },
            });
        }
        let tur_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -phys.vehicle.turret_yaw + 1.5707963);
        let tur_p = ctf.p + physics3d::rotate_quat(ctf.q, float3 { 0.0, 0.92, -0.15 });
        boxes.push(render3d::BoxInstance {
            position: tur_p,
            half: float3 { 0.88, 0.38, 1.05 },
            rotation: float4 { tur_q.x, tur_q.y, tur_q.z, tur_q.w },
            color: [66, 80, 64, 255],
            material: float4 { 0.42, 0.72, 0.0, 0.0 },
        });
        let fwd = normalize(float3 { cos(phys.vehicle.turret_yaw), 0.04, sin(phys.vehicle.turret_yaw) });
        let barrel_q = mul_quat(tur_q, physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963));
        cylinders.push(render3d::BoxInstance {
            position: tur_p + fwd * float3 { 1.65, 1.65, 1.65 },
            half: float3 { 0.14, 1.35, 0.14 },
            rotation: float4 { barrel_q.x, barrel_q.y, barrel_q.z, barrel_q.w },
            color: [54, 60, 58, 255],
            material: float4 { 0.32, 0.85, 0.0, 0.0 },
        });
    }

    let blink: f32 = if sin(cfg.time_sec * 16.0) > 0.0 { 1.0 } else { 0.15 };
    for c in phys.c4s {
        if !c.active { continue; }
        let p = physics3d::c4_world_pos(c);
        boxes.push(render3d::BoxInstance {
            position: p,
            half: float3 { 0.18, 0.12, 0.24 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [235, 42, 32, 255],
            material: float4 { 0.35, 0.2, 0.0, blink },
        });
    }
    for pr in phys.projectiles {
        if !pr.active { continue; }
        boxes.push(render3d::BoxInstance {
            position: pr.pos,
            half: float3 { 0.16, 0.16, 0.34 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [255, 195, 70, 255],
            material: float4 { 0.3, 0.4, 0.0, 1.8 },
        });
    }

    let shake = particles::shake_offset(vfx, cfg.time_sec);
    render3d::render(gfx3d, boxes, cylinders, shards, tf, vfx,
                     eye + shake, target + shake * float3 { 0.4, 0.4, 0.4 },
                     cfg.sun_elev, cfg.debug_mode, cfg.time_sec, dt);
}
