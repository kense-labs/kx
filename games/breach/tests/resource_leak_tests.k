// Automated zero-leak & anti-zombie stress suite for KX games:
//   1. GPU (119 handles across resizes & double-init) + Nuklear UI zero-leak proof
//   2. Box3D world/crater/shard/C4/RPG/vehicle churn & hard capacity caps
//   3. Offline HDR audio sound/voice saturation & clean release
//   4. Managed subprocess timeout kill-escalation, double-start reap, & anti-zombie proof
import std;
import vec;
import os;
import net;
import gfx;
import gfx.audio;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.geometry;
import engine.domain.char_body;
import engine.domain.audio_bus;
import engine.infrastructure.transport;
import engine.infrastructure.udp_transport;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.audio_mix;
import engine.interfaces.engine3d;
import games.breach.domain.scenarios;
import games.breach.presentation.hud;

fn test_gpu_and_ui_zero_leak() {
    assert(gfx::open_headless(1280, 720, 0));
    defer gfx::close();

    var gfx3d = render3d::Renderer3D { .. };
    var ui_state = hud::State { .. };
    render3d::init(gfx3d);
    hud::init(ui_state);
    let baseline = render3d::live_handles(gfx3d);
    assert(baseline == 123); // 128 -> 123 via Live RDG Transient VRAM Aliasing (17 logical -> 12 physical, 48% transient VRAM saved!)
    assert(hud::live_handles(ui_state) == 1);

    // Custom mesh register + release must be strictly zero-leak.
    var cm = geometry::MeshData { .. };
    geometry::build_bevel_box(cm, float3 { 1.0, 1.0, 1.0 }, 0.08, 2);
    let mid = render3d::register_mesh(gfx3d, cm);
    assert(mid >= 0 && render3d::live_handles(gfx3d) == baseline + 2);
    render3d::release_mesh(gfx3d, mid);
    assert(render3d::live_handles(gfx3d) == baseline);

    // SubViewport offscreen render-target create + release must be strictly zero-leak.
    let svp = render3d::create_subviewport(gfx3d, 256, 256, false);
    assert(svp >= 0 && render3d::live_handles(gfx3d) == baseline + 2);
    render3d::release_subviewport(gfx3d, svp);
    assert(render3d::live_handles(gfx3d) == baseline);

    // Repeated viewport resizes must release old RTs and keep live GPU handle count constant.
    render3d::ensure_targets(gfx3d, 640, 360);
    assert(render3d::live_handles(gfx3d) == baseline);
    render3d::ensure_targets(gfx3d, 1920, 1080);
    assert(render3d::live_handles(gfx3d) == baseline);
    render3d::ensure_targets(gfx3d, 800, 600);
    assert(render3d::live_handles(gfx3d) == baseline);
    render3d::ensure_targets(gfx3d, 1280, 720);
    assert(render3d::live_handles(gfx3d) == baseline);

    // Real Headless GPU Breach HUD composited over live 3D Watchtower scene + non-zero pixel check!
    var b_dest = destruction::State { .. };
    var b_tf = terrain::Field { .. };
    var b_phys = physics3d::World3D { .. };
    var b_vfx = particles::Pool { .. };
    var b_bp = scenarios::Blueprint { .. };
    var b_boxes: render3d::BoxInstance[>..] = [];
    var b_cfg = engine3d::Config { .. };
    scenarios::build(b_bp, scenarios::WATCHTOWER);
    engine3d::reset_world(b_dest, b_tf, b_phys, b_vfx, 2048, 4);
    for blk in b_bp.blocks {
        let _ = physics3d::spawn_block(b_phys, b_dest, blk.pos, blk.half, blk.mat, blk.dynamic, blk.load_bearing, blk.tint);
    }
    physics3d::spawn_vehicle(b_phys, b_bp.vehicle_pos, -0.62);
    if b_phys.bodies.len > 0 {
        b_phys.transforms.resize(b_phys.bodies.len, physics::transform_identity);
        physics::transforms(b_phys.bodies, b_phys.transforms);
    }
    let _ = gfx::frame();
    engine3d::render(b_cfg, b_dest, b_tf, b_phys, b_vfx, gfx3d, b_boxes,
                     b_bp.cam_pos, float3 { 0.0, 3.0, 0.0 }, 1.0 / 60.0);
    let tel = hud::Telemetry {
        fps: 60.0, total_bodies: b_phys.blocks.len, awake_bodies: 12, intact_welds: 251, total_welds: 251,
        draw_calls: gfx3d.last_draw_calls, drawn_inst: gfx3d.last_drawn, culled_inst: gfx3d.last_culled,
        integrity_pct: 100, master_vu_pct: 72, sfx_vu_pct: 64, amb_vu_pct: 28, reverb_pct: 48, ..
    };
    let _ = hud::draw(ui_state, tel, 1.0 / 60.0);
    gfx::flush();
    let hud_px = gfx::read_pixels(gfx::screen());
    var hud_lit: i64 = 0;
    var pi: i64 = 0;
    while pi + 3 < hud_px.len {
        if hud_px[pi] > 12 || hud_px[pi + 1] > 12 || hud_px[pi + 2] > 12 { hud_lit += 1; }
        pi += 4;
    }
    assert(hud_lit > 150000);
    let _ = gfx::screenshot("build/breach_hud_e2e.png");
    physics3d::shutdown(b_phys);
    assert(physics3d::live_handles(b_phys) == 0);

    // A queued burst and the prior frame's temporal state belong to the old scene.
    render3d::queue_gpu_burst(gfx3d, float3 { 1.0, 2.0, 3.0 }, 100.0);
    assert(gfx3d.pending_burst && gfx3d.burst_count > 0);
    // Double-init must cleanly release prior GPU & UI handles before re-creating.
    render3d::init(gfx3d);
    assert(!gfx3d.pending_burst && gfx3d.burst_count == 0 && gfx3d.gpu_cursor == 0);
    assert(!gfx3d.has_history && !gfx3d.hist_flip && gfx3d.taa_frame == 0);
    assert(gfx3d.prev_jitter.x == 0.0 && gfx3d.prev_jitter.y == 0.0);
    assert(gfx3d.last_draw_calls == 0 && gfx3d.last_drawn == 0);
    hud::init(ui_state);
    assert(render3d::live_handles(gfx3d) == baseline);
    assert(hud::live_handles(ui_state) == 1);

    // Shutdown + idempotent second shutdown must leave 0 live handles.
    hud::shutdown(ui_state);
    hud::shutdown(ui_state);
    render3d::shutdown(gfx3d);
    render3d::shutdown(gfx3d);
    assert(render3d::live_handles(gfx3d) == 0);
    assert(hud::live_handles(ui_state) == 0);
    print("ok GPU (", baseline, "->0 handles across 4 resizes + double-init) & UI zero-leak");
}

