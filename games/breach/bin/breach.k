// KX Breach: Frostbite-aligned 3D destruction sandbox, drivable JOINT_WHEEL
// armored vehicle, deformable crater terrain, FrostEd-lite scene editor, and
// headless `--smoke` visual/physics CI.
import std;
import vec;
import math;
import os;
import gfx;
import physics;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.audio_mix;
import engine.interfaces.engine3d;
import games.breach.domain.scenarios;
import games.breach.presentation.hud;

fn camera_basis(yaw: f32, pitch: f32) -> float3, float3 {
    let cp = cos(pitch);
    let fwd = normalize(float3 { cos(yaw) * cp, sin(pitch), sin(yaw) * cp });
    let right = normalize(cross(fwd, float3 { 0.0, 1.0, 0.0 }));
    return fwd, right;
}

fn spawn_from_blueprint(bp: const scenarios::Blueprint&, strength: f32,
                        dest: destruction::State&, tf: terrain::Field&,
                        phys: physics3d::World3D&, vfx: particles::Pool&, workers: i32) {
    let cap = max(2048, bp.blocks.len * 2) as i32;
    engine3d::reset_world(dest, tf, phys, vfx, cap, workers);
    for b in bp.blocks {
        let _ = physics3d::spawn_block(phys, dest, b.pos, b.half, b.mat, b.dynamic, b.load_bearing, b.tint);
    }
    for w in bp.welds {
        let _ = physics3d::weld_blocks(phys, dest, w.a, w.b, strength);
    }
    physics3d::spawn_vehicle(phys, bp.vehicle_pos);
    if phys.bodies.len > 0 {
        phys.transforms.resize(phys.bodies.len, physics::transform_identity);
        physics::transforms(phys.bodies, phys.transforms);
    }
}

fn load_scenario(bp: scenarios::Blueprint&, id: i64, strength: f32,
                 dest: destruction::State&, tf: terrain::Field&,
                 phys: physics3d::World3D&, vfx: particles::Pool&, workers: i32) {
    scenarios::build(bp, id);
    spawn_from_blueprint(bp, strength, dest, tf, phys, vfx, workers);
}

