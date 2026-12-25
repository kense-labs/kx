// End-to-end physics, terrain crater, JOINT_WHEEL vehicle, Box3D recording/replay,
// blueprint codec, and offline occluded HDR audio tests for KX Breach.
import std;
import vec;
import physics;
import gfx.audio;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.application.physics3d;
import engine.application.audio_mix;
import engine.application.render3d;
import engine.interfaces.engine3d;
import games.breach.domain.scenarios;

fn test_scenarios_and_destruction() {
    var bp = scenarios::Blueprint { .. };
    var bp2 = scenarios::Blueprint { .. };
    var dest = destruction::State { .. };
    var tf = terrain::Field { .. };
    var phys = physics3d::World3D { .. };
    defer physics3d::shutdown(phys);

    // 1. Validate all 3 blueprints + FrostEd-lite text serialize/deserialize round-trip.
    for id in scenarios::COUNT {
        scenarios::build(bp, id);
        assert(bp.blocks.len > 40);
        if id == scenarios::FORTRESS { assert(bp.blocks.len > 700); }
        else { assert(bp.welds.len > 20); }
    }
    scenarios::build(bp, scenarios::WATCHTOWER);
    var saved_txt: u8[>..] = [];
    scenarios::serialize(bp, saved_txt);
    assert(scenarios::deserialize(saved_txt, bp2));
    assert(bp2.blocks.len == bp.blocks.len && bp2.welds.len == bp.welds.len);

    // 2. Load Watchtower onto deformable HeightField terrain, verify stability then blast collapse + crater.
    terrain::init(tf);
    physics3d::init(phys, 2048, 4);
    physics3d::sync_terrain_collider(phys, tf);
    destruction::clear(dest);
    for b in bp.blocks {
        let _ = physics3d::spawn_block(phys, dest, b.pos, b.half, b.mat, b.dynamic, b.load_bearing, b.tint);
    }
    for w in bp.welds {
        let _ = physics3d::weld_blocks(phys, dest, w.a, w.b, 1.0);
    }
    let initial_welds = dest.welds.len;
    assert(initial_welds > 80 && destruction::integrity_ratio(dest) > 0.99);

    for i in 10 { physics3d::step(phys, dest, 1.0 / 60.0); }
    assert(dest.broken_welds == 0);

    physics3d::detonate(phys, dest, float3 { 3.2, 1.5, 3.2 }, 170.0, 8.0);
    let fractures = phys.pending_fractures.len;
    assert(fractures > 0);
    var cfg = engine3d::Config { .. };
    var vfx = particles::Pool { .. };
    var renderer = render3d::Renderer3D { .. };
    var mix = audio_mix::Mixer { .. };
    let right = float3 { 1.0, 0.0, 0.0 };
    // An intervening 120 Hz frame must neither lose nor duplicate the command.
    engine3d::step(cfg, dest, tf, phys, vfx, renderer, mix, 1.0 / 120.0, bp.cam_pos, right);
    assert(phys.blasts.len == 0 && tf.crater_count == 0 && phys.pending_fractures.len == fractures);
    engine3d::step(cfg, dest, tf, phys, vfx, renderer, mix, 1.0 / 30.0, bp.cam_pos, right);
    assert(phys.fractures.len >= fractures && phys.pending_fractures.len == 0);
    // V7 projects two marks on the ground and one on each wall axis.
    assert(phys.blasts.len == 1 && tf.crater_count == 1 && renderer.decal_cursor == 4);
    assert(cfg.fire_cursor == 1 && cfg.crater_fires[0].w > 15.9);
    assert(vfx.trauma > 0.0 && terrain::sample_height(tf, 3.2, 3.2) < -0.9);
    for i in 58 { physics3d::step(phys, dest, 1.0 / 60.0); }
    assert(dest.broken_welds > 5);
    assert(dest.detonations >= 1);
    assert(phys.shards.len >= 4);
    assert(destruction::integrity_ratio(dest) < 0.9);
    print("ok Box3D watchtower stability, weld fracture (", dest.broken_welds, "/", initial_welds,
          "), hull shards (", phys.shards.len, "), crater & barrel chain (", dest.detonations, ")");
}

