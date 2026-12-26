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
import engine.domain.gltf;
import engine.domain.net_sync;
import engine.domain.net_udp;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.materials;
import engine.domain.world_stream;
import engine.application.scenery;
import engine.domain.profiler;
import engine.domain.input_map;
import engine.domain.char_body;
import engine.domain.audio_bus;
import engine.domain.undo_redo;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.audio_mix;
import engine.interfaces.engine3d;
import games.breach.domain.scenarios;
import games.breach.interfaces.sync_client;
import games.breach.interfaces.scene_assets;
import games.breach.interfaces.scene_visual;
import games.breach.interfaces.udp_room;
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
    engine3d::reset_world(dest, tf, phys, vfx, cap, workers, bp.seed);
    for b in bp.blocks {
        let _ = physics3d::spawn_block(phys, dest, b.pos, b.half, b.mat, b.dynamic, b.load_bearing, b.tint);
    }
    for w in bp.welds {
        let _ = physics3d::weld_blocks(phys, dest, w.a, w.b, strength);
    }
    physics3d::spawn_vehicle(phys, bp.vehicle_pos, bp.vehicle_yaw);
    if phys.bodies.len > 0 {
        phys.transforms.resize(phys.bodies.len, physics::transform_identity);
        physics::transforms(phys.bodies, phys.transforms);
    }
}

fn load_scenario(bp: scenarios::Blueprint&, id: i64, strength: f32,
                 dest: destruction::State&, tf: terrain::Field&,
                 phys: physics3d::World3D&, vfx: particles::Pool&, workers: i32,
                 initial: const u8[:] = "") {
    if initial.len > 0 { assert(scenarios::deserialize(initial, bp)); }
    else { scenarios::build(bp, id); }
    spawn_from_blueprint(bp, strength, dest, tf, phys, vfx, workers);
}

fn to_mm(v: f32) -> i64 {
    return clamp(round(v * 1000.0) as i64, -net_sync::MAX_COORD_MM, net_sync::MAX_COORD_MM);
}

fn apply_remote_event(ev: net_sync::Event, dest: destruction::State&, tf: terrain::Field&,
                      phys: physics3d::World3D&, vfx: particles::Pool&, mix: audio_mix::Mixer&) {
    let pt = float3 { ev.x_mm / 1000.0, ev.y_mm / 1000.0, ev.z_mm / 1000.0 };
    if ev.kind == net_sync::EVT_RIFLE {
        particles::emit_chip(vfx, pt, float3 { 0.0, 1.0, 0.0 });
        audio_mix::trigger(mix, audio_mix::SFX_RIFLE, pt, 90.0, 3.0, 1.0);
    } else if ev.kind == net_sync::EVT_DETONATE {
        let pwr = clamp(ev.param as f32, 40.0, 300.0);
        physics3d::detonate(phys, dest, pt, pwr, clamp(4.8 + pwr * 0.024, 4.0, 13.0));
    } else if ev.kind == net_sync::EVT_C4_PLANT {
        let ok, _ = physics3d::plant_c4(phys, pt + float3 { 0.0, 0.6, 0.0 }, float3 { 0.0, -1.0, 0.0 });
        if ok { audio_mix::trigger(mix, audio_mix::SFX_C4_PLANT, pt, 80.0, 3.0); }
    } else if ev.kind == net_sync::EVT_C4_DETONATE {
        let _ = physics3d::detonate_all_c4(phys, dest, clamp(ev.param as f32, 40.0, 300.0));
    } else if ev.kind == net_sync::EVT_CRATER {
        let _ = terrain::deform_crater(tf, pt.x, pt.z, 4.0, 0.9);
        physics3d::sync_terrain_collider(phys, tf);
    }
}

fn set_cockpit_camera(veh: const physics3d::Vehicle&, pos: float3&, yaw: f32&, pitch: f32&) {
    let eye, fwd = physics3d::cockpit_pose(veh);
    pos = eye;
    yaw = atan2(fwd.z, fwd.x);
    pitch = asin(clamp(fwd.y, -0.9999, 0.9999));
}

fn append_wheel_trace(path: const u8[:], phys: const physics3d::World3D&) -> bool {
    if phys.wheel_trace.len == 0 { return true; }
    var rows: u8[>..] = [];
    for w in phys.wheel_trace {
        format(rows, w.index, ",", w.index / (phys.wheel_hz as f64), ",", w.wheel, ",",
               w.center.x, ",", w.center.y, ",", w.center.z, ",", w.hit, ",", w.surface_y, ",",
               w.clearance, ",", w.compression, ",", w.grounded, ",", w.surface_id, "\n");
    }
    return append_file(path, rows);
}

