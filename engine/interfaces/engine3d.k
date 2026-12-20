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
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.audio_mix;

struct Config {
    time_sec:       f32  = 0.0,
    time_scale:     f32  = 1.0,
    sun_elev:       f32  = 0.44, // Dramatic golden-hour Frostbite sunlight
    debug_mode:     i32  = 0,
    show_viewmodel: bool = false,
    weapon_id:      i64  = 1,
    recoil:         f32  = 0.0,
    walk_bob:       f32  = 0.0,
    c4_armed:       i64  = 0,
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
    let dt = clamp(raw_dt, 0.0, 0.05) * clamp(cfg.time_scale, 0.05, 2.0);
    cfg.time_sec += dt;
    cfg.recoil = max(0.0, cfg.recoil - raw_dt * 4.5);
    physics3d::step(phys, dest, dt);
    particles::step(vfx, dt);

    // Emit glowing rocket exhaust smoke & incandescent plume along flying RPG trajectories.
    for pr in phys.projectiles {
        if !pr.active { continue; }
        particles::spawn(vfx, particles::Particle {
            pos: pr.pos,
            vel: float3 { particles::randf(vfx, -0.7, 0.7), particles::randf(vfx, 0.2, 1.2), particles::randf(vfx, -0.7, 0.7) },
            size: 0.34, grow: 1.25, age: 0.0, life: 0.65,
            color: float4 { 0.62, 0.60, 0.58, 0.44 },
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
        if snaps < 6 { particles::emit_collapse_dust(vfx, fr.point, 1.3); }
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

// Render detailed 28-part NATO armored IFV / battle tank from Box3D chassis & wheel transforms.
fn emit_armored_vehicle(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                        veh: const physics3d::Vehicle&) {
    let cp = veh.chassis_tf.p;
    let cq = veh.chassis_tf.q;
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let armor_col: u8[4] = [74, 86, 68, render3d::MAT_TAG_ARMOR];
    let armor_dk:  u8[4] = [56, 66, 54, render3d::MAT_TAG_ARMOR];
    let steel_col: u8[4] = [62, 68, 70, render3d::MAT_TAG_STEEL];
    let armor_mat = float4 { 0.44, 0.58, 0.0, 0.0 };
    let steel_mat = float4 { 0.30, 0.86, 0.0, 0.0 };

    // Main armored lower hull + sloped upper deck + sloped front glacis plate
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.04, 0.0 }, float3 { 1.24, 0.44, 2.28 }, id_q, armor_col, armor_mat);
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.48, -0.20 }, float3 { 1.08, 0.14, 1.85 }, id_q, armor_dk, armor_mat);
    let glacis_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.48);
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.24, 2.15 }, float3 { 1.20, 0.18, 0.62 }, glacis_q, armor_col, armor_mat);

    // Armored side skirts + ERA reactive armor blocks along both flanks
    for side in 2 {
        let sx: f32 = if side == 0 { -1.34 } else { 1.34 };
        push_rel_box(boxes, cp, cq, float3 { sx, 0.12, 0.0 }, float3 { 0.08, 0.28, 2.22 }, id_q, armor_dk, armor_mat);
        for k in 3 {
            let ez = -1.15 + k * 1.15;
            push_rel_box(boxes, cp, cq, float3 { sx * 1.04, 0.28, ez }, float3 { 0.07, 0.16, 0.44 }, id_q, armor_col, armor_mat);
        }
    }

    // Rear engine louver grilles + front steel tow shackles
    push_rel_box(boxes, cp, cq, float3 { 0.0, 0.58, -1.55 }, float3 { 0.82, 0.06, 0.48 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 { -0.78, -0.05, 2.48 }, float3 { 0.12, 0.12, 0.16 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 {  0.78, -0.05, 2.48 }, float3 { 0.12, 0.12, 0.16 }, id_q, steel_col, steel_mat);

    // Crisp recessed tactical LED headlights (front +Z) & red tail lights (rear -Z)
    let hl_col: u8[4] = [255, 240, 200, render3d::MAT_TAG_GLASS];
    let tl_col: u8[4] = [255, 42, 28, render3d::MAT_TAG_GLASS];
    push_rel_box(boxes, cp, cq, float3 { -0.92, 0.26, 2.40 }, float3 { 0.20, 0.12, 0.06 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 {  0.92, 0.26, 2.40 }, float3 { 0.20, 0.12, 0.06 }, id_q, steel_col, steel_mat);
    push_rel_box(boxes, cp, cq, float3 { -0.92, 0.26, 2.45 }, float3 { 0.13, 0.07, 0.04 }, id_q, hl_col, float4 { 0.1, 0.1, 0.0, 1.35 });
    push_rel_box(boxes, cp, cq, float3 {  0.92, 0.26, 2.45 }, float3 { 0.13, 0.07, 0.04 }, id_q, hl_col, float4 { 0.1, 0.1, 0.0, 1.35 });
    push_rel_box(boxes, cp, cq, float3 { -0.96, 0.22, -2.31 }, float3 { 0.13, 0.07, 0.04 }, id_q, tl_col, float4 { 0.1, 0.1, 0.0, 1.4 });
    push_rel_box(boxes, cp, cq, float3 {  0.96, 0.22, -2.31 }, float3 { 0.13, 0.07, 0.04 }, id_q, tl_col, float4 { 0.1, 0.1, 0.0, 1.4 });

    // 4 lugged rubber armored wheels with procedural recessed metallic hubs (MAT_TAG_TIRE)
    let wheel_align = physics::quat_axis_angle(float3 { 0.0, 0.0, 1.0 }, 1.5707963);
    for i in 4 {
        let wtf = veh.wheel_tfs[i];
        let wq = mul_quat(wtf.q, wheel_align);
        cyls.push(render3d::BoxInstance {
            position: wtf.p,
            half: float3 { 0.58, 0.34, 0.58 },
            rotation: float4 { wq.x, wq.y, wq.z, wq.w },
            color: [30, 32, 34, render3d::MAT_TAG_TIRE],
            material: float4 { 0.90, 0.06, 0.0, 0.0 },
        });
    }

    // Sloped turret + gun mantlet + commander cupola + whip antenna + stowage rack
    let tur_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -veh.turret_yaw + 1.5707963);
    let tur_p = cp + physics3d::rotate_quat(cq, float3 { 0.0, 0.92, -0.10 });
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.0, 0.0 }, float3 { 0.92, 0.34, 1.12 }, id_q, armor_col, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.05, 1.12 }, float3 { 0.56, 0.24, 0.22 }, id_q, armor_dk, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.0, 0.18, -1.16 }, float3 { 0.78, 0.18, 0.28 }, id_q, steel_col, steel_mat);
    // Commander cupola + periscope glass
    let glass_col: u8[4] = [28, 38, 48, render3d::MAT_TAG_GLASS];
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.36, 0.42, -0.20 }, float3 { 0.30, 0.14, 0.30 }, id_q, armor_dk, armor_mat);
    push_rel_box(boxes, tur_p, tur_q, float3 { 0.34, 0.40, 0.15 }, float3 { 0.18, 0.10, 0.20 }, id_q, glass_col, float4 { 0.08, 0.2, 0.0, 0.0 });
    // Whip radio antenna
    push_rel_cyl(cyls, tur_p, tur_q, float3 { -0.70, 1.25, -0.82 }, float3 { 0.025, 1.05, 0.025 }, id_q, steel_col, steel_mat);

    // 120mm rifled cannon barrel + bore evacuator + slotted muzzle brake + coaxial MG
    let barrel_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 2.55 }, float3 { 0.115, 1.55, 0.115 }, barrel_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 2.25 }, float3 { 0.175, 0.32, 0.175 }, barrel_q, armor_dk, armor_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.0, 0.05, 4.05 }, float3 { 0.16, 0.18, 0.16 }, barrel_q, steel_col, steel_mat);
    push_rel_cyl(cyls, tur_p, tur_q, float3 { 0.28, 0.06, 1.52 }, float3 { 0.035, 0.42, 0.035 }, barrel_q, steel_col, steel_mat);
}