fn test_ground_contact() {
    var bp = scenarios::Blueprint { .. };
    var dest = destruction::State { .. };
    var tf = terrain::Field { .. };
    var phys = physics3d::World3D { .. };
    defer physics3d::shutdown(phys);
    terrain::init(tf);
    physics3d::init(phys, 512, 1);
    physics3d::sync_terrain_collider(phys, tf);
    let ground = scenarios::add_arena_floor(bp);
    for b in bp.blocks {
        let _ = physics3d::spawn_block(phys, dest, b.pos, b.half, b.mat, b.dynamic);
    }
    let _ = terrain::deform_crater(tf, 0.0, 0.0, 6.0, 1.5);
    physics3d::sync_terrain_collider(phys, tf);
    let hit = physics3d::raycast(phys, float3 { 0.0, 4.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 12.0);
    assert(hit.hit && hit.point.y < -1.3 && abs(hit.point.y - terrain::sample_height(tf, 0.0, 0.0)) < 0.001);
    assert(physics::user_data(physics::body(hit.shape)) == (ground + 1) as u64);
    physics3d::spawn_vehicle(phys, float3 { 0.0, 0.2, 0.0 });
    physics3d::drive_vehicle(phys, 0.0, 0.0, true);
    for i in 180 { physics3d::step(phys, dest, 1.0 / 60.0); }
    assert(phys.vehicle.chassis_tf.p.y < 0.5 && phys.vehicle.wheel_tfs[0].p.y < 0.0);
    print("ok terrain supports wheels inside arena crater, ray y=", hit.point.y);
}

fn test_partition(mat: i64, expected: i64) {
    var pw = physics3d::World3D { .. };
    var ds = destruction::State { .. };
    physics3d::init(pw, 512, 1);
    defer physics3d::shutdown(pw);
    let center = float3 { 3.5, 4.0, -2.0 };
    let half = float3 { 0.8, 1.2, 0.5 };
    let tint: u8[4] = [197, 235, 175, 255];
    let id = physics3d::spawn_block(pw, ds, center, half, mat, true, false, tint);
    let parent = pw.blocks[id].body;
    assert(length(physics::local_center(parent)) < 0.0001);
    let q = physics::quat_axis_angle(float3 { 0.0, 1.0, 0.0 }, 0.85);
    physics::set_transform(parent, center, q);
    let vel = float3 { 2.0, 0.25, -0.4 };
    physics::set_linear_velocity(parent, vel);
    physics::set_angular_velocity(parent, float3 { 0.0, 0.9, 0.0 });
    let mass = physics::mass(parent);
    let impact = center + float3 { -0.4, 0.3, 0.1 };
    let _ = destruction::apply_damage(ds, id, 400.0);
    if mat == destruction::MAT_EXPLOSIVE {
        // A primed drum must remain live until its fuse actually expires.
        physics3d::split_block(pw, ds, id, impact, 1.5);
        assert(pw.shards.len == 0 && physics::is_enabled(parent));
        var fired: i64[>..] = [];
        destruction::step_fuses(ds, 0.1, fired);
        assert(fired.len == 1);
    }
    physics3d::split_block(pw, ds, id, impact, 1.5);
    physics3d::split_block(pw, ds, id, impact, 1.5);
    assert(pw.shards.len == expected && pw.blocks[id].fragmented && !physics::is_enabled(parent));
    var child_mass: f32 = 0.0;
    var mean = float3 { 0.0, 0.0, 0.0 };
    var momentum = float3 { 0.0, 0.0, 0.0 };
    for i in pw.shards.len {
        let s = pw.shards[i];
        assert(s.source == id && s.mat == mat && s.color == tint && s.node >= 2);
        let tf = physics::transform(s.body);
        assert(length(physics::local_center(s.body)) < 0.0001);
        let p = physics::local_point(parent, tf.p);
        let m = physics::mass(s.body);
        child_mass += m;
        mean += p * float3 { m, m, m };
        momentum += physics::linear_velocity(s.body) * float3 { m, m, m };
        assert(abs(tf.q.y - q.y) < 0.0001 && abs(tf.q.w - q.w) < 0.0001);
        assert(abs(p.x) + s.scale.x <= half.x + 0.0001);
        assert(abs(p.y) + s.scale.y <= half.y + 0.0001);
        assert(abs(p.z) + s.scale.z <= half.z + 0.0001);
        for j in i {
            let sibling = pw.shards[j];
            let d = p - physics::local_point(parent, physics::position(sibling.body));
            let h = s.scale + sibling.scale;
            assert(abs(d.x) >= h.x - 0.0001 || abs(d.y) >= h.y - 0.0001 || abs(d.z) >= h.z - 0.0001);
        }
    }
    assert(abs(child_mass - mass) < mass * 0.0001 && length(mean) < mass * 0.0001);
    assert(length(momentum - vel * float3 { mass, mass, mass }) < mass * 0.0001);
    print("ok partition material=", mat, " pieces=", expected, " parent/child mass=", mass, "/", child_mass);
}

fn test_trajectory(fps: i64, hz: i64, trace: physics3d::WheelSample[>..]&) -> float3 {
    var phys = physics3d::World3D { wheel_hz: hz, .. };
    var tf = terrain::Field { .. };
    var ds = destruction::State { .. };
    var cfg = engine3d::Config { .. };
    var vfx = particles::Pool { .. };
    var renderer = render3d::Renderer3D { .. };
    var mix = audio_mix::Mixer { .. };
    engine3d::reset_world(ds, tf, phys, vfx, 512, 1);
    defer physics3d::shutdown(phys);
    let start = float3 { 0.0, 0.2, 10.0 };
    physics3d::spawn_vehicle(phys, start);
    trace.clear();
    var grounded: i64 = 0;
    var distinct: i64 = 0;
    var peak: f32 = 0.0;
    for i in (fps * 3 / 2) {
        physics3d::drive_vehicle(phys, 1.0, 0.12, false);
        engine3d::step(cfg, ds, tf, phys, vfx, renderer, mix, 1.0 / fps, start, float3 { 1.0, 0.0, 0.0 });
        peak = max(peak, abs(phys.vehicle.mount));
        for sample in phys.wheel_trace {
            assert(sample.index == trace.len / 4 + 1 && sample.wheel == trace.len % 4);
            if sample.grounded { grounded += 1; }
            if trace.len >= 4 && length(sample.center - trace[trace.len - 4].center) > 0.000001 { distinct += 1; }
            trace.push(sample);
        }
    }
    assert(phys.ticks == 90 && trace.len == hz * 6);
    assert(grounded > trace.len / 2 && distinct > trace.len * 9 / 10 && peak > 0.0001);
    let eye, forward = physics3d::cockpit_pose(phys.vehicle);
    assert(abs(length(forward) - 1.0) < 0.001 && length(eye - start) > 3.5);
    return eye;
}

fn test_fixed_step() {
    var reference: physics3d::WheelSample[>..] = [];
    var run: physics3d::WheelSample[>..] = [];
    let rates: i64[4] = [60, 120, 240, 480];
    for hz in rates {
        let eye = test_trajectory(60, hz, reference);
        let fps_list: i64[2] = [30, 120];
        for fps in fps_list {
            let replay_eye = test_trajectory(fps, hz, run);
            assert(length(eye - replay_eye) == 0.0 && reference.len == run.len);
            for i in run.len {
                assert(length(reference[i].center - run[i].center) == 0.0);
                assert(reference[i].compression == run[i].compression && reference[i].grounded == run[i].grounded);
            }
        }
        print("ok 30/60/120 FPS, wheel probes ", hz, " Hz, samples=", reference.len, " cockpit=", eye);
    }
}

fn test_weather(weather: i32) -> float3, u64, u64 {
    var cfg = engine3d::Config { weather: weather, .. };
    var phys = physics3d::World3D { .. };
    var tf = terrain::Field { .. };
    var ds = destruction::State { .. };
    var vfx = particles::Pool { .. };
    var renderer = render3d::Renderer3D { .. };
    var mix = audio_mix::Mixer { .. };
    engine3d::reset_world(ds, tf, phys, vfx, 512, 1);
    defer physics3d::shutdown(phys);
    let source = float3 { 0.0, 4.0, 0.0 };
    let right = float3 { 1.0, 0.0, 0.0 };
    let down = float3 { 0.0, -1.0, 0.0 };
    let planted, _ = physics3d::plant_c4(phys, source, down);
    assert(planted && physics3d::detonate_all_c4(phys, ds, 120.0) == 1);
    physics3d::spawn_rpg(phys, float3 { 14.0, 4.0, 0.0 }, down, 120.0);
    engine3d::step(cfg, ds, tf, phys, vfx, renderer, mix, 1.0 / 60.0, source, right);
    assert(phys.blasts.len == 1 && !phys.blasts[0].projectile && tf.crater_count == 1);
    let smoke = vfx.items[0].vel;
    var seen: i64 = 0;
    for i in 10 {
        engine3d::step(cfg, ds, tf, phys, vfx, renderer, mix, 1.0 / 30.0, source, right);
        for blast in phys.blasts { assert(blast.projectile); seen += 1; }
    }
    assert(seen == 1 && tf.crater_count == 2 && renderer.decal_cursor == 8 && cfg.fire_cursor == 2);
    assert(phys.shards.len == 0);
    return smoke, vfx.seed, vfx.audio_seed;
}

fn test_isolated_streams() {
    let smoke, seed, sound = test_weather(render3d::WEATHER_GOLDEN);
    let other, next_seed, next_sound = test_weather(render3d::WEATHER_STORM);
    assert(length(smoke - other) == 0.0 && seed == next_seed && sound == next_sound);
    var pool = particles::Pool { .. };
    particles::reset(pool, 1234);
    let audio0 = particles::audio_random(pool);
    particles::reset(pool, 1234);
    let _ = particles::weather_random(pool);
    let _ = particles::next_u32(pool);
    assert(particles::audio_random(pool) == audio0);
    print("ok C4/RPG exactly once, repeatable smoke and audio across weather presets");
}

fn test_vehicle_and_replay() {
    var dest = destruction::State { .. };
    var tf = terrain::Field { .. };
    var phys = physics3d::World3D { .. };
    defer physics3d::shutdown(phys);

    terrain::init(tf);
    physics3d::init(phys, 512, 4);
    physics3d::sync_terrain_collider(phys, tf);
    physics3d::spawn_vehicle(phys, float3 { 0.0, 0.2, 10.0 });
    assert(phys.vehicle.active);
    let start_pos = phys.vehicle.chassis_tf.p;

    for i in 90 {
        physics3d::drive_vehicle(phys, 1.0, 0.12, false);
        physics3d::step(phys, dest, 1.0 / 60.0);
    }
    let end_pos = phys.vehicle.chassis_tf.p;
    let moved = length(end_pos - start_pos);
    assert(moved > 3.5 && end_pos.y > 0.2 && end_pos.y < 3.5);
    assert(physics3d::validate_deterministic_replay(40, 4));
    print("ok JOINT_WHEEL armored vehicle drive (", round(moved * 10.0) as i64 / 10,
          "m) and Box3D deterministic replay");
}

fn test_offline_hdr_audio() {
    var mix = audio_mix::Mixer { .. };
    assert(audio_mix::init(mix, true));
    defer audio_mix::close(mix);

    let ear = float3 { 0.0, 2.0, 10.0 };
    let right = float3 { 1.0, 0.0, 0.0 };
    audio_mix::update(mix, 0.016, ear, right);
    let base_db = mix.hdr.ceiling_db;
    assert(base_db >= 50.0 && base_db < 65.0);

    audio_mix::trigger(mix, audio_mix::SFX_EXPLOSION, float3 { 2.0, 2.0, 10.0 }, 116.0, 5.0, 1.0, true, 0.0);
    audio_mix::update(mix, 0.016, ear, right);
    assert(mix.hdr.ceiling_db > 110.0);

    var pcm: f32[2048] = [0.0; 2048];
    assert(audio::render(pcm[..]));
    var energy: f32 = 0.0;
    for s in pcm { energy += s * s; }
    assert(energy > 0.5);
    print("ok offline procedural PCM synth and HDR loudness ceiling (", round(mix.hdr.ceiling_db) as i64, " dB)");
}

fn glass_audio(wet: bool, samples: f32[>..]&) {
    var cfg = engine3d::Config { cockpit: true, weather: if wet { render3d::WEATHER_STORM } else { render3d::WEATHER_GOLDEN }, .. };
    var phys = physics3d::World3D { .. };
    var tf = terrain::Field { .. };
    var ds = destruction::State { .. };
    var vfx = particles::Pool { .. };
    var renderer = render3d::Renderer3D { .. };
    var mix = audio_mix::Mixer { .. };
    engine3d::reset_world(ds, tf, phys, vfx, 512, 1);
    defer physics3d::shutdown(phys);
    assert(audio_mix::init(mix, true));
    defer audio_mix::close(mix);
    physics3d::spawn_vehicle(phys, float3 { 0.0, 0.2, 10.0 });
    let right = float3 { 1.0, 0.0, 0.0 };
    var pcm: f32[1600] = [0.0; 1600]; // 48 kHz stereo over one 60 Hz tick
    samples.clear();
    for i in 120 {
        let ear, _ = physics3d::cockpit_pose(phys.vehicle);
        let prev = vfx.glass.angle;
        engine3d::step(cfg, ds, tf, phys, vfx, renderer, mix, physics3d::TICK_DT, ear, right);
        assert(vfx.glass.hits == vfx.glass.count + vfx.glass.wiped + vfx.glass.drained);
        assert(mix.drops_played == vfx.glass.hits);
        for j in vfx.glass.count {
            let bead = vfx.glass.beads[j];
            if bead.w > 0.0 { assert(!particles::swept(bead, prev, vfx.glass.angle)); }
        }
        assert(audio::render(pcm[..]));
        samples.append(pcm[..]);
    }
    if wet {
        assert(vfx.glass.hits > 85 && vfx.glass.wiped > 20 && mix.wipes_played == 3);
        print("ok windshield drops/audio=", mix.drops_played, " cleared=", vfx.glass.wiped,
              " live=", vfx.glass.count, " wiper reversals=", mix.wipes_played);
    } else {
        assert(vfx.glass.hits == 0 && vfx.glass.count == 0 && mix.wipes_played == 0);
    }
    let _ = particles::step_glass(vfx.glass, physics3d::TICK_DT, false);
    assert(vfx.glass.count == 0 && vfx.glass.angle == -1.39);
}

fn test_glass() {
    // The blade crosses a bead between two samples, and misses one beyond its tip.
    assert(particles::swept(float4 { 0.0, 0.11, 0.004, 0.0 }, -0.055, 0.055));
    assert(!particles::swept(float4 { 0.0, 0.39, 0.004, 0.0 }, -0.055, 0.055));
    var wet: f32[>..] = [];
    var dry: f32[>..] = [];
    glass_audio(false, dry);
    glass_audio(true, wet);
    assert(wet.len == dry.len && wet.len == 192000);
    var diff: f32 = 0.0;
    for i in wet.len {
        let d = wet[i] - dry[i];
        diff += d * d;
    }
    assert(diff > 1.0);
    print("ok windshield storm vs dry PCM squared difference=", diff);
}

fn main() {
    test_scenarios_and_destruction();
    test_partition(destruction::MAT_CONCRETE, 8);
    test_partition(destruction::MAT_BRICK, 4);
    test_partition(destruction::MAT_STEEL, 2);
    test_partition(destruction::MAT_WOOD, 4);
    test_partition(destruction::MAT_EXPLOSIVE, 4);
    test_ground_contact();
    test_fixed_step();
    test_isolated_streams();
    test_vehicle_and_replay();
    test_offline_hdr_audio();
    test_glass();
}