fn test_physics_and_audio_zero_leak() {
    var dest = destruction::State { .. };
    var tf = terrain::Field { .. };
    var phys = physics3d::World3D { .. };
    var vfx = particles::Pool { .. };
    var mix = audio_mix::Mixer { .. };
    var bp = scenarios::Blueprint { .. };
    scenarios::build(bp, scenarios::WATCHTOWER);

    // 10 full world resets + crater rebuilds + cap-exceeding shard/C4/RPG/vehicle churn.
    for cycle in 10 {
        engine3d::reset_world(dest, tf, phys, vfx, 2048, 4);
        assert(physics3d::live_handles(phys) == 4);
        for b in bp.blocks {
            let _ = physics3d::spawn_block(phys, dest, b.pos, b.half, b.mat, b.dynamic, b.load_bearing, b.tint);
        }
        for w in bp.welds {
            let _ = physics3d::weld_blocks(phys, dest, w.a, w.b, 1.0);
        }
        // Respawn vehicle twice in same world to verify old joints/wheels/chassis destruction.
        physics3d::spawn_vehicle(phys, bp.vehicle_pos);
        physics3d::spawn_vehicle(phys, bp.vehicle_pos + float3 { 2.0, 0.0, 0.0 });
        // Repeatedly rebuild terrain heightfield collider on crater deformation.
        for c in 4 {
            let _ = terrain::deform_crater(tf, -4.0 + c * 2.5, 2.0, 3.2, 0.8);
            physics3d::sync_terrain_collider(phys, tf);
        }
        // Exceed shard (96), C4 (64), and RPG (64) hard caps to verify bounded eviction.
        if cycle == 0 {
            for s in 120 {
                physics3d::spawn_hull_shard(phys, float3 { 0.0, 4.0, 0.0 }, float3 { 1.0, 2.0, 0.0 }, 0.5, [140, 140, 140, 255]);
            }
            assert(phys.shards.len == 96);
            for p in 80 {
                physics3d::spawn_rpg(phys, float3 { 0.0, 3.0, 15.0 }, float3 { 0.0, 0.0, -1.0 }, 100.0);
            }
            assert(phys.projectiles.len == 64);
            for k in 80 {
                let _, _ = physics3d::plant_c4(phys, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 });
            }
            assert(phys.c4s.len <= 64);
        }
        physics3d::step(phys, dest, 1.0 / 60.0);
        if cycle == 0 {
            var cb = char_body::Body { pos: float3 { 0.0, 2.0, 14.0 }, .. };
            for _s in 6 { physics3d::step_character_body(phys, tf, cb, float3 { 4.0, 0.0, -3.0 }, false, 1.0 / 60.0); }
            assert(cb.pos.x > 0.1 && cb.pos.y >= 1.5);
            var ov_s: i64[>..] = [];
            var ov_b: i64[>..] = [];
            assert(physics3d::overlap_sphere(phys, float3 { 0.0, 2.0, 0.0 }, 6.0, ov_s) > 0);
            assert(physics3d::overlap_box(phys, float3 { 0.0, 2.0, 0.0 }, float3 { 6.0, 6.0, 6.0 }, ov_b) > 0);
        }
        assert(physics3d::live_handles(phys) == 4);
    }
    physics3d::shutdown(phys);
    physics3d::shutdown(phys);
    assert(physics3d::live_handles(phys) == 0);
    assert(phys.shards.len == 0 && phys.c4s.len == 0 && phys.projectiles.len == 0);

    // Audio double-init/close & voice saturation test.
    let expected_audio = audio_mix::SFX_COUNT + 1;
    for round in 3 {
        mix.muted = round == 1;
        assert(audio_mix::init(mix, true));
        assert(audio_mix::live_handles(mix) == expected_audio);
        assert(mix.reverb_zone_count == 0 && mix.active_reverb_wet == 0.0 && mix.active_lp_hz == 18000.0);
        if mix.muted {
            var pcm: f32[512] = [1.0; 512];
            assert(audio::render(pcm[..]));
            for sample in pcm { assert(sample == 0.0); }
        }
        assert(audio_mix::add_reverb_zone(mix, float3 { 0.0, 2.0, 5.0 }, 8.0, 0.55, 3200.0) == 0);
        audio_bus::set_bus_volume_db(mix.bus_rack, audio_bus::BUS_SFX, -6.0);
        audio_bus::set_bus_solo(mix.bus_rack, audio_bus::BUS_AMB, round == 1);
        for s in 60 {
            audio_mix::trigger(mix, audio_mix::SFX_RIFLE, float3 { 0.0, 1.0, 0.0 }, 96.0, 2.0);
        }
        audio_mix::update(mix, 0.016, float3 { 0.0, 2.0, 5.0 }, float3 { 1.0, 0.0, 0.0 });
        assert(mix.active_reverb_wet > 0.35);
        audio_mix::close(mix);
        audio_mix::close(mix);
        assert(audio_mix::live_handles(mix) == 0);
    }
    print("ok Box3D (10 resets, 4->0 handles, hard caps) & Audio (", expected_audio, "->0 handles) zero-leak");
}