// Render perimeter battlefield environment: 4 corner floodlight towers, pillboxes & tapered pine forest.
fn emit_battlefield_props(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                          cones: render3d::BoxInstance[>..]&, time_sec: f32) {
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let steel: u8[4] = [74, 80, 88, render3d::MAT_TAG_STEEL];
    let conc:  u8[4] = [148, 146, 140, render3d::MAT_TAG_CONCRETE];
    let lamp:  u8[4] = [255, 232, 185, render3d::MAT_TAG_GLASS];
    let strobe_on: f32 = if sin(time_sec * 4.5) > 0.35 { 3.5 } else { 0.15 };

    let towers: float2[4] = [
        float2 { -24.0, -22.0 }, float2 {  24.0, -22.0 },
        float2 { -24.0,  22.0 }, float2 {  24.0,  22.0 },
    ];
    for t in towers {
        // Concrete pedestal footing
        boxes.push(render3d::BoxInstance {
            position: float3 { t.x, 0.65, t.y }, half: float3 { 0.75, 0.65, 0.75 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.88, 0.04, 0.0, 0.0 },
        });
        // Tall steel lattice mast
        cyls.push(render3d::BoxInstance {
            position: float3 { t.x, 8.2, t.y }, half: float3 { 0.20, 7.2, 0.20 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: steel, material: float4 { 0.36, 0.84, 0.0, 0.0 },
        });
        // Floodlight crossbar angled toward arena center
        let ang = atan2(-t.y, -t.x) + 1.5707963;
        let q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -ang);
        let top = float3 { t.x, 15.3, t.y };
        push_rel_box(boxes, top, q, float3 { 0.0, 0.0, 0.0 }, float3 { 1.45, 0.16, 0.22 }, id_q, steel, float4 { 0.34, 0.85, 0.0, 0.0 });
        push_rel_box(boxes, top, q, float3 { -0.75, -0.05, 0.20 }, float3 { 0.36, 0.22, 0.08 }, id_q, lamp, float4 { 0.1, 0.1, 0.0, 2.2 });
        push_rel_box(boxes, top, q, float3 {  0.75, -0.05, 0.20 }, float3 { 0.36, 0.22, 0.08 }, id_q, lamp, float4 { 0.1, 0.1, 0.0, 2.2 });
        // Blinking red aviation warning light on top of mast
        boxes.push(render3d::BoxInstance {
            position: float3 { t.x, 15.85, t.y }, half: float3 { 0.14, 0.14, 0.14 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [255, 36, 24, render3d::MAT_TAG_GLASS],
            material: float4 { 0.1, 0.1, 0.0, strobe_on },
        });
    }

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

    // Flanking concrete command pillboxes & tactical sandbag emplacements
    let sand: u8[4] = [178, 158, 122, render3d::MAT_TAG_FABRIC];
    let bunkers: float2[2] = [float2 { -19.0, -14.0 }, float2 { 19.0, -14.0 }];
    for b in bunkers {
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 1.4, b.y }, half: float3 { 2.8, 1.4, 2.2 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.88, 0.04, 0.0, 0.0 },
        });
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 2.95, b.y }, half: float3 { 3.1, 0.24, 2.5 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: conc, material: float4 { 0.86, 0.04, 0.0, 0.0 },
        });
        // Recessed dark firing slit
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 1.85, b.y + 2.18 }, half: float3 { 1.75, 0.24, 0.08 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
            color: [16, 18, 20, render3d::MAT_TAG_GLASS], material: float4 { 0.25, 0.1, 0.0, 0.0 },
        });
        // Stacked sandbag wall in front of pillbox
        boxes.push(render3d::BoxInstance {
            position: float3 { b.x, 0.42, b.y + 3.4 }, half: float3 { 2.4, 0.42, 0.55 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: sand, material: float4 { 0.94, 0.0, 0.0, 0.0 },
        });
    }
    // Foreground tactical sandbag cover wing on the right side of the pad
    let sb_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, -0.35);
    boxes.push(render3d::BoxInstance {
        position: float3 { 10.6, 0.44, 6.2 }, half: float3 { 2.1, 0.44, 0.52 },
        rotation: float4 { sb_q.x, sb_q.y, sb_q.z, sb_q.w }, color: sand, material: float4 { 0.94, 0.0, 0.0, 0.0 },
    });
    boxes.push(render3d::BoxInstance {
        position: float3 { 10.6, 1.02, 6.2 }, half: float3 { 1.65, 0.26, 0.44 },
        rotation: float4 { sb_q.x, sb_q.y, sb_q.z, sb_q.w }, color: sand, material: float4 { 0.94, 0.0, 0.0, 0.0 },
    });

    // Distant battlefield tapered conifer pines rooted directly on outer terrain heightfield
    let trunk_col: u8[4] = [78, 56, 38, render3d::MAT_TAG_WOOD];
    let pine_col:  u8[4] = [44, 68, 38, render3d::MAT_TAG_FABRIC];
    let pine_dk:   u8[4] = [30, 50, 28, render3d::MAT_TAG_FABRIC];
    let trees: float2[18] = [
        float2 { -36.0, -44.0 }, float2 { -22.0, -56.0 }, float2 {  -8.0, -52.0 },
        float2 {  14.0, -58.0 }, float2 {  32.0, -48.0 }, float2 {  46.0, -34.0 },
        float2 { -48.0, -24.0 }, float2 { -54.0,  -6.0 }, float2 {  52.0, -12.0 },
        float2 {  48.0,  14.0 }, float2 { -44.0,  20.0 }, float2 { -30.0, -74.0 },
        float2 {   4.0, -78.0 }, float2 {  38.0, -70.0 }, float2 { -18.0, -88.0 },
        float2 {  22.0, -86.0 }, float2 { -56.0, -54.0 }, float2 {  56.0, -52.0 },
    ];
    for i in 18 {
        let tx = trees[i].x;
        let tz = trees[i].y;
        let ty = render3d::outer_terrain_h(tx, tz);
        let s: f32 = 0.85 + ((i * 37) % 5) * 0.14;
        cyls.push(render3d::BoxInstance {
            position: float3 { tx, ty + 1.4 * s, tz }, half: float3 { 0.22 * s, 1.5 * s, 0.22 * s },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: trunk_col, material: float4 { 0.92, 0.0, 0.0, 0.0 },
        });
        cones.push(render3d::BoxInstance {
            position: float3 { tx, ty + 3.6 * s, tz }, half: float3 { 2.25 * s, 1.95 * s, 2.25 * s },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: pine_dk, material: float4 { 0.94, 0.0, 0.0, 0.0 },
        });
        cones.push(render3d::BoxInstance {
            position: float3 { tx, ty + 5.4 * s, tz }, half: float3 { 1.72 * s, 1.85 * s, 1.72 * s },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: pine_col, material: float4 { 0.94, 0.0, 0.0, 0.0 },
        });
        cones.push(render3d::BoxInstance {
            position: float3 { tx, ty + 7.1 * s, tz }, half: float3 { 1.15 * s, 1.65 * s, 1.15 * s },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: pine_col, material: float4 { 0.94, 0.0, 0.0, 0.0 },
        });
    }
}