fn main() {
    var smoke = false;
    var smoke_frames: i64 = 100;
    var before_path: u8[>..] = [];
    var after_path:  u8[>..] = [];
    let argv = args();
    var a: i64 = 1;
    while a < argv.len {
        if argv[a] == "--smoke" { smoke = true; a += 1; continue; }
        if a + 1 < argv.len {
            if argv[a] == "--frames" {
                let n, ok = parse_int(argv[a + 1]);
                if ok && n > 10 { smoke_frames = n; }
                a += 2; continue;
            }
            if argv[a] == "--before" { before_path.clear(); before_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--after"  { after_path.clear(); after_path.append(argv[a + 1]); a += 2; continue; }
        }
        a += 1;
    }

    if smoke {
        guard gfx::open_headless(1280, 720, 0) else {
            write_stderr(str("gfx headless error: ", gfx::error(), "\n"));
            return;
        }
    } else {
        guard gfx::open("KX Breach — Frostbite-Aligned Destruction Sandbox", 1440, 900, gfx::WINDOW_RESIZABLE) else {
            write_stderr(str("gfx error: ", gfx::error(), "\n"));
            return;
        }
    }
    defer gfx::close();

    let workers = clamp(hardware_threads(), 1, 8) as i32;
    var cfg = engine3d::Config { .. };
    var dest = destruction::State { .. };
    var tf = terrain::Field { .. };
    var phys = physics3d::World3D { .. };
    var vfx = particles::Pool { .. };
    var gfx3d = render3d::Renderer3D { .. };
    var mix = audio_mix::Mixer { .. };
    var boxes: render3d::BoxInstance[>..] = [];
    var bp = scenarios::Blueprint { .. };
    var ui_state = hud::State { .. };

    engine3d::init(dest, tf, phys, vfx, gfx3d, mix, true, !smoke, false, workers);
    defer engine3d::shutdown(phys, mix);
    if !smoke {
        hud::init(ui_state);
        defer hud::shutdown(ui_state);
    }

    load_scenario(bp, scenarios::WATCHTOWER, ui_state.weld_strength, dest, tf, phys, vfx, workers);
    var cam_pos = bp.cam_pos;
    var cam_yaw = bp.cam_yaw;
    var cam_pitch = bp.cam_pitch;
    var char_vel_y: f32 = 0.0;

    var fps_smooth: f32 = 60.0;
    var frame_idx: i64 = 0;
    var before_sample: u8[>..] = [];

    while gfx::frame() {
        let raw_dt = if smoke { 1.0 / 60.0 } else { clamp(gfx::delta_time() as f32, 0.001, 0.05) };
        fps_smooth = fps_smooth * 0.92 + (1.0 / max(0.001, raw_dt)) * 0.08;

        // Global shortcuts
        if !smoke {
            if gfx::key_pressed("Escape") {
                if ui_state.feedback_open { ui_state.feedback_open = false; }
                else if ui_state.mouse_locked {
                    ui_state.mouse_locked = false;
                    let _ = gfx::set_mouse_relative(false);
                } else { break; }
            }
            if !ui_state.feedback_open {
                if gfx::key_pressed("Tab") { ui_state.panel_open = !ui_state.panel_open; }
                if gfx::key_pressed("F2") { ui_state.editor_mode = !ui_state.editor_mode; }
                if gfx::key_pressed("F9") {
                    ui_state.feedback_open = true;
                    ui_state.mouse_locked = false;
                    let _ = gfx::set_mouse_relative(false);
                }
                if gfx::key_pressed("M") {
                    ui_state.mouse_locked = !ui_state.mouse_locked;
                    let _ = gfx::set_mouse_relative(ui_state.mouse_locked);
                }
                if gfx::key_pressed("V") {
                    ui_state.control_mode = if ui_state.control_mode == hud::MODE_VEHICLE { hud::MODE_FLY } else { hud::MODE_VEHICLE };
                }
                if gfx::key_pressed("F") {
                    ui_state.control_mode = if ui_state.control_mode == hud::MODE_WALK { hud::MODE_FLY } else { hud::MODE_WALK };
                }
                if gfx::key_pressed("1") { ui_state.weapon = scenarios::WEAPON_RIFLE; }
                if gfx::key_pressed("2") { ui_state.weapon = scenarios::WEAPON_RPG; }
                if gfx::key_pressed("3") { ui_state.weapon = scenarios::WEAPON_C4; }
                if gfx::key_pressed("4") { ui_state.weapon = scenarios::WEAPON_SHOCKWAVE; }
                if gfx::key_pressed("T") {
                    ui_state.time_scale = if ui_state.time_scale > 0.5 { 0.2 } else { 1.0 };
                }
                if gfx::key_pressed("R") {
                    load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                    cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
                }
                if gfx::key_pressed("G") {
                    let _ = physics3d::detonate_all_c4(phys, dest, ui_state.blast_power);
                }
            }
        }

        // Camera & Movement (Free-Cam / FPS Capsule Walk / Armored Vehicle)
        let ui_busy = !smoke && hud::wants_input(ui_state);
        if !smoke && !ui_state.feedback_open {
            if ui_state.mouse_locked || (gfx::mouse_down(gfx::MOUSE_RIGHT) && !ui_busy) {
                let d = gfx::mouse_delta();
                cam_yaw += d.x * 0.0032;
                cam_pitch = clamp(cam_pitch - d.y * 0.0032, -1.35, 1.35);
            }
            let fwd, right = camera_basis(cam_yaw, cam_pitch);
            if ui_state.control_mode == hud::MODE_VEHICLE && phys.vehicle.active {
                var th: f32 = 0.0;
                var st: f32 = 0.0;
                if gfx::key_down("W") { th += 1.0; }
                if gfx::key_down("S") { th -= 1.0; }
                if gfx::key_down("D") { st += 1.0; }
                if gfx::key_down("A") { st -= 1.0; }
                physics3d::drive_vehicle(phys, th, st, gfx::key_down("Space"));
                phys.vehicle.turret_yaw = cam_yaw;
                let vpos = phys.vehicle.chassis_tf.p;
                cam_pos = vpos - fwd * float3 { 9.0, 9.0, 9.0 } + float3 { 0.0, 4.2, 0.0 };
            } else if ui_state.control_mode == hud::MODE_WALK {
                physics3d::drive_vehicle(phys, 0.0, 0.0, true);
                let move_spd: f32 = (if gfx::key_down("Left Shift") { 11.5 } else { 6.5 }) * raw_dt;
                let h_fwd = normalize(float3 { fwd.x, 0.0, fwd.z });
                var wish = float3 { 0.0, 0.0, 0.0 };
                if gfx::key_down("W") { wish = wish + h_fwd * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("S") { wish = wish - h_fwd * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("D") { wish = wish + right * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("A") { wish = wish - right * float3 { move_spd, move_spd, move_spd }; }
                physics3d::step_character(phys, tf, cam_pos, wish, char_vel_y,
                                          gfx::key_pressed("Space") && !ui_busy, raw_dt);
            } else {
                physics3d::drive_vehicle(phys, 0.0, 0.0, true);
                let move_spd: f32 = (if gfx::key_down("Left Shift") { 20.0 } else { 10.5 }) * raw_dt;
                if gfx::key_down("W") { cam_pos = cam_pos + fwd * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("S") { cam_pos = cam_pos - fwd * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("D") { cam_pos = cam_pos + right * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("A") { cam_pos = cam_pos - right * float3 { move_spd, move_spd, move_spd }; }
                if gfx::key_down("E") { cam_pos.y += move_spd; }
                if gfx::key_down("Q") { cam_pos.y = max(1.1, cam_pos.y - move_spd); }
                cam_pos.y = max(terrain::sample_height(tf, cam_pos.x, cam_pos.z) + 1.0, cam_pos.y);
            }
        }

        let fwd, right = camera_basis(cam_yaw, cam_pitch);

        // Smoke test script: drive vehicle briefly & fire 2 RPGs into watchtower base + ground
        if smoke {
            physics3d::drive_vehicle(phys, 0.85, 0.0, false);
            if frame_idx == 15 {
                let aim = normalize(float3 { 3.2, 1.2, 3.2 } - cam_pos);
                physics3d::spawn_rpg(phys, cam_pos, aim, 165.0);
            }
            if frame_idx == 28 {
                let aim = normalize(float3 { -3.2, 1.2, 3.2 } - cam_pos);
                physics3d::spawn_rpg(phys, cam_pos, aim, 165.0);
            }
        } else if !ui_busy && gfx::mouse_pressed(gfx::MOUSE_LEFT) {
            if ui_state.editor_mode {
                let hit = physics3d::raycast(phys, cam_pos, fwd, 90.0);
                if hit.hit {
                    let half = if ui_state.editor_mat == destruction::MAT_EXPLOSIVE { float3 { 0.44, 0.72, 0.44 } }
                               else { float3 { 0.75, 0.75, 0.75 } };
                    let place = hit.point + hit.normal * half;
                    let new_id = physics3d::spawn_block(phys, dest, place, half, ui_state.editor_mat, true,
                                                        ui_state.editor_mat == destruction::MAT_CONCRETE);
                    let _ = scenarios::add_block(bp, place, half, ui_state.editor_mat, true,
                                                 ui_state.editor_mat == destruction::MAT_CONCRETE);
                    if ui_state.editor_weld {
                        let hit_bid = (physics::user_data(physics::body(hit.shape)) as i64) - 1;
                        if hit_bid >= 0 && hit_bid < phys.blocks.len {
                            let _ = physics3d::weld_blocks(phys, dest, hit_bid, new_id, ui_state.weld_strength);
                            scenarios::add_weld(bp, hit_bid, new_id);
                        }
                    }
                    audio_mix::trigger(mix, audio_mix::SFX_C4_PLANT, place, 80.0, 3.0, 1.2);
                }
            } else if ui_state.control_mode == hud::MODE_VEHICLE && phys.vehicle.active {
                let muz, dir = physics3d::vehicle_muzzle(phys);
                audio_mix::trigger(mix, audio_mix::SFX_EXPLOSION, muz, 108.0, 4.0, 1.25);
                physics3d::spawn_rpg(phys, muz, dir, ui_state.blast_power * 1.2, 58.0);
            } else if ui_state.weapon == scenarios::WEAPON_RIFLE {
                audio_mix::trigger(mix, audio_mix::SFX_RIFLE, cam_pos, 96.0, 2.0,
                                   0.95 + particles::randf(vfx, 0.0, 0.1), false);
                let hit, pt, nrm = physics3d::fire_rifle(phys, dest, cam_pos, fwd);
                if hit { particles::emit_chip(vfx, pt, nrm); }
            } else if ui_state.weapon == scenarios::WEAPON_RPG {
                audio_mix::trigger(mix, audio_mix::SFX_RIFLE, cam_pos, 98.0, 3.0, 0.65, false);
                physics3d::spawn_rpg(phys, cam_pos, fwd, ui_state.blast_power);
            } else if ui_state.weapon == scenarios::WEAPON_C4 {
                let ok, pt = physics3d::plant_c4(phys, cam_pos, fwd);
                if ok { audio_mix::trigger(mix, audio_mix::SFX_C4_PLANT, pt, 82.0, 3.0); }
            } else {
                let hit = physics3d::raycast(phys, cam_pos, fwd, 120.0);
                if hit.hit {
                    physics3d::detonate(phys, dest, hit.point + hit.normal * float3 { 0.4, 0.4, 0.4 },
                                        ui_state.blast_power * 1.15, 8.5);
                }
            }
        }

        cfg.time_scale = ui_state.time_scale;
        cfg.sun_elev = ui_state.sun_elev;
        cfg.debug_mode = ui_state.debug_mode;
        mix.muted = ui_state.muted;
        engine3d::step(cfg, dest, tf, phys, vfx, gfx3d, mix, raw_dt, cam_pos, right);
        let scaled_dt = clamp(raw_dt, 0.0, 0.05) * clamp(cfg.time_scale, 0.05, 2.0);
        engine3d::render(cfg, dest, tf, phys, vfx, gfx3d, boxes, cam_pos,
                         cam_pos + fwd * float3 { 20.0, 20.0, 20.0 }, scaled_dt);

        if !smoke {
            let aim = physics3d::raycast(phys, cam_pos, fwd, 140.0);
            var aim_hp: i64 = 100;
            var aim_dist: f32 = 0.0;
            var aim_hit = false;
            if aim.hit {
                let bid = (physics::user_data(physics::body(aim.shape)) as i64) - 1;
                if bid >= 0 && bid < phys.blocks.len && phys.blocks[bid].dynamic {
                    aim_hit = true;
                    aim_dist = length(aim.point - cam_pos);
                    aim_hp = round((1.0 - destruction::damage_ratio(dest, bid)) * 100.0) as i64;
                }
            }
            let tel = hud::Telemetry {
                fps: fps_smooth,
                frame_ms: raw_dt * 1000.0,
                phys_ms: phys.last_step_ms,
                workers: phys.workers,
                total_bodies: phys.blocks.len,
                awake_bodies: physics3d::awake_count(phys),
                intact_welds: destruction::intact_welds(dest),
                total_welds: dest.welds.len,
                craters: tf.crater_count,
                particles: vfx.items.len,
                c4_armed: phys.c4s.len,
                hdr_db: mix.hdr.ceiling_db,
                integrity_pct: round(destruction::integrity_ratio(dest) * 100.0) as i64,
                aim_hit: aim_hit,
                aim_dist: aim_dist,
                aim_hp_pct: aim_hp,
            };
            let act = hud::draw(ui_state, tel, raw_dt);
            if act.switch_scenario >= 0 {
                ui_state.scenario = act.switch_scenario;
                load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
            }
            if act.reset_requested {
                load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
            }
            if act.detonate_c4 {
                let _ = physics3d::detonate_all_c4(phys, dest, ui_state.blast_power);
            }
            if act.export_feedback {
                hud::save_feedback(ui_state, tel);
            }
            if act.save_scene {
                let _ = make_dir("feedback");
                var text: u8[>..] = [];
                scenarios::serialize(bp, text);
                if write_file("feedback/custom_scene.kxscene", text) {
                    hud::toast(ui_state, "Saved feedback/custom_scene.kxscene");
                }
            }
            if act.load_scene {
                var text: u8[>..] = [];
                if read_file("feedback/custom_scene.kxscene", text) && scenarios::deserialize(text, bp) {
                    spawn_from_blueprint(bp, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                    hud::toast(ui_state, "Loaded feedback/custom_scene.kxscene");
                } else {
                    hud::toast(ui_state, "No valid feedback/custom_scene.kxscene found");
                }
            }
        }

        if smoke && frame_idx == 10 {
            if before_path.len > 0 { assert(gfx::screenshot(before_path)); }
            before_sample = gfx::read_pixels(gfx::screen());
        }
        frame_idx += 1;
        if smoke && frame_idx >= smoke_frames {
            if after_path.len > 0 { assert(gfx::screenshot(after_path)); }
            let after_sample = gfx::read_pixels(gfx::screen());
            assert(before_sample.len == after_sample.len && after_sample.len > 0);
            var non_zero: i64 = 0;
            var diff_bytes: i64 = 0;
            var idx: i64 = 0;
            while idx < after_sample.len {
                if after_sample[idx] != 0 { non_zero += 1; }
                let delta = after_sample[idx] as i64 - before_sample[idx];
                if delta > 8 || delta < -8 { diff_bytes += 1; }
                idx += 16;
            }
            assert(non_zero > 1000);
            assert(diff_bytes > 500);
            assert(dest.broken_welds > 5);
            assert(tf.crater_count >= 1);
            assert(destruction::integrity_ratio(dest) < 0.92);
            print("ok breach smoke: frames=", frame_idx, " broken_welds=", dest.broken_welds,
                  "/", dest.welds.len, " craters=", tf.crater_count,
                  " integrity=", round(destruction::integrity_ratio(dest) * 100.0) as i64,
                  "% diff_samples=", diff_bytes);
            break;
        }
    }
}