fn main() {
    // Keep runtime model failures observable to headless callers. The
    // renderer and physics cleanup defers below run before this exit.
    var visual_failed = false;
    defer { if visual_failed { exit(2); } }
    var smoke = false;
    var cockpit = false;
    var wheel_hz: i64 = 60;
    var trace_path: u8[>..] = [];
    var asset_path: u8[>..] = [];
    var scene_path: u8[>..] = [];
    var weather_override = false;
    var force_viewmodel = false;
    var init_weather: i32 = render3d::WEATHER_GOLDEN;
    var init_debug: i32 = render3d::DEBUG_PBR;
    var init_taa: bool = true;
    var init_weapon: i64 = scenarios::WEAPON_RPG;
    var smoke_frames: i64 = 100;
    var before_path: u8[>..] = [];
    var mid_path:    u8[>..] = [];
    var after_path:  u8[>..] = [];
    var hud_snap:    u8[>..] = [];
    var connect_host: u8[>..] = [];
    var connect_port: i32 = 18766;
    var udp_port: i32 = 0;
    var udp_hosting = false;
    var client_id: i64 = (clock_ns() % 899999) + 100000;
    let argv = args();
    var a: i64 = 1;
    while a < argv.len {
        if argv[a] == "--cockpit" { cockpit = true; a += 1; continue; }
        if argv[a] == "--scene" {
            if scene_path.len > 0 || a + 1 >= argv.len || argv[a + 1].len == 0 {
                write_stderr("Expected one --scene FILE.kxscene\n");
                exit(2);
            }
            scene_path.append(argv[a + 1]);
            a += 2; continue;
        }
        if argv[a] == "--asset" || argv[a] == "--wheel-hz" || argv[a] == "--wheel-trace" {
            if a + 1 >= argv.len || argv[a + 1].len == 0 {
                write_stderr(str("Missing value for ", argv[a], "\n"));
                return;
            }
            if argv[a] == "--asset" {
                asset_path.clear(); asset_path.append(argv[a + 1]);
            } else if argv[a] == "--wheel-trace" {
                trace_path.clear(); trace_path.append(argv[a + 1]);
            } else {
                let hz, valid = parse_int(argv[a + 1]);
                if !valid || !physics3d::valid_wheel_hz(hz) {
                    write_stderr("--wheel-hz expects 60, 120, 240 or 480\n");
                    return;
                }
                wheel_hz = hz;
            }
            a += 2; continue;
        }
        if argv[a] == "--smoke" { smoke = true; a += 1; continue; }
        if argv[a] == "--viewmodel" { force_viewmodel = true; a += 1; continue; }
        if argv[a] == "--no-taa" { init_taa = false; a += 1; continue; }
        if argv[a] == "--udp-host" || argv[a] == "--udp" {
            udp_hosting = argv[a] == "--udp-host";
            let port_arg = a + (if udp_hosting { 1 } else { 2 });
            if udp_port > 0 || connect_host.len > 0 || port_arg >= argv.len ||
               (!udp_hosting && argv[a + 1] != udp_room::LOOPBACK) {
                write_stderr("Choose one network mode: --udp-host PORT, --udp 127.0.0.1 PORT or --connect HOST PORT\n");
                return;
            }
            let p, ok = parse_int(argv[port_arg]);
            if !ok || p < 1 || p > 65535 {
                write_stderr("UDP port must be 1..65535\n");
                return;
            }
            udp_port = p as i32;
            a = port_arg + 1; continue;
        }
        if argv[a] == "--connect" && udp_port > 0 {
            write_stderr("Choose either HTTP or loopback UDP\n");
            return;
        }
        if a + 2 < argv.len && argv[a] == "--connect" {
            connect_host.clear();
            connect_host.append(argv[a + 1]);
            let p, ok = parse_int(argv[a + 2]);
            if ok && p > 0 && p <= 65535 { connect_port = p as i32; }
            a += 3; continue;
        }
        if a + 1 < argv.len {
            if argv[a] == "--frames" {
                let n, ok = parse_int(argv[a + 1]);
                if ok && n > 0 { smoke_frames = n; }
                a += 2; continue;
            }
            if argv[a] == "--client-id" {
                let id, ok = parse_int(argv[a + 1]);
                if ok && id > 0 { client_id = id; }
                a += 2; continue;
            }
            if argv[a] == "--weather" {
                weather_override = true;
                if argv[a + 1] == "storm" { init_weather = render3d::WEATHER_STORM; }
                else if argv[a + 1] == "dusk" { init_weather = render3d::WEATHER_DUSK; }
                else { init_weather = render3d::WEATHER_GOLDEN; }
                a += 2; continue;
            }
            if argv[a] == "--debug" {
                let dm, ok = parse_int(argv[a + 1]);
                if ok && dm >= 0 && dm <= 11 { init_debug = dm as i32; }
                a += 2; continue;
            }
            if argv[a] == "--weapon" {
                let wm, ok = parse_int(argv[a + 1]);
                if ok && wm >= 0 && wm <= 3 { init_weapon = wm; }
                a += 2; continue;
            }
            if argv[a] == "--before" { before_path.clear(); before_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--mid"    { mid_path.clear();    mid_path.append(argv[a + 1]);    a += 2; continue; }
            if argv[a] == "--after"  { after_path.clear();  after_path.append(argv[a + 1]);  a += 2; continue; }
            if argv[a] == "--hud-snap" { hud_snap.clear();  hud_snap.append(argv[a + 1]);    a += 2; continue; }
        }
        a += 1;
    }

    // The scripted demolition needs enough time to break the watchtower.
    // A custom scene has no firing script and can be previewed in a few ticks.
    if scene_path.len == 0 && smoke_frames <= 10 { smoke_frames = 100; }
    let snap_frame = min(10, smoke_frames - 1);
    var bp = scenarios::Blueprint { .. };
    var initial_scene: u8[>..] = [];
    var editor_file: u8[>..] = [];
    if scene_path.len > 0 {
        if stat_kind(scene_path, true) != 1 || stat_size(scene_path, true) > scenarios::MAX_SCENE_BYTES ||
           !read_file(scene_path, initial_scene) || !scenarios::deserialize(initial_scene, bp) {
            write_stderr(str("Invalid Breach scene: ", scene_path, "\n"));
            exit(2);
        }
        if bp.visuals.len > 0 && asset_path.len > 0 {
            write_stderr("This scene already binds models. Omit --asset.\n");
            exit(2);
        }
        for v in bp.visuals {
            if !scene_assets::available(scene_path,v) {
                write_stderr(str("Invalid or unavailable scene visual: ",v.file[..],"\n"));
                exit(2);
            }
        }
        format(editor_file, scene_assets::directory(scene_path), "/custom_scene.kxscene");
    } else {
        editor_file.append("feedback/custom_scene.kxscene");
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
    var ui_state = hud::State { .. };
    ui_state.weather = init_weather;
    ui_state.debug_mode = init_debug;
    ui_state.taa_enabled = init_taa;
    ui_state.weapon = init_weapon;
    if init_weather == render3d::WEATHER_DUSK { ui_state.sun_elev = 0.16; }
    var sync = sync_client::Client { .. };
    var udp_log = net_sync::Log { .. };
    var peer = net_udp::Predictor { .. };
    var udp = udp_room::Room { log: udp_log, remote: peer, .. };
    defer udp_room::close(udp);
    var remote_evs: net_sync::Event[>..] = [];
    var mat_lib = materials::Library { .. };
    materials::init_defaults(mat_lib);
    var wstream = world_stream::Streamer { .. };
    var landscape = scenery::Cache { .. };
    var prof = profiler::Tracker { .. };
    var history = scenarios::History { .. };
    if cockpit { ui_state.control_mode = hud::MODE_VEHICLE; }
    phys.wheel_hz = wheel_hz;

    engine3d::init(dest, tf, phys, vfx, gfx3d, mix, true, !smoke, false, workers);
    defer engine3d::shutdown(phys, gfx3d, mix);
    // Watchtower Bunker interior acoustic reverb zone (auto-warms & deepens reverb inside concrete walls!)
    let _ = audio_mix::add_reverb_zone(mix, float3 { 0.0, 2.0, 0.0 }, 8.5, 0.52, 3400.0);
    render3d::upload_materials(gfx3d, mat_lib);
    var imported = gltf::Asset { .. };
    var binding = scene_visual::State { transient: asset_path.len > 0, .. };
    if bp.visuals.len > 0 {
        if !scene_visual::prepare(binding, imported, gfx3d, bp, scene_path) {
            visual_failed = true;
            write_stderr("Unable to upload scene visual\n");
            return;
        }
        hud::sync_visual(ui_state,scenarios::first_visual(bp));
    }
    if asset_path.len > 0 {
        var bytes: u8[>..] = [];
        if !read_file(asset_path, bytes) || !gltf::parse_asset(bytes, imported)
           || !render3d::upload_asset(gfx3d, imported, float3 { 0.0, 4.0, 8.0 }, 3.0) {
            visual_failed = true;
            write_stderr(str("Unable to read or decode glTF asset: ", asset_path, "\n"));
            return;
        }
    }
    if trace_path.len > 0 {
        let header = "sample,time_s,wheel,x_m,y_m,z_m,hit,surface_y_m,clearance_m,compression_m,grounded,surface_id\n";
        if !write_file(trace_path, header) {
            write_stderr(str("Cannot create telemetry file: ", trace_path, "\n"));
            return;
        }
    }
    if !smoke || hud_snap.len > 0 { hud::init(ui_state); }
    defer hud::shutdown(ui_state);
    if udp_port > 0 {
        if !udp_room::open(udp, sync, udp_hosting, udp_port, client_id) {
            write_stderr("Unable to open loopback UDP room, check the port and client ID\n");
            return;
        }
        if smoke {
            let deadline = clock_ns() + 10000000000;
            while !udp.ready && clock_ns() < deadline {
                var changed = false;
                let _ = udp_room::poll(udp, sync, remote_evs, changed);
                if !udp.ready { sleep_ms(5); }
            }
            if !udp.ready {
                write_stderr("Loopback UDP handshake timed out\n");
                return;
            }
        }
    } else if connect_host.len > 0 {
        if sync_client::connect(sync, connect_host, connect_port, client_id) {
            hud::toast(ui_state, str("LAN synced: seat ", sync.seat, " epoch ", sync.epoch));
        } else {
            hud::toast(ui_state, str("LAN connect failed: ", connect_host, ":", connect_port));
        }
    }

    if initial_scene.len > 0 {
        ui_state.scenario = bp.id;
        ui_state.weld_strength = bp.weld_strength;
        if !weather_override {
            ui_state.weather = bp.weather;
            ui_state.sun_elev = bp.sun_elev;
        }
        spawn_from_blueprint(bp, bp.weld_strength, dest, tf, phys, vfx, workers);
    } else {
        load_scenario(bp, scenarios::WATCHTOWER, ui_state.weld_strength, dest, tf, phys, vfx, workers);
    }
    var cam_pos = bp.cam_pos;
    var cam_yaw = bp.cam_yaw;
    var cam_pitch = bp.cam_pitch;
    var cbody = char_body::Body { pos: cam_pos, .. };
    var prev_ctrl_mode: i64 = ui_state.control_mode;
    var imap = input_map::Map { .. };
    let _ = input_map::add_action(imap, "move_fwd", 0.05);
    let _ = input_map::add_action(imap, "move_back", 0.05);
    let _ = input_map::add_action(imap, "move_left", 0.05);
    let _ = input_map::add_action(imap, "move_right", 0.05);
    let _ = input_map::add_action(imap, "move_up", 0.05);
    let _ = input_map::add_action(imap, "move_down", 0.05);
    let _ = input_map::add_action(imap, "sprint", 0.05);
    let _ = input_map::add_action(imap, "jump", 0.05);

    var fps_smooth: f32 = 60.0;
    var frame_idx: i64 = 0;
    var before_sample: u8[>..] = [];

    while gfx::frame() {
        let frame_dt = if smoke { physics3d::TICK_DT } else { gfx::delta_time() as f32 };
        let raw_dt = clamp(frame_dt, 0.0, 0.05);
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
            if !ui_state.feedback_open && !ui_state.editing_file {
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
                if gfx::key_pressed("C") && ui_state.control_mode == hud::MODE_VEHICLE {
                    cockpit = !cockpit;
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
                if gfx::key_pressed("L") {
                    ui_state.weather = (ui_state.weather + 1) % 3;
                    ui_state.sun_elev = if ui_state.weather == render3d::WEATHER_DUSK { 0.16 }
                                        else if ui_state.weather == render3d::WEATHER_STORM { 0.55 }
                                        else { 0.42 };
                    hud::toast(ui_state, str("Atmosphere: ", hud::weather_label(ui_state.weather)));
                }
                if gfx::key_pressed("R") {
                    if !sync.connected || sync.seat == 1 {
                        if sync.connected { let _ = udp_room::request_reset(udp, sync, ui_state.scenario); }
                        load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers, initial_scene);
                        hud::sync_visual(ui_state,scenarios::first_visual(bp));
                        render3d::clear_decals(gfx3d);
                        scenarios::clear_history(history);
                        cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
                        cbody = char_body::Body { pos: cam_pos, .. };
                    } else {
                        hud::toast(ui_state, "LAN reset is host-only (Seat 1)");
                    }
                }
                if gfx::key_pressed("G") {
                    let _ = physics3d::detonate_all_c4(phys, dest, ui_state.blast_power);
                    if sync.connected {
                        let _ = udp_room::submit_event(udp, sync, net_sync::EVT_C4_DETONATE, 0, 0, 0,
                                                          round(ui_state.blast_power) as i64);
                    }
                }
            }
        }

        // Camera & Movement (Free-Cam / FPS Capsule Walk / Armored Vehicle)
        let ui_busy = !smoke && hud::wants_input(ui_state);
        if !smoke && !ui_state.feedback_open && !ui_state.editing_file {
            if ui_state.mouse_locked || (gfx::mouse_down(gfx::MOUSE_RIGHT) && !ui_busy) {
                let d = gfx::mouse_delta();
                cam_yaw += d.x * 0.0032;
                cam_pitch = clamp(cam_pitch - d.y * 0.0032, -1.35, 1.35);
            }
            let fwd, right = camera_basis(cam_yaw, cam_pitch);
            var wish_strafe: f32 = 0.0;
            if ui_state.control_mode != prev_ctrl_mode {
                if ui_state.control_mode == hud::MODE_WALK {
                    cbody = char_body::Body { pos: cam_pos, .. };
                }
                prev_ctrl_mode = ui_state.control_mode;
            }
            input_map::begin_frame(imap, raw_dt);
            if !ui_busy {
                input_map::set_action_raw(imap, "move_fwd",   if gfx::key_down("W") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "move_back",  if gfx::key_down("S") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "move_right", if gfx::key_down("D") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "move_left",  if gfx::key_down("A") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "move_up",    if gfx::key_down("E") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "move_down",  if gfx::key_down("Q") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "sprint",     if gfx::key_down("Left Shift") { 1.0 } else { 0.0 });
                input_map::set_action_raw(imap, "jump",       if gfx::key_down("Space") { 1.0 } else { 0.0 }, 0.12);
            }
            let mv = input_map::get_vector(imap, "move_left", "move_right", "move_back", "move_fwd");
            if ui_state.control_mode == hud::MODE_VEHICLE && phys.vehicle.active {
                physics3d::drive_vehicle(phys, mv.y, mv.x, input_map::is_action_pressed(imap, "jump"));
                phys.vehicle.turret_yaw = cam_yaw;
                let vpos = phys.vehicle.chassis_tf.p;
                cam_pos = vpos - fwd * float3 { 9.0, 9.0, 9.0 } + float3 { 0.0, 4.2, 0.0 };
            } else if ui_state.control_mode == hud::MODE_WALK {
                physics3d::drive_vehicle(phys, 0.0, 0.0, true);
                let spd: f32 = if input_map::is_action_pressed(imap, "sprint") { 11.5 } else { 6.5 };
                let h_fwd = normalize(float3 { fwd.x, 0.0, fwd.z });
                let wish_v = (h_fwd * float3 { mv.y, mv.y, mv.y } + right * float3 { mv.x, mv.x, mv.x }) * float3 { spd, spd, spd };
                wish_strafe = -mv.x;
                if length(mv) > 0.05 { cfg.walk_bob += raw_dt * 11.0; }
                let do_jump = (cbody.on_floor || cbody.coyote_timer > 0.0) && input_map::consume_buffered(imap, "jump");
                physics3d::step_character_body(phys, tf, cbody, wish_v, do_jump, raw_dt);
                cam_pos = cbody.pos;
            } else {
                physics3d::drive_vehicle(phys, 0.0, 0.0, true);
                let spd: f32 = if input_map::is_action_pressed(imap, "sprint") { 20.0 } else { 10.5 };
                let vy = input_map::get_axis(imap, "move_down", "move_up");
                cam_pos = cam_pos + (fwd * float3 { mv.y, mv.y, mv.y } + right * float3 { mv.x, mv.x, mv.x }) * float3 { spd * raw_dt, spd * raw_dt, spd * raw_dt };
                cam_pos.y = max(1.1, cam_pos.y + vy * spd * raw_dt);
                wish_strafe = -mv.x;
                if length(mv) > 0.05 { cfg.walk_bob += raw_dt * 6.5; }
                cam_pos.y = max(terrain::sample_height(tf, cam_pos.x, cam_pos.z) + 1.0, cam_pos.y);
            }
            cfg.strafe_tilt = cfg.strafe_tilt + (wish_strafe - cfg.strafe_tilt) * clamp(raw_dt * 10.0, 0.0, 1.0);
        }

        cfg.cockpit = cockpit && ui_state.control_mode == hud::MODE_VEHICLE && phys.vehicle.active;
        if cfg.cockpit {
            set_cockpit_camera(phys.vehicle, cam_pos, cam_yaw, cam_pitch);
            phys.vehicle.turret_yaw = cam_yaw;
        }
        let fwd, right = camera_basis(cam_yaw, cam_pitch);

        // Saved scenes can have arbitrary geometry. Preview them without
        // driving or firing the watchtower-specific demolition script.
        if smoke && initial_scene.len == 0 {
            physics3d::drive_vehicle(phys, 0.85, 0.0, false);
            if frame_idx == 15 && (udp_port == 0 || udp_hosting) {
                let aim = normalize(float3 { 3.2, 1.2, 3.2 } - bp.cam_pos);
                physics3d::spawn_rpg(phys, bp.cam_pos, aim, 120.0);
            }
            if frame_idx == 28 && (udp_port == 0 || !udp_hosting) {
                let aim = normalize(float3 { -3.2, 1.2, 3.2 } - bp.cam_pos);
                physics3d::spawn_rpg(phys, bp.cam_pos, aim, 120.0);
            }
        } else if !smoke && !ui_busy && gfx::mouse_pressed(gfx::MOUSE_LEFT) {
            if ui_state.editor_mode {
                let hit = physics3d::raycast(phys, cam_pos, fwd, 90.0);
                if hit.hit && phys.blocks.len < physics3d::MAX_BLOCKS {
                    hud::capture_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                    scenarios::checkpoint(history, bp, true);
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
                particles::add_flash(vfx, muz, float3 { 1.0, 0.72, 0.28 }, 42.0, 9.0, 0.14);
                physics3d::spawn_rpg(phys, muz, dir, ui_state.blast_power * 1.2, 58.0);
            } else if ui_state.weapon == scenarios::WEAPON_RIFLE {
                cfg.recoil = 0.45;
                audio_mix::trigger(mix, audio_mix::SFX_RIFLE, cam_pos, 96.0, 2.0,
                                   0.95 + particles::audio_random(vfx) * 0.1, false);
                particles::add_flash(vfx, cam_pos + fwd * float3 { 1.0, 1.0, 1.0 },
                                     float3 { 1.0, 0.82, 0.45 }, 16.0, 5.0, 0.07);
                let hit, pt, nrm = physics3d::fire_rifle(phys, dest, cam_pos, fwd);
                if hit {
                    particles::emit_chip(vfx, pt, nrm);
                    render3d::add_decal(gfx3d, pt, nrm, 0.36, 0);
                    ui_state.hit_timer = 0.16;
                    if sync.connected {
                        let _ = udp_room::submit_event(udp, sync, net_sync::EVT_RIFLE,
                                                          to_mm(pt.x), to_mm(pt.y), to_mm(pt.z), 1);
                    }
                }
            } else if ui_state.weapon == scenarios::WEAPON_RPG {
                cfg.recoil = 1.0;
                audio_mix::trigger(mix, audio_mix::SFX_RPG_FIRE, cam_pos, 102.0, 3.0, 0.96, false);
                particles::add_flash(vfx, cam_pos + fwd * float3 { 1.2, 1.2, 1.2 },
                                     float3 { 1.0, 0.58, 0.18 }, 32.0, 7.5, 0.12);
                physics3d::spawn_rpg(phys, cam_pos, fwd, ui_state.blast_power);
            } else if ui_state.weapon == scenarios::WEAPON_C4 {
                let ok, pt = physics3d::plant_c4(phys, cam_pos, fwd);
                if ok {
                    audio_mix::trigger(mix, audio_mix::SFX_C4_PLANT, pt, 82.0, 3.0);
                    if sync.connected {
                        let _ = udp_room::submit_event(udp, sync, net_sync::EVT_C4_PLANT,
                                                          to_mm(pt.x), to_mm(pt.y), to_mm(pt.z), 1);
                    }
                }
            } else {
                let hit = physics3d::raycast(phys, cam_pos, fwd, 120.0);
                if hit.hit {
                    let bp_pt = hit.point + hit.normal * float3 { 0.4, 0.4, 0.4 };
                    let pwr = ui_state.blast_power * 1.15;
                    physics3d::detonate(phys, dest, bp_pt, pwr, 8.5);
                    if sync.connected {
                        let _ = udp_room::submit_event(udp, sync, net_sync::EVT_DETONATE,
                                                          to_mm(bp_pt.x), to_mm(bp_pt.y), to_mm(bp_pt.z),
                                                          round(pwr) as i64);
                    }
                }
            }
        }

        cfg.time_scale = ui_state.time_scale;
        cfg.sun_elev = ui_state.sun_elev;
        cfg.weather = ui_state.weather;
        cfg.debug_mode = ui_state.debug_mode;
        cfg.taa_enabled = ui_state.taa_enabled;
        cfg.quality_tier = ui_state.quality_tier;
        cfg.show_viewmodel = (force_viewmodel || !smoke) && !ui_state.editor_mode && ui_state.control_mode != hud::MODE_VEHICLE;
        cfg.weapon_id = ui_state.weapon;
        cfg.c4_armed = phys.c4s.len;
        cfg.editor_preview_active = false;
        if !smoke && ui_state.editor_mode && !ui_busy {
            let phit = physics3d::raycast(phys, cam_pos, fwd, 90.0);
            if phit.hit {
                let half = if ui_state.editor_mat == destruction::MAT_EXPLOSIVE { float3 { 0.44, 0.72, 0.44 } }
                           else { float3 { 0.75, 0.75, 0.75 } };
                cfg.editor_preview_active = true;
                cfg.editor_preview_pos = phit.point + phit.normal * half;
                cfg.editor_preview_half = half;
            }
        }
        mix.muted = ui_state.muted;
        audio_bus::set_bus_volume_db(mix.bus_rack, audio_bus::BUS_MASTER, ui_state.master_db);
        audio_bus::set_bus_volume_db(mix.bus_rack, audio_bus::BUS_SFX, ui_state.sfx_db);
        audio_bus::set_bus_volume_db(mix.bus_rack, audio_bus::BUS_AMB, ui_state.amb_db);
        audio_bus::set_bus_mute(mix.bus_rack, audio_bus::BUS_SFX, ui_state.sfx_mute);
        audio_bus::set_bus_solo(mix.bus_rack, audio_bus::BUS_AMB, ui_state.amb_solo);
        let prev_broken = dest.broken_welds;
        let prev_dets = dest.detonations;
        engine3d::step(cfg, dest, tf, phys, vfx, gfx3d, mix, raw_dt, cam_pos, right);
        if !smoke {
            let new_broken = dest.broken_welds - prev_broken;
            let new_dets = dest.detonations - prev_dets;
            if new_dets > 0 {
                hud::push_score(ui_state, new_dets * 150, "CHAIN DETONATION");
            } else if new_broken >= 12 {
                hud::push_score(ui_state, new_broken * 10, "STRUCTURAL COLLAPSE");
            } else if new_broken > 0 {
                hud::push_score(ui_state, new_broken * 10, "STRUCTURAL BREACH");
            }
        }
        if trace_path.len > 0 && !append_wheel_trace(trace_path, phys) {
            write_stderr(str("Unable to append telemetry file: ", trace_path, "\n"));
            trace_path.clear();
        }
        if sync.connected {
            for bl in phys.blasts {
                if !bl.projectile { continue; }
                let _ = udp_room::submit_event(udp, sync, net_sync::EVT_DETONATE,
                                                  to_mm(bl.point.x), to_mm(bl.point.y), to_mm(bl.point.z),
                                                  round(bl.power) as i64);
            }
            sync.poll_accum += raw_dt;
            if udp_port > 0 || sync.poll_accum >= 0.15 {
                sync.poll_accum = 0.0;
                var ep_changed = false;
                if udp_room::poll(udp, sync, remote_evs, ep_changed) {
                    if ep_changed {
                        if udp_port > 0 { ui_state.scenario = udp.log.scenario; }
                        if ui_state.scenario != bp.id { initial_scene.clear(); }
                        load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers, initial_scene);
                        hud::sync_visual(ui_state,scenarios::first_visual(bp));
                        cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
                        cbody = char_body::Body { pos: cam_pos, .. };
                        scenarios::clear_history(history);
                        render3d::clear_decals(gfx3d);
                        hud::toast(ui_state, str("LAN host reset -> Epoch ", sync.epoch));
                    }
                    for ev in remote_evs {
                        if ev.client != sync.client_id {
                            apply_remote_event(ev, dest, tf, phys, vfx, mix);
                        }
                    }
                }
            }
        }
        if udp_port > 0 {
            let driving = (smoke || ui_state.control_mode == hud::MODE_VEHICLE) && phys.vehicle.active;
            udp_room::movement(udp, if driving { phys.vehicle.chassis_tf.p } else { cam_pos }, phys.ticks);
            cfg.peer_visible = udp.ready && udp.remote.reconciles > 0;
            if cfg.peer_visible {
                let x = udp.remote.state.pos_x_mm / 1000.0;
                let z = udp.remote.state.pos_z_mm / 1000.0;
                cfg.peer_pos = float3 { x, terrain::sample_height(tf, x, z) + 1.0, z };
            }
        }
        let scaled_dt = clamp(raw_dt, 0.0, 0.05) * clamp(cfg.time_scale, 0.05, 2.0);
        if cfg.cockpit { set_cockpit_camera(phys.vehicle, cam_pos, cam_yaw, cam_pitch); }
        let view_dir, _ = camera_basis(cam_yaw, cam_pitch);
        let t_rdr0 = clock_ns();
        scenery::update(landscape, wstream, cam_pos);
        if binding.transient && imported.animations.len > 0 && !render3d::animate_asset(gfx3d, imported, 0, cfg.time_sec) {
            visual_failed = true;
            write_stderr("Unable to update glTF animation\n");
            return;
        }
        let replaced, posed = scene_visual::pose(binding, imported, gfx3d, bp, editor_file, phys, dest, cfg.time_sec);
        if !posed {
            visual_failed = true;
            write_stderr("Unable to position scene visual\n");
            return;
        }
        engine3d::render(cfg, dest, tf, phys, vfx, gfx3d, boxes, cam_pos,
                         cam_pos + view_dir * float3 { 20.0, 20.0, 20.0 }, scaled_dt, landscape, replaced, binding.hosts);
        let rdr_ms = ((clock_ns() - t_rdr0) as f32) / 1000000.0;
        profiler::record(prof, profiler::FrameSample {
            total_ms: frame_dt * 1000.0,
            phys_ms: phys.last_step_ms,
            render_ms: rdr_ms,
            draw_calls: gfx3d.last_draw_calls,
            lights: gfx3d.last_lights,
            decals: min(gfx3d.decal_cursor, render3d::MAX_DECALS),
        });
        let ps = profiler::summarize(prof);

        if !smoke || (hud_snap.len > 0 && frame_idx >= snap_frame - 1 && frame_idx <= snap_frame) {
            let aim = physics3d::raycast(phys, cam_pos, view_dir, 140.0);
            var aim_hp: i64 = 100;
            var aim_dist: f32 = 0.0;
            var aim_hit = false;
            var aim_uid: i64 = 0;
            if aim.hit {
                let bid = (physics::user_data(physics::body(aim.shape)) as i64) - 1;
                if bid >= 0 && bid < bp.blocks.len && bid < phys.blocks.len && !phys.blocks[bid].fragmented &&
                   bp.blocks[bid].mat != destruction::MAT_GROUND {
                    aim_uid = bp.blocks[bid].uid;
                }
                if bid >= 0 && bid < phys.blocks.len && phys.blocks[bid].dynamic {
                    aim_hit = true;
                    aim_dist = length(aim.point - cam_pos);
                    aim_hp = round((1.0 - destruction::damage_ratio(dest, bid)) * 100.0) as i64;
                }
            }
            let tel = hud::Telemetry {
                fps: fps_smooth,
                frame_ms: frame_dt * 1000.0,
                phys_ms: phys.last_step_ms,
                workers: phys.workers,
                total_bodies: physics::counters(phys.world).body_count,
                awake_bodies: physics3d::awake_count(phys),
                intact_welds: destruction::intact_welds(dest),
                total_welds: dest.welds.len,
                craters: tf.crater_count,
                particles: vfx.items.len,
                c4_armed: phys.c4s.len,
                hdr_db: mix.hdr.ceiling_db,
                integrity_pct: round(destruction::integrity_ratio(dest) * 100.0) as i64,
                aim_hit: aim_hit,
                aim_uid: aim_uid,
                visual_count: bp.visuals.len,
                aim_bound: scenarios::visual_index(bp,aim_uid) >= 0,
                aim_dist: aim_dist,
                aim_hp_pct: aim_hp,
                cam_yaw: cam_yaw,
                recoil: cfg.recoil,
                net_connected: sync.connected,
                net_udp: udp_port > 0,
                net_ready: udp.ready,
                net_seat: sync.seat,
                net_epoch: sync.epoch,
                net_seq: sync.last_seq,
                net_digest: sync.digest,
                draw_calls: gfx3d.last_draw_calls,
                active_lights: gfx3d.last_lights,
                decals: min(gfx3d.decal_cursor, render3d::MAX_DECALS),
                stream_cells: wstream.resident.len,
                resident_props: landscape.props.len,
                submitted_props: landscape.submitted,
                render_ms: ps.render_ms,
                frame_p95_ms: ps.p95_ms,
                drawn_inst: gfx3d.last_drawn,
                culled_inst: gfx3d.last_culled,
                undo_depth: undo_redo::undo_depth(history.edits),
                redo_depth: undo_redo::redo_depth(history.edits),
                master_vu_pct: clamp(round((mix.bus_rack.buses[audio_bus::BUS_MASTER].peak_db + 60.0) * 1.66) as i64, 0, 100),
                sfx_vu_pct:    clamp(round((mix.bus_rack.buses[audio_bus::BUS_SFX].peak_db + 60.0) * 1.66) as i64, 0, 100),
                amb_vu_pct:    clamp(round((mix.bus_rack.buses[audio_bus::BUS_AMB].peak_db + 60.0) * 1.66) as i64, 0, 100),
                reverb_pct:    clamp(round(mix.active_reverb_wet * 100.0) as i64, 0, 100),
            };
            let act = hud::draw(ui_state, tel, raw_dt);
            if act.switch_scenario >= 0 {
                if !sync.connected || sync.seat == 1 {
                    ui_state.scenario = act.switch_scenario;
                    initial_scene.clear();
                    if sync.connected { let _ = udp_room::request_reset(udp, sync, ui_state.scenario); }
                    load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                    hud::sync_visual(ui_state,scenarios::first_visual(bp));
                    render3d::clear_decals(gfx3d);
                    scenarios::clear_history(history);
                    cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
                    cbody = char_body::Body { pos: cam_pos, .. };
                } else {
                    hud::toast(ui_state, "LAN scenario switch is host-only (Seat 1)");
                }
            }
            if act.reset_requested {
                if !sync.connected || sync.seat == 1 {
                    if sync.connected { let _ = udp_room::request_reset(udp, sync, ui_state.scenario); }
                    load_scenario(bp, ui_state.scenario, ui_state.weld_strength, dest, tf, phys, vfx, workers, initial_scene);
                    hud::sync_visual(ui_state,scenarios::first_visual(bp));
                    render3d::clear_decals(gfx3d);
                    scenarios::clear_history(history);
                    cam_pos = bp.cam_pos; cam_yaw = bp.cam_yaw; cam_pitch = bp.cam_pitch;
                    cbody = char_body::Body { pos: cam_pos, .. };
                } else {
                    hud::toast(ui_state, "LAN reset is host-only (Seat 1)");
                }
            }
            if act.detonate_c4 {
                let _ = physics3d::detonate_all_c4(phys, dest, ui_state.blast_power);
                if sync.connected {
                    let _ = udp_room::submit_event(udp, sync, net_sync::EVT_C4_DETONATE, 0, 0, 0,
                                                      round(ui_state.blast_power) as i64);
                }
            }
            if act.export_feedback {
                hud::save_feedback(ui_state, tel);
            }
            if act.inspect_visual {
                let at = scenarios::visual_index(bp,aim_uid);
                if at >= 0 { hud::sync_visual(ui_state,bp.visuals[at]); }
                else { hud::toast(ui_state,"Aim at a bound block"); }
            }
            if act.bind_visual || act.remove_visual {
                hud::capture_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                if hud::edit_visual(ui_state, binding, imported, gfx3d, bp, editor_file, history, aim_uid, act.remove_visual) {
                    hud::toast(ui_state, if act.remove_visual { "Model removed" } else { "Bound model to aimed block" });
                } else if binding.transient {
                    hud::toast(ui_state, "Restart without --asset to bind a model");
                } else if act.bind_visual && bp.visuals.len >= scenarios::MAX_VISUALS &&
                          scenarios::visual_index(bp,aim_uid) < 0 {
                    hud::toast(ui_state,"16 models bound. Remove one to free a slot.");
                } else {
                    hud::toast(ui_state, "Check target and model file in the scene directory");
                }
            }
            if act.save_scene {
                hud::capture_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                if hud::save_blueprint(bp, editor_file) {
                    hud::toast(ui_state, str("Saved ", editor_file));
                } else {
                    hud::toast(ui_state, "Cannot save scene. Check model and output directory");
                }
            }
            if act.load_scene {
                if hud::load_blueprint(binding, imported, gfx3d, bp, editor_file, initial_scene) {
                    hud::restore_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                    cbody = char_body::Body { pos: cam_pos, .. };
                    spawn_from_blueprint(bp, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                    scenarios::clear_history(history);
                    render3d::clear_decals(gfx3d);
                    hud::toast(ui_state, str("Loaded ", editor_file));
                } else {
                    hud::toast(ui_state, "Cannot load scene. Check file and visual dependency");
                }
            }
            if act.undo_requested || act.redo_requested {
                hud::capture_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                let restored = scene_visual::restore(binding, imported, gfx3d, bp, editor_file, history, act.undo_requested);
                if restored {
                    hud::restore_scene(ui_state, bp, cam_pos, cam_yaw, cam_pitch);
                    cbody = char_body::Body { pos: cam_pos, .. };
                    spawn_from_blueprint(bp, ui_state.weld_strength, dest, tf, phys, vfx, workers);
                    render3d::clear_decals(gfx3d);
                    hud::toast(ui_state, if act.undo_requested { "FrostEd Undo" } else { "FrostEd Redo" });
                } else {
                    hud::toast(ui_state, "No valid snapshot or model unavailable");
                }
            }
            if act.reload_materials {
                var mtext: u8[>..] = [];
                if read_file("feedback/materials.kmat", mtext) {
                    let applied = materials::parse_kmat(mtext, mat_lib);
                    if applied > 0 {
                        render3d::upload_materials(gfx3d, mat_lib);
                        hud::toast(ui_state, str("Hot-reloaded ", applied, " materials from feedback/materials.kmat"));
                    } else {
                        hud::toast(ui_state, "No valid material changes in feedback/materials.kmat");
                    }
                } else {
                    let _ = make_dir("feedback");
                    var dump: u8[>..] = [];
                    materials::serialize_kmat(mat_lib, dump);
                    let _ = write_file("feedback/materials.kmat", dump);
                    hud::toast(ui_state, "Wrote default feedback/materials.kmat (edit & click Reload)");
                }
            }
        }

        if smoke && frame_idx == snap_frame {
            if hud_snap.len > 0 {
                gfx::flush();
                assert(gfx::screenshot(hud_snap));
                print("rendered ", hud_snap);
                // A HUD-only snapshot can finish early. Other requested outputs and
                // the custom scene or network smoke checks still need the full run.
                if before_path.len == 0 && mid_path.len == 0 && after_path.len == 0 &&
                   trace_path.len == 0 && initial_scene.len == 0 && udp_port == 0 { break; }
            }
            if before_path.len > 0 { assert(gfx::screenshot(before_path)); }
            before_sample = gfx::read_pixels(gfx::screen());
        }
        if smoke && frame_idx == 58 && mid_path.len > 0 {
            assert(gfx::screenshot(mid_path));
        }
        frame_idx += 1;
        // Headless frames have no swapchain to throttle submission. Bound the
        // number of render targets the GPU can keep in flight during smoke tests.
        if smoke && frame_idx % 3 == 0 { gfx::flush(); }
        if smoke && frame_idx >= smoke_frames {
            if udp_port > 0 {
                let missing_blast = initial_scene.len == 0 && (sync.last_seq < 2 || udp.remote_events < 1);
                if missing_blast || !udp_room::converged(udp) {
                    if frame_idx < smoke_frames + 300 {
                        sleep_ms(10);
                        continue;
                    }
                    write_stderr("Loopback UDP smoke did not converge\n");
                    return;
                }
                for _k in 3 {
                    udp_room::broadcast(udp, sync);
                    sleep_ms(10);
                }
                print("ok udp game: seat=", sync.seat, " epoch=", sync.epoch, " seq=", sync.last_seq,
                      " digest=", sync.digest, " remote=", udp.remote_events, " reconciles=", udp.remote.reconciles);
            }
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
            if initial_scene.len > 0 {
                assert(phys.ticks > 0 && phys.blocks.len == bp.blocks.len && dest.welds.len == bp.welds.len);
                for v, i in bp.visuals {
                    let host = binding.hosts[i];
                    print("ok breach visual: uid=",v.uid," scale=",v.scale,
                          " draws=",scene_visual::draw_count(gfx3d,i)," animated=",i == 0 && imported.animations.len > 0,
                          " start_y=",bp.blocks[host].pos.y," end_y=",phys.transforms[host].p.y);
                }
                print("ok breach scene: id=", bp.id, " blocks=", bp.blocks.len, " welds=", bp.welds.len,
                      " weather=", ui_state.weather, " seed=", bp.seed, " ticks=", phys.ticks, " pixels=", non_zero);
                break;
            }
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