// Render tactile First-Person 3D Weapon Viewmodel (exact trig basis: local +Z == fwd, +Y == up).
fn emit_viewmodel(boxes: render3d::BoxInstance[>..]&, cyls: render3d::BoxInstance[>..]&,
                  cones: render3d::BoxInstance[>..]&, cfg: const Config&, eye: float3, target: float3) {
    let fwd = normalize(target - eye);
    let right = normalize(cross(fwd, float3 { 0.0, 1.0, 0.0 }));
    let up = cross(right, fwd);
    let yaw = atan2(fwd.x, fwd.z);
    let pitch = -asin(clamp(fwd.y, -0.98, 0.98));
    let base_q = mul_quat(physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, yaw),
                          physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, pitch));
    let id_q = physics::Quat { x: 0.0, y: 0.0, z: 0.0, w: 1.0 };
    let cyl_z = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);

    let bob_x = sin(cfg.walk_bob) * 0.010;
    let bob_y = abs(cos(cfg.walk_bob)) * -0.012;
    let kick_z = -cfg.recoil * 0.085;
    let cant_q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, 0.05);
    let kick_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, -cfg.recoil * 0.16);
    let wq = mul_quat(mul_quat(base_q, cant_q), kick_q);
    let wp = eye + right * float3 { 0.25 + bob_x, 0.25 + bob_x, 0.25 + bob_x }
                 + up    * float3 { -0.22 + bob_y, -0.22 + bob_y, -0.22 + bob_y }
                 + fwd   * float3 { 0.56 + kick_z, 0.56 + kick_z, 0.56 + kick_z };

    let gun_col:  u8[4] = [48, 52, 58, render3d::MAT_TAG_STEEL];
    let dark_col: u8[4] = [28, 30, 34, render3d::MAT_TAG_ARMOR];
    let olive:    u8[4] = [74, 86, 64, render3d::MAT_TAG_ARMOR];
    let wood:     u8[4] = [132, 86, 52, render3d::MAT_TAG_WOOD];
    let gun_mat = float4 { 0.26, 0.88, 0.0, 0.0 };

    if cfg.weapon_id == 0 {
        // AP Assault Rifle + Suppressor + Holographic Red-Dot Sight (+Z forward)
        let red_dot: u8[4] = [255, 35, 25, render3d::MAT_TAG_GLASS];
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.0, 0.0 }, float3 { 0.030, 0.044, 0.20 }, id_q, gun_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.008, 0.24 }, float3 { 0.025, 0.032, 0.14 }, id_q, dark_col, float4 { 0.46, 0.45, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.012, 0.48 }, float3 { 0.015, 0.14, 0.015 }, cyl_z, gun_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.088, 0.06 }, float3 { 0.019, 0.072, 0.036 },
                     physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 0.18), dark_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.064, 0.02 }, float3 { 0.026, 0.024, 0.044 }, id_q, dark_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.068, 0.05 }, float3 { 0.005, 0.005, 0.005 }, id_q,
                     red_dot, float4 { 0.1, 0.1, 0.0, 3.2 });
    } else if cfg.weapon_id == 1 {
        // RPG-7 Rocket Launcher: olive tube, wooden heat-shield, tapered PG-7V warhead cone (+Z forward)
        let wh_col: u8[4] = [66, 80, 56, render3d::MAT_TAG_ARMOR];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.06 }, float3 { 0.036, 0.36, 0.036 }, cyl_z, olive, float4 { 0.44, 0.56, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.04 }, float3 { 0.044, 0.15, 0.044 }, cyl_z, wood, float4 { 0.78, 0.04, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.44 }, float3 { 0.056, 0.045, 0.056 }, cyl_z, wh_col, float4 { 0.40, 0.64, 0.0, 0.0 });
        push_rel_cyl(cones, wp, wq, float3 { 0.0, 0.0, 0.56 }, float3 { 0.056, 0.095, 0.056 }, cyl_z, wh_col, float4 { 0.38, 0.66, 0.0, 0.0 });
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.072, 0.12 }, float3 { 0.016, 0.058, 0.022 }, id_q, dark_col, gun_mat);
        push_rel_box(boxes, wp, wq, float3 { 0.0, 0.048, 0.32 }, float3 { 0.008, 0.030, 0.008 }, id_q, gun_col, gun_mat);
    } else if cfg.weapon_id == 2 {
        // Tactical C4 Clacker Detonator with armed status LED
        push_rel_box(boxes, wp, wq, float3 { 0.0, -0.02, -0.02 }, float3 { 0.044, 0.068, 0.026 }, id_q, olive, float4 { 0.55, 0.35, 0.0, 0.0 });
        push_rel_cyl(cyls, wp, wq, float3 { -0.028, 0.075, -0.02 }, float3 { 0.006, 0.055, 0.006 }, id_q, gun_col, gun_mat);
        let led_col: u8[4] = if cfg.c4_armed > 0 { [255, 40, 28, render3d::MAT_TAG_GLASS] } else { [45, 240, 100, render3d::MAT_TAG_GLASS] };
        push_rel_box(boxes, wp, wq, float3 { 0.016, 0.030, -0.05 }, float3 { 0.010, 0.010, 0.006 }, id_q, led_col, float4 { 0.1, 0.1, 0.0, 2.8 });
    } else {
        // Shockwave Pulse Emitter with glowing cyan plasma coils
        let cyan_col: u8[4] = [55, 225, 255, render3d::MAT_TAG_GLASS];
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.16 }, float3 { 0.040, 0.24, 0.040 }, cyl_z, gun_col, gun_mat);
        push_rel_cyl(cyls, wp, wq, float3 { 0.0, 0.0, 0.28 }, float3 { 0.048, 0.028, 0.048 }, cyl_z,
                     cyan_col, float4 { 0.1, 0.1, 0.0, 3.0 });
    }
}

