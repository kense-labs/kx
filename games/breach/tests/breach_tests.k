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
    let _ = terrain::deform_crater(tf, 3.2, 3.2, 4.8, 1.35);
    physics3d::sync_terrain_collider(phys, tf);
    for i in 60 { physics3d::step(phys, dest, 1.0 / 60.0); }
    assert(dest.broken_welds > 5);
    assert(dest.detonations >= 1);
    assert(phys.shards.len >= 4);
    assert(tf.crater_count == 1 && terrain::sample_height(tf, 3.2, 3.2) < -0.9);
    assert(destruction::integrity_ratio(dest) < 0.9);
    print("ok Box3D watchtower stability, weld fracture (", dest.broken_welds, "/", initial_welds,
          "), hull shards (", phys.shards.len, "), crater & barrel chain (", dest.detonations, ")");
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

fn main() {
    test_scenarios_and_destruction();
    test_vehicle_and_replay();
    test_offline_hdr_audio();
}