fn free_port() -> i32 {
    let probe = net::listen_tcp("127.0.0.1", 0);
    assert(probe >= 0);
    let port = net::local_port(probe);
    net::close(probe);
    return port;
}

fn test_subprocess_anti_zombie(server_bin: const u8[:], krun_bin: const u8[:], kernel_bin: const u8[:]) {
    // 1. Short-lived KRun kernel invocations via transport::run_bounded (5 cycles).
    var kcmd: u8[>..] = [];
    format(kcmd, krun_bin, "\0run\0--\0", kernel_bin, "\0");
    var out: u8[>..] = [];
    for i in 5 {
        out.clear();
        assert(transport::kernel(kcmd, "1;0;", out));
        assert(out.len >= 3 && out[..3] == "ok,");
    }

    // 2. Deliberately hanging server via run_bounded(timeout=200ms) must kill+reap cleanly.
    let p1 = free_port();
    var hang_cmd: u8[>..] = [];
    format(hang_cmd, server_bin, "\0", krun_bin, "\0", kernel_bin, "\0127.0.0.1\0", p1, "\0");
    out.clear();
    let _, ok_hang = transport::run_bounded(hang_cmd, out, 200, 4096);
    assert(!ok_hang);

    // 3. Long-lived Managed Child: double-start auto-reaps prior child, stop_child is idempotent.
    let p2 = free_port();
    let p3 = free_port();
    var cmd2: u8[>..] = [];
    var cmd3: u8[>..] = [];
    format(cmd2, server_bin, "\0", krun_bin, "\0", kernel_bin, "\0127.0.0.1\0", p2, "\0");
    format(cmd3, server_bin, "\0", krun_bin, "\0", kernel_bin, "\0127.0.0.1\0", p3, "\0");
    var ch = transport::Child { .. };
    assert(transport::start_child(ch, cmd2, true));
    assert(transport::child_alive(ch));
    // Re-starting on the same Child handle must reap the first server automatically.
    assert(transport::start_child(ch, cmd3, true));
    assert(transport::child_alive(ch));
    transport::stop_child(ch, 500);
    transport::stop_child(ch, 500); // idempotent
    assert(!ch.active && ch.pid < 0 && !transport::child_alive(ch));
    // Non-blocking UDP socket lifecycle zero-leak check.
    var sock = udp_transport::Socket { .. };
    assert(udp_transport::open(sock, "127.0.0.1", 0));
    assert(udp_transport::live_handles(sock) == 1 && sock.port > 0);
    udp_transport::close(sock);
    udp_transport::close(sock);
    assert(udp_transport::live_handles(sock) == 0);

    print("ok anti-zombie transport (5 KRun runs + timeout kill-reap + double-start reap + UDP 1->0)");
}

fn main() {
    let argv = args();
    if argv.len == 2 && argv[1] == "--native" {
        test_gpu_and_ui_zero_leak();
        test_physics_and_audio_zero_leak();
        var sock = udp_transport::Socket { .. };
        assert(udp_transport::open(sock, "127.0.0.1", 0));
        assert(udp_transport::live_handles(sock) == 1 && sock.port > 0);
        udp_transport::close(sock);
        udp_transport::close(sock);
        assert(udp_transport::live_handles(sock) == 0);
        print("ok native zero-leak (GPU+UI + Physics+Audio + UDP 1->0)");
        return;
    }
    assert(argv.len == 4); // server_bin, krun_bin, kernel_bin
    test_gpu_and_ui_zero_leak();
    test_physics_and_audio_zero_leak();
    test_subprocess_anti_zombie(argv[1], argv[2], argv[3]);
}