fn render(cfg: const Config&, dest: const destruction::State&, tf: terrain::Field&,
          phys: const physics3d::World3D&, vfx: particles::Pool&,
          gfx3d: render3d::Renderer3D&, boxes: render3d::BoxInstance[>..]&,
          eye: float3, target: float3, dt: f32) {
    boxes.clear();
    var cylinders: render3d::BoxInstance[>..] = [];
    var cones: render3d::BoxInstance[>..] = [];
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
            boxes.push(inst);
        }
    }

    // Pre-fractured convex hull debris rendered via CBMC-verified OBJ shard mesh.
    for sh in phys.shards {
        let stf = physics::transform(sh.body);
        shards.push(render3d::BoxInstance {
            position: stf.p,
            half: sh.scale,
            rotation: float4 { stf.q.x, stf.q.y, stf.q.z, stf.q.w },
            color: [sh.color[0], sh.color[1], sh.color[2], render3d::MAT_TAG_CONCRETE],
            material: float4 { 0.88, 0.05, 0.45, 0.0 },
        });
    }

    if phys.vehicle.active {
        emit_armored_vehicle(boxes, cylinders, phys.vehicle);
    }

    emit_battlefield_props(boxes, cylinders, cones, cfg.time_sec);

    if cfg.show_viewmodel {
        emit_viewmodel(boxes, cylinders, cones, cfg, eye, target);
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
    for pr in phys.projectiles {
        if !pr.active { continue; }
        let dir = normalize(pr.vel);
        let pr_q = physics::quat_axis_angle(float3 { 1.0, 0.0, 0.0 }, 1.5707963);
        cylinders.push(render3d::BoxInstance {
            position: pr.pos,
            half: float3 { 0.12, 0.36, 0.12 },
            rotation: float4 { pr_q.x, pr_q.y, pr_q.z, pr_q.w },
            color: [255, 195, 70, render3d::MAT_TAG_GLASS],
            material: float4 { 0.2, 0.4, 0.0, 2.8 },
        });
        let _ = dir;
    }

    let shake = particles::shake_offset(vfx, cfg.time_sec);
    render3d::render(gfx3d, boxes, cylinders, cones, shards, tf, vfx,
                     eye + shake, target + shake * float3 { 0.4, 0.4, 0.4 },
                     cfg.sun_elev, cfg.debug_mode, cfg.time_sec, dt);
}
