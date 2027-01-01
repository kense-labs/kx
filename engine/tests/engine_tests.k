import engine.domain.timing;
import engine.interfaces.engine;
import engine.application.plugins;
import engine.domain.session;
import engine.application.sprite;
import engine.domain.snapshot;
import engine.domain.ecs;
import engine.application.app;
import engine.domain.input;
import engine.domain.animation;
import engine.domain.spatial;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.audio_hdr;
import engine.domain.terrain;
import engine.domain.mesh_obj;
import engine.domain.net_sync;
import engine.domain.lifecycle;
import engine.domain.gltf;
import engine.domain.skeleton;
import engine.domain.materials;
import engine.domain.fracture;
import engine.domain.net_udp;
import engine.domain.world_stream;
import engine.domain.profiler;
import engine.domain.culling;
import engine.domain.geometry;
import engine.domain.geometry_kit;
import engine.domain.subd;
import engine.domain.tex_canvas;
import engine.domain.world_ir;
import engine.domain.scene_tree;
import engine.domain.tween;
import engine.domain.input_map;
import engine.domain.char_body;
import engine.domain.nav3d;
import engine.domain.audio_bus;
import engine.domain.undo_redo;
import engine.domain.solid_model;
import engine.domain.model_pipe;
import engine.domain.spatial_index;
import engine.domain.anim_graph;
import engine.domain.ai_bt;
import engine.domain.ai_utility;
import engine.domain.ai_grid;
import engine.domain.ai_eqs;
import engine.domain.agent_protocol;
import engine.domain.audio_bank;
import engine.domain.camera_rig;
import engine.domain.selection;
import engine.domain.net_lockstep;
import engine.domain.type_registry;
import engine.domain.semantic_layers;
import engine.domain.resource_db;
import engine.domain.scene_inherit;
import engine.domain.render_server;
import engine.domain.surface_shader;
import engine.domain.material_graph;
import engine.domain.task_plan;
import engine.domain.ui_theme;
import engine.domain.ui_control;
import engine.domain.export_preset;
import engine.domain.signal_bus;
import engine.domain.scene_runtime;
import engine.domain.anim_state;
import engine.domain.ik;
import engine.domain.trigger_volume;
import engine.domain.verlet_sim;
import engine.domain.audio_dsp;
import engine.domain.audio_music;
import engine.domain.net_bitstream;
import engine.domain.net_rollback;
import engine.domain.net_interest;
import engine.domain.meshlet;
import engine.domain.ai_goap;
import engine.domain.ai_perception;
import engine.domain.gameplay_tags;
import engine.domain.sequencer;
import engine.domain.procgen_wfc;
import engine.domain.sdf_scene;
import engine.domain.vsm_pages;
import engine.domain.niagara_fx;
import engine.domain.anim_motion_match;
import engine.domain.anim_retarget;
import engine.domain.morph_target;
import engine.domain.ktx2;
import engine.domain.virtual_tex;
import engine.domain.audio_metasound;
import engine.domain.net_iris;
import engine.domain.net_prediction;
import engine.domain.gizmo;
import engine.domain.pcg_graph;
import engine.domain.blueprint_vm;
import engine.domain.pak_archive;
import engine.domain.groom_hair;
import engine.domain.rdg_graph;
import engine.domain.nanite_stream;
import engine.domain.mesh_sdf_bake;
import engine.domain.compress_lz;
import engine.domain.ddc_cache;
import engine.domain.hdr_exr;
import engine.domain.usd_stage;
import engine.domain.usdc_reader;
import engine.domain.frame_pipeline;
import engine.domain.anim_inertial;
import engine.domain.net_secure_session;
import engine.domain.crash_report;
import engine.domain.landscape_lod;
import engine.domain.mass_crowd;
import engine.domain.state_tree;
import engine.domain.chaos_vehicle;
import engine.domain.chaos_field;
import engine.domain.save_game;
import engine.domain.enhanced_input;
import engine.domain.loc_table;
import engine.domain.bvh_gpu;
import engine.domain.audio_acoustics;
import engine.domain.world_ofpa;
import engine.domain.asset_cooker;
import engine.domain.smart_object;
import engine.domain.water_buoyancy;
import engine.domain.spline_mesh;
import engine.domain.runtime_object;
import engine.interfaces.runtime;
import engine.domain.replay_stream;
import engine.domain.pso_cache;
import engine.domain.node_graph_ui;
import engine.domain.usd_ascii;
import engine.domain.irradiance_probe;
import engine.domain.gas_abilities;
import engine.domain.time_of_day;
import engine.domain.pose_warp;
import engine.domain.biome_foliage;
import engine.domain.narrative_graph;
import engine.domain.inventory_craft;
import engine.domain.audio_synth;
import engine.domain.anim_montage;
import engine.domain.xpbd_joints;
import engine.domain.net_lobby;
import engine.domain.squad_tactics;
import engine.domain.data_curves;
import engine.domain.post_volume;
import engine.domain.mesh_slice;
import engine.domain.ballistics;
import engine.domain.voice_chat;
import engine.domain.patch_manifest;
import engine.domain.gameplay_meta;
import engine.domain.ai_diagnostics;
import engine.domain.ai_playtest;
import engine.domain.physics_ccd;
import engine.domain.audio_convolve;
import engine.domain.het_volume;
import engine.domain.restir_lights;
import engine.domain.ai_scene_diff;
import engine.domain.facial_rig;
import engine.domain.surface_cards;
import engine.domain.asset_stream;
import engine.domain.trimesh_bvh;
import engine.domain.audio_stream;
import engine.domain.ai_director;
import engine.domain.substrate_slab;
import engine.domain.anim_dynamics;
import engine.domain.gameplay_cues;
import engine.domain.nav_hpa;
import engine.domain.movie_queue;
import engine.domain.post_accessibility;
import engine.domain.control_rig;
import engine.domain.debris_sleep;
import engine.domain.attr_aggregator;
import engine.domain.rep_graph;
import engine.domain.celestial_sky;
import engine.domain.mesh_uv_check;
import engine.domain.audio_ducking;
import engine.domain.asset_registry;
import engine.domain.stream_sources;
import engine.domain.sky_lut;
import engine.domain.async_io_ring;
import engine.domain.gameplay_tick;
import engine.domain.dedicated_server;
import engine.interfaces.runtime;
import engine.interfaces.sim_env;
import vec;

fn systems(key: i64, w: ecs::World&, r: ecs::World&) {
    if key == spatial::INTEGRATE { spatial::integrate(w); }
    else if key == spatial::PROPAGATE { spatial::propagate(w); }
    else if key == animation::ADVANCE { animation::advance(w); }
    else { ecs::emit(w, key, 0, ecs::Value { .. }); }
}

fn storage() {
    var w = ecs::World { .. };
    let id = ecs::spawn(w);
    for k in 32 { ecs::put(w, id, k, k); }
    let checkpoint = w.revision;
    for k in 16 { ecs::remove(w, id, k * 2); }
    ecs::flush(w);
    for k in 16 { ecs::put(w, id, k * 2, k * 2); }
    for k in 32 {
        assert(ecs::get(w, id, k).x == k);
        assert(ecs::changed(w, id, k, checkpoint) == (k % 2 == 0));
    }
    for i in 500 {
        let temp = ecs::spawn(w);
        ecs::put(w, temp, 0, 1);
        ecs::despawn(w, temp);
        ecs::flush(w);
    }
    assert(w.cells.len == 33);
    ecs::reset(w);
    assert(w.cells.len == 0 && w.free == -1);
    print("ok sparse storage and change tracking");
}

fn timing() {
    var schedule = app::App { max_steps: 2, .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    app::add(schedule, app::UPDATE, 3, 1);
    app::depends(schedule, 3, 2);
    app::add(schedule, app::UPDATE, 2);
    app::add(schedule, app::UPDATE, 1);
    app::add(schedule, app::UPDATE, 4, 0, 1);
    assert(app::compile_schedule(schedule));
    app::frame(schedule, w, r, 80, systems);
    assert(w.tick == 2 && schedule.elapsed == 48);
    assert(w.messages.len == 3 && w.messages[0].topic == 2 && w.messages[2].topic == 3);
    schedule.state = 1;
    app::frame(schedule, w, r, 0, systems);
    assert(w.tick == 4 && w.messages.len == 4);
    app::frame(schedule, w, r, 0, systems);
    assert(w.tick == 5 && schedule.elapsed == 0);
    print("ok graph, state and catch-up");
}

fn space() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var r = ecs::World { .. };
    assert(app::plugin(a, 1, plugins::spatial_plugin));
    assert(app::plugin(a, 2, plugins::animation_plugin));
    assert(app::compile_schedule(a));
    let id = ecs::spawn(w);
    ecs::put(w, id, spatial::LOCAL, 0, 0);
    ecs::put(w, id, spatial::BODY, 4, 4);
    ecs::put(w, id, spatial::VELOCITY, 100, 5);
    let child = ecs::spawn(w);
    ecs::put(w, child, spatial::LOCAL, 3, 2);
    assert(spatial::attach(w, child, id));
    assert(!spatial::attach(w, id, child));
    for i in 2 {
        let wall = ecs::spawn(w);
        ecs::put(w, wall, spatial::LOCAL, 80 - 50 * i, 0);
        ecs::put(w, wall, spatial::BODY, 1, 40);
        ecs::put(w, wall, spatial::STATIC, 1);
    }
    animation::play(w, id, 10, 3, 2, false);
    animation::play(w, child, 20, 2, 1, true);
    app::frame(a, w, r, 16, systems);
    assert(ecs::get(w, id, spatial::LOCAL).x == 25);
    assert(ecs::get(w, child, spatial::GLOBAL).x == 28);
    assert(ecs::get(w, child, spatial::GLOBAL).y == 7);
    assert(w.messages.len == 1 && w.messages[0].data.x == 4);
    assert(ecs::get(w, child, animation::FRAME).x == 21);
    app::frame(a, w, r, 80, systems);
    assert(ecs::get(w, child, animation::FRAME).x == 20);
    assert(ecs::get(w, id, animation::FRAME).x == 12);
    assert(w.messages.len == 1 && w.messages[0].topic == animation::FINISHED);
    ecs::despawn(w, id);
    ecs::flush(w);
    app::frame(a, w, r, 16, systems);
    assert(w.messages.len == 0 && !ecs::has(w, child, spatial::PARENT));
    print("ok swept collisions, hierarchy and animation");
}

fn packets() {
    var c = input::Channel { .. };
    assert(input::submit(c, 1, 16, 10));
    assert(!input::submit(c, 1, 32, 11));
    assert(input::submit(c, 3, 0, 12));
    assert(!input::submit(c, 2, 32, 13));
    assert(input::sample(c, 50, 200) == 16);
    assert(input::sample(c, 100, 200) == 0);
    assert(input::submit(c, 4, 1, 150));
    assert(input::sample(c, 350, 200) == 0);
    var history = input::History { capacity: 3, .. };
    for i in 5 { assert(input::record(history, input::Frame { tick: i + 1, left: i, right: 0 })); }
    let _, stale = input::lookup(history, 2);
    let f, ok = input::lookup(history, 4);
    assert(!stale && ok && f.left == 3);
    assert(!input::record(history, f));
    print("ok input ordering, expiry and replay ring");
}

fn graphics() {
    var w = ecs::World { .. };
    var r = sprite::Renderer { .. };
    assert(sprite::resize(r, 3, 2));
    let red:    i64    = 4278190335;
    let blue:   i64    = 65535;
    let pixels: i64[4] = [0, 0, red, blue];
    let handle = sprite::upload(r, 2, 1, pixels[..]);
    assert(handle == 1);
    let id = ecs::spawn(w);
    ecs::put(w, 0, sprite::CAMERA, 5, 4);
    ecs::put(w, id, spatial::GLOBAL, 4, 4);
    ecs::put(w, id, sprite::IMAGE, handle, 3);
    ecs::put(w, id, sprite::SCALE, -2, 1);
    ecs::put(w, id, animation::FRAME, 1);
    sprite::extract(w, r);
    ecs::put(w, id, spatial::GLOBAL, 300, 400);
    sprite::draw(r, 0);
    assert(r.pixels[0] == blue && r.pixels[1] == red && r.pixels[2] == red);
    assert(r.pixels[3] == 0);
    sprite::extract(w, r);
    sprite::draw(r, 0);
    assert(r.pixels[0] == 0);
    assert(sprite::over(4278190208, blue) == 2147516415);
    print("ok sprite atlas, mirroring, clipping, alpha and camera");
}

fn rollback() {
    var w = ecs::World { .. };
    var s = snapshot::State { .. };
    let a = ecs::spawn(w);
    let b = ecs::spawn(w);
    ecs::put(w, a, 1, 9, -5);
    ecs::put(w, 0, 4, 30);
    ecs::despawn(w, b);
    assert(!snapshot::capture(w, s));
    ecs::flush(w);
    w.tick = 88;
    assert(snapshot::capture(w, s));
    ecs::put(w, a, 1, 0);
    let _ = ecs::spawn(w);
    snapshot::restore(s, w);
    assert(!ecs::live(w, b) && w.tick == 88);
    assert(ecs::get(w, a, 1).y == -5 && ecs::get(w, 0, 4).x == 30);
    assert(!ecs::changed(w, a, 1, s.revision));
    assert(ecs::spawn(w) == b + 1);
    print("ok snapshot restore");
}

fn sessions() {
    var r = session::Room { .. };
    assert(session::join(r, 20, 0) == 0);
    assert(session::create(r, 10, 0) == 1);
    assert(session::create(r, 20, 0) == 0);
    assert(session::update(r, 10, 0, 0, 0, 3, 0, true));
    assert(!r.left.ready);
    assert(session::join(r, 20, 0) == 2);
    assert(session::join(r, 30, 0) == 0);
    assert(!session::update(r, 30, 1, 0, 0, 1, 0, true));
    assert(session::update(r, 10, 1, 0, 0, 1, 3, true));
    assert(session::update(r, 20, 1, 0, 0, 2, 1, true));
    assert(r.phase == session::COUNTDOWN && r.arena == 3);
    let _, early = session::poll(r, 1999);
    assert(!early);
    let f, ok = session::poll(r, 2000);
    assert(ok && f.tick == 1);
    assert(session::update(r, 10, 2, 2010, 8, 7, 1, false));
    assert(!session::update(r, 10, 1, 2020, 2, 1, 2, true));
    let next, advanced = session::poll(r, 2050);
    assert(advanced && next.left == 8 && r.left.choice == 1);
    session::finish(r);
    assert(session::update(r, 10, 3, 2100, 8, 6, 0, true));
    assert(session::update(r, 20, 2, 2100, 0, 4, 1, true));
    assert(r.epoch == 2 && r.tick == 0 && r.phase == session::COUNTDOWN);
    let _, expired = session::poll(r, 7100);
    assert(!expired && r.left.client == 0 && r.right.client == 0);
    assert(session::create(r, 40, 7200) == 1);
    assert(session::join(r, 50, 7200) == 2);
    assert(session::update(r, 40, 1, 7500, 0, 2, 3, true));
    let _, idle = session::poll(r, 12200);
    assert(!idle && r.left.client == 40 && !r.left.ready && r.right.client == 0);
    assert(session::join(r, 60, 12201) == 2);
    session::leave(r, 40);
    assert(r.right.client == 0 && r.arena == 0);
    print("ok session admission, countdown, rematch and dropout");
}

fn player(key: i64, w: ecs::World&, view: ecs::World&) {
    assert(key == 9001);
    let id = ecs::spawn(w);
    ecs::put(w, id, spatial::LOCAL, 0, 0);
    ecs::put(w, id, spatial::VELOCITY, 1, 0);
    ecs::put(w, id, spatial::BODY, 1, 1);
    ecs::put(w, id, sprite::IMAGE, 1, 0);
    animation::play(w, id, 0, 2, 1, true);
}

fn engine_pipeline() {
    var a = app::App { .. };
    var w = ecs::World { .. };
    var view = ecs::World { .. };
    var r = sprite::Renderer { .. };
    assert(engine::install_2d(a));
    app::add(a, app::STARTUP, 9001);
    assert(app::compile_schedule(a));
    let colors: i64[2] = [255, 65535];
    assert(sprite::upload(r, 1, 1, colors[..]) == 1);
    assert(sprite::resize(r, 4, 1));
    engine::update(a, w, view, r, 16, 0, player);
    assert(r.pixels[1] == 65535 && r.pixels[0] == 0);
    engine::update(a, w, view, r, 16, 0, player);
    assert(r.pixels[2] == 255 && r.pixels[1] == 0);
    print("ok independent engine pipeline");
}

fn frost_domain() {
    // Destruction: radial falloff, weld tracking, explosive chain detonation, integrity.
    var ds = destruction::State { .. };
    let col = destruction::register_block(ds, destruction::MAT_CONCRETE, true);
    let wall = destruction::register_block(ds, destruction::MAT_BRICK, false);
    let barrel = destruction::register_block(ds, destruction::MAT_EXPLOSIVE, false);
    let w0 = destruction::register_weld(ds, col, wall);
    assert(destruction::intact_welds(ds) == 1);
    assert(destruction::integrity_ratio(ds) > 0.99);
    assert(destruction::blast_damage(0.0, 10.0, 100.0) > 99.0);
    assert(destruction::blast_damage(10.0, 10.0, 100.0) == 0.0);
    assert(destruction::mark_weld_broken(ds, w0));
    assert(!destruction::mark_weld_broken(ds, w0));
    assert(destruction::intact_welds(ds) == 0 && ds.broken_welds == 1);
    assert(destruction::apply_damage(ds, barrel, 15.0, 0.05));
    var fired: i64[>..] = [];
    destruction::step_fuses(ds, 0.02, fired);
    assert(fired.len == 0);
    destruction::step_fuses(ds, 0.05, fired);
    assert(fired.len == 1 && fired[0] == barrel && ds.detonations == 1);
    assert(destruction::integrity_ratio(ds) < 0.4);

    // Particles & blast light flash lifecycle.
    var pp = particles::Pool { .. };
    particles::emit_explosion(pp, float3 { 0.0, 2.0, 0.0 }, 100.0);
    assert(pp.items.len > 50 && pp.trauma > 0.4);
    assert(particles::light_intensity(pp.lights[0]) > 10.0);
    particles::step(pp, 0.8);
    assert(particles::light_intensity(pp.lights[0]) == 0.0);

    // HDR Audio: close blast raises ceiling and ducks quiet ambience, then recovers.
    var hdr = audio_hdr::Engine { .. };
    let ear = float3 { 0.0, 1.5, 0.0 };
    let right = float3 { 1.0, 0.0, 0.0 };
    var srcs: audio_hdr::Source[2] = [
        audio_hdr::Source { pos: ear, loudness_db: 55.0, ref_dist: 1.0, spatial: false, active: true },
        audio_hdr::Source { pos: float3 { 5.0, 1.5, 0.0 }, loudness_db: 115.0, ref_dist: 5.0, spatial: true, active: true },
    ];
    var mixed: audio_hdr::MixResult[2] = [audio_hdr::MixResult { .. }; 2];
    audio_hdr::mix(hdr, 0.016, ear, right, srcs[..], mixed[..]);
    assert(hdr.ceiling_db >= 114.9);
    assert(mixed[1].gain > 0.99 && mixed[1].pan > 0.95);
    assert(mixed[0].gain == 0.0); // 55 dB is 60 dB below 115 dB ceiling -> fully ducked
    srcs[1].active = false;
    for i in 180 { audio_hdr::mix(hdr, 0.02, ear, right, srcs[..], mixed[..]); }
    assert(mixed[0].gain > 0.95); // recovered once blast ceiling decayed

    // Occlusion attenuation check.
    let clear_db = audio_hdr::effective_loudness(
        audio_hdr::Source { pos: float3 { 5.0, 1.5, 0.0 }, loudness_db: 95.0, ref_dist: 5.0, occlusion_db: 0.0, spatial: true, active: true },
        ear);
    let occ_db = audio_hdr::effective_loudness(
        audio_hdr::Source { pos: float3 { 5.0, 1.5, 0.0 }, loudness_db: 95.0, ref_dist: 5.0, occlusion_db: 12.0, spatial: true, active: true },
        ear);
    assert(clear_db - occ_db > 11.9 && clear_db - occ_db < 12.1);

    // Terrain crater deformation & bounds safety.
    var tf = terrain::Field { .. };
    terrain::init(tf);
    assert(terrain::cell_index(-1, 0) == -1 && terrain::cell_index(terrain::GRID, 0) == -1);
    assert(terrain::sample_height(tf, 0.0, 0.0) == 0.0);
    let mod = terrain::deform_crater(tf, 0.0, 0.0, 4.5, 1.4);
    assert(mod > 10 && tf.crater_count == 1);
    assert(terrain::sample_height(tf, 0.0, 0.0) < -1.0);
    let nrm = terrain::sample_normal(tf, terrain::GRID / 2 + 2, terrain::GRID / 2);
    assert(nrm.y > 0.5);

    // OBJ mesh parser & face-index safety.
    assert(mesh_obj::parse_face_index("1/2/3", 4) == 0);
    assert(mesh_obj::parse_face_index("-1//1", 4) == 3);
    assert(mesh_obj::parse_face_index("0", 4) == -1);
    assert(mesh_obj::parse_face_index("5", 4) == -1);
    assert(mesh_obj::parse_face_index("abc", 4) == -1);
    assert(mesh_obj::parse_face_index("1000000", 1000000) == 999999);
    assert(mesh_obj::parse_face_index("1000001", 1000000) == -1);
    assert(mesh_obj::parse_face_index("-1000001/2", 1000000) == -1);
    var md = mesh_obj::MeshData { .. };
    let quad_obj = "# quad\nv 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4\n";
    assert(mesh_obj::parse_obj(quad_obj, md));
    assert(md.indices.len == 6 && md.positions.len == 6);

    // Net sync: wire round-trip, monotonic sequence, epoch isolation, deterministic digest.
    var log_a = net_sync::Log { .. };
    var log_b = net_sync::Log { .. };
    net_sync::reset_epoch(log_a, 0);
    net_sync::reset_epoch(log_b, 0);
    let ev1 = net_sync::Event { seq: 1, epoch: log_a.epoch, client: 101, kind: net_sync::EVT_DETONATE,
                                x_mm: 3200, y_mm: 1500, z_mm: -2100, param: 140 };
    var wire: u8[>..] = [];
    net_sync::encode_event_line(ev1, wire);
    var decoded = net_sync::Event { .. };
    assert(net_sync::parse_event_line(wire, decoded));
    assert(decoded.seq == 1 && decoded.x_mm == 3200 && decoded.z_mm == -2100);
    assert(net_sync::commit(log_a, ev1));
    assert(!net_sync::commit(log_a, ev1)); // duplicate seq rejected
    assert(!net_sync::commit(log_a, net_sync::Event { seq: 2, epoch: log_a.epoch - 1, client: 101,
                                                      kind: net_sync::EVT_RIFLE, x_mm: 0, y_mm: 0, z_mm: 0, param: 1 }));
    assert(net_sync::commit(log_b, decoded));
    assert(log_a.digest == log_b.digest);
    var bad = net_sync::Event { .. };
    assert(!net_sync::parse_event_line("1,2,3", bad));
    assert(!net_sync::parse_event_line("999999999999,1,1,1,0,0,0,0", bad));

    // Lifecycle ledger: acquire/release symmetry, peak tracking, double-free detection.
    var led = lifecycle::Ledger { .. };
    lifecycle::acquire(led, lifecycle::KIND_GPU, 49);
    lifecycle::acquire(led, lifecycle::KIND_PHYSICS, 4);
    lifecycle::acquire(led, lifecycle::KIND_PROCESS, 1);
    assert(lifecycle::total_live(led) == 54 && !lifecycle::is_clean(led));
    assert(lifecycle::release(led, lifecycle::KIND_GPU, 49));
    assert(lifecycle::release(led, lifecycle::KIND_PHYSICS, 4));
    assert(lifecycle::release(led, lifecycle::KIND_PROCESS, 1));
    assert(lifecycle::is_clean(led) && led.peak[lifecycle::KIND_GPU] == 49);
    assert(!lifecycle::release(led, lifecycle::KIND_PROCESS, 1));
    assert(led.underflows == 1 && !lifecycle::is_clean(led));
    lifecycle::reset(led);
    assert(lifecycle::is_clean(led));

    // glTF 2.0 bounds-checked parser + embedded base64 buffer unpacking.
    var gp: i64 = 0;
    let gv, gok = gltf::parse_u32_token("  429", gp, 1000);
    assert(gok && gv == 429 && gp == 5);
    var gp_bad: i64 = 0;
    let _, gbad = gltf::parse_u32_token("999999999999", gp_bad, 100000);
    assert(!gbad);
    let sample_gltf = "{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{}],\"accessors\":[{},{}],\"skins\":[{}],\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorFactor\":[0.8,0.4,0.2,1.0],\"roughnessFactor\":0.5,\"metallicFactor\":0.25}}],\"nodes\":[{\"translation\":[1.0,2.0,3.0]},{\"translation\":[0.0,1.0,0.0]}],\"buffers\":[{\"uri\":\"data:application/octet-stream;base64,AAAAAAAA6AMAAAAAAADoAwAAAAABAAIA\"}],\"kxVertexCount\":3,\"kxIndexCount\":3}";
    var asset = gltf::Asset { .. };
    assert(gltf::parse_gltf(sample_gltf, asset));
    assert(asset.valid && asset.version_major == 2 && asset.mesh_count == 1 && asset.skin_count == 1);
    assert(asset.materials.len == 1 && asset.materials[0].roughness > 0.49 && asset.materials[0].roughness < 0.51);
    assert(asset.nodes.len == 2 && asset.positions.len == 3 && asset.indices.len == 3);

    // Skeletal hierarchy FK + 2-bone analytical IK solver.
    var rig = skeleton::Rig { .. };
    let b0 = skeleton::add_bone(rig, -1, float3 { 0.0, 0.0, 0.0 });
    let b1 = skeleton::add_bone(rig, b0, float3 { 0.0, 0.0, 0.3 });
    let b2 = skeleton::add_bone(rig, b1, float3 { 0.0, 0.0, 0.3 });
    assert(b0 == 0 && b1 == 1 && b2 == 2);
    skeleton::eval_pose(rig, skeleton::mat4_identity());
    assert(abs(rig.world_mats[2].c3.z - 0.6) < 0.01);
    let elb, wri = skeleton::solve_two_bone_ik(
        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.45 }, float3 { 0.0, -1.0, 0.2 }, 0.30, 0.30);
    assert(abs(length(elb) - 0.30) < 0.01 && abs(length(wri - elb) - 0.30) < 0.01);
    assert(abs(wri.z - 0.45) < 0.01 && elb.y < -0.05);

    // Data-driven PBR material registry + hot-reload `.kmat` roundtrip.
    var mlib = materials::Library { .. };
    materials::init_defaults(mlib);
    var kmat_txt: u8[>..] = [];
    materials::serialize_kmat(mlib, kmat_txt);
    assert(kmat_txt.len > 64);
    assert(materials::parse_kmat("M 1 0.9 0.8 0.7 0.42 0.10 0.09 0.0\n", mlib) == 1);
    assert(mlib.version == 2 && abs(mlib.entries[1].albedo_rough.w - 0.42) < 0.01);

    // Deterministic 3D Voronoi structural fracture with strict mass conservation.
    var vshards: fracture::CellShard[>..] = [];
    fracture::subdivide_block(float3 { 0.0, 2.0, 0.0 }, float3 { 0.85, 0.68, 0.40 },
                              float3 { 0.0, 0.5, 2.0 }, 8.0, 1337, vshards);
    assert(vshards.len == 8);
    var msum: f32 = 0.0;
    for vs in vshards { msum += vs.mass_frac; }
    assert(abs(msum - 1.0) < 0.001);

    // Binary UDP packet codec + Client-Side Prediction & Server Reconciliation.
    var pred = net_udp::Predictor { .. };
    var srv_st = net_udp::EntityState { .. };
    let c1 = net_udp::predict_input(pred, 4000, 0, 1);
    let c2 = net_udp::predict_input(pred, 4000, 2000, 0);
    let c3 = net_udp::predict_input(pred, 0, 2000, 0);
    assert(pred.pending.len == 3 && c3.seq == 3);
    var pkt: u8[>..] = [];
    net_udp::encode_input(1, 0, 0, c1, pkt);
    var dh = net_udp::Header { .. };
    var dcmd = net_udp::InputCmd { .. };
    assert(net_udp::decode_input(pkt, dh, dcmd) && dcmd.seq == 1 && dcmd.move_x == 4000);
    let _, bad_hdr = net_udp::decode_header("short");
    assert(!bad_hdr);
    // Server processes c1 and c2, sends authoritative snapshot with ack_seq=2; client reconciles c3!
    net_udp::step_entity(srv_st, c1);
    net_udp::step_entity(srv_st, c2);
    srv_st.ack_seq = 2;
    assert(net_udp::reconcile(pred, srv_st));
    assert(pred.pending.len == 1 && pred.pending[0].seq == 3);
    net_udp::step_entity(srv_st, c3);
    srv_st.ack_seq = 3;
    assert(pred.state.pos_x_mm == srv_st.pos_x_mm && pred.state.pos_z_mm == srv_st.pos_z_mm);
    assert(pred.state.digest == srv_st.digest);

    // World Partition cell streamer (hysteresis + floating-origin rebasing).
    var ws = world_stream::Streamer { .. };
    world_stream::update(ws, world_stream::WorldPos64 { x: 10.0, y: 0.0, z: 10.0 });
    assert(ws.resident.len == 25 && ws.rebases == 0);
    world_stream::update(ws, world_stream::WorldPos64 { x: 1200.0, y: 0.0, z: -800.0 });
    assert(ws.rebases == 1 && ws.resident.len == 25 && ws.to_unload.len == 25);
    let local_p = world_stream::to_local_f32(ws, world_stream::WorldPos64 { x: 1205.0, y: 2.0, z: -796.0 });
    assert(abs(local_p.x) < 64.0 && abs(local_p.z) < 64.0);

    // Rolling pass profiler.
    var prof = profiler::Tracker { .. };
    profiler::record(prof, profiler::FrameSample { total_ms: 8.0, phys_ms: 1.5, render_ms: 4.5, draw_calls: 12, lights: 8, decals: 16, .. });
    profiler::record(prof, profiler::FrameSample { total_ms: 12.0, phys_ms: 2.5, render_ms: 6.5, draw_calls: 14, lights: 10, decals: 18, .. });
    let ps = profiler::summarize(prof);
    assert(abs(ps.avg_ms - 10.0) < 0.01 && abs(ps.max_ms - 12.0) < 0.01 && ps.lights == 10);

    // glTF 2.0 binary .glb container header & chunk validation + parsing.
    let glb_json = "{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{}]}   "; // 44 bytes (4-byte aligned)
    var glb_bytes: u8[>..] = [];
    // 12-byte GLB header: magic="glTF"(0x46546C67), ver=2, total=20+44=64
    glb_bytes.append([0x67, 0x6C, 0x54, 0x46,  2, 0, 0, 0,  64, 0, 0, 0]);
    // 8-byte JSON chunk header: len=44, type="JSON"(0x4E4F534A)
    glb_bytes.append([44, 0, 0, 0,  0x4A, 0x53, 0x4F, 0x4E]);
    glb_bytes.append(glb_json);
    let ghdr, gok_glb = gltf::parse_glb_header(glb_bytes);
    assert(gok_glb && ghdr.version == 2 && ghdr.json_len == 44 && ghdr.bin_len == 0);
    var glb_asset = gltf::Asset { .. };
    assert(gltf::parse_glb(glb_bytes, glb_asset) && glb_asset.valid && glb_asset.mesh_count == 1);
    let _, gbad_glb = gltf::parse_glb_header("short");
    assert(!gbad_glb);
    // Regression: malicious u32 wraparound jlen = 0xFFFFFFFC (20 + jlen wraps to 16 in u32) must be rejected!
    var evil_glb: u8[>..] = [];
    evil_glb.append([0x67, 0x6C, 0x54, 0x46,  2, 0, 0, 0,  24, 0, 0, 0]);
    evil_glb.append([0xFC, 0xFF, 0xFF, 0xFF,  0x4A, 0x53, 0x4F, 0x4E,  0, 0, 0, 0]);
    let _, gevil_ok = gltf::parse_glb_header(evil_glb);
    assert(!gevil_ok);

    // Frustum culling & integer hysteresis LOD selector.
    let id_frust = culling::extract_frustum(
        float4 { 1.0, 0.0, 0.0, 0.0 },
        float4 { 0.0, 1.0, 0.0, 0.0 },
        float4 { 0.0, 0.0, 1.0, 0.0 },
        float4 { 0.0, 0.0, 0.0, 1.0 });
    assert(culling::sphere_visible(id_frust, float3 { 0.0, 0.0, 0.5 }, 0.25));
    assert(!culling::sphere_visible(id_frust, float3 { 5.0, 0.0, 0.5 }, 0.25));
    assert(culling::aabb_visible(id_frust, float3 { 0.0, 0.0, 0.5 }, float3 { 0.2, 0.2, 0.2 }));
    assert(!culling::aabb_visible(id_frust, float3 { 0.0, 0.0, -3.0 }, float3 { 0.2, 0.2, 0.2 }));
    assert(culling::select_lod(10000, -1, 2000) == culling::LOD_ULTRA);
    assert(culling::select_lod(29500, culling::LOD_ULTRA, 2000) == culling::LOD_ULTRA); // hysteresis holds LOD0
    assert(culling::select_lod(30500, culling::LOD_ULTRA, 2000) == culling::LOD_HIGH);  // crossed 28m+2m
    assert(culling::select_lod(27000, culling::LOD_HIGH, 2000) == culling::LOD_HIGH);   // hysteresis holds LOD1
    assert(culling::select_lod(25000, culling::LOD_HIGH, 2000) == culling::LOD_ULTRA);  // crossed 28m-2m
    assert(culling::select_lod(200000, culling::LOD_MEDIUM, 2000) == culling::LOD_FAR);

    // Voyager Parametric Geometry Builder: bevel boxes, organic trees, rally car, tangents, AO & outward CCW winding!
    var gmesh = geometry::MeshData { .. };
    geometry::build_bevel_box(gmesh, float3 { 1.0, 0.5, 0.5 }, 0.08, 2);
    assert(gmesh.verts.len > 100 && gmesh.indices.len >= 300);
    assert(gmesh.aabb_max.x > 0.98 && gmesh.aabb_min.x < -0.98);
    assert(mesh_signed_vol(gmesh) > 1.5);
    geometry::build_uv_sphere(gmesh, float3 { 1.0, 1.0, 1.0 }, 12, 18);
    assert(mesh_signed_vol(gmesh) > 3.5);
    geometry::build_cylinder(gmesh, 0.5, 0.5, 1.0, 16, 0.04);
    assert(mesh_signed_vol(gmesh) > 1.2);
    geometry::build_capsule(gmesh, 0.5, 0.5, 16);
    assert(mesh_signed_vol(gmesh) > 1.0);
    geometry::build_torus(gmesh, 2.0, 0.4, 20, 12);
    assert(mesh_signed_vol(gmesh) > 4.0);
    geometry::build_sculpted_rock(gmesh, float3 { 1.0, 0.8, 1.0 }, 19);
    assert(mesh_signed_vol(gmesh) > 1.5);
    geometry::build_organic_tree_trunk(gmesh, 6.0, 0.3, 42);
    assert(gmesh.verts.len > 150 && gmesh.aabb_max.y > 5.5);
    geometry::build_organic_foliage(gmesh, 2.2, 5.0, true, 101);
    assert(gmesh.verts.len > 500 && gmesh.indices.len > 1000 && mesh_signed_vol(gmesh) > 2.0);
    geometry::build_rally_car_body(gmesh);
    assert(gmesh.verts.len > 400 && gmesh.aabb_max.z > 2.0 && mesh_signed_vol(gmesh) > 2.5 && mesh_winding_alignment(gmesh) > 0.85);
    geometry::build_arch(gmesh, 3.0, 4.0, 1.2, 0.5, 12);
    assert(gmesh.verts.len > 100 && gmesh.aabb_max.y > 3.5);
    geometry::build_pitched_roof(gmesh, 2.0, 1.4, 3.0, 0.3);
    assert(gmesh.verts.len > 20 && gmesh.indices.len > 30);
    geometry::build_plane(gmesh, 10.0, 10.0, 4, 4);
    assert(mesh_avg_normal_y(gmesh) > 0.95);
    let rpts: float3[3] = [float3 { 0.0, 0.0, -10.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 10.0 }];
    geometry::build_road_ribbon(gmesh, rpts[..], 3.0, 0.25);
    assert(mesh_avg_normal_y(gmesh) > 0.85);

    // Standard IEEE-754 f32 glTF 2.0 bufferView/accessor decoding + MeshData conversion.
    let f32_one: u8[4] = [0x00, 0x00, 0x80, 0x3F];
    let f32_neg2: u8[4] = [0x00, 0x00, 0x00, 0xC0];
    assert(abs(gltf::read_f32_le(f32_one[..], 0) - 1.0) < 0.0001);
    assert(abs(gltf::read_f32_le(f32_neg2[..], 0) + 2.0) < 0.0001);
    var std_bin: u8[>..] = [];
    // 3 vertices (36 bytes): (0,0,0), (1,0,0), (0,1,0) + 3 u16 indices (6 bytes) + 2 pad = 44 bytes
    std_bin.append([
        0x00, 0x00, 0x00, 0x00,  0x00, 0x00, 0x00, 0x00,  0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x80, 0x3F,  0x00, 0x00, 0x00, 0x00,  0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,  0x00, 0x00, 0x80, 0x3F,  0x00, 0x00, 0x00, 0x00,
        0, 0,  1, 0,  2, 0,  0, 0
    ]);
    let std_json = "{\"asset\":{\"version\":\"2.0\"},\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]}";
    var std_asset = gltf::Asset { .. };
    assert(gltf::parse_gltf_with_bin(std_json, std_bin, std_asset));
    assert(std_asset.positions.len == 3 && std_asset.indices.len == 3);
    assert(abs(std_asset.positions[1].x - 1.0) < 0.001 && abs(std_asset.positions[2].y - 1.0) < 0.001);
    assert(gltf::to_mesh_data(std_asset, gmesh, true) && gmesh.verts.len == 3 && gmesh.indices.len == 3);

    // Voyager Declarative World IR (.kxworld) parsing, scatter expansion & live LLM patching.
    let sample_world = "{\"title\":\"Test World\",\"environment\":{\"preset\":\"wet_forest\",\"sun_elevation\":0.32,\"tonemapper\":\"agx\",\"wetness\":0.85},\"cameras\":[{\"name\":\"hero\",\"pos\":[6,2,10],\"target\":[0,1,0],\"fov\":45,\"f_stop\":2.8,\"dof\":true}],\"materials\":[{\"name\":\"car\",\"base_color\":[0.8,0.1,0.08],\"roughness\":0.22,\"metallic\":0.7,\"clearcoat\":1.0,\"procedural\":\"car_paint\"}],\"meshes\":[{\"name\":\"car_body\",\"kind\":\"rally_car\"}],\"nodes\":[{\"id\":\"hero_car\",\"mesh\":\"car_body\",\"material\":\"car\",\"pos\":[0,0,0],\"rot\":[0,25,0]}],\"scatters\":[{\"mesh\":\"car_body\",\"material\":\"car\",\"count\":5,\"seed\":99,\"area_min\":[-10,-10],\"area_max\":[10,10]}],\"lights\":[{\"kind\":\"spot\",\"pos\":[0,3,2],\"dir\":[0,-0.2,1],\"color\":[1,0.9,0.7],\"intensity\":45,\"range\":30,\"cone_deg\":32,\"cast_shadow\":true}]}";
    var w = world_ir::World { .. };
    assert(world_ir::parse_world(sample_world, w) && w.valid);
    assert(w.env.preset == world_ir::ENV_WET_FOREST && w.env.tonemapper == world_ir::TONE_AGX);
    assert(w.cameras.len == 1 && w.cameras[0].dof_enabled && w.mats.len == 1 && w.mats[0].clearcoat > 0.99);
    assert(w.nodes.len == 1 && w.lights.len == 1 && w.lights[0].cast_shadow);
    let sc_added = world_ir::expand_scatters(w);
    assert(sc_added == 5 && w.nodes.len == 6);
    assert(world_ir::apply_patch("{\"nodes\":[{\"id\":\"hero_car\",\"mesh\":\"car_body\",\"material\":\"car\",\"pos\":[2,0,4]}]}", w));
    assert(w.nodes.len == 6 && abs(w.nodes[0].pos.x - 2.0) < 0.01 && abs(w.nodes[0].pos.z - 4.0) < 0.01);

    print("ok destruction, particles, HDR audio, terrain, OBJ, glTF/GLB, skeleton/IK, materials, Voronoi, net_udp, world_stream, culling, profiler, geometry, world_ir & lifecycle");
}

fn mesh_signed_vol(m: const geometry::MeshData&) -> f32 {
    var vol: f32 = 0.0;
    var i: i64 = 0;
    while i + 2 < m.indices.len {
        let a = m.verts[m.indices[i + 0] as i64].pos;
        let b = m.verts[m.indices[i + 1] as i64].pos;
        let c = m.verts[m.indices[i + 2] as i64].pos;
        vol += dot(a, cross(b, c));
        i += 3;
    }
    return vol / 6.0;
}

fn mesh_avg_normal_y(m: const geometry::MeshData&) -> f32 {
    var ny: f32 = 0.0;
    var cnt: i64 = 0;
    var i: i64 = 0;
    while i + 2 < m.indices.len {
        let a = m.verts[m.indices[i + 0] as i64].pos;
        let b = m.verts[m.indices[i + 1] as i64].pos;
        let c = m.verts[m.indices[i + 2] as i64].pos;
        let cr = cross(b - a, c - a);
        let l = length(cr);
        if l > 0.00001 { ny += cr.y / l; cnt += 1; }
        i += 3;
    }
    return if cnt > 0 { ny / cnt } else { 0.0 };
}

fn mesh_winding_alignment(m: const geometry::MeshData&) -> f32 {
    var aligned: i64 = 0;
    var total: i64 = 0;
    var i: i64 = 0;
    while i + 2 < m.indices.len {
        let v0 = m.verts[m.indices[i + 0] as i64];
        let v1 = m.verts[m.indices[i + 1] as i64];
        let v2 = m.verts[m.indices[i + 2] as i64];
        let fnrm = cross(v1.pos - v0.pos, v2.pos - v0.pos);
        if length(fnrm) > 0.000001 {
            let vn = v0.normal + v1.normal + v2.normal;
            if dot(fnrm, vn) > 0.0 { aligned += 1; }
            total += 1;
        }
        i += 3;
    }
    return if total > 0 { aligned as f32 / total } else { 0.0 };
}

fn voyager_v2_domain() {
    var m = geometry::MeshData { .. };
    // 1. Porous foliage card kits
    geometry_kit::build_pine_foliage_cards(m, 2.6, 7.4, 42);
    assert(m.verts.len >= 1000 && m.indices.len >= 3000);
    geometry_kit::build_oak_foliage_cards(m, 2.5, 3.6, 303);
    assert(m.verts.len >= 1500 && m.indices.len >= 4000);
    geometry_kit::build_fern_clump(m, 0.95, 0.68, 55);
    assert(m.verts.len >= 120 && m.indices.len >= 300);

    // 2. Hero automotive running gear (outward winding verified!)
    geometry_kit::build_tire_tread(m, 0.37, 0.155, 24);
    assert(m.verts.len > 200 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_spoke_rim(m, 0.255, 0.145, 6);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);

    // 3. Architectural & storytelling kits
    geometry_kit::build_cornice_house(m, 2.4, 3.0, 2.2);
    assert(m.verts.len > 500 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_recessed_window(m, 0.48, 0.64, 0.16);
    assert(m.verts.len > 200 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_detailed_roof(m, 2.5, 1.5, 2.4, 0.40);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_detailed_arch(m, 3.2, 4.4, 2.2, 0.75, 16);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_classical_fountain(m, 2.35);
    assert(m.verts.len > 600 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_water_arcs(m, 0.94, 2.10, 0.58, 8);
    assert(m.verts.len > 500 && mesh_winding_alignment(m) > 0.95);
    geometry_kit::build_cafe_bistro(m);
    assert(m.verts.len > 300 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_planter_pot(m, 0.36, 0.52);
    assert(m.verts.len > 150 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_guardrail(m, 4.5);
    assert(m.verts.len > 150 && mesh_winding_alignment(m) > 0.90);
    // High-craft V4 procedural builders (WRC interior, signs, understory, Pixar critter, Mediterranean town architecture!)
    geometry_kit::build_car_interior(m);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_rally_sign(m);
    assert(m.verts.len > 120 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_grass_tuft(m, 0.55, 0.48, 77);
    assert(m.verts.len > 200);
    geometry_kit::build_fallen_log(m, 2.8, 0.22, 91);
    assert(m.verts.len > 100 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_critter(m);
    assert(m.verts.len > 800 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_balcony(m, 1.10, 0.65);
    assert(m.verts.len > 300 && mesh_winding_alignment(m) > 0.90);
    geometry_kit::build_shopfront(m, 1.45, 2.65);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.88);
    geometry_kit::build_street_lamp(m, 3.6);
    assert(m.verts.len > 250 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_bench(m, 1.65);
    assert(m.verts.len > 250 && mesh_winding_alignment(m) > 0.88);
    geometry_kit::build_flower_box(m, 0.48, 31);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_produce_crate(m, 0.34);
    assert(m.verts.len > 400 && mesh_winding_alignment(m) > 0.85);
    geometry_kit::build_parasol(m, 1.45, 2.55);
    assert(m.verts.len > 150 && mesh_winding_alignment(m) > 0.85);

    // 4. World IR parent->child hierarchical transform + verge_max_w + cutout proc IDs
    var w = world_ir::World { .. };
    let src = "{\"materials\":[{\"name\":\"pine\",\"procedural\":\"pine_cards\"},{\"name\":\"oak\",\"procedural\":\"oak_cards\"},{\"name\":\"fern\",\"procedural\":\"fern_cards\"}],\"meshes\":[{\"name\":\"t\",\"kind\":\"tire_tread\"}],\"nodes\":[{\"id\":\"car\",\"mesh\":\"t\",\"material\":\"pine\",\"pos\":[10,2,5],\"rot\":[0,90,0],\"scale\":[1,1,1]},{\"id\":\"wheel\",\"parent\":\"car\",\"mesh\":\"t\",\"material\":\"pine\",\"pos\":[0,0,2],\"rot\":[0,0,0],\"scale\":[1,1,1]}],\"scatters\":[{\"mesh\":\"t\",\"material\":\"fern\",\"count\":12,\"avoid_road_w\":4.0,\"verge_max_w\":7.5}]}";
    assert(world_ir::parse_world(src, w));
    assert(w.mats.len == 3 && w.mats[0].proc_id == materials::PROC_PINE_CARDS);
    assert(w.mats[1].proc_id == materials::PROC_OAK_CARDS && w.mats[2].proc_id == materials::PROC_FERN_CARDS);
    assert(w.meshes.len == 1 && w.meshes[0].kind == world_ir::MESH_TIRE_TREAD);
    assert(w.scatters.len == 1 && abs(w.scatters[0].verge_max_w - 7.5) < 0.01);
    assert(w.nodes.len == 2);
    // Parent at (10,2,5) rotated +90 deg around Y maps local (0,0,2) -> (+2,0,0) => world (12, 2, 5)!
    let wp, wq, ws = world_ir::node_world_transform(w, 1);
    assert(abs(wp.x - 12.0) < 0.02 && abs(wp.y - 2.0) < 0.02 && abs(wp.z - 5.0) < 0.02);
    assert(abs(ws.x - 1.0) < 0.01 && abs(wq.w) < 0.8);

    // 5. Turing-complete patch remove_nodes (cascading parent->child delete!), ground_y query, and JSON round-trip export!
    let p_add = "{\"meshes\":[{\"name\":\"g\",\"kind\":\"plane\",\"size\":[20,1,20],\"p0\":0.0}],\"nodes\":[{\"id\":\"floor\",\"mesh\":\"g\",\"material\":\"pine\",\"pos\":[0,1.5,0]}]}";
    assert(world_ir::apply_patch(p_add, w));
    assert(abs(world_ir::query_ground_y(w, 0.0, 0.0) - 1.5) < 0.02);
    assert(world_ir::apply_patch("{\"remove_nodes\":[\"car\"]}", w));
    // Removing parent "car" cascades cleanly to child "wheel", leaving only "floor"!
    assert(w.nodes.len == 1 && world_ir::eq_name32(w.nodes[0].id, w.nodes[0].id_len, "floor"));
    var exported: u8[>..] = [];
    world_ir::serialize_world_json(w, exported);
    var w2 = world_ir::World { .. };
    assert(world_ir::parse_world(exported, w2) && w2.nodes.len == 1 && w2.mats.len == 3);
}

fn voyager_v5_domain() {
    // 1. Pure-K 512x512 Typography & Decal Canvas Engine (including UTF-8 accented Latin-1 "CAFFÈ LA PIAZZA")
    var c = tex_canvas::Canvas { .. };
    var sp = tex_canvas::StyleSpec { .. };
    sp.preset_len = world_ir::copy_name32("cafe_sign", sp.preset);
    sp.title_len  = world_ir::copy_name64("CAFF\xC3\x88 LA PIAZZA", sp.title);
    sp.sub_len    = world_ir::copy_name64("ESPRESSO * GELATO", sp.subtitle);
    sp.bg_color   = [22, 13, 8, 255];
    sp.accent     = [255, 220, 102, 255];
    sp.text_color = [255, 253, 240, 255];
    tex_canvas::generate_style(c, sp);
    assert(c.w == 512 && c.h == 512 && c.pixels.len == 512 * 512 * 4);
    var bright_px: i64 = 0;
    var dark_px: i64 = 0;
    var pi: i64 = 0;
    while pi + 3 < c.pixels.len {
        let luma = (c.pixels[pi] as i64) + c.pixels[pi + 1] + c.pixels[pi + 2];
        if luma > 500 { bright_px += 1; } else if luma < 140 { dark_px += 1; }
        pi += 16;
    }
    assert(bright_px > 2000 && dark_px > 20000);
    // Verify other V5 presets cleanly produce non-uniform 512x512 canvases
    sp.preset_len = world_ir::copy_name32("eu_plate", sp.preset);
    sp.title_len  = world_ir::copy_name64("KX-07 WRC", sp.title);
    tex_canvas::generate_style(c, sp);
    assert(c.pixels.len == 512 * 512 * 4);
    sp.preset_len = world_ir::copy_name32("street_plaque", sp.preset);
    sp.title_len  = world_ir::copy_name64("VIA DEL SOLE", sp.title);
    tex_canvas::generate_style(c, sp);
    assert(c.pixels.len == 512 * 512 * 4);

    // 2. Pure-K Loop Subdivision Surfaces (4x triangle refinement + positive volume + outward winding)
    var bm = geometry::MeshData { .. };
    geometry::build_bevel_box(bm, float3 { 0.8, 0.8, 0.8 }, 0.08, 1);
    let tris_before = bm.indices.len / 3;
    subd::subdivide_loop(bm, 1, 62.0);
    let tris_after = bm.indices.len / 3;
    assert(tris_after == tris_before * 4);
    assert(mesh_signed_vol(bm) > 1.5 && mesh_winding_alignment(bm) > 0.90);

    // 3. Pure-K Lathe & Loft surface builders + V5 curved glass & signboard builders
    let prof: float2[6] = [
        float2 { 0.01, 0.0 }, float2 { 0.45, 0.04 }, float2 { 0.55, 0.45 },
        float2 { 0.32, 0.85 }, float2 { 0.42, 1.10 }, float2 { 0.01, 1.15 },
    ];
    var lm = geometry::MeshData { .. };
    subd::build_lathe(lm, prof[..], 16);
    assert(lm.verts.len > 80 && lm.indices.len > 240 && mesh_winding_alignment(lm) > 0.85);
    let rings: float3[12] = [
        float3 { -0.5, 0.0, -0.5 }, float3 { 0.5, 0.0, -0.5 }, float3 { 0.5, 0.0, 0.5 }, float3 { -0.5, 0.0, 0.5 },
        float3 { -0.4, 0.6, -0.4 }, float3 { 0.4, 0.6, -0.4 }, float3 { 0.4, 0.6, 0.4 }, float3 { -0.4, 0.6, 0.4 },
        float3 { -0.2, 1.2, -0.2 }, float3 { 0.2, 1.2, -0.2 }, float3 { 0.2, 1.2, 0.2 }, float3 { -0.2, 1.2, 0.2 },
    ];
    subd::build_loft(lm, rings[..], 4, 3, true);
    assert(lm.verts.len > 12 && lm.indices.len >= 48);

    geometry_kit::build_sign_board(lm, float3 { 0.8, 0.25, 0.014 });
    assert(lm.verts.len >= 20 && mesh_winding_alignment(lm) > 0.95);
    geometry_kit::build_curved_glass(lm, 0.77, 0.63, 0.39);
    assert(lm.verts.len > 40 && lm.indices.len > 100);
    geometry_kit::build_side_window_glass(lm, 1.0);
    assert(lm.verts.len > 12 && lm.indices.len > 24);

    // 4. World IR V5 schema (textures, animations, subdivide, probe_pos) + partial-field patch preservation!
    var w = world_ir::World { .. };
    let v5_src = "{\"title\":\"V5 Domain\",\"environment\":{\"preset\":\"sunny_town\",\"probe_pos\":[1.5,2.0,-3.0],\"probe_exclude_r\":2.2},\"textures\":[{\"name\":\"t1\",\"preset\":\"cafe_sign\",\"title\":\"CAFE\",\"subtitle\":\"1924\"}],\"materials\":[{\"name\":\"m1\",\"base_color\":[0.8,0.4,0.2],\"roughness\":0.6,\"albedo_tex\":\"t1\",\"procedural\":\"clean_pbr\"}],\"meshes\":[{\"name\":\"b1\",\"kind\":\"bevel_box\",\"size\":[1,1,1],\"subdivide\":1,\"crease_deg\":55}],\"nodes\":[{\"id\":\"hero\",\"mesh\":\"b1\",\"material\":\"m1\",\"pos\":[2,0,3],\"rot\":[0,45,0],\"scale\":[1.2,1.2,1.2]}],\"animations\":[{\"target\":\"hero\",\"kind\":\"bob\",\"axis\":[0,1,0],\"amp\":0.2,\"speed\":2.5}]}";
    assert(world_ir::parse_world(v5_src, w));
    assert(w.textures.len == 1 && w.anims.len == 1 && w.anims[0].kind == world_ir::ANIM_BOB);
    assert(w.meshes.len == 1 && w.meshes[0].subdivide == 1 && abs(w.meshes[0].crease_deg - 55.0) < 0.1);
    assert(abs(w.env.probe_pos.x - 1.5) < 0.01 && abs(w.env.probe_exclude_r - 2.2) < 0.01);
    // Partial node update MUST preserve mesh, material, rot, and scale!
    assert(world_ir::apply_patch("{\"nodes\":[{\"id\":\"hero\",\"pos\":[5,1,6]}]}", w));
    assert(w.nodes.len == 1 && abs(w.nodes[0].pos.x - 5.0) < 0.01 && abs(w.nodes[0].rot_deg.y - 45.0) < 0.1);
    assert(world_ir::eq_name32(w.nodes[0].mesh, w.nodes[0].mesh_len, "b1"));
    assert(world_ir::eq_name32(w.nodes[0].material, w.nodes[0].mat_len, "m1"));
    // Partial material update MUST preserve base_color and albedo_tex!
    assert(world_ir::apply_patch("{\"materials\":[{\"name\":\"m1\",\"roughness\":0.25}]}", w));
    assert(abs(w.mats[0].roughness - 0.25) < 0.01 && abs(w.mats[0].base_color.x - 0.8) < 0.01 && w.mats[0].albedo_tex_len == 2);
    // Round-trip JSON export & re-parse
    var js: u8[>..] = [];
    world_ir::serialize_world_json(w, js);
    var w3 = world_ir::World { .. };
    assert(world_ir::parse_world(js, w3) && w3.textures.len == 1 && w3.anims.len == 1 && w3.meshes[0].subdivide == 1);
    print("ok voyager v5 domain (tex_canvas UTF-8, Loop SubD, lathe/loft, partial patch & round-trip)");
}

fn godot_core_domain() {
    // 1. SceneTree: Generational NodeId, Dirty Global Transform3D, NodePath, Groups, Signals, ProcessMode, queue_free, Area3D
    var st = scene_tree::Tree { .. };
    scene_tree::reset(st);
    let world_n = scene_tree::add_node(st, st.root_id, "World",
        scene_tree::Transform3D { pos: float3 { 10.0, 0.0, 5.0 }, .. });
    let player_n = scene_tree::add_node(st, world_n, "Player",
        scene_tree::Transform3D { pos: float3 { 2.0, 1.0, -1.0 }, .. });
    let ui_n = scene_tree::add_node(st, st.root_id, "PauseMenu",
        scene_tree::Transform3D { .. }, -1, scene_tree::PROCESS_WHEN_PAUSED);
    let hud_n = scene_tree::add_node(st, st.root_id, "AlwaysHud",
        scene_tree::Transform3D { .. }, -1, scene_tree::PROCESS_ALWAYS);
    let trigger_n = scene_tree::add_node(st, world_n, "GoalZone",
        scene_tree::Transform3D { pos: float3 { 5.0, 1.0, -1.0 }, .. });

    // Cached global transform propagation: World(10,0,5) + Player(2,1,-1) = (12,1,4)
    let pg = scene_tree::get_global(st, player_n);
    assert(abs(pg.pos.x - 12.0) < 0.001 && abs(pg.pos.y - 1.0) < 0.001 && abs(pg.pos.z - 4.0) < 0.001);

    // NodePath resolution ("/root/World/Player", "../GoalZone")
    let found_p = scene_tree::get_node(st, st.root_id, "/root/World/Player");
    let found_g = scene_tree::get_node(st, player_n, "../GoalZone");
    assert(scene_tree::id_eq(found_p, player_n) && scene_tree::id_eq(found_g, trigger_n));

    // ProcessMode pause inheritance
    assert(scene_tree::can_process(st, player_n) && !scene_tree::can_process(st, ui_n) && scene_tree::can_process(st, hud_n));
    st.paused = true;
    assert(!scene_tree::can_process(st, player_n) && scene_tree::can_process(st, ui_n) && scene_tree::can_process(st, hud_n));
    st.paused = false;

    // Groups
    assert(scene_tree::add_to_group(st, player_n, "actors"));
    assert(scene_tree::add_to_group(st, trigger_n, "triggers"));
    var g_out: scene_tree::NodeId[>..] = [];
    scene_tree::get_nodes_in_group(st, "actors", g_out);
    assert(g_out.len == 1 && scene_tree::id_eq(g_out[0], player_n));

    // Area3D signals (`body_entered` -> `body_exited`)
    let _ = scene_tree::add_area(st, trigger_n, 1.8);
    assert(scene_tree::connect(st, trigger_n, scene_tree::SIG_BODY_ENTERED, hud_n, 101));
    assert(scene_tree::connect(st, trigger_n, scene_tree::SIG_BODY_EXITED,  hud_n, 102));
    let subs: scene_tree::NodeId[1] = [player_n];
    assert(scene_tree::step_areas(st, subs[..]) == 0 && st.sig_queue.len == 0); // 3m away -> outside
    scene_tree::set_local(st, player_n, scene_tree::Transform3D { pos: float3 { 4.8, 1.0, -1.0 }, .. });
    assert(scene_tree::step_areas(st, subs[..]) == 1 && st.sig_queue.len == 1 && st.sig_queue[0].handler == 101);
    scene_tree::clear_signals(st);
    scene_tree::set_local(st, player_n, scene_tree::Transform3D { pos: float3 { 0.0, 1.0, -1.0 }, .. });
    assert(scene_tree::step_areas(st, subs[..]) == 1 && st.sig_queue.len == 1 && st.sig_queue[0].handler == 102);

    // Deferred queue_free() cascades subtree & invalidates generational NodeId cleanly!
    scene_tree::queue_free(st, world_n);
    assert(scene_tree::is_valid(st, player_n)); // still alive until flush_freed!
    let freed = scene_tree::flush_freed(st);
    assert(freed == 3 && !scene_tree::is_valid(st, world_n) && !scene_tree::is_valid(st, player_n));
    let reused = scene_tree::add_node(st, st.root_id, "Reused");
    assert(scene_tree::is_valid(st, reused) && !scene_tree::is_valid(st, player_n)); // generation incremented!

    // 2. Tween (12 TransitionTypes x 4 EaseTypes, parallel/chain) + AnimationPlayer + StateMachine cross-fade
    for tr in 12 {
        for es in 4 {
            let v0 = tween::sample_curve(tr as i32, es as i32, 0.0);
            let v1 = tween::sample_curve(tr as i32, es as i32, 1.0);
            let vm = tween::sample_curve(tr as i32, es as i32, 0.5);
            assert(abs(v0) < 0.01 && abs(v1 - 1.0) < 0.01 && vm > -1.5 && vm < 2.5);
        }
    }
    var tw = tween::Runner { .. };
    let t0 = tween::add_tweener(tw, "hero", tween::PROP_POS, float3 { 0.0, 0.0, 0.0 }, float3 { 10.0, 0.0, 0.0 },
                                1.0, tween::TRANS_CUBIC, tween::EASE_OUT, 0.0, true, 1);
    let t1 = tween::add_tweener(tw, "hero", tween::PROP_SCALE, float3 { 1.0, 1.0, 1.0 }, float3 { 2.0, 2.0, 2.0 },
                                0.5, tween::TRANS_BACK, tween::EASE_OUT, 0.0, false, 1); // sequential group 1!
    for _k in 5 { let _ = tween::step(tw, 0.1); }
    assert(tw.items[t0].current_v.x > 7.0 && !tw.items[t0].finished && tw.items[t1].elapsed == 0.0);
    for _k in 6 { let _ = tween::step(tw, 0.1); }
    assert(tw.items[t0].finished && abs(tw.items[t0].current_v.x - 10.0) < 0.01 && tw.cur_group == 1);
    for _k in 6 { let _ = tween::step(tw, 0.1); }
    assert(tw.items[t1].finished && abs(tw.items[t1].current_v.x - 2.0) < 0.01);

    // AnimationPlayer Cubic track + AnimationTree cross-fade StateMachine
    var clip_a = tween::AnimClip { length: 1.0, looping: true, .. };
    var tr_a = tween::Track { prop: tween::PROP_POS, interp: tween::INTERP_CUBIC, .. };
    assert(tween::push_key(tr_a, 0.0, float3 { 0.0, 0.0, 0.0 }));
    assert(tween::push_key(tr_a, 0.5, float3 { 0.0, 2.0, 0.0 }));
    assert(tween::push_key(tr_a, 1.0, float3 { 0.0, 0.0, 0.0 }));
    assert(tween::push_track(clip_a, tr_a));
    var clip_b = tween::AnimClip { length: 1.0, looping: true, .. };
    var tr_b = tween::Track { prop: tween::PROP_POS, interp: tween::INTERP_LINEAR, .. };
    assert(tween::push_key(tr_b, 0.0, float3 { 10.0, 0.0, 0.0 }));
    assert(tween::push_key(tr_b, 1.0, float3 { 10.0, 0.0, 0.0 }));
    assert(tween::push_track(clip_b, tr_b));
    var sm = tween::StateMachine { .. };
    let ia = tween::add_clip(sm, clip_a);
    let ib = tween::add_clip(sm, clip_b);
    tween::step_state_machine(sm, 0.5);
    assert(abs(tween::sample_state_machine(sm, 0).y - 2.0) < 0.05 && ia == 0);
    assert(tween::travel(sm, ib, 0.4));
    tween::step_state_machine(sm, 0.2);
    let mid_blend = tween::sample_state_machine(sm, 0);
    assert(mid_blend.x > 3.0 && mid_blend.x < 7.0); // smooth mid-crossfade!
    tween::step_state_machine(sm, 0.25);
    assert(abs(tween::sample_state_machine(sm, 0).x - 10.0) < 0.05);

    // 3. InputMap: deadzone, circularly-clamped `get_vector()`, and 120ms input buffer!
    var im = input_map::Map { .. };
    let _ = input_map::add_action(im, "move_left", 0.15);
    let _ = input_map::add_action(im, "move_right", 0.15);
    let _ = input_map::add_action(im, "move_up", 0.15);
    let _ = input_map::add_action(im, "move_down", 0.15);
    let _ = input_map::add_action(im, "jump", 0.1);
    assert(input_map::bind_code(im, "jump", 32));
    input_map::begin_frame(im, 0.016);
    input_map::set_action_raw(im, "move_right", 1.0);
    input_map::set_action_raw(im, "move_up", 1.0);
    input_map::feed_code(im, 32, 1.0, 0.12);
    let mv = input_map::get_vector(im, "move_left", "move_right", "move_down", "move_up");
    assert(abs(length(mv) - 1.0) < 0.01 && mv.x > 0.68 && mv.y > 0.68); // circular clamp kills 1.414x diagonal boost!
    assert(input_map::is_action_just_pressed(im, "jump"));
    input_map::begin_frame(im, 0.05); // released 50ms later, still inside 120ms buffer!
    assert(input_map::is_action_just_released(im, "jump"));
    assert(input_map::consume_buffered(im, "jump"));
    assert(!input_map::consume_buffered(im, "jump")); // consumed once!

    // 4. CharacterBody3D: move_and_slide wall projection, coyote jump, floor snap & stair auto-step!
    var cb = char_body::Body { pos: float3 { 0.0, 1.65, 0.0 }, on_floor: true, coyote_timer: 0.12, .. };
    let wmins: float3[1] = [float3 { 1.0, 0.0, -5.0 }];
    let wmaxs: float3[1] = [float3 { 2.0, 4.0,  5.0 }];
    // Walk diagonally (+X, +Z) into tall X=1 wall -> MUST slide cleanly along +Z without penetrating X=1!
    for _s in 30 {
        let _ = char_body::apply_jump_and_gravity(cb, float3 { 4.0, 0.0, 4.0 }, false, 1.0 / 60.0);
        char_body::move_and_slide_aabbs(cb, 1.0 / 60.0, 0.0, wmins[..], wmaxs[..]);
    }
    assert(cb.on_wall && cb.pos.x < 0.65 && cb.pos.z > 1.5); // slid cleanly along +Z!
    // Coyote jump still works 60ms after stepping off floor!
    cb.on_floor = false;
    cb.coyote_timer = 0.08;
    assert(char_body::apply_jump_and_gravity(cb, float3 { 0.0, 0.0, 0.0 }, true, 0.016));
    assert(cb.velocity.y > 7.0);

    // 5. NavigationServer3D: obstacle bake + binary-heap A* + Funnel string-pulling + RVO2 head-on avoidance!
    var nmap = nav3d::NavMap { .. };
    nav3d::init_map(nmap, -10.0, -10.0, 10.0, 10.0, 0.5);
    let omins: float3[1] = [float3 { -0.5, 0.0, -3.5 }];
    let omaxs: float3[1] = [float3 {  0.5, 2.0,  3.5 }];
    nav3d::bake_obstacles(nmap, omins[..], omaxs[..], 0.45);
    var path: float3[>..] = [];
    assert(nav3d::find_path(nmap, float3 { -4.0, 0.0, 0.0 }, float3 { 4.0, 0.0, 0.0 }, path));
    // Funnel string-pulling simplifies ~24 grid steps down to <= 6 tight corner waypoints routing around wall!
    assert(path.len >= 3 && path.len <= 8);
    assert(abs(path[path.len - 1].x - 4.0) < 0.6);
    // RVO2 head-on two-agent swap: agents pass smoothly without colliding (min center distance > 0.65m)!
    var apool = nav3d::AgentPool { .. };
    var open_map = nav3d::NavMap { .. };
    nav3d::init_map(open_map, -10.0, -10.0, 10.0, 10.0, 0.5);
    let a0 = nav3d::spawn_agent(apool, open_map, "a0", float3 { -3.5, 0.0, 0.0 }, float3 {  3.5, 0.0, 0.0 }, 3.2, 0.45);
    let a1 = nav3d::spawn_agent(apool, open_map, "a1", float3 {  3.5, 0.0, 0.0 }, float3 { -3.5, 0.0, 0.0 }, 3.2, 0.45);
    var min_sep: f32 = 999.0;
    for _step in 160 {
        let _ = nav3d::step_agents(apool, open_map, 0.025);
        let d = length(apool.items[a0].pos - apool.items[a1].pos);
        if d < min_sep { min_sep = d; }
    }
    assert(min_sep > 0.65 && apool.items[a0].reached && apool.items[a1].reached);

    // 6. AudioServer Bus Rack (Master/SFX/Ambience, Mute, Solo, Cycle Safety) + Biquad/Limiter/Reverb DSP!
    var rack = audio_bus::Rack { .. };
    audio_bus::init_defaults(rack);
    assert(audio_bus::get_bus_index(rack, "SFX") == audio_bus::BUS_SFX);
    assert(!audio_bus::set_bus_send(rack, audio_bus::BUS_SFX, audio_bus::BUS_SFX)); // cycle rejected!
    audio_bus::set_bus_volume_db(rack, audio_bus::BUS_MASTER, -6.0);
    let g_sfx = audio_bus::effective_gain(rack, audio_bus::BUS_SFX);
    assert(g_sfx > 0.45 && g_sfx < 0.55); // -6 dB ~= 0.501!
    audio_bus::set_bus_solo(rack, audio_bus::BUS_AMB, true);
    assert(audio_bus::effective_gain(rack, audio_bus::BUS_SFX) == 0.0 && audio_bus::effective_gain(rack, audio_bus::BUS_AMB) > 0.2);
    audio_bus::set_bus_solo(rack, audio_bus::BUS_AMB, false);
    audio_bus::set_bus_mute(rack, audio_bus::BUS_SFX, true);
    assert(audio_bus::effective_gain(rack, audio_bus::BUS_SFX) == 0.0);

    // DSP: Low-pass biquad attenuates Nyquist high-frequency square wave while preserving DC/low-freq, limiter clamps peaks!
    var lp = audio_bus::biquad_design(audio_bus::FILTER_LP, 48000.0, 400.0);
    var sig: f32[>..] = [];
    sig.resize(256, 0.0);
    for i in 256 { sig[i] = if i % 2 == 0 { 2.5 } else { -2.5 }; }
    audio_bus::biquad_process(lp, sig[..]);
    assert(abs(sig[200]) < 0.15); // 24 kHz alternating signal strongly attenuated by 400 Hz LP!
    for i in 256 { sig[i] = 3.0; }
    audio_bus::soft_limit(sig[..], 0.95);
    assert(sig[0] <= 0.951 && sig[0] > 0.85);
    audio_bus::apply_reverb(sig[..], 48000, 0.5, 0.25);
    audio_bus::update_meter(rack, audio_bus::BUS_MASTER, sig[..]);
    assert(rack.buses[audio_bus::BUS_MASTER].peak_db > -6.0);

    print("ok godot core domain (SceneTree/Signals/Area3D, Tween/StateMachine, InputMap, CharacterBody3D, Nav3D A*+Funnel+RVO2, AudioBus+DSP)");
}

fn godot_v7_deep_domain() {
    // 1. SceneTree v7: lifecycle notifications, %UniqueName, call_group, Area3D Box/Layers/Masks, 500-cycle stress, CBMC R9 target
    assert(scene_tree::validate_slot_gen(0, 1, 4, true, 1));
    assert(!scene_tree::validate_slot_gen(-1, 1, 4, true, 1));
    assert(!scene_tree::validate_slot_gen(4, 1, 4, true, 1));
    assert(!scene_tree::validate_slot_gen(1, 1, 4, false, 1));
    assert(!scene_tree::validate_slot_gen(1, 1, 4, true, 2)); // ABA stale generation rejected!
    assert(!scene_tree::validate_slot_gen(1, 0, 4, true, 0));

    var st = scene_tree::Tree { .. };
    scene_tree::reset(st);
    let hero = scene_tree::add_node(st, st.root_id, "Hero", scene_tree::Transform3D { pos: float3 { 0.0, 0.0, 0.0 }, .. });
    assert(st.notifs.len == 2 && st.notifs[0].kind == scene_tree::NOTIF_ENTER_TREE && st.notifs[1].kind == scene_tree::NOTIF_READY);
    scene_tree::set_unique_name(st, hero, true);
    assert(scene_tree::id_eq(scene_tree::get_node(st, st.root_id, "%Hero"), hero));
    assert(scene_tree::add_to_group(st, hero, "squad"));
    let listener = scene_tree::add_node(st, st.root_id, "HQ");
    assert(scene_tree::connect(st, hero, "alert", listener, 77));
    assert(scene_tree::call_group(st, "squad", "alert", 99) == 1 && st.sig_queue.len == 1 && st.sig_queue[0].arg_i64 == 99);
    scene_tree::clear_signals(st);

    // Area3D Box trigger + collision layer/mask filtering + area_entered/area_exited!
    let zone_a = scene_tree::add_node(st, st.root_id, "ZoneA", scene_tree::Transform3D { pos: float3 { 5.0, 0.0, 0.0 }, .. });
    let zone_b = scene_tree::add_node(st, st.root_id, "ZoneB", scene_tree::Transform3D { pos: float3 { 5.5, 0.0, 0.0 }, .. });
    let _ = scene_tree::add_area_box(st, zone_a, float3 { 1.5, 1.5, 1.5 }, 1, 2); // masks layer 2 ONLY!
    let _ = scene_tree::add_area(st, zone_b, 1.0, 2, 1);
    assert(scene_tree::connect(st, zone_a, scene_tree::SIG_BODY_ENTERED, listener, 201));
    assert(scene_tree::connect(st, zone_a, scene_tree::SIG_AREA_ENTERED, listener, 202));
    scene_tree::set_local(st, hero, scene_tree::Transform3D { pos: float3 { 5.0, 0.0, 0.0 }, .. });
    let subs: scene_tree::NodeId[1] = [hero];
    let lyr1: u32[1] = [1]; // Does NOT match zone_a mask=2
    let lyr2: u32[1] = [2]; // Matches zone_a mask=2!
    let tr1 = scene_tree::step_areas_masked(st, subs[..], lyr1[..]);
    assert(tr1 >= 1); // area_entered between zone_a & zone_b fires, hero body_entered masked out!
    var saw_area = false; var saw_body = false;
    for ev in st.sig_queue {
        if ev.handler == 202 { saw_area = true; }
        if ev.handler == 201 { saw_body = true; }
    }
    assert(saw_area && !saw_body);
    scene_tree::clear_signals(st);
    let _ = scene_tree::step_areas_masked(st, subs[..], lyr2[..]);
    for ev in st.sig_queue { if ev.handler == 201 { saw_body = true; } }
    assert(saw_body);

    // 500-cycle spawn/reparent/queue_free stress + EXIT_TREE notifications!
    scene_tree::clear_notifications(st);
    for cyc in 500 {
        let a = scene_tree::add_node(st, st.root_id, "TmpA");
        let b = scene_tree::add_node(st, a, "TmpB");
        assert(!scene_tree::reparent(st, a, b)); // cycle rejected!
        scene_tree::queue_free(st, a);
        assert(scene_tree::flush_freed(st) == 2);
        assert(!scene_tree::is_valid(st, a) && !scene_tree::is_valid(st, b));
        if cyc % 50 == 0 { scene_tree::clear_notifications(st); }
    }
    assert(st.live_count == 5); // root + hero + listener + zone_a + zone_b

    // 2. UndoRedo v7: step_cursor (CBMC R12), MERGE_ENDS, branch truncation, ring eviction & 120-step fuzz!
    let c1, n1, ok1 = undo_redo::step_cursor(0, 0, 4, undo_redo::OP_COMMIT);
    assert(ok1 && c1 == 1 && n1 == 1);
    let c2, n2, ok2 = undo_redo::step_cursor(1, 3, 4, undo_redo::OP_COMMIT);
    assert(ok2 && c2 == 2 && n2 == 2); // forward redo truncated!
    let _, _, ok_bad = undo_redo::step_cursor(0, 0, 4, undo_redo::OP_UNDO);
    assert(!ok_bad);

    var uh = undo_redo::History { .. };
    undo_redo::init(uh, 4);
    assert(undo_redo::commit(uh, undo_redo::Entry { action_id: 5, merge_mode: undo_redo::MERGE_ENDS, node_idx: 3, old_pos: float3 { 0.0, 0.0, 0.0 }, new_pos: float3 { 1.0, 0.0, 0.0 }, .. }, "drag1"));
    assert(undo_redo::commit(uh, undo_redo::Entry { action_id: 5, merge_mode: undo_redo::MERGE_ENDS, node_idx: 3, old_pos: float3 { 1.0, 0.0, 0.0 }, new_pos: float3 { 4.0, 0.0, 0.0 }, .. }, "drag2"));
    assert(undo_redo::undo_depth(uh) == 1); // merged into 1 atomic entry preserving original old_pos!
    let eu, uok = undo_redo::undo(uh);
    assert(uok && abs(eu.old_pos.x) < 0.001 && abs(eu.new_pos.x - 4.0) < 0.001);
    let er, rok = undo_redo::redo(uh);
    assert(rok && abs(er.new_pos.x - 4.0) < 0.001);
    // Ring overflow eviction at cap=4 + 120-step deterministic fuzz!
    var fseed: u32 = 1337;
    for _fi in 120 {
        fseed = fseed * 1664525 + 1013904223;
        let op = ((fseed >> 16) % 3) as i64;
        if op == 0 {
            let _ = undo_redo::commit(uh, undo_redo::Entry { action_id: (_fi as i32) + 10, node_idx: 1, .. });
        } else if op == 1 {
            let _, _ = undo_redo::undo(uh);
        } else {
            let _, _ = undo_redo::redo(uh);
        }
        assert(uh.cursor >= 0 && uh.cursor <= uh.count && uh.count <= uh.cap);
    }

    // 3. Tween 48-curve full sweep + BlendSpace1D/2D + Keyframe Event Tracks!
    for tr in 12 {
        for es in 4 {
            for s in 41 {
                let u = s as f32 / 40.0;
                let y = tween::sample_curve(tr as i32, es as i32, u);
                assert(y == y && y > -2.5 && y < 3.5);
                if s == 0 { assert(abs(y) < 0.005); }
                if s == 40 { assert(abs(y - 1.0) < 0.005); }
            }
        }
    }
    var sm = tween::StateMachine { .. };
    var c_idle = tween::AnimClip { length: 1.0, looping: true, .. };
    var t_idle = tween::Track { prop: tween::PROP_POS, .. };
    let _ = tween::push_key(t_idle, 0.0, float3 { 0.0, 0.0, 0.0 });
    let _ = tween::push_track(c_idle, t_idle);
    let _ = tween::push_event(c_idle, 0.25, 11);
    let _ = tween::push_event(c_idle, 0.75, 22);
    var evs: i32[>..] = [];
    assert(tween::poll_clip_events(c_idle, 0.1, 0.5, evs) == 1 && evs[0] == 11);
    assert(tween::poll_clip_events(c_idle, 0.7, 0.1, evs) == 1 && evs[0] == 22); // wrap-around!
    var c_run = tween::AnimClip { length: 1.0, looping: true, .. };
    var t_run = tween::Track { prop: tween::PROP_POS, .. };
    let _ = tween::push_key(t_run, 0.0, float3 { 0.0, 10.0, 0.0 });
    let _ = tween::push_track(c_run, t_run);
    let i0 = tween::add_clip(sm, c_idle);
    let i1 = tween::add_clip(sm, c_run);
    var bs1 = tween::BlendSpace1D { .. };
    assert(tween::add_blend_point_1d(bs1, 0.0, i0) && tween::add_blend_point_1d(bs1, 1.0, i1));
    assert(abs(tween::sample_blend_1d(bs1, sm, 0.5, 0, 0.0).y - 5.0) < 0.05);
    var bs2 = tween::BlendSpace2D { .. };
    assert(tween::add_blend_point_2d(bs2, float2 { -1.0, 0.0 }, i0) && tween::add_blend_point_2d(bs2, float2 { 1.0, 0.0 }, i1));
    assert(abs(tween::sample_blend_2d(bs2, sm, float2 { 0.0, 0.0 }, 0, 0.0).y - 5.0) < 0.05);

    // 4. InputMap 36-angle circular clamp + CharacterBody3D moving platform velocity inheritance!
    var im = input_map::Map { .. };
    let _ = input_map::add_action(im, "lx", 0.1); let _ = input_map::add_action(im, "rx", 0.1);
    let _ = input_map::add_action(im, "dy", 0.1); let _ = input_map::add_action(im, "uy", 0.1);
    for a in 36 {
        let ang = (a as f32 / 36.0) * 6.2831853;
        input_map::begin_frame(im, 0.016);
        let cx = cos(ang); let sy = sin(ang);
        input_map::set_action_raw(im, "rx", max(0.0, cx));
        input_map::set_action_raw(im, "lx", max(0.0, -cx));
        input_map::set_action_raw(im, "uy", max(0.0, sy));
        input_map::set_action_raw(im, "dy", max(0.0, -sy));
        assert(length(input_map::get_vector(im, "lx", "rx", "dy", "uy", 0.1)) <= 1.001);
    }
    var pcb = char_body::Body { pos: float3 { 0.0, 1.65, 0.0 }, on_floor: true, platform_vel: float3 { 3.0, 1.5, 0.0 }, .. };
    assert(char_body::apply_jump_and_gravity(pcb, float3 { 2.0, 0.0, 0.0 }, true, 0.016));
    assert(pcb.velocity.x > 4.9 && pcb.velocity.y > pcb.jump_speed + 1.0);

    // 5. Multi-Layer Nav3D (Layer 0 + Layer 1 Deck + NavLink3D + Live NavObstacle3D + Masks + 8-Agent RVO2 + CBMC R10/R13)!
    assert(nav3d::layer_cell_index(1, 5, 7, 16, 16, 2) == 256 + 7 * 16 + 5);
    assert(nav3d::layer_cell_index(2, 0, 0, 16, 16, 2) == -1);
    assert(nav3d::layer_cell_index(0, -1, 0, 16, 16, 2) == -1);
    assert(nav3d::layer_mask_allows(1, 3) && !nav3d::layer_mask_allows(1, 2));
    assert(world_ir::parse_process_mode_code("inherit") == 0 && world_ir::parse_process_mode_code("always") == 3 && world_ir::parse_process_mode_code("bogus") == -1);

    var ml = nav3d::NavMap { .. };
    nav3d::init_map(ml, -8.0, -8.0, 8.0, 8.0, 0.5, 1);
    let dcells = nav3d::bake_walkable_deck(ml, float3 { -4.0, 0.0, 1.0 }, float3 { 4.0, 0.0, 6.0 }, 3.5, 1);
    assert(dcells > 30 && ml.num_layers == 2);
    let lk_i = nav3d::add_nav_link(ml, float3 { 0.0, 0.0, 0.5 }, float3 { 0.0, 3.5, 1.5 }, 0, 1, true, 1.0, 1);
    assert(lk_i == 0);
    var mpath: float3[>..] = [];
    assert(nav3d::find_path(ml, float3 { -2.0, 0.0, -4.0 }, float3 { 2.0, 3.5, 5.0 }, mpath));
    assert(mpath.len >= 3 && mpath[0].y < 0.5 && mpath[mpath.len - 1].y > 3.0);

    // Live NavObstacle3D carving + removal without rebake!
    var dmap = nav3d::NavMap { .. };
    nav3d::init_map(dmap, -8.0, -8.0, 8.0, 8.0, 0.5);
    var dp1: float3[>..] = [];
    assert(nav3d::find_path(dmap, float3 { -5.0, 0.0, 0.0 }, float3 { 5.0, 0.0, 0.0 }, dp1) && dp1.len == 2);
    let oi = nav3d::add_obstacle(dmap, float3 { 0.0, 0.0, 0.0 }, 2.2, 0);
    assert(oi == 0);
    var dp2: float3[>..] = [];
    assert(nav3d::find_path(dmap, float3 { -5.0, 0.0, 0.0 }, float3 { 5.0, 0.0, 0.0 }, dp2) && dp2.len >= 3); // detours around dynamic obstacle!
    assert(nav3d::remove_obstacle(dmap, oi));
    assert(nav3d::find_path(dmap, float3 { -5.0, 0.0, 0.0 }, float3 { 5.0, 0.0, 0.0 }, dp1) && dp1.len == 2); // straight path restored!

    // 8-Agent RVO2 Crowd Cross-Traffic Ring Test!
    var crowd = nav3d::AgentPool { .. };
    for ai in 8 {
        let ang = (ai as f32 / 8.0) * 6.2831853;
        let sp = float3 { cos(ang) * 5.0, 0.0, sin(ang) * 5.0 };
        let gp = float3 { -sp.x, 0.0, -sp.z };
        assert(nav3d::spawn_agent(crowd, dmap, "c", sp, gp, 3.0, 0.38) == ai);
    }
    var min_crowd_d: f32 = 999.0;
    for _st in 220 {
        let _ = nav3d::step_agents(crowd, dmap, 0.025);
        for i in 8 {
            for j in (i + 1)..8 {
                let d = length(crowd.items[i].pos - crowd.items[j].pos);
                if d < min_crowd_d { min_crowd_d = d; }
            }
        }
    }
    var reached_n: i64 = 0;
    for i in 8 { if crowd.items[i].reached { reached_n += 1; } }
    assert(min_crowd_d > 0.50 && reached_n >= 6);

    // 6. AudioBus v7: can_route_bus multi-hop cycle safety (CBMC R11) + ReverbZone spatial eval!
    let tbl: i64[5] = [-1, 0, 1, 2, 0]; // 3 -> 2 -> 1 -> 0 (Master)
    assert(!audio_bus::can_route_bus(tbl[..], 5, 1, 3)); // 1 -> 3 -> 2 -> 1 cycle rejected!
    assert(!audio_bus::can_route_bus(tbl[..], 5, 0, 1)); // Master cannot redirect!
    assert(audio_bus::can_route_bus(tbl[..], 5, 4, 3));  // 4 -> 3 -> 2 -> 1 -> 0 valid DAG!
    let rzs: audio_bus::ReverbZone[1] = [audio_bus::ReverbZone { active: true, center: float3 { 0.0, 0.0, 0.0 }, radius: 5.0, reverb_wet: 0.6, lp_cutoff_hz: 3000.0 }];
    let w_in, lp_in = audio_bus::eval_reverb_zone(rzs[..], 1, float3 { 0.0, 0.0, 0.0 });
    let w_out, lp_out = audio_bus::eval_reverb_zone(rzs[..], 1, float3 { 9.0, 0.0, 0.0 });
    assert(w_in > 0.5 && lp_in < 4000.0 && w_out < 0.01 && lp_out > 17000.0);

    print("ok godot v7 deep domain (SceneTree 500x stress, UndoRedo fuzz, 48x41 Tween+BlendSpace, Multi-Layer Nav+8-Agent RVO, AudioBus DAG+ReverbZone)");
}

fn solid_model_pipe_domain() {
    // 1. CBMC R14 target: check_closed_manifold_edges (closed tetrahedron + negative cases)
    var tet: u64[12] = [
        solid_model::pack_directed_edge(0, 1), solid_model::pack_directed_edge(0, 2), solid_model::pack_directed_edge(0, 3),
        solid_model::pack_directed_edge(1, 0), solid_model::pack_directed_edge(1, 2), solid_model::pack_directed_edge(1, 3),
        solid_model::pack_directed_edge(2, 0), solid_model::pack_directed_edge(2, 1), solid_model::pack_directed_edge(2, 3),
        solid_model::pack_directed_edge(3, 0), solid_model::pack_directed_edge(3, 1), solid_model::pack_directed_edge(3, 2),
    ];
    assert(solid_model::check_closed_manifold_edges(tet[..], 4));
    assert(!solid_model::check_closed_manifold_edges(tet[..], 3));  // out-of-range vertex rejected
    assert(!solid_model::check_closed_manifold_edges(tet[..10], 4)); // open boundary rejected
    let dup: u64[2] = [solid_model::pack_directed_edge(0, 1), solid_model::pack_directed_edge(0, 1)];
    assert(!solid_model::check_closed_manifold_edges(dup[..], 2));   // duplicate directed edge rejected
    let self_e: u64[2] = [solid_model::pack_directed_edge(0, 0), solid_model::pack_directed_edge(1, 1)];
    assert(!solid_model::check_closed_manifold_edges(self_e[..], 2)); // self-loop rejected

    // 2. CBMC R15 target: validate_glb_layout
    let l1, ok1 = solid_model::validate_glb_layout(101, 0);
    assert(ok1 && l1.json_len == 104 && l1.bin_len == 0 && !l1.has_bin && l1.total_len == 124);
    let l2, ok2 = solid_model::validate_glb_layout(101, 13);
    assert(ok2 && l2.json_len == 104 && l2.bin_len == 16 && l2.has_bin && l2.total_len == 148);
    let _, ok_bad0 = solid_model::validate_glb_layout(0, 16);
    let _, ok_bad1 = solid_model::validate_glb_layout(100, -1);
    let _, ok_bad2 = solid_model::validate_glb_layout(16777216, 4);
    assert(!ok_bad0 && !ok_bad1 && !ok_bad2);

    // 3. All watertight primitives (box, bevel_box, cyl, cone, icosphere, torus, revolve, extrude, tube)
    var m = geometry::MeshData { .. };
    var t = solid_model::TopologyReport { .. };
    solid_model::prim_box(m, float3 { 2.0, 1.0, 3.0 });
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && abs(t.volume - 6.0) < 0.01);
    solid_model::prim_bevel_box(m, float3 { 2.0, 1.0, 1.0 }, 0.1, 2);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 1.5);
    solid_model::prim_cylinder(m, 0.5, 0.5, 2.0, 20);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 1.4);
    solid_model::prim_cylinder(m, 0.6, 0.0, 1.5, 18);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.5);
    solid_model::prim_icosphere(m, 0.5, 2);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.48);
    solid_model::prim_torus(m, 0.5, 0.14, 18, 10);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 1 && t.volume > 0.15);
    let pr: f32[4] = [0.0, 0.4, 0.25, 0.0];
    let py: f32[4] = [0.0, 0.0, 0.8, 0.8];
    solid_model::prim_revolve(m, pr[..], py[..], 16);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.2);
    let ex: f32[5] = [-1.0, 1.0, 1.0, 0.0, -1.0];
    let ez: f32[5] = [-1.0, -1.0, 0.5, 1.2, 0.5];
    solid_model::prim_extrude(m, ex[..], ez[..], 0.5);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 1.0);
    let tpath: float3[3] = [float3 { 0.0, 0.0, 0.0 }, float3 { 0.5, 0.5, 0.0 }, float3 { 1.0, 0.5, 0.5 }];
    let trad: f32[3] = [0.08, 0.06, 0.04];
    solid_model::prim_tube(m, tpath[..], trad[..], 10);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.005);
    solid_model::prim_capsule(m, 0.3, 1.4, 20);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.3);
    solid_model::prim_gear(m, 16, 0.08, 0.24);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 0.25);

    // 4. Local BSP Solid Boolean CSG (add, cut, intersect, 320-plane convex intersect, 3-axis cross holes, overlapping & batch cuts) + modifiers
    var a = geometry::MeshData { .. };
    var b = geometry::MeshData { .. };
    var out = geometry::MeshData { .. };
    solid_model::prim_box(a, float3 { 2.0, 1.0, 1.0 });
    solid_model::prim_box(b, float3 { 1.0, 2.0, 1.0 });
    solid_model::csg_union(a, b, out);
    assert(solid_model::inspect_topology(out, t) && t.watertight && t.shells == 1 && t.genus == 0 && abs(t.volume - 3.0) < 0.02);
    solid_model::csg_intersect(a, b, out);
    assert(solid_model::inspect_topology(out, t) && t.watertight && t.shells == 1 && t.genus == 0 && abs(t.volume - 1.0) < 0.02);
    // 320-face convex icosphere intersect exercises deep iterative BSP (>256 depth)!
    solid_model::prim_box(a, float3 { 1.2, 1.2, 1.2 });
    solid_model::prim_icosphere(b, 0.8, 2);
    solid_model::csg_intersect(a, b, out);
    assert(solid_model::inspect_topology(out, t) && t.watertight && t.shells == 1 && t.genus == 0 && t.volume > 1.5 && t.volume < 1.65);
    solid_model::prim_box(a, float3 { 2.0, 0.4, 2.0 });
    solid_model::prim_cylinder(b, 0.35, 0.35, 1.0, 16);
    assert(solid_model::csg_cut(a, b, out));
    assert(solid_model::inspect_topology(out, t) && t.watertight && t.shells == 1 && t.genus == 1 && t.volume > 1.3 && t.volume < 1.55);

    // Modifiers preserve watertightness
    solid_model::prim_box(m, float3 { 1.0, 1.0, 1.0 });
    solid_model::inset_faces(m, solid_model::SEL_TOP, 0.25, -0.15);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.volume < 1.0 && t.volume > 0.8);
    solid_model::mirror_mesh(m, 0);
    assert(solid_model::inspect_topology(m, t) && t.watertight && t.volume > 0.8);
    solid_model::deform_taper(m, 0.7);
    solid_model::deform_twist(m, 25.0);
    assert(solid_model::inspect_topology(m, t) && t.watertight);

    // 5. `.pipe` Evaluator: multi-hole bracket, --variant isolation, near-touching warning, syntax error, GLB/STL/OBJ round-trips!
    let pipe_src = "w = 2.4\nplate = box(w, 0.4, 1.6) | cut(cyl(0.32, 0.8, segs=16)) | cut(cyl(0.14, 0.8, segs=12), at=[(0.8,0,0),(-0.8,0,0)]) | mat(\"steel\", color=\"#7890a8\", metallic=0.9, roughness=0.25)\n";
    var sc = solid_model::PartScene { .. };
    var er = model_pipe::EvalResult { .. };
    assert(model_pipe::eval_script(pipe_src, "", sc, er));
    assert(er.ok && sc.parts.len == 1 && sc.parts[0].topo.watertight && sc.parts[0].topo.genus == 3);
    let vol_base = sc.parts[0].topo.volume;
    // Variant override changes width cleanly without mutating script
    assert(model_pipe::eval_script(pipe_src, "w=3.2", sc, er));
    assert(er.ok && sc.parts.len == 1 && sc.parts[0].topo.watertight && sc.parts[0].topo.volume > vol_base + 0.4);
    // Re-evaluating without variant proves strict variant isolation (no stale override leaked)
    assert(model_pipe::eval_script(pipe_src, "", sc, er));
    assert(abs(sc.parts[0].topo.volume - vol_base) < 0.001);

    // Near-touching gap warning detection (Bob's signature check!)
    let gap_src = "a = box(1, 1, 1)\nb = box(1, 1, 1, at=(1.005, 0, 0))\n";
    assert(model_pipe::eval_script(gap_src, "", sc, er));
    assert(er.ok && er.warnings.len >= 1);

    // Syntax error gives line & column
    let bad_src = "a = box(1, 1, 1)\nb = unknown_prim(2)\n";
    assert(!model_pipe::eval_script(bad_src, "", sc, er));
    assert(!er.ok && er.err_line == 2 && er.err_len > 0);

    // Export GLB -> compact vertex dedup + round-trip parse via CBMC-verified gltf::parse_glb_header + gltf::parse_glb!
    assert(model_pipe::eval_script(pipe_src, "", sc, er));
    var glb_bytes: u8[>..] = [];
    assert(solid_model::export_glb(sc, glb_bytes, true));
    let ghdr, gok = gltf::parse_glb_header(glb_bytes);
    assert(gok && ghdr.length == glb_bytes.len && ghdr.bin_len > 0);
    var ga = gltf::Asset { .. };
    assert(gltf::parse_glb(glb_bytes, ga));
    // Compact GLB dedup shrinks vertex buffer well below unshared 3*tris
    assert(ga.positions.len < sc.parts[0].topo.tris * 2);
    var gm = geometry::MeshData { .. };
    assert(gltf::to_mesh_data(ga, gm, false));
    assert(solid_model::inspect_topology(gm, t) && t.watertight && t.genus == 3);

    // Spline revolve + bored spur gear + overlapping cuts + grouped scene GLB hierarchy
    let adv_src = "v = revolve(spline([(0,0),(0.25,0),(0.4,0.2),(0.28,0.6),(0.22,0.9),(0,0.9)], 4), segs=20) | smooth()\ng = gear(12, 0.08, 0.2) | cut(cyl(0.18, 0.5, segs=16)) | move(1.5, 0, 0)\nov = box(2, 0.4, 1.2) | cut(cyl(0.3, 0.8, segs=14), at=[(-0.2,0,0),(0.2,0,0)]) | move(-1.5, 0, 0)\ngroup(\"kit/parts\", [\"v\", \"g\", \"ov\"])\n";
    assert(model_pipe::eval_script(adv_src, "", sc, er));
    assert(er.ok && sc.parts.len == 3);
    assert(sc.parts[0].topo.watertight && sc.parts[0].topo.genus == 0);
    assert(sc.parts[1].topo.watertight && sc.parts[1].topo.genus == 1);
    assert(sc.parts[2].topo.watertight && sc.parts[2].topo.genus == 1);
    assert(solid_model::export_glb(sc, glb_bytes, false));
    let _, gok_grp = gltf::parse_glb_header(glb_bytes);
    assert(gok_grp);

    // Closed revolve washer (CW & CCW -> watertight g=1 positive volume), inline nested modifier tool, & units("mm") GLB meter scaling
    let rev_src = "w_ccw = revolve([(0.5,0),(1.0,0),(1.0,1.0),(0.5,1.0),(0.5,0)], segs=24)\nw_cw = revolve([(0.5,0),(0.5,1.0),(1.0,1.0),(1.0,0),(0.5,0)], segs=24) | move(3, 0, 0)\nwheel = cyl(1.4, 0.3, segs=20) | cut(cyl(1.0, 0.8, segs=20)) | add(box(0.8, 0.2, 0.16) | radial(4, 0.7)) | move(-3, 0, 0)\n";
    assert(model_pipe::eval_script(rev_src, "", sc, er));
    assert(er.ok && sc.parts.len == 3);
    assert(sc.parts[0].topo.watertight && sc.parts[0].topo.genus == 1 && sc.parts[0].topo.volume > 2.2);
    assert(sc.parts[1].topo.watertight && sc.parts[1].topo.genus == 1 && sc.parts[1].topo.volume > 2.2);
    assert(sc.parts[2].topo.watertight && sc.parts[2].topo.genus >= 1);

    let mm_src = "units(\"mm\")\nbox(100, 50, 20)\n";
    assert(model_pipe::eval_script(mm_src, "", sc, er));
    assert(er.ok && abs(er.unit_scale - 0.001) < 0.00001 && abs(sc.unit_scale - 0.001) < 0.00001);
    assert(solid_model::export_glb(sc, glb_bytes, true));
    var ga_mm = gltf::Asset { .. };
    assert(gltf::parse_glb(glb_bytes, ga_mm));
    var gm_mm = geometry::MeshData { .. };
    assert(gltf::to_mesh_data(ga_mm, gm_mm, false));
    assert(abs(gm_mm.aabb_max.x - 0.05) < 0.002 && abs(gm_mm.aabb_max.y - 0.025) < 0.002);

    assert(model_pipe::eval_script(pipe_src, "", sc, er));

    // Export OBJ -> round-trip parse via mesh_obj::parse_obj!
    var obj_bytes: u8[>..] = [];
    assert(solid_model::export_obj(sc, obj_bytes, true));
    var om = mesh_obj::MeshData { .. };
    assert(mesh_obj::parse_obj(obj_bytes, om) && om.indices.len / 3 == sc.parts[0].topo.tris);

    // Export Binary STL -> strict watertight gate accepts closed solid & rejects open mesh!
    var stl_bytes: u8[>..] = [];
    assert(solid_model::export_stl_binary(sc, stl_bytes, true, true));
    assert(stl_bytes.len == 84 + sc.parts[0].topo.tris * 50);
    // Open 1-triangle mesh must be rejected by strict watertight STL gate
    var open_m = geometry::MeshData { .. };
    solid_model::push_tri_flat(open_m, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 });
    var open_sc = solid_model::PartScene { .. };
    let _ = solid_model::scene_add_part(open_sc, "open", open_m, solid_model::PartMaterial { .. }, false);
    assert(!open_sc.parts[0].topo.watertight);
    assert(!solid_model::export_stl_binary(open_sc, stl_bytes, true, true));

    print("ok solid_model & model_pipe domain (CBMC R14/R15 kernels, 9 watertight prims, Local BSP CSG g=3, variants, gap warnings, GLB/STL/OBJ round-trips)");
}

fn phase1_core_and_perf() {
    // 1. ECS 128-bit signatures, O(1) SparseSet SoA & QueryCache
    var w = ecs::World { .. };
    var pos_set = ecs::SparseSet<float3> { kind: 72, .. };
    var tag_set = ecs::SparseSet<i64> { kind: 105, .. };
    let e1 = ecs::spawn(w);
    let e2 = ecs::spawn(w);
    let e3 = ecs::spawn(w);
    ecs::sparse_insert(w, pos_set, e1, float3 { 1.0, 2.0, 3.0 });
    ecs::sparse_insert(w, pos_set, e2, float3 { 4.0, 5.0, 6.0 });
    ecs::sparse_insert(w, pos_set, e3, float3 { 7.0, 8.0, 9.0 });
    ecs::sparse_insert(w, tag_set, e1, 11);
    ecs::sparse_insert(w, tag_set, e3, 33);
    assert(ecs::sparse_has(w, pos_set, e2) && ecs::sparse_get(pos_set, e2).x == 4.0);
    assert(ecs::sparse_remove(w, pos_set, e2));
    assert(!ecs::sparse_has(w, pos_set, e2) && pos_set.values.len == 2);
    assert(ecs::sparse_get(pos_set, e3).z == 9.0);
    var qc = ecs::QueryCache {
        required: ecs::sig_or(ecs::sig_bit(72), ecs::sig_bit(105)),
        ..
    };
    assert(ecs::query_cached(w, qc) == 2 && qc.entities[0] == e1 && qc.entities[1] == e3);
    // Cached fast path hit
    assert(ecs::query_cached(w, qc) == 2);

    // 2. Deterministic SpatialHash3D + DynamicBvh
    var sh = spatial_index::SpatialHash3D { .. };
    spatial_index::hash_init(sh, 4.0);
    spatial_index::hash_upsert(sh, 10, float3 { 1.0, 0.0, 1.0 }, float3 { 0.5, 0.5, 0.5 });
    spatial_index::hash_upsert(sh, 2,  float3 { 2.0, 0.0, 1.5 }, float3 { 0.5, 0.5, 0.5 });
    spatial_index::hash_upsert(sh, 7,  float3 { 25.0, 0.0, 25.0 }, float3 { 0.5, 0.5, 0.5 });
    var hits: i64[>..] = [];
    assert(spatial_index::hash_query_sphere(sh, float3 { 1.5, 0.0, 1.2 }, 2.0, hits) == 2);
    assert(hits[0] == 2 && hits[1] == 10); // deterministic ascending sort
    spatial_index::hash_upsert(sh, 7, float3 { 1.6, 0.0, 1.1 }, float3 { 0.5, 0.5, 0.5 });
    assert(spatial_index::hash_query_sphere(sh, float3 { 1.5, 0.0, 1.2 }, 2.0, hits) == 3);
    assert(hits[0] == 2 && hits[1] == 7 && hits[2] == 10);
    assert(spatial_index::hash_remove(sh, 7));
    assert(spatial_index::hash_query_sphere(sh, float3 { 1.5, 0.0, 1.2 }, 2.0, hits) == 2);

    var bvh = spatial_index::DynamicBvh { .. };
    var bitems: spatial_index::BvhItem[>..] = [];
    bitems.push(spatial_index::BvhItem { entity: 100, bmin: float3 { -1.0, 0.0, 4.0 }, bmax: float3 { 1.0, 2.0, 6.0 } });
    bitems.push(spatial_index::BvhItem { entity: 200, bmin: float3 { -1.0, 0.0, 12.0 }, bmax: float3 { 1.0, 2.0, 14.0 } });
    spatial_index::bvh_build(bvh, bitems);
    let rhit, rt = spatial_index::bvh_raycast_closest(bvh, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 50.0);
    assert(rhit == 100 && abs(rt - 4.0) < 0.01);

    // 3. Delta Snapshot, BranchPool & Deterministic State Hash
    var sw = ecs::World { .. };
    let sa = ecs::spawn(sw);
    ecs::put(sw, sa, 0, 10, 20);
    var bp = snapshot::BranchPool { .. };
    assert(snapshot::pool_set_base(bp, sw));
    let h_base = snapshot::state_hash(sw);
    ecs::put(sw, sa, 0, 99, 88);
    let b1 = snapshot::pool_fork(bp, sw);
    let h_b1 = snapshot::state_hash(sw);
    assert(b1 == 0 && h_b1 != h_base);
    ecs::put(sw, sa, 0, 777, 666);
    let b2 = snapshot::pool_fork(bp, sw);
    assert(b2 == 1);
    assert(snapshot::pool_restore(bp, b1, sw));
    assert(ecs::get(sw, sa, 0).x == 99 && snapshot::state_hash(sw) == h_b1);

    // 4. Parallel Wave Scheduler conflict grouping
    var pa = app::App { .. };
    let s0 = ecs::sig_bit(0);
    let s1 = ecs::sig_bit(1);
    app::add_rw(pa, app::UPDATE, 10, ecs::sig_zero(), s0);
    app::add_rw(pa, app::UPDATE, 11, ecs::sig_zero(), s1); // disjoint write -> wave 0
    app::add_rw(pa, app::UPDATE, 12, s0, ecs::sig_bit(2)); // reads s0 written by 10 -> wave 1
    assert(app::compile_schedule(pa));
    assert(app::wave_count(pa, app::UPDATE) == 2);

    // 5. Profiler percentiles & JSON export
    var pr = profiler::Tracker { .. };
    for i in 20 {
        profiler::record(pr, profiler::FrameSample {
            total_ms: i + 1, phys_ms: 1.0, render_ms: 4.0,
            nav_ms: 0.5, ai_ms: 0.8, draw_calls: 10, upload_count: 1, ..
        });
    }
    let sum = profiler::summarize(pr);
    assert(sum.p95_ms >= 18.0 && sum.p99_ms >= 19.0 && sum.upload_count == 1);
    var pjs: u8[>..] = [];
    profiler::to_json(pr, pjs);
    assert(pjs.len > 40);

    // 6. Unified Runtime Composition Root
    var rcfg = runtime::SessionConfig { .. };
    var rclk = runtime::SessionClock { .. };
    var rw = ecs::World { .. };
    var rtree = scene_tree::Tree { .. };
    var rsh = spatial_index::SpatialHash3D { .. };
    var rnav = nav3d::NavMap { .. };
    var rag = nav3d::AgentPool { .. };
    var rtw = tween::Runner { .. };
    var rhist = undo_redo::History { .. };
    var rbp = snapshot::BranchPool { .. };
    var rprof = profiler::Tracker { .. };
    var robj = runtime::ObjectRuntime { .. };
    runtime::init(rcfg, rclk, rw, rtree, rsh, rag, rtw, rhist, rbp, rprof, robj);
    let runtime_entity = runtime::spawn_object(robj, 1, 0);
    assert(runtime::object_is_alive(robj, runtime_entity));
    assert(runtime::audit_objects(robj));
    let re = ecs::spawn(rw);
    ecs::put(rw, re, 1, 42, 0);
    let rb = runtime::fork_branch(rbp, rw);
    let stepped = runtime::step_frame(rcfg, rclk, 0.051, rw, rtree, rnav, rag, rtw);
    assert(stepped == 3 && rclk.tick == 3);
    assert(runtime::restore_branch(rbp, rb, rclk, rw) && rclk.tick == 0);
    assert(runtime::destroy_object(robj, runtime_entity));
    assert(runtime_object::is_clean(robj.registry));

    print("ok phase1 core (SoA SparseSet128, QueryCache, SpatialHash3D, BVH, Delta/BranchPool, ParallelWave, Profiler JSON, Unified Runtime)");
}

fn bt_test_act(action_id: i32, bb: ai_bt::Blackboard&) -> i32 {
    ai_bt::bb_set_i64(bb, 0, action_id);
    return ai_bt::ST_SUCCESS;
}

fn sim_reset(seed: u64, w: ecs::World&) {
    let e = ecs::spawn(w);
    ecs::put(w, e, 0, (seed % 100) as i64, 0);
}

fn sim_policy(tick: i64, w: const ecs::World&) -> i64 {
    return (tick + ecs::get(w, 1, 0).x) % 3;
}

fn sim_step(action: i64, w: ecs::World&) -> f32 {
    let v = ecs::get(w, 1, 0);
    ecs::put(w, 1, 0, v.x + action + 1, v.y + 1);
    return (action + 1) as f32;
}

fn sim_done(w: const ecs::World&) -> bool {
    return ecs::get(w, 1, 0).y >= 20;
}

fn phase2_to_5_ai_native() {
    // 1. Phase 2: Universal Skeletal Animation Graph & GPU Instanced Bone Palette
    var rig = skeleton::Rig { .. };
    let root_b = skeleton::add_bone(rig, -1, float3 { 0.0, 0.0, 0.0 });
    let arm_b  = skeleton::add_bone(rig, root_b, float3 { 0.0, 1.0, 0.0 });
    assert(root_b == 0 && arm_b == 1);
    var clip = anim_graph::Clip { duration: 1.0, looping: true, .. };
    let ts: f32[2] = [0.0, 1.0];
    let vs: float4[2] = [float4 { 0.0, 1.0, 0.0, 0.0 }, float4 { 0.0, 3.0, 0.0, 0.0 }];
    assert(anim_graph::clip_add_channel(clip, arm_b, anim_graph::TRACK_POS, ts, vs));
    var p_rest = anim_graph::Pose { .. };
    var p_anim = anim_graph::Pose { .. };
    var p_mix  = anim_graph::Pose { .. };
    anim_graph::pose_from_rig(p_rest, rig);
    anim_graph::pose_from_rig(p_anim, rig);
    anim_graph::sample_clip(clip, 0.5, p_anim);
    assert(abs(p_anim.bones[1].pos.y - 2.0) < 0.01);
    let mask: f32[2] = [0.0, 0.5];
    anim_graph::blend_poses(p_rest, p_anim, 1.0, mask, p_mix);
    assert(abs(p_mix.bones[1].pos.y - 1.5) < 0.01);
    var palette: skeleton::Mat4[>..] = [];
    let no_ibms: skeleton::Mat4[>..] = [];
    for inst_i in 4 {
        assert(anim_graph::pack_pose_into_palette(rig, p_mix, no_ibms, skeleton::mat4_identity(), inst_i, 32, palette));
    }
    assert(palette.len == 128);

    // 2. Phase 3: Chunked Large-World Deformable Terrain + Spline Carving + Dirty Sync
    var cf = terrain::ChunkedField { .. };
    assert(terrain::chunked_init(cf, 4, 4, 1.0, 0.0, 0.0));
    var dirty_ids: i64[>..] = [];
    assert(terrain::chunked_consume_dirty(cf, terrain::DIRTY_ALL, dirty_ids) == 16);
    assert(terrain::chunked_consume_dirty(cf, terrain::DIRTY_RENDER, dirty_ids) == 0);
    let spline_pts: float2[3] = [float2 { 20.0, 20.0 }, float2 { 35.0, 20.0 }, float2 { 35.0, 35.0 }];
    let carved = terrain::chunked_deform_spline(cf, spline_pts, 2.5, -1.5, 0.15, 3);
    assert(carved > 50);
    assert(terrain::chunked_sample_height(cf, 27.5, 20.0) < -0.5);
    assert(terrain::chunked_consume_dirty(cf, terrain::DIRTY_PHYSICS, dirty_ids) >= 1);

    // 3. Phase 3: Nav3D Flow Field + Spatial-Hash Accelerated RVO2 (>24 agents)
    var nm = nav3d::NavMap { .. };
    nav3d::init_map(nm, 0.0, 0.0, 32.0, 32.0, 1.0);
    nm.baked = true;
    for i in nm.walkable.len { nm.walkable[i] = 1; }
    var ff = nav3d::FlowField { .. };
    assert(nav3d::bake_flow_field(nm, float3 { 28.0, 0.0, 28.0 }, 0, 0xFFFFFFFF, ff));
    let fdir = nav3d::sample_flow_dir(nm, ff, float3 { 4.0, 0.0, 4.0 });
    assert(fdir.x > 0.5 && fdir.z > 0.5);
    var ap = nav3d::AgentPool { .. };
    for ai in 32 {
        let px = 2.0 + ((ai % 8) as f32) * 1.5;
        let pz = 2.0 + ((ai / 8) as f32) * 1.5;
        let idx = nav3d::spawn_agent(ap, nm, "ag", float3 { px, 0.0, pz }, float3 { 28.0, 0.0, 28.0 }, 3.0, 0.4);
        assert(idx >= 0);
    }
    assert(nav3d::step_agents(ap, nm, 0.1) == 32);

    // 4. Phase 4: AI Native Core (BT, Utility, Grid, EQS, MCP Protocol, SimEnv)
    var bt = ai_bt::Tree { .. };
    let sel = ai_bt::add_node(bt, ai_bt::Node { kind: ai_bt::NODE_SELECTOR, .. });
    let grd = ai_bt::add_node(bt, ai_bt::Node { kind: ai_bt::NODE_GUARD_GT, bb_key: 1, param: 0.5, .. });
    let act1 = ai_bt::add_node(bt, ai_bt::Node { kind: ai_bt::NODE_ACTION, action_id: 101, .. });
    let act2 = ai_bt::add_node(bt, ai_bt::Node { kind: ai_bt::NODE_ACTION, action_id: 202, .. });
    assert(ai_bt::add_child(bt, grd, act1));
    assert(ai_bt::add_child(bt, sel, grd));
    assert(ai_bt::add_child(bt, sel, act2));
    var bb = ai_bt::Blackboard { .. };
    var bi = ai_bt::Instance { .. };
    ai_bt::bb_set_f32(bb, 1, 0.2);
    assert(ai_bt::tick(bt, bi, bb, 0.1, bt_test_act) == ai_bt::ST_SUCCESS && bi.active_action == 202);
    ai_bt::bb_set_f32(bb, 1, 0.9);
    assert(ai_bt::tick(bt, bi, bb, 0.1, bt_test_act) == ai_bt::ST_SUCCESS && bi.active_action == 101);

    var ub = ai_utility::Brain { .. };
    let ua0 = ai_utility::add_action(ub, ai_utility::ActionDef { action_id: 10, base_weight: 1.0, hysteresis: 0.1, .. });
    let ua1 = ai_utility::add_action(ub, ai_utility::ActionDef { action_id: 20, base_weight: 1.0, hysteresis: 0.1, .. });
    assert(ai_utility::add_consideration(ub, ua0, ai_utility::Consideration { input_idx: 0, curve: ai_utility::CURVE_LINEAR, .. }));
    assert(ai_utility::add_consideration(ub, ua1, ai_utility::Consideration { input_idx: 1, curve: ai_utility::CURVE_QUAD, .. }));
    let uin: f32[2] = [0.3, 0.9];
    let uact, usc = ai_utility::decide(ub, uin, 0.1);
    assert(uact == 20 && usc > 0.7);

    var sf = ai_grid::ScalarField { .. };
    assert(ai_grid::scalar_init(sf, 32, 32, 1.0, 0.0, 0.0));
    ai_grid::scalar_stamp_radial(sf, 16.0, 16.0, 5.0, 10.0);
    assert(ai_grid::scalar_sample(sf, 16.0, 16.0) > 5.0);
    ai_grid::scalar_diffuse_decay(sf, 0.25, 0.1);

    var vg = ai_grid::VisibilityGrid { .. };
    assert(ai_grid::vis_init(vg, 32, 32, 1.0, 0.0, 0.0));
    // Place a tall wall along x = 12
    for wz in 4..28 { ai_grid::vis_set_occluder(vg, 12, wz, 5.0); }
    assert(ai_grid::vis_has_los(vg, float3 { 8.0, 1.5, 16.0 }, float3 { 10.0, 1.5, 16.0 }));
    assert(!ai_grid::vis_has_los(vg, float3 { 8.0, 1.5, 16.0 }, float3 { 18.0, 1.5, 16.0 }));
    let lit = ai_grid::vis_stamp_observer(vg, float3 { 8.0, 1.5, 16.0 }, 10.0);
    assert(lit > 10 && ai_grid::vis_state_at(vg, 18.0, 16.0) == ai_grid::VIS_UNSEEN);

    var eqs = ai_eqs::QueryResult { .. };
    let ncand = ai_eqs::gen_rings(eqs, float3 { 12.0, 0.0, 16.0 }, 3.0, 6.0, 2, 8);
    assert(ncand == 16);
    // Find occluded (defilade) spot relative to observer at (8, 1.5, 16)
    ai_eqs::score_los(eqs, vg, float3 { 8.0, 1.5, 16.0 }, 1.5, true, 10.0, true);
    let best_eqs = ai_eqs::finalize_best(eqs);
    assert(best_eqs >= 0 && eqs.items[best_eqs].pos.x > 12.0);

    var reg = agent_protocol::ToolRegistry { .. };
    agent_protocol::register_core_engine_tools(reg);
    assert(reg.tools.len == 11 && agent_protocol::find_tool(reg, "engine.eqs_query") >= 0);
    var tjson: u8[>..] = [];
    agent_protocol::render_tools_list_json(reg, tjson);
    assert(tjson.len > 200);
    assert(agent_protocol::tx_begin(reg, 42));
    assert(!agent_protocol::tx_begin(reg, 43)); // cannot nest active dry-run
    let rb_bid, rb_ok = agent_protocol::tx_rollback(reg);
    assert(rb_ok && rb_bid == 42 && reg.tx_state == agent_protocol::TX_ROLLED_BACK);

    var simw = ecs::World { .. };
    let rsum1 = sim_env::run_rollout(sim_env::RolloutConfig { seed: 7, max_ticks: 50, .. }, simw, sim_reset, sim_policy, sim_step, sim_done);
    let rsum2 = sim_env::run_rollout(sim_env::RolloutConfig { seed: 7, max_ticks: 50, .. }, simw, sim_reset, sim_policy, sim_step, sim_done);
    assert(rsum1.terminated && rsum1.ticks_run == 20 && rsum1.final_hash == rsum2.final_hash);
    var simbp = snapshot::BranchPool { .. };
    let pre_cf_hash = snapshot::state_hash(simw);
    let cf_score, cf_hash, cf_ok = sim_env::evaluate_counterfactual(simbp, simw, 2, 5, sim_step);
    assert(cf_ok && cf_score == 15.0 && cf_hash != pre_cf_hash && snapshot::state_hash(simw) == pre_cf_hash);

    // 5. Phase 5: Audio Bank (WAV PCM16 + Voice Stealing), CameraRig, Selection, Deterministic Lockstep
    var wav: u8[>..] = [];
    // Synthesize a valid 4-sample mono 16-bit 48kHz RIFF/WAVE buffer (52 bytes)
    let hdr_bytes: u8[44] = [
        'R','I','F','F', 44,0,0,0, 'W','A','V','E',
        'f','m','t',' ', 16,0,0,0, 1,0, 1,0, 0x80,0xBB,0,0, 0,0x77,1,0, 2,0, 16,0,
        'd','a','t','a', 8,0,0,0
    ];
    for b in hdr_bytes { wav.push(b); }
    let pcm: u8[8] = [0,0, 0,64, 0,127, 0,0];
    for b in pcm { wav.push(b); }
    let winfo = audio_bank::parse_wav_header(wav);
    assert(winfo.valid && winfo.sample_count == 4 && winfo.sample_rate == 48000);
    var decoded: f32[>..] = [];
    assert(audio_bank::decode_wav_mono_f32(wav, winfo, decoded) && decoded.len == 4 && decoded[1] > 0.45);
    var vs = audio_bank::VoiceScheduler { .. };
    assert(audio_bank::acquire_voice_slot(vs, 10.0, 0, 2) == 0);
    assert(audio_bank::acquire_voice_slot(vs, 20.0, 0, 2) == 1);
    assert(audio_bank::acquire_voice_slot(vs, 30.0, 0, 2) == 0 && vs.stolen_count == 1);

    var crig = camera_rig::Rig { mode: camera_rig::MODE_TOPDOWN, .. };
    camera_rig::step(crig, 1.0, 0.0, 2.0, 0.0, 0.0, 2.0, 0.05);
    assert(crig.focus.x > 0.0 && crig.eye.y > 3.0);

    var sel_s = selection::State { .. };
    sel_s.selected.push(5); sel_s.selected.push(9);
    assert(selection::save_group(sel_s, 1));
    sel_s.selected.clear();
    assert(selection::recall_group(sel_s, 1) == 2 && sel_s.selected[1] == 9);
    assert(selection::enqueue_order(sel_s, selection::Order { kind: 1, .. }, false));
    assert(selection::enqueue_order(sel_s, selection::Order { kind: 2, .. }, true));
    let ord0, o_ok = selection::pop_order(sel_s);
    assert(o_ok && ord0.kind == 1 && sel_s.order_count == 1);

    var ls = net_lockstep::Session { .. };
    assert(net_lockstep::init(ls, 2, 1));
    assert(net_lockstep::submit_peer_turn(ls, 1, 0, net_lockstep::TurnCmd { kind: 9, .. }, true));
    assert(!net_lockstep::can_advance(ls));
    assert(net_lockstep::submit_peer_turn(ls, 0, 0, net_lockstep::TurnCmd { kind: 4, .. }, true));
    assert(net_lockstep::can_advance(ls));
    var out_cmds: net_lockstep::TurnCmd[>..] = [];
    assert(net_lockstep::pop_ready_turn(ls, out_cmds) && out_cmds.len == 2);
    assert(out_cmds[0].peer_id == 0 && out_cmds[1].peer_id == 1 && ls.exec_turn == 1);
    assert(net_lockstep::report_state_hash(ls, 0, 0, 0xABCD));
    assert(!net_lockstep::report_state_hash(ls, 1, 0, 0xDEAD)); // desync detected!
    assert(ls.desync_detected && ls.desync_turn == 0);

    print("ok phases 2-5 AI-Native engine (AnimGraph/Palette, ChunkedTerrain/Spline, NavFlow/RVO-Hash, BT/Utility/Grid/EQS, MCP-Tx, SimEnv, WAV/Steal, CameraRig, Selection, Lockstep)");
}

struct DemoReflectedActor {
    hp:    i64    = 100,
    speed: f32    = 4.5,
    alive: bool   = true,
    pos:   float3 = float3 { 1.0, 2.0, 3.0 },
}

fn ws1_to_7_vnext_tests() {
    // WS1: Compile-Time ClassDB TypeRegistry + Global 32-bit SemanticLayers
    var treg = type_registry::Registry { .. };
    let sample_act = DemoReflectedActor { .. };
    let tid = type_registry::register_struct(treg, "DemoReflectedActor", sample_act);
    assert(tid == 0 && treg.types[tid].field_count == 4);
    assert(type_registry::set_field_range(treg, tid, "speed", 0.0, 20.0));
    var schema_js: u8[>..] = [];
    assert(type_registry::emit_json_schema(treg, tid, schema_js) && schema_js.len > 60);
    var inst_js: u8[>..] = [];
    type_registry::serialize_struct_json(sample_act, inst_js);
    assert(inst_js.len > 30);

    var lt = semantic_layers::LayerTable { .. };
    semantic_layers::init_defaults(lt);
    assert(semantic_layers::find_layer_bit(lt, "cover") == semantic_layers::BIT_COVER);
    assert(semantic_layers::layers_match(semantic_layers::BIT_ACTOR, semantic_layers::BIT_COVER,
                                         semantic_layers::BIT_COVER, semantic_layers::BIT_ACTOR));
    assert(!semantic_layers::layers_match(semantic_layers::BIT_ACTOR, semantic_layers::BIT_TERRAIN,
                                          semantic_layers::BIT_COVER, semantic_layers::BIT_ACTOR));
    var sh_m = spatial_index::SpatialHash3D { .. };
    spatial_index::hash_init(sh_m, 4.0);
    spatial_index::hash_upsert(sh_m, 1, float3 { 0.0, 0.0, 0.0 }, float3 { 0.5, 0.5, 0.5 }, semantic_layers::BIT_ACTOR);
    spatial_index::hash_upsert(sh_m, 2, float3 { 0.5, 0.0, 0.0 }, float3 { 0.5, 0.5, 0.5 }, semantic_layers::BIT_COVER);
    var mhits: i64[>..] = [];
    assert(spatial_index::hash_query_sphere(sh_m, float3 { 0.0, 0.0, 0.0 }, 3.0, mhits, 2.0, semantic_layers::BIT_COVER) == 1);
    assert(mhits[0] == 2);

    // WS2: Shared ResourceDB (dedup + refcount + LRU eviction) & Scene Inheritance
    var rdb = resource_db::Store { budget_bytes: 1000, .. };
    let r1 = resource_db::intern(rdb, resource_db::RES_MESH, "meshes/wall.glb", 600, 10);
    let r1_dup = resource_db::intern(rdb, resource_db::RES_MESH, "meshes/wall.glb", 600, 10);
    assert(r1.slot == r1_dup.slot && rdb.entries[r1.slot].ref_count == 2 && rdb.used_bytes == 600);
    let r2 = resource_db::intern(rdb, resource_db::RES_TEXTURE, "tex/brick.png", 600, 20);
    assert(rdb.used_bytes == 1200);
    assert(resource_db::release(rdb, r2)); // r2 now has ref_count == 0 -> eligible for LRU eviction
    var ev_out: i64[>..] = [];
    assert(resource_db::evict_lru_to_budget(rdb, ev_out) == 1 && ev_out[0] == 20);
    assert(!resource_db::is_valid(rdb, r2) && resource_db::is_valid(rdb, r1) && rdb.used_bytes == 600);

    var ilib = scene_inherit::Library { .. };
    let base_t = scene_inherit::define_root(ilib, "unit_base", scene_inherit::NodeProps {
        scale: float3 { 1.0, 1.0, 1.0 }, mat_id: 2, custom_tag: 10, ..
    });
    let child_t = scene_inherit::define_inherited(ilib, "unit_heavy", base_t, scene_inherit::DeltaOverride {
        mask: scene_inherit::OV_SCALE | scene_inherit::OV_TAG,
        props: scene_inherit::NodeProps { scale: float3 { 1.5, 1.5, 1.5 }, custom_tag: 99, .. },
    });
    assert(base_t == 0 && child_t == 1);
    // Editing parent mat_id propagates to inherited child automatically while keeping child's scale & tag!
    ilib.templates[base_t].base_props.mat_id = 7;
    let res_p, res_ok = scene_inherit::resolve(ilib, child_t, scene_inherit::DeltaOverride { .. });
    assert(res_ok && res_p.mat_id == 7 && res_p.custom_tag == 99 && abs(res_p.scale.x - 1.5) < 0.01);

    // WS3: MultiMesh RID Pool & Surface Shader Sandbox Validator/Compiler
    var mm = render_server::MultiMeshPool { .. };
    let rid = render_server::create_multimesh(mm, 3, 100);
    assert(render_server::is_valid(mm, rid));
    assert(render_server::set_instance(mm, rid, 42, render_server::MultiMeshInstance {
        position: float3 { 5.0, 0.0, -3.0 }, custom_data: float4 { 1.0, 0.5, 0.0, 1.0 }, ..
    }));
    assert(render_server::free_multimesh(mm, rid) && !render_server::is_valid(mm, rid));

    var glsl_out: u8[>..] = [];
    assert(surface_shader::compile_surface_hook("OUT.albedo = vec3(0.2, 0.8, 1.0); OUT.roughness = 0.1;", glsl_out) == surface_shader::ERR_OK);
    assert(glsl_out.len > 120);
    assert(surface_shader::validate_snippet("layout(set=0) uniform Bad { int x; };") == surface_shader::ERR_FORBIDDEN_TOKEN);
    assert(surface_shader::validate_snippet("if (true) { OUT.alpha = 0.5;") == surface_shader::ERR_UNBALANCED_BRACE);

    // WS4: TaskPlan deterministic 4-worker partition & WorldStream HLOD tiers
    var wr: task_plan::WorkRange[>..] = [];
    assert(task_plan::split_work(100, 4, wr) == 4 && wr[0].begin == 0 && wr[3].end == 100);
    var ws = world_stream::Streamer { load_radius: 2, unload_radius: 3, .. };
    world_stream::update(ws, world_stream::WorldPos64 { x: 10.0, y: 0.0, z: 10.0 });
    assert(ws.resident.len == 25 && ws.hlod_tiers.len == 25);
    assert(world_stream::select_cell_hlod(0) == world_stream::HLOD_FULL);
    assert(world_stream::select_cell_hlod(2) == world_stream::HLOD_MED);
    assert(world_stream::select_cell_hlod(3) == world_stream::HLOD_PROXY);

    // WS5: Declarative Control UI Responsive Layout + FocusNav + AI Overlap Auditor
    var ut = ui_control::Tree { .. };
    let uroot = ui_control::reset(ut);
    let bar = ui_control::add_control(ut, uroot, "top_bar", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.0, anchor_t: 0.0, anchor_r: 1.0, anchor_b: 0.1,
        padding: 8.0, gap: 8.0, ..
    });
    let b0 = ui_control::add_control(ut, bar, "btn_play", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    let b1 = ui_control::add_control(ut, bar, "btn_opts", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    let vp_rect = ui_control::add_control(ut, uroot, "minimap", ui_control::Control {
        kind: ui_control::CTRL_VIEWPORT_RECT, anchor_l: 0.78, anchor_t: 0.72, anchor_r: 0.98, anchor_b: 0.96,
        subviewport_id: 0, ..
    });
    assert(b0 > 0 && b1 > 0 && vp_rect > 0);
    ui_control::solve_layout(ut, 1280.0, 720.0);
    assert(ut.nodes[b0].rect.w > 500.0 && ut.nodes[b1].rect.x > ut.nodes[b0].rect.x + ut.nodes[b0].rect.w);
    assert(ui_control::focus_move(ut, ui_control::DIR_RIGHT) == b0);
    assert(ui_control::focus_move(ut, ui_control::DIR_RIGHT) == b1);
    let rep = ui_control::audit_layout(ut, 1280.0, 720.0);
    assert(rep.out_of_bounds == 0 && rep.zero_area == 0 && rep.sibling_overlap == 0);

    // WS7: Cross-Platform ExportPreset & Manifest Hash Integrity
    var mf = export_preset::Manifest { preset: export_preset::Preset { platform: export_preset::PLATFORM_WINDOWS_X86_64, .. }, .. };
    assert(export_preset::add_asset(mf, "scenes/main.kxworld", "{\"title\":\"demo\"}"));
    assert(export_preset::add_asset(mf, "shaders/cluster.spv", "SPVDATA0123456789"));
    assert(export_preset::verify_manifest(mf) && mf.entries.len == 2);

    print("ok ws1-7 vnext (TypeRegistry/ClassDB, SemanticLayers, ResourceDB/LRU, SceneInherit, MultiMesh, SurfaceShader, TaskPlan/HLOD, ControlUI+Audit, ExportPreset)");
}

fn wave_b_deep_soak_tests() {
    // 1. Track 1: Conservative Hi-Z Occlusion Pyramid (64x32 -> 1x1)
    var hz = culling::HiZBuffer { .. };
    culling::hiz_clear(hz);
    // Simple perspective-like clip projection looking down -Z (c2.z = -1.0, c2.w = -1.0 -> z_ndc in [0..1])
    let c0 = float4 { 1.0, 0.0, 0.0, 0.0 };
    let c1 = float4 { 0.0, 1.0, 0.0, 0.0 };
    let c2 = float4 { 0.0, 0.0, -1.02, -1.0 };
    let c3 = float4 { 0.0, 0.0, -0.2, 0.0 };
    // Large wall occluder at z = -5.0 spanning x in [-3..3], y in [-3..3]
    culling::hiz_rasterize_occluder(hz, c0, c1, c2, c3, float3 { 0.0, 0.0, -5.0 }, float3 { 3.0, 3.0, 0.25 });
    culling::hiz_build_pyramid(hz);
    // Small crate directly behind the wall at z = -12.0 must be conservatively occluded!
    assert(!culling::hiz_test_aabb(hz, c0, c1, c2, c3, float3 { 0.0, 0.0, -12.0 }, float3 { 0.4, 0.4, 0.4 }));
    // Crate in front of wall at z = -3.0 or far off to the right at x = 8.0 must stay visible!
    assert(culling::hiz_test_aabb(hz, c0, c1, c2, c3, float3 { 0.0, 0.0, -3.0 }, float3 { 0.4, 0.4, 0.4 }));
    assert(culling::hiz_test_aabb(hz, c0, c1, c2, c3, float3 { 8.0, 0.0, -10.0 }, float3 { 0.5, 0.5, 0.5 }));

    // 2. Track 2: Full Interactive Control UI Widgets (Split, Scroll, Slider, Checkbox, TabBar, Events)
    var ut = ui_control::Tree { .. };
    let r0 = ui_control::reset(ut);
    let spl = ui_control::add_control(ut, r0, "split", ui_control::Control {
        kind: ui_control::CTRL_SPLIT_H, padding: 4.0, gap: 6.0, split_ratio: 0.4, ..
    });
    let scr = ui_control::add_control(ut, spl, "scroll", ui_control::Control {
        kind: ui_control::CTRL_SCROLL, padding: 4.0, gap: 4.0, ..
    });
    for _i in 6 {
        let _ = ui_control::add_control(ut, scr, "item", ui_control::Control {
            kind: ui_control::CTRL_BUTTON, min_h: 90.0, focusable: true, ..
        });
    }
    let rhs = ui_control::add_control(ut, spl, "rhs", ui_control::Control {
        kind: ui_control::CTRL_VBOX, padding: 4.0, gap: 6.0, ..
    });
    let sld = ui_control::add_control(ut, rhs, "sld", ui_control::Control {
        kind: ui_control::CTRL_SLIDER, slider_min: 0.0, slider_max: 100.0, slider_val: 10.0, focusable: true, ..
    });
    let chk = ui_control::add_control(ut, rhs, "chk", ui_control::Control {
        kind: ui_control::CTRL_CHECKBOX, checked: false, focusable: true, ..
    });
    let tab = ui_control::add_control(ut, rhs, "tab", ui_control::Control {
        kind: ui_control::CTRL_TAB_BAR, active_tab: 0, tab_count: 4, focusable: true, ..
    });
    ui_control::solve_layout(ut, 800.0, 300.0);
    assert(ut.nodes[scr].scroll_max_y > 100.0);
    assert(ui_control::dispatch_scroll(ut, ut.nodes[scr].rect.x + 20.0, ut.nodes[scr].rect.y + 20.0, 45.0));
    assert(ut.nodes[scr].scroll_y > 40.0);
    let sr = ut.nodes[sld].rect;
    let _ = ui_control::dispatch_pointer_down(ut, sr.x + sr.w * 0.75, sr.y + sr.h * 0.5);
    ui_control::dispatch_pointer_up(ut, sr.x + sr.w * 0.75, sr.y + sr.h * 0.5);
    assert(ut.nodes[sld].slider_val > 70.0);
    let cr = ut.nodes[chk].rect;
    let _ = ui_control::dispatch_pointer_down(ut, cr.x + 10.0, cr.y + 10.0);
    ui_control::dispatch_pointer_up(ut, cr.x + 10.0, cr.y + 10.0);
    assert(ut.nodes[chk].checked);
    let tr = ut.nodes[tab].rect;
    let _ = ui_control::dispatch_pointer_down(ut, tr.x + tr.w * 0.85, tr.y + tr.h * 0.5);
    ui_control::dispatch_pointer_up(ut, tr.x + tr.w * 0.85, tr.y + tr.h * 0.5);
    assert(ut.nodes[tab].active_tab == 3);

    // 3. Track 3: SignalBus (Immediate, Deferred, One-Shot) + SceneRuntime (Bottom-Up _ready, Prefab, Groups, Pause)
    var bus = signal_bus::Bus { .. };
    let c_imm = signal_bus::connect(bus, 20, 100, 1, signal_bus::CONNECT_IMMEDIATE);
    let c_def = signal_bus::connect(bus, 20, 101, 2, signal_bus::CONNECT_DEFERRED);
    let c_os  = signal_bus::connect(bus, 20, 102, 3, signal_bus::CONNECT_ONE_SHOT);
    assert(signal_bus::is_connected(bus, c_imm) && signal_bus::is_connected(bus, c_def) && signal_bus::is_connected(bus, c_os));
    let _ = signal_bus::emit(bus, 20, signal_bus::SignalPayload { sender_id: 1, int_arg: 42, .. });
    assert(!signal_bus::is_connected(bus, c_os)); // ONE_SHOT auto-disconnected atomically!
    assert(bus.deliv_count == 2 && bus.def_count == 1);
    assert(signal_bus::flush_deferred(bus) == 1 && bus.deliv_count == 3);
    assert(signal_bus::disconnect(bus, c_imm) && !signal_bus::is_connected(bus, c_imm));

    var plib = scene_inherit::Library { .. };
    let base_t = scene_inherit::define_root(plib, "unit_base", scene_inherit::NodeProps {
        pos: float3 { 1.0, 2.0, 3.0 }, mesh_id: 7, mat_id: 3, ..
    });
    let var_t = scene_inherit::define_inherited(plib, "unit_heavy", base_t, scene_inherit::DeltaOverride {
        mask: scene_inherit::OV_MAT, props: scene_inherit::NodeProps { mat_id: 11, .. },
    });
    var srt = scene_runtime::Runtime { .. };
    let sroot = scene_runtime::reset(srt);
    let parent_n = scene_runtime::instantiate_prefab(srt, bus, plib, var_t, scene_inherit::DeltaOverride { .. }, sroot, "squad_lead");
    let child_n  = scene_runtime::spawn_node(srt, bus, parent_n, "turret", scene_tree::PROCESS_ALWAYS);
    assert(parent_n > 0 && child_n > parent_n && srt.nodes[parent_n].mesh_id == 7 && srt.nodes[parent_n].mat_id == 11);
    assert(scene_runtime::flush_ready(srt, bus) == 3);
    // Strict Godot bottom-up `_ready()` order: child_n MUST precede parent_n, and parent_n MUST precede root!
    assert(srt.ready_order[0] == child_n && srt.ready_order[1] == parent_n && srt.ready_order[2] == sroot);
    assert(scene_runtime::add_to_group(srt, parent_n, 4) && scene_runtime::add_to_group(srt, child_n, 4));
    assert(scene_runtime::call_group(srt, bus, 4, 99) == 2);
    srt.paused = true;
    let stepped = scene_runtime::step_lifecycle(srt, bus, true);
    assert(stepped == 1 && srt.nodes[child_n].physics_ticks == 1 && srt.nodes[parent_n].physics_ticks == 0);
    let _ = scene_runtime::exit_subtree(srt, bus, parent_n, 0);
    assert(!srt.nodes[parent_n].alive && !srt.nodes[child_n].alive);

    // 4. Track 4: AnimStateMachine + 1D/2D BlendSpaces + RootMotion + Analytic 2-Bone & FABRIK IK
    var sm = anim_state::StateMachine { .. };
    let st_idle = anim_state::add_state(sm, anim_state::AnimState { clip_id: 10, duration: 1.0, looping: true, .. });
    let st_run  = anim_state::add_state(sm, anim_state::AnimState { clip_id: 20, duration: 0.8, looping: true, .. });
    let st_atk  = anim_state::add_state(sm, anim_state::AnimState { clip_id: 30, duration: 0.5, looping: false, .. });
    assert(anim_state::add_transition(sm, anim_state::Transition {
        from_state: st_idle, to_state: st_run, param_idx: 0, op: anim_state::COND_GT, threshold: 0.5, blend_dur: 0.2, ..
    }));
    assert(anim_state::add_transition(sm, anim_state::Transition {
        from_state: -1, to_state: st_atk, param_idx: 1, op: anim_state::COND_TRIGGER, blend_dur: 0.1, atomic: true, ..
    }));
    anim_state::set_float(sm, 0, 2.0);
    let c0, c1, bw = anim_state::step(sm, 0.05);
    assert(c0 == 10 && c1 == 20 && bw >= 0.0 && sm.in_transition);
    let _ = anim_state::step(sm, 0.20);
    assert(!sm.in_transition && sm.active_state == st_run);
    anim_state::fire_trigger(sm, 1);
    let _ = anim_state::step(sm, 0.02);
    assert(sm.in_transition && sm.transition_atomic && sm.target_state == st_atk);

    var bs1 = anim_state::BlendSpace1D { count: 3, .. };
    bs1.pts[0] = anim_state::BlendPoint1D { pos: 0.0, clip_id: 1 };
    bs1.pts[1] = anim_state::BlendPoint1D { pos: 2.0, clip_id: 2 };
    bs1.pts[2] = anim_state::BlendPoint1D { pos: 6.0, clip_id: 3 };
    let ba, bb_c, bw1 = anim_state::eval_blend_1d(bs1, 4.0);
    assert(ba == 2 && bb_c == 3 && abs(bw1 - 0.5) < 0.01);

    var bs2 = anim_state::BlendSpace2D { count: 4, .. };
    bs2.pts[0] = anim_state::BlendPoint2D { x: 0.0, y: 1.0, clip_id: 1 };
    bs2.pts[1] = anim_state::BlendPoint2D { x: 0.0, y: -1.0, clip_id: 2 };
    bs2.pts[2] = anim_state::BlendPoint2D { x: 1.0, y: 0.0, clip_id: 3 };
    bs2.pts[3] = anim_state::BlendPoint2D { x: -1.0, y: 0.0, clip_id: 4 };
    var w2: f32[16] = [0.0; 16];
    assert(anim_state::eval_blend_2d(bs2, 0.25, 0.4, w2) == 4);
    assert(abs((w2[0] + w2[1] + w2[2] + w2[3]) - 1.0) < 0.001);

    let rm_wrap = anim_state::extract_root_motion_delta(
        float3 { 0.0, 0.0, 1.9 }, float3 { 0.0, 0.0, 0.1 },
        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 2.0 }, true
    );
    assert(abs(rm_wrap.z - 0.2) < 0.001);

    let ik2 = ik::solve_two_bone_ik(
        float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.5, 0.1 }, float3 { 0.0, 0.0, 0.0 },
        float3 { 0.0, 0.25, 0.45 }, float3 { 0.0, 0.5, 2.0 }
    );
    assert(ik2.reached && length(ik2.tip - float3 { 0.0, 0.25, 0.45 }) < 0.003);
    assert(abs(length(ik2.mid - float3 { 0.0, 1.0, 0.0 }) - length(float3 { 0.0, -0.5, 0.1 })) < 0.003);

    var chain: float3[16] = [float3 { 0.0, 0.0, 0.0 }; 16];
    for j in 6 { chain[j] = float3 { 0.0, j * 0.5, 0.0 }; }
    let fab_tgt = float3 { 1.2, 1.4, 0.4 };
    assert(ik::solve_fabrik(chain, 6, fab_tgt, 20, 0.002));
    assert(length(chain[5] - fab_tgt) < 0.005);
    assert(abs(length(chain[1] - chain[0]) - 0.5) < 0.003);

    // 5. Track 5: TriggerVolume Enter/Stay/Exit + Verlet Cloth/Rope 120-Frame Stability
    var tsys = trigger_volume::System { .. };
    let vz = trigger_volume::add_volume(tsys, trigger_volume::Volume {
        shape: trigger_volume::SHAPE_SPHERE, center: float3 { 0.0, 0.0, 0.0 },
        half_extents: float3 { 4.0, 4.0, 4.0 }, layer_mask: 0x1, reverb_preset_id: 2, gravity_scale: 0.5, ..
    });
    assert(vz == 0);
    let b_in: trigger_volume::ProbeBody[1] = [trigger_volume::ProbeBody { entity_id: 77, pos: float3 { 1.0, 0.0, 0.0 }, layer_bit: 1, .. }];
    let b_out: trigger_volume::ProbeBody[1] = [trigger_volume::ProbeBody { entity_id: 77, pos: float3 { 10.0, 0.0, 0.0 }, layer_bit: 1, .. }];
    assert(trigger_volume::step(tsys, b_in) == 1 && tsys.events[0].kind == trigger_volume::TRIG_ENTER);
    assert(trigger_volume::step(tsys, b_in) == 1 && tsys.events[0].kind == trigger_volume::TRIG_STAY);
    assert(trigger_volume::step(tsys, b_out) == 1 && tsys.events[0].kind == trigger_volume::TRIG_EXIT);
    let zenv = trigger_volume::sample_zone_env(tsys, float3 { 0.5, 0.0, 0.0 }, 1);
    assert(zenv.matched && zenv.reverb_preset_id == 2 && abs(zenv.gravity_scale - 0.5) < 0.01);

    var vs = verlet_sim::Solver { wind: float3 { 4.5, 0.0, 1.2 }, ground_y: 0.0, .. };
    let cloth0 = verlet_sim::build_cloth(vs, float3 { 0.0, 3.0, 0.0 }, 6, 6, 0.25, true);
    assert(cloth0 == 0 && verlet_sim::add_sphere_collider(vs, float3 { 0.6, 2.0, 0.3 }, 0.35));
    for f in 120 { verlet_sim::step(vs, 1.0 / 60.0, 6, f * 0.016); }
    assert(length(vs.particles[0].pos - float3 { 0.0, 3.0, 0.0 }) < 0.0001); // pinned top row stays locked
    assert(vs.particles[35].pos.x > 0.2 && vs.particles[35].pos.y >= 0.0);   // wind blows banner + stays above ground

    // 6. Track 6: Audio DSP Doppler + Adaptive Music Sequencer Beat-Quantized Transitions
    let dop_in  = audio_dsp::doppler_pitch_ratio(float3 { 10.0, 0.0, 0.0 }, float3 { -40.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 });
    let dop_out = audio_dsp::doppler_pitch_ratio(float3 { 10.0, 0.0, 0.0 }, float3 {  40.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 });
    assert(dop_in > 1.08 && dop_out < 0.92);

    var mseq = audio_music::Sequencer { .. };
    let ms0 = audio_music::add_section(mseq, audio_music::Section { bpm: 120.0, beats_per_bar: 4, stem_targets: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0], .. });
    let ms1 = audio_music::add_section(mseq, audio_music::Section { bpm: 120.0, beats_per_bar: 4, stem_targets: [0.3, 1.0, 0.9, 0.0, 0.0, 0.0, 0.0, 0.0], .. });
    assert(ms0 == 0 && ms1 == 1 && audio_music::queue_section(mseq, ms1, audio_music::QUANT_NEXT_BAR));
    var switched_bar = false;
    for _t in 150 { // 2.5 seconds @ 120 BPM (> 1 full 4-beat bar)
        if audio_music::step(mseq, 1.0 / 60.0) { switched_bar = true; }
    }
    assert(switched_bar && mseq.active_section == ms1 && mseq.stem_gains[1] > 0.5);
    let ga, gb = audio_music::equal_power_gains(0.37);
    assert(abs(ga * ga + gb * gb - 1.0) < 0.001);

    // 7. Track 7: BitStream 47-bit Quaternion Codec + 500-Frame Rollback Soak + 200-Tick Starvation-Free Interest Soak
    var bw_pkt = net_bitstream::BitWriter { .. };
    assert(net_bitstream::write_bits(bw_pkt, 0x15, 5));
    assert(net_bitstream::write_bits(bw_pkt, net_bitstream::zigzag_encode(-12345), 16));
    assert(net_bitstream::write_quantized_f32(bw_pkt, 42.25, -100.0, 100.0, 16));
    let q_src = normalize(float4 { 0.25, -0.55, 0.35, 0.71 });
    assert(net_bitstream::write_quat_smallest3(bw_pkt, q_src));
    assert(net_bitstream::writer_bytes_used(bw_pkt) == 11); // 5+16+16+47 = 84 bits = 11 bytes!
    var br_pkt = net_bitstream::reader_from_writer(bw_pkt);
    let u5, ok5 = net_bitstream::read_bits(br_pkt, 5);
    let zz, okz = net_bitstream::read_bits(br_pkt, 16);
    let qf, okf = net_bitstream::read_quantized_f32(br_pkt, -100.0, 100.0, 16);
    let q_dec, okq = net_bitstream::read_quat_smallest3(br_pkt);
    assert(ok5 && u5 == 0x15 && okz && net_bitstream::zigzag_decode(zz) == -12345);
    assert(okf && abs(qf - 42.25) < 0.01 && okq);
    assert(abs(dot(q_src, q_dec)) > 0.9999);

    // 500-Frame GGPO Rollback Soak with delayed out-of-order remote packets & mispredictions
    var rb = net_rollback::Session { .. };
    for f in 500 {
        let local_in: u64 = ((f * 7 + 3) % 16) as u64;
        let _pred = net_rollback::begin_frame(rb, local_in);
        net_rollback::commit_frame_hash(rb, f, ((f as u64) * 2654435761) ^ local_in);
        // Deliver delayed remote inputs 3 frames late (with periodic input changes forcing rollbacks!)
        if f >= 3 {
            let rf = f - 3;
            let remote_in: u64 = ((rf / 11) % 4) as u64;
            let need_rb, rb_from = net_rollback::receive_remote_input(rb, rf, remote_in);
            if need_rb {
                assert(rb_from == rf && rb.current_frame - rb_from <= net_rollback::MAX_ROLLBACK_FRAMES);
                // Resimulate rf..current_frame with corrected inputs
                for sf in rb_from..rb.current_frame {
                    net_rollback::commit_frame_hash(rb, sf, ((sf as u64) * 2654435761) ^ remote_in);
                }
            }
        }
    }
    // Flush final 3 in-flight remote frames
    for rf in 497..500 {
        let _nr, _rf = net_rollback::receive_remote_input(rb, rf, ((rf / 11) % 4) as u64);
    }
    assert(rb.confirmed_frame == 499 && rb.rollback_count > 10 && rb.max_rollback_depth <= 16);
    let stall = net_rollback::update_network_metrics(rb, 55.0, 480);
    assert(stall >= 0 && rb.rtt_ms_ema > 30.0);

    // 200-Tick Spatial Interest Management Starvation-Free Soak
    var im = net_interest::Manager { .. };
    for i in 32 {
        let dist = if i < 24 { 5.0 + i * 3.0 } else { 200.0 }; // 24 in-range, 8 out-of-range
        let _ = net_interest::register_entity(im, 1000 + i, float3 { dist, 0.0, 0.0 }, 20, 100.0, false, 1.0);
    }
    var batch: i64[>..] = [];
    for tick in 200 {
        let cnt, used = net_interest::select_batch(im, float3 { 0.0, 0.0, 0.0 }, tick, 64, batch);
        assert(cnt == 3 && used == 60 && used <= 64);
    }
    for i in 24 { assert(im.entities[i].sent_count >= 1); }      // ZERO starvation across all 24 in-range entities!
    for i in 24..32 { assert(im.entities[i].sent_count == 0); } // Out-of-range entities never waste bandwidth!

    print("ok wave-b deep soak (Hi-Z, ControlUI widgets, SignalBus+SceneRuntime, AnimSM+IK, Trigger+Verlet120f, AudioDSP+Music, BitStream47b+Rollback500f+Interest200t)");
}

fn wave_c_production_tests() {
    // 1. C1: Meshlet Clustering + Normal-Cone Backface Culling + Vertex-Clustering LOD Simplifier
    var sph = geometry::MeshData { .. };
    geometry::build_uv_sphere(sph, float3 { 1.5, 1.5, 1.5 }, 16, 24);
    var mm = meshlet::MeshletMesh { .. };
    let n_cl = meshlet::build_meshlets(sph, mm);
    assert(n_cl >= 6 && mm.total_tris == sph.indices.len / 3);
    for ci in n_cl {
        let cl = mm.clusters[ci];
        assert(cl.vert_count <= 64 && cl.tri_count <= 124);
        assert(meshlet::valid_meshlet_tris(cl.tri_offset, cl.tri_count, mm.total_tris));
    }
    let f_c0 = float4 { 1.0, 0.0, 0.0, 0.0 };
    let f_c1 = float4 { 0.0, 1.0, 0.0, 0.0 };
    let f_c2 = float4 { 0.0, 0.0, -1.01, -1.0 };
    let f_c3 = float4 { 0.0, 0.0, -0.2, 0.0 };
    let fr = culling::extract_frustum(f_c0, f_c1, f_c2, f_c3);
    var vis_cl: i64[>..] = [];
    let v_cnt, cone_culled = meshlet::cull_meshlets(mm, fr, float3 { 0.0, 0.0, -8.0 }, 1.0, float3 { 0.0, 0.0, 0.0 }, vis_cl);
    assert(v_cnt > 0 && cone_culled > 0);
    var lod_m = geometry::MeshData { .. };
    let kept = meshlet::simplify_lod_grid(sph, 0.55, lod_m);
    assert(kept > 20 && kept < mm.total_tris);

    // 2. C3a: GOAP A* Multi-Step Tactical Planner
    let B_HAS_AMMO:  u64 = 1 << 0;
    let B_LOADED:    u64 = 1 << 1;
    let B_IN_COVER:  u64 = 1 << 2;
    let B_FLANKED:   u64 = 1 << 3;
    let B_NEUTRAL:   u64 = 1 << 4;
    var aset = ai_goap::ActionSet { .. };
    assert(ai_goap::add_action(aset, ai_goap::Action { id: 1, cost: 2, pre: ai_goap::StateCond { .. }, eff_set: B_HAS_AMMO, .. }));
    assert(ai_goap::add_action(aset, ai_goap::Action { id: 2, cost: 1, pre: ai_goap::StateCond { values: B_HAS_AMMO, mask: B_HAS_AMMO }, eff_set: B_LOADED, .. }));
    assert(ai_goap::add_action(aset, ai_goap::Action { id: 3, cost: 2, pre: ai_goap::StateCond { .. }, eff_set: B_IN_COVER, .. }));
    assert(ai_goap::add_action(aset, ai_goap::Action { id: 4, cost: 2, pre: ai_goap::StateCond { values: B_IN_COVER, mask: B_IN_COVER }, eff_set: B_FLANKED, .. }));
    assert(ai_goap::add_action(aset, ai_goap::Action { id: 5, cost: 1, pre: ai_goap::StateCond { values: B_LOADED | B_FLANKED, mask: B_LOADED | B_FLANKED }, eff_set: B_NEUTRAL, .. }));
    let gplan = ai_goap::plan(aset, 0, ai_goap::StateCond { values: B_NEUTRAL, mask: B_NEUTRAL });
    assert(gplan.found && gplan.len == 5 && gplan.total_cost == 8 && gplan.action_ids[4] == 5);
    // Unreachable predicate must cleanly return found == false
    let uplan = ai_goap::plan(aset, 0, ai_goap::StateCond { values: (1 as u64) << 12, mask: (1 as u64) << 12 });
    assert(!uplan.found);

    // 3. C3b: Multi-Modal AI Perception Memory (Vision + LOS + Sound + Damage + Decay)
    var vg = ai_grid::VisibilityGrid { .. };
    assert(ai_grid::vis_init(vg, 32, 32, 1.0, 0.0, 0.0));
    for z in 4..28 { ai_grid::vis_set_occluder(vg, 16, z, 4.0); }
    var mb = ai_perception::MemoryBank { .. };
    let scfg = ai_perception::SightConfig { .. };
    // Behind wall at x=22 -> sight blocked!
    assert(!ai_perception::sense_sight(mb, scfg, vg, float3 { 10.0, 0.0, 16.0 }, float3 { 1.0, 0.0, 0.0 }, 101, float3 { 22.0, 0.0, 16.0 }, float3 { 0.0, 0.0, 0.0 }, 0.5));
    // Open line-of-sight at x=14 -> sight succeeds!
    assert(ai_perception::sense_sight(mb, scfg, vg, float3 { 10.0, 0.0, 16.0 }, float3 { 1.0, 0.0, 0.0 }, 101, float3 { 14.0, 0.0, 16.0 }, float3 { 0.0, 0.0, 0.0 }, 0.4));
    assert(ai_perception::report_sound(mb, scfg, float3 { 10.0, 0.0, 16.0 }, 202, float3 { 18.0, 0.0, 16.0 }, 1.2));
    assert(ai_perception::report_damage(mb, 303, float3 { 12.0, 0.0, 16.0 }));
    let top_th = ai_perception::highest_threat_slot(mb, float3 { 10.0, 0.0, 16.0 });
    assert(top_th >= 0 && mb.entries[top_th].target_id == 303);
    for _t in 100 { ai_perception::tick_decay(mb, scfg, 0.25, 10.0); }
    assert(ai_perception::highest_threat_slot(mb, float3 { 10.0, 0.0, 16.0 }) == -1);

    // 4. C4a: Gameplay Tags & GAS Timed Attribute Modifiers
    var aset_g = gameplay_tags::AttributeSet { .. };
    gameplay_tags::init_attr(aset_g, 0, 100.0, 0.0, 250.0); // HP
    gameplay_tags::add_tag(aset_g.base_tags, 1); // unit.infantry
    let _ = gameplay_tags::apply_modifier(aset_g, gameplay_tags::Modifier { attr_id: 0, op: gameplay_tags::MOD_ADD, magnitude: 25.0, remaining_sec: 1.0, grant_tag: 5, .. });
    let _ = gameplay_tags::apply_modifier(aset_g, gameplay_tags::Modifier { attr_id: 0, op: gameplay_tags::MOD_MULT, magnitude: 1.5, remaining_sec: -1.0, .. });
    assert(abs(aset_g.attrs[0].curr_val - 187.5) < 0.01); // (100 + 25) * 1.5 = 187.5
    assert(gameplay_tags::has_tag(aset_g.eff_tags, 5));
    assert(gameplay_tags::tick_modifiers(aset_g, 1.1) == 1);
    assert(abs(aset_g.attrs[0].curr_val - 150.0) < 0.01 && !gameplay_tags::has_tag(aset_g.eff_tags, 5));

    // 5. C4b: Keyframe Timeline & Cutscene Sequencer (Step/Linear/Hermite + EventMarkers)
    var tl = sequencer::Timeline { duration: 2.0, looping: true, .. };
    let tr0 = sequencer::add_track(tl, 1, 0);
    assert(tr0 == 0);
    assert(sequencer::add_key(tl, tr0, sequencer::Keyframe { time: 0.0, value: 0.0, out_tangent: 2.0, interp: sequencer::INTERP_HERMITE, .. }));
    assert(sequencer::add_key(tl, tr0, sequencer::Keyframe { time: 2.0, value: 10.0, in_tangent: 2.0, interp: sequencer::INTERP_HERMITE, .. }));
    assert(sequencer::add_marker(tl, 0.5, 77) && sequencer::add_marker(tl, 1.9, 88));
    assert(abs(sequencer::eval_track(tl, tr0, 1.0) - 5.0) < 0.01);
    assert(sequencer::step(tl, 0.6) == 1 && tl.fired_events[0] == 77);
    let _ = sequencer::step(tl, 1.2);
    assert(sequencer::step(tl, 0.4) == 1 && tl.fired_events[0] == 88); // wraps across 2.0!

    // 6. C5: Deterministic 2D Wave Function Collapse (WFC) Procedural Level Generator
    var rs = procgen_wfc::RuleSet { .. };
    let t_grass = procgen_wfc::add_tile(rs, 6, true);
    let t_coast = procgen_wfc::add_tile(rs, 3, true);
    let t_water = procgen_wfc::add_tile(rs, 3, false);
    let t_road  = procgen_wfc::add_tile(rs, 2, true);
    for d in 4 {
        let di = d as i32;
        let _ = procgen_wfc::allow_neighbor(rs, t_grass, di, t_grass);
        let _ = procgen_wfc::allow_neighbor(rs, t_grass, di, t_coast);
        let _ = procgen_wfc::allow_neighbor(rs, t_grass, di, t_road);
        let _ = procgen_wfc::allow_neighbor(rs, t_coast, di, t_coast);
        let _ = procgen_wfc::allow_neighbor(rs, t_coast, di, t_water);
        let _ = procgen_wfc::allow_neighbor(rs, t_water, di, t_water);
        let _ = procgen_wfc::allow_neighbor(rs, t_road,  di, t_road);
    }
    var g1 = procgen_wfc::Grid { .. };
    var g2 = procgen_wfc::Grid { .. };
    assert(procgen_wfc::solve(g1, rs, 16, 16, 1337, 8));
    assert(procgen_wfc::verify_solution(g1, rs));
    assert(procgen_wfc::solve(g2, rs, 16, 16, 1337, 8));
    for i in 576 { assert(g1.collapsed[i] == g2.collapsed[i]); } // bit-exact seeded determinism!

    print("ok wave-c production (Meshlet+ConeCull+LOD, GOAP A*, PerceptionMemory, GameplayTags/GAS, SequencerHermite, WFC16x16)");
}

fn ue5_parity_domain_tests() {
    // 1. Nanite Cluster DAG watertightness across all error thresholds
    assert(meshlet::dag_cut_watertight(0, 100, 500, 0));
    assert(meshlet::dag_cut_watertight(0, 100, 500, 99));
    assert(meshlet::dag_cut_watertight(0, 100, 500, 100));
    assert(meshlet::dag_cut_watertight(0, 100, 500, 499));
    var sp = geometry::MeshData { .. };
    geometry::build_uv_sphere(sp, float3 { 2.0, 2.0, 2.0 }, 16, 24);
    var dag = meshlet::ClusterDag { .. };
    assert(meshlet::build_cluster_dag(sp, dag) >= 8 && dag.lod_counts[0] > 0 && dag.lod_counts[1] > 0);

    // 2. Software Lumen SDF CPU oracle (off-screen emissive wall hit)
    var s = sdf_scene::Scene { .. };
    sdf_scene::set_clipmap_center(s, float3 { 0.0, 2.0, 0.0 }, 0.5);
    let _ = sdf_scene::add_box(s, float3 { 0.0, 2.0, 8.0 }, float3 { 6.0, 4.0, 0.5 }, float3 { 0.8, 0.2, 0.1 }, float3 { 12.0, 2.0, 0.5 });
    let hit, dist, rad = sdf_scene::trace_ray(s, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 24.0);
    assert(hit && dist > 6.5 && dist < 8.0 && rad.x > 10.0);

    // 3. VSM Physical Page Pool LRU & Cache Hit Ratio
    var vp = vsm_pages::Pool { .. };
    vsm_pages::reset(vp);
    vsm_pages::begin_frame(vp);
    for l in 16 {
        let p, need = vsm_pages::request_page(vp, l, 0, 0);
        assert(p >= 0 && need);
    }
    vsm_pages::begin_frame(vp);
    for l in 16 {
        let p, need = vsm_pages::request_page(vp, l, 0, 0);
        assert(p >= 0 && !need);
    }
    assert(vsm_pages::cache_hit_ratio(vp) > 0.99);

    // 4. Niagara FX programmable stack + ground bounce + Eulerian smoke advection
    var nfx = niagara_fx::System { .. };
    let eid = niagara_fx::add_emitter(nfx, niagara_fx::EmitterDesc { origin: float3 { 0.0, 1.5, 0.0 }, spawn_rate: 120.0, .. });
    assert(eid == 0);
    niagara_fx::inject_fluid(nfx, 16, 4, 3.0, 0.0, 2.0);
    for _f in 40 { niagara_fx::step(nfx, 0.025); }
    var smoke_above: f32 = 0.0;
    for gy in 5..20 { smoke_above += nfx.dens[niagara_fx::fluid_cell_idx(16, gy)]; }
    assert(nfx.alive_count > 10 && nfx.bounces > 0 && smoke_above > 0.05);

    // 5. Motion Matching + IK Retargeting + BlendShape Morph Targets + Chaos Voronoi
    var mdb = anim_motion_match::Database { .. };
    for k in 60 {
        let spd = if k < 30 { 1.5 } else { 5.5 };
        let _ = anim_motion_match::add_frame(mdb, anim_motion_match::PoseFeature {
            clip_id: if k < 30 { 0 } else { 1 }, frame_in_clip: (k % 30) as i32,
            fut02_pos: float2 { 0.0, spd * 0.2 }, fut05_pos: float2 { 0.0, spd * 0.5 },
            hip_speed: spd, ..
        });
    }
    var mst = anim_motion_match::MatcherState { .. };
    let f_run = anim_motion_match::update(mdb, mst, anim_motion_match::PoseFeature {
        fut02_pos: float2 { 0.0, 1.1 }, fut05_pos: float2 { 0.0, 2.75 }, hip_speed: 5.5, ..
    }, 0.016);
    assert(f_run >= 30 && mst.switches == 1);

    var r_src = skeleton::Rig { .. };
    var r_dst = skeleton::Rig { .. };
    let sb0 = skeleton::add_bone(r_src, -1, float3 { 0.0, 1.0, 0.0 });
    let db0 = skeleton::add_bone(r_dst, -1, float3 { 0.0, 1.5, 0.0 });
    r_src.local_pose[sb0].pos = float3 { 0.0, 1.2, 0.0 };
    var rp = anim_retarget::RetargetProfile { height_scale: 1.5, .. };
    assert(anim_retarget::bind_slot(rp, anim_retarget::SLOT_PELVIS, sb0, db0));
    assert(anim_retarget::apply_retarget(rp, r_src, r_dst) == 1 && abs(r_dst.local_pose[db0].pos.y - 1.8) < 0.01);

    // 6. KTX2/BC7 + Virtual Texturing + MetaSounds + Iris Reflection Replication + Lag-Comp Prediction + Gizmo
    var pay: u8[>..] = []; pay.resize(4096, 7);
    var kbuf: u8[>..] = [];
    ktx2::encode_ktx2_mip0(145, 64, 64, pay[..], kbuf);
    let kh = ktx2::parse_ktx2(kbuf[..]);
    assert(kh.valid && kh.format == ktx2::FMT_BC7 && kh.mips[0].byte_len == 4096);

    var vtc = virtual_tex::PageCache { .. };
    virtual_tex::begin_frame(vtc, 2);
    let s0, u0 = virtual_tex::request_tile(vtc, virtual_tex::TileKey { tex_id: 1, mip: 0, tx: 0, ty: 0 });
    let s1, u1 = virtual_tex::request_tile(vtc, virtual_tex::TileKey { tex_id: 1, mip: 0, tx: 1, ty: 0 });
    let s2, u2 = virtual_tex::request_tile(vtc, virtual_tex::TileKey { tex_id: 1, mip: 0, tx: 2, ty: 0 });
    assert(s0 >= 0 && u0 && s1 >= 0 && u1 && s2 < 0 && !u2); // upload budget = 2 enforced!

    var srv_rep = net_iris::ReplicationState { .. };
    var cli_rep = net_iris::ReplicationState { .. };
    assert(net_iris::spawn_obj(srv_rep, 5, 1005, float3 { 12.5, 3.0, -8.25 }, float4 { 0.0, 0.0, 0.0, 1.0 }, 85, 0x1234));
    var bw_rep = net_bitstream::BitWriter { .. };
    assert(net_iris::pack_delta(srv_rep, 0, bw_rep) == 1);
    assert(net_iris::apply_delta(cli_rep, bw_rep) == 1);
    assert(cli_rep.objs[5].health == 85 && cli_rep.objs[5].tags == 0x1234 && abs(cli_rep.objs[5].pos.x - 12.5) < 0.05);
    net_iris::ack_conn(srv_rep, 0);
    assert(net_iris::pack_delta(srv_rep, 0, bw_rep) == 0); // clean after Ack!

    // Client prediction reconciliation + 64-tick server hitbox rewind (Lag Compensation)
    var cp = net_prediction::ClientPredictor { .. };
    for t in 10 {
        net_prediction::predict_local(cp, net_prediction::MoveInput { tick: t, dir: float3 { 1.0, 0.0, 0.0 }, speed: 6.0, dt: 0.0166667 });
    }
    let rec_err = net_prediction::reconcile(cp, 5, float3 { 0.5, 0.0, 0.0 });
    assert(rec_err > 0.05 && cp.reconciles == 1);
    var lcs = net_prediction::LagCompServer { .. };
    for t in 20 {
        let p_t: float3[1] = [float3 { t * 0.5, 1.0, -5.0 }];
        let r_t: f32[1] = [0.6];
        net_prediction::record_server_tick(lcs, t, 1, p_t[..], r_t[..]);
    }
    // Target moved to x=9.5 at tick 19, but shooter with 10-tick RTT aimed at x=4.5 (tick 9) -> rewound hit MUST register!
    let hit_id, _ = net_prediction::raycast_rewound(lcs, 9, float3 { 4.5, 1.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 20.0);
    assert(hit_id == 0 && lcs.rewinds == 1);

    // Gizmo 3D axis drag + grid snap
    var gz = gizmo::State { mode: gizmo::MODE_TRANSLATE, snap_grid: 0.5, .. };
    assert(gizmo::begin_drag(gz, float3 { 0.8, 0.0, 5.0 }, float3 { 0.0, 0.0, -1.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 }));
    let gp, _, _ = gizmo::update_drag(gz, float3 { 2.4, 0.0, 5.0 }, float3 { 0.0, 0.0, -1.0 });
    assert(abs(gp.x - 1.5) < 0.01);

    // Pure-K Material Graph DAG Compiler + Cycle Rejection + Bytecode VM Reference Evaluator
    var mg = material_graph::Graph { .. };
    let mc0 = material_graph::add_node(mg, material_graph::OP_CONST_VEC3, -1, -1, -1, 0.2, 0.4, 0.8);
    let mc1 = material_graph::add_node(mg, material_graph::OP_CONST_VEC3, -1, -1, -1, 1.0, 0.5, 0.0);
    let mfr = material_graph::add_node(mg, material_graph::OP_FRESNEL, -1, -1, -1, 2.0, 0.0, 0.0);
    let mlr = material_graph::add_node(mg, material_graph::OP_LERP, mc0, mc1, mfr);
    let _ = material_graph::add_node(mg, material_graph::OP_OUT_ALBEDO, mlr);
    var mprog = material_graph::CompiledProgram { .. };
    assert(material_graph::compile(mg, mprog) && mprog.valid && mprog.op_count == 5);
    let meval = material_graph::eval_cpu(mprog, float2 { 0.5, 0.5 }, float3 { 0.0, 1.0, 0.0 },
                                         float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 0.0);
    assert(abs(meval.albedo.z - 0.8) < 0.01);
    // Cycle rejection check
    var cyc = material_graph::Graph { .. };
    let ca = material_graph::add_node(cyc, material_graph::OP_ADD, 1, -1);
    let _  = material_graph::add_node(cyc, material_graph::OP_ADD, ca, -1);
    var bad_prog = material_graph::CompiledProgram { .. };
    assert(!material_graph::compile(cyc, bad_prog) && !bad_prog.valid);

    // Multi-Instance ClusterDagPool + VSM GPU Bitset + SVT GPU Feedback + LWC Rebase
    var dpool = meshlet::ClusterDagPool { .. };
    let dm0 = meshlet::pool_add_mesh(dpool, sp);
    assert(dm0 == 0 && dpool.clusters.len > 0);
    var nins: meshlet::NaniteInstance[2] = [
        meshlet::NaniteInstance { dag_meta: float4 { 0.0, 0.0, 0.0, 0.0 }, .. },
        meshlet::NaniteInstance { dag_meta: float4 { 0.0, 0.0, 0.0, 0.0 }, .. },
    ];
    var work: meshlet::NaniteWorkItem[>..] = [];
    assert(meshlet::build_work_queue(dpool, nins[..], work) == dpool.clusters.len * 2);
    var vpool = vsm_pages::Pool { .. };
    vsm_pages::reset(vpool);
    var vbits: u32[512] = [0; 512];
    vbits[0] = 5; // virtual keys 0 and 2 requested
    var vjobs: vsm_pages::VsmRenderJob[>..] = [];
    vsm_pages::begin_frame(vpool);
    assert(vsm_pages::process_gpu_request_bitset(vpool, vbits[..], vjobs) == 2 && vjobs.len == 2);
    assert(world_stream::needs_origin_rebase(300, 0, 256) && !world_stream::needs_origin_rebase(100, 200, 256));
    assert(world_stream::hlod_batch_visible(0, false) && !world_stream::hlod_batch_visible(0, true));
    assert(world_stream::hlod_batch_visible(2, true) && !world_stream::hlod_batch_visible(3, true));

    // Wave 3 Deep Parity Domain Checks: QEM Simplifier, VSM Page Crop/Table, 2-Tier SDF Cascade, Material VM v2, 3D Convex Shard Mesh!
    var qem_out = geometry::MeshData { .. };
    assert(meshlet::simplify_qem_boundary_locked(sp, qem_out, 8) > 0 && qem_out.indices.len < sp.indices.len);
    assert(meshlet::valid_vis_pack(42, 123) && !meshlet::valid_vis_pack(42, 128));
    assert(meshlet::valid_dag_err_monotone(200, 100) && !meshlet::valid_dag_err_monotone(50, 100));
    let crop0 = vsm_pages::page_crop_ndc(0, 0);
    assert(abs(crop0.x - 16.0) < 0.01 && abs(crop0.z - 15.0) < 0.01);
    var vpt: u32[4352] = [0; 4352];
    assert(vsm_pages::build_gpu_page_table(vpool, 17, vpt[..]) >= 2);
    assert(sdf_scene::valid_cascade_nesting(35, 160) && sdf_scene::select_cascade_tier(800, 1100) == 0 && sdf_scene::select_cascade_tier(1500, 1100) == 1);
    assert(virtual_tex::valid_tile_border_px(64, 2) && virtual_tex::svt_atlas_offset_x(33) == 64);
    var mg2 = material_graph::Graph { .. };
    let gwp = material_graph::add_node(mg2, material_graph::OP_WORLD_POS);
    let gtr = material_graph::add_node(mg2, material_graph::OP_TRIPLANAR, gwp, -1, -1, 0.0, 0.5, 0.0);
    let gsm = material_graph::add_node(mg2, material_graph::OP_SMOOTHSTEP, gtr, -1, -1, 0.1, 0.9, 0.0);
    let _   = material_graph::add_node(mg2, material_graph::OP_OUT_ALBEDO, gsm);
    let _   = material_graph::add_node(mg2, material_graph::OP_OUT_NORM_STR, gsm);
    var mp2 = material_graph::CompiledProgram { .. };
    assert(material_graph::compile(mg2, mp2) && mp2.valid);
    let ev2 = material_graph::eval_cpu(mp2, float2 { 0.5, 0.5 }, float3 { 1.2, 0.4, -0.8 }, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 0.0);
    assert(ev2.normal_str >= 0.0 && ev2.normal_str <= 1.0);
    var fpos: float3[>..] = []; var fnrm: float3[>..] = []; var fuv: float2[>..] = []; var fidx: u32[>..] = [];
    let ftris = fracture::build_shard_convex_mesh(float3 { 0.4, 0.5, 0.4 }, 991, fpos, fnrm, fuv, fidx);
    assert(ftris >= 8 && fidx.len == ftris * 3 && fpos.len == fnrm.len && fpos.len == fuv.len);

    // Wave 4 Complete Parity Domain Checks: PCG Graph (Determinism + Non-Overlap + Spline Exclude),
    // Declarative `.kxworld` Material Graphs, GPU Fluid/Ribbon & Collapse Support SMT Guards!
    assert(pcg_graph::valid_pcg_grid(12, 12) && !pcg_graph::valid_pcg_grid(46, 10));
    assert(pcg_graph::valid_prune_radius_mm(1200) && !pcg_graph::valid_prune_radius_mm(10));
    assert(pcg_graph::valid_pcg_jitter_pct(42) && !pcg_graph::valid_pcg_jitter_pct(60));
    assert(niagara_fx::gpu_fluid_cell_idx(32, 16) == 16 * 64 + 32 && niagara_fx::ribbon_quad_verts(10) == 60);
    assert(material_graph::valid_vm_slot(3) && !material_graph::valid_vm_slot(32));
    assert(fracture::valid_support_edge(0, 1, 4) && !fracture::valid_support_edge(2, 2, 4));
    assert(fracture::valid_detached_count(3, 5) && !fracture::valid_detached_count(6, 5));

    let pcg_spec = pcg_graph::GraphSpec {
        area_min: float2 { -12.0, -12.0 }, area_max: float2 { 12.0, 12.0 },
        cell_spacing: 2.0, seed: 2026, noise_thresh: 0.25, prune_radius: 1.5, ..
    };
    let pcg_splines: pcg_graph::SplineSeg[1] = [pcg_graph::SplineSeg {
        a: float3 { 0.0, 0.0, -14.0 }, b: float3 { 0.0, 0.0, 14.0 }, half_width: 3.0,
    }];
    var pcg_a: pcg_graph::Point[>..] = [];
    var pcg_b: pcg_graph::Point[>..] = [];
    let cnt_a = pcg_graph::execute(pcg_spec, pcg_splines[..], pcg_a);
    let cnt_b = pcg_graph::execute(pcg_spec, pcg_splines[..], pcg_b);
    assert(cnt_a >= 12 && cnt_a == cnt_b);
    for i in cnt_a {
        assert(abs(pcg_a[i].pos.x - pcg_b[i].pos.x) < 0.0001 && abs(pcg_a[i].pos.z - pcg_b[i].pos.z) < 0.0001);
        assert(abs(pcg_a[i].pos.x) >= 2.99); // Road spline corridor along X=0 strictly excluded!
        for j in (i + 1)..cnt_a {
            let dx = pcg_a[i].pos.x - pcg_a[j].pos.x;
            let dz = pcg_a[i].pos.z - pcg_a[j].pos.z;
            assert(dx * dx + dz * dz >= 1.5 * 1.5 - 0.001); // Self-prune non-overlap guaranteed!
        }
    }
    var w_mg = world_ir::World { .. };
    let mg_json = "{\"materials\":[{\"name\":\"m0\",\"vm_slot\":3},{\"name\":\"m1\",\"svt\":true}],\"material_graphs\":[{\"name\":\"g0\",\"vm_slot\":3,\"nodes\":[{\"op\":1,\"p0\":0.5,\"p1\":0.8,\"p2\":0.2},{\"op\":14,\"a\":0}]}]}";
    assert(world_ir::parse_world(mg_json, w_mg));
    assert(w_mg.mat_graphs.len == 1 && w_mg.mat_graphs[0].vm_slot == 3 && w_mg.mat_graphs[0].node_count == 2);
    assert(w_mg.mats.len == 2 && abs(w_mg.mats[0].proc_id - 103.0) < 0.01 && abs(w_mg.mats[1].proc_id - 132.0) < 0.01);

    // Wave 5 Domain Checks: Blueprint VM (Fuel Termination + GAS), ZenLoader .kxpak (Pack/Mount/Tamper-Reject), IK FABRIK/LookAt!
    var bp_vm = blueprint_vm::Vm { .. };
    var bp_gas = gameplay_tags::AttributeSet { .. };
    gameplay_tags::init_attr(bp_gas, 0, 100.0, 0.0, 500.0);
    var bp_prog = blueprint_vm::Program { event_kind: blueprint_vm::EVENT_ON_PERCEIVE, .. };
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_LOAD_CONST, 0, 0, 0, 12.0);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_LOAD_CONST, 1, 0, 0, 3.0);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_MUL, 2, 0, 1);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_ADD_TAG, 5);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_GAS_MOD_ADD, 0, 6, 0, 35.0);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_EMIT_SIGNAL, 77, 2);
    let _ = blueprint_vm::add_inst(bp_prog, blueprint_vm::OP_HALT);
    let bp_res = blueprint_vm::execute(bp_vm, bp_prog, bp_gas, 32);
    assert(bp_res.halted_ok && !bp_res.out_of_fuel && abs(bp_vm.regs[2] - 36.0) < 0.01);
    assert(gameplay_tags::has_tag(bp_gas.eff_tags, 5) && gameplay_tags::has_tag(bp_gas.eff_tags, 6));
    assert(abs(bp_gas.attrs[0].curr_val - 135.0) < 0.01 && bp_res.action_count == 1 && bp_res.actions[0].target == 77);
    // Infinite-loop Blueprint strictly terminates with `out_of_fuel == true`!
    var bp_inf = blueprint_vm::Program { .. };
    let _ = blueprint_vm::add_inst(bp_inf, blueprint_vm::OP_JMP, 0);
    let inf_res = blueprint_vm::execute(bp_vm, bp_inf, bp_gas, 12);
    assert(inf_res.out_of_fuel && !inf_res.halted_ok && inf_res.steps == 12);

    // ZenLoader .kxpak pack -> mount -> extract -> tamper rejection!
    var pb = pak_archive::Builder { .. };
    let asset_a = "kx_ue5_world_payload_v5";
    let asset_b = "KX2_COMPRESSED_TILE_DATA";
    assert(pak_archive::builder_add(pb, "scenes/main.kxworld", asset_a));
    assert(pak_archive::builder_add(pb, "tex/albedo.ktx2", asset_b));
    var pak_raw: u8[>..] = [];
    assert(pak_archive::builder_finish(pb, pak_raw));
    var arc = pak_archive::Archive { .. };
    assert(pak_archive::mount(pak_raw[..], arc) && arc.entry_count == 2);
    var out_a: u8[>..] = [];
    assert(pak_archive::extract(pak_raw[..], arc, "scenes/main.kxworld", out_a) && out_a == asset_a);
    // Flip 1 byte in payload -> checksum verification MUST reject tampered archive!
    pak_raw[pak_raw.len - 1] ^= 0xFF;
    var bad_out: u8[>..] = [];
    assert(!pak_archive::extract(pak_raw[..], arc, "tex/albedo.ktx2", bad_out));

    // IK FABRIK 4-joint chain + LookAt clamps
    assert(ik::valid_ik_joint_idx(3, 4) && ik::valid_aim_joints(3) && ik::clamp_look_at_deg(120) == 85);
    var chain: float3[16] = [float3 { 0.0, 0.0, 0.0 }; 16];
    chain[0] = float3 { 0.0, 0.0, 0.0 }; chain[1] = float3 { 0.0, 0.5, 0.0 };
    chain[2] = float3 { 0.0, 1.0, 0.0 }; chain[3] = float3 { 0.0, 1.5, 0.0 };
    let fab_tgt = float3 { 0.85, 0.95, 0.25 };
    assert(ik::solve_fabrik(chain, 4, fab_tgt, 16, 0.005));
    assert(length(chain[3] - fab_tgt) < 0.02);

    // Wave 6 AAA Domain Checks: Groom Hair, Landscape CDLOD, Mass 32k Crowd, StateTree, Chaos Vehicle, Chaos Field, Patch Serialize!
    var gh = groom_hair::GroomAsset { .. };
    assert(groom_hair::build_scalp_groom(gh, float3 { 0.0, 1.6, 0.0 }, 0.2, 32, 0.07) == 32);
    var gh_disp: f32 = 0.0;
    for s in 6 { gh_disp = groom_hair::step(gh, 0.016, s * 0.016); }
    var gh_segs: float4[>..] = [];
    assert(gh_disp > 0.0002 && groom_hair::pack_gpu_segments(gh, gh_segs) == 32 * 7 && gh_segs.len == 32 * 14);

    var ls = landscape_lod::LandscapeState { .. };
    landscape_lod::init_landscape(ls, 16.0);
    assert(landscape_lod::paint_chunk_splat(ls, 3, 4, 3, 90));
    let _ = landscape_lod::update_cdlod(ls, float2 { -40.0, -40.0 });
    assert(landscape_lod::is_fully_balanced(ls));

    var cw = mass_crowd::CrowdWorld { .. };
    assert(mass_crowd::spawn_grid(cw, 2048, 120.0) == 2048);
    let tk0 = mass_crowd::step_crowd(cw, float2 { 0.0, 0.0 }, float2 { 10.0, 10.0 }, 0.016);
    assert(tk0 > 200 && tk0 < 2048); // LOD decimation reduces distant ticks!

    var st = state_tree::Tree { .. };
    let st_root = state_tree::add_state(st, -1, 0, 0, 10, 0);
    let _ = state_tree::add_state(st, st_root as i32, 1, 0, 20, 10); // Combat (flag 1)
    let _ = state_tree::add_state(st, st_root as i32, 0, 1, 30, 5);  // Patrol (forbids flag 1)
    var sr = state_tree::Runner { .. };
    assert(state_tree::tick(st, sr, 0) == 30 && sr.enter_count == 1 && sr.exit_count == 0);
    assert(state_tree::tick(st, sr, 1) == 20 && sr.enter_count == 2 && sr.exit_count == 1);

    var cv = chaos_vehicle::VehicleState { .. };
    let vcfg = chaos_vehicle::VehicleConfig { .. };
    for _t in 60 { chaos_vehicle::step_vehicle(cv, vcfg, 1.0, 0.0, 0.25, 0.0, 1.0 / 60.0); }
    assert(cv.speed_mps > 5.0 && abs(cv.yaw_rad) > 0.05 && cv.ack_steer_l > cv.ack_steer_r);

    var cf = chaos_field::FieldSet { .. };
    let _ = chaos_field::add_field(cf, chaos_field::FieldDesc {
        kind: chaos_field::FIELD_RADIAL_IMPULSE, origin: float3 { 0.0, 0.0, 0.0 }, radius: 10.0, magnitude: 20.0, ..
    });
    let _ = chaos_field::add_field(cf, chaos_field::FieldDesc {
        kind: chaos_field::FIELD_STRAIN_DAMAGE, origin: float3 { 0.0, 0.0, 0.0 }, radius: 10.0, magnitude: 15.0, ..
    });
    let fsmp = chaos_field::sample_at(cf, float3 { 2.0, 0.0, 0.0 });
    assert(fsmp.force.x > 5.0 && fsmp.strain > 5.0);

    var patch_js: u8[>..] = [];
    var w_ser = world_ir::World { .. };
    assert(world_ir::parse_world("{\"nodes\":[{\"id\":\"p0\",\"pos\":[1,2,3],\"data_layer\":\"l1\"}]}", w_ser));
    assert(world_ir::serialize_nodes_patch(w_ser, patch_js) == 1);
    var w_re = world_ir::World { .. };
    assert(world_ir::parse_world(patch_js[..], w_re) && w_re.nodes.len == 1 && abs(w_re.nodes[0].pos.y - 2.0) < 0.01);

    // Wave 7 Domain Checks: Multi-Pak Priority Stack, SaveGame v1->v2 Migration & Tamper Reject,
    // Enhanced Input Context Priority Stack, UTF-8 Localization Fallback, and Chrome-Tracing Profiler Export!
    var pb_base = pak_archive::Builder { .. };
    assert(pak_archive::builder_add(pb_base, "cfg/game.json", "base_v1"));
    assert(pak_archive::builder_add(pb_base, "tex/base.ktx2", "base_tex"));
    var pak_base: u8[>..] = [];
    assert(pak_archive::builder_finish(pb_base, pak_base));
    var pb_dlc = pak_archive::Builder { .. };
    assert(pak_archive::builder_add(pb_dlc, "cfg/game.json", "dlc_v2_override"));
    var pak_dlc: u8[>..] = [];
    assert(pak_archive::builder_finish(pb_dlc, pak_dlc));
    var pstack = pak_archive::PakStack { .. };
    let l_base = pak_archive::stack_mount_layer(pstack, pak_base[..], 10);
    let l_dlc  = pak_archive::stack_mount_layer(pstack, pak_dlc[..], 50);
    assert(l_base >= 0 && l_dlc >= 0 && pak_archive::stack_resolve_layer(pstack, "cfg/game.json") == l_dlc);
    assert(pak_archive::stack_resolve_layer(pstack, "tex/base.ktx2") == l_base);
    assert(pak_archive::stack_unmount_layer(pstack, l_dlc));
    assert(pak_archive::stack_resolve_layer(pstack, "cfg/game.json") == l_base);

    // SaveGame V1 -> V2 automatic migration + FNV-32 tamper rejection
    var sg_v1 = save_game::SaveData { slot_id: 2, player_pos: float3 { 12.5, 3.25, -7.5 }, health_pct: 82, score: 4500, gas_tags: 0x101, .. };
    var sg_bytes: u8[>..] = [];
    assert(save_game::encode_version(sg_v1, save_game::SAVE_VER_V1, sg_bytes) && sg_bytes.len == 48);
    var sg_dec = save_game::SaveData { .. };
    assert(save_game::decode(sg_bytes[..], sg_dec) && sg_dec.migrated && sg_dec.version == 2 && sg_dec.stamina_pct == 100 && sg_dec.score == 4500);
    assert(abs(sg_dec.player_pos.x - 12.5) < 0.002);
    sg_bytes[15] ^= 0x55; // tamper 1 byte -> MUST reject!
    assert(!save_game::decode(sg_bytes[..], sg_dec));

    // Enhanced Input priority context stack + Hold + Chord triggers
    var ei = enhanced_input::Subsystem { .. };
    assert(enhanced_input::set_context(ei, 0, true, 10)); // OnFoot (low priority)
    assert(enhanced_input::set_context(ei, 1, true, 50)); // Menu (high priority)
    let _ = enhanced_input::add_binding(ei, 0, 101, 32, enhanced_input::TRIG_PRESSED); // Space -> Jump
    let _ = enhanced_input::add_binding(ei, 1, 202, 32, enhanced_input::TRIG_PRESSED); // Space -> MenuConfirm (overrides!)
    let _ = enhanced_input::add_binding(ei, 0, 103, 69, enhanced_input::TRIG_HOLD, 300); // E held 300ms
    let _ = enhanced_input::add_binding(ei, 0, 104, 81, enhanced_input::TRIG_CHORD, 1, 16); // Shift+Q chord
    enhanced_input::set_key(ei, 32, true);
    enhanced_input::set_key(ei, 69, true);
    enhanced_input::set_key(ei, 81, true);
    enhanced_input::set_key(ei, 16, true);
    let _ = enhanced_input::evaluate(ei, 150);
    assert(enhanced_input::is_action_triggered(ei, 202) && !enhanced_input::is_action_triggered(ei, 101)); // Menu consumed Space!
    assert(!enhanced_input::is_action_triggered(ei, 103) && enhanced_input::is_action_triggered(ei, 104));
    let _ = enhanced_input::evaluate(ei, 200);
    assert(enhanced_input::is_action_triggered(ei, 103)); // E reached 350ms >= 300ms!
    assert(enhanced_input::set_context(ei, 1, false, 50)); // Pop Menu -> Jump restored!
    let _ = enhanced_input::evaluate(ei, 16);
    assert(enhanced_input::is_action_triggered(ei, 101) && !enhanced_input::is_action_triggered(ei, 202));

    // Multi-locale UTF-8 Localization String Table with fallback chain & `{0}`/`{1}` substitution
    var lt = loc_table::Table { .. };
    assert(loc_table::put(lt, loc_table::LOC_EN_US, "hud.welcome", "Hello {0}, score {1}!"));
    assert(loc_table::put(lt, loc_table::LOC_ZH_CN, "hud.welcome", "你好 {0}，得分 {1}！"));
    assert(loc_table::put(lt, loc_table::LOC_EN_US, "hud.only_en", "Fallback {0}"));
    var lout: u8[>..] = [];
    assert(loc_table::set_locale(lt, loc_table::LOC_ZH_CN));
    assert(loc_table::format_text(lt, "hud.welcome", "KX", "99", lout) && lout == "你好 KX，得分 99！");
    assert(loc_table::format_text(lt, "hud.only_en", "OK", "", lout) && lout == "Fallback OK");

    // Chrome-Tracing Profiler Export
    var tlog = profiler::TraceLog { .. };
    assert(profiler::record_span(tlog, "Nanite", 0, 420, 1) && profiler::record_span(tlog, "Lumen", 420, 310, 1));
    var tjson: u8[>..] = [];
    assert(profiler::export_chrome_trace_json(tlog, tjson) == 2 && tjson.len > 40);

    // Wave 8 Domain Checks: SAH Linear BVH (S1), 24-Ray 3D Acoustics + Sabine RT60 (S4),
    // World Partition OFPA 3-Way Merge + Prefab Overrides (S5), and BFS Asset Cooker Tree-Shaker (S6)!
    var bvh = bvh_gpu::BvhScene { .. };
    let _ = bvh_gpu::add_box(bvh, float3 { -4.0, -0.5, -4.0 }, float3 { 4.0, 0.0, 4.0 }, float3 { 0.7, 0.7, 0.7 }, 0.6, 0.0, 0.0);
    let _ = bvh_gpu::add_box(bvh, float3 { -1.0,  0.0, -2.0 }, float3 { 1.0, 2.0, 0.0 }, float3 { 0.9, 0.2, 0.2 }, 0.3, 0.8, 0.0);
    let _ = bvh_gpu::add_box(bvh, float3 {  2.0,  0.0, -2.0 }, float3 { 3.5, 1.5, -0.5 }, float3 { 0.2, 0.9, 0.3 }, 0.4, 0.1, 0.0);
    let bvh_nodes = bvh_gpu::build_bvh(bvh);
    assert(bvh_nodes >= 5 && bvh.leaf_count >= 3 && bvh.max_depth < bvh_gpu::MAX_BVH_STACK);
    let rhit, rt_d, rtri = bvh_gpu::cpu_raycast(bvh, float3 { 0.0, 1.0, 4.0 }, float3 { 0.0, 0.0, -1.0 });
    assert(rhit && abs(rt_d - 4.0) < 0.05 && bvh_gpu::valid_bvh_tri_idx(rtri, bvh.tris.len));
    let rmiss, _, _ = bvh_gpu::cpu_raycast(bvh, float3 { 0.0, 1.0, 4.0 }, float3 { 0.0, 1.0, 0.0 });
    assert(!rmiss && bvh_gpu::clamp_pt_bounces(99) == bvh_gpu::MAX_PT_BOUNCES && bvh_gpu::valid_pt_spp(16));

    // S4: 3D Acoustic Ray-Tracing (enclosed concrete room vs occluded wall)
    var room_boxes: audio_acoustics::AcousticBox[>..] = [];
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -6.0, -1.0, -6.0 }, bmax: float3 {  6.0,  0.0,  6.0 }, absorption: 0.08 }); // floor
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -6.0,  4.0, -6.0 }, bmax: float3 {  6.0,  5.0,  6.0 }, absorption: 0.10 }); // ceiling
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -7.0,  0.0, -6.0 }, bmax: float3 { -6.0,  4.0,  6.0 }, absorption: 0.12 }); // -X wall
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 {  6.0,  0.0, -6.0 }, bmax: float3 {  7.0,  4.0,  6.0 }, absorption: 0.12 }); // +X wall
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -6.0,  0.0, -7.0 }, bmax: float3 {  6.0,  4.0, -6.0 }, absorption: 0.12 }); // -Z wall
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -6.0,  0.0,  6.0 }, bmax: float3 {  6.0,  4.0,  7.0 }, absorption: 0.12 }); // +Z wall
    room_boxes.push(audio_acoustics::AcousticBox { bmin: float3 { -0.2,  0.0, -1.5 }, bmax: float3 {  0.2,  3.5,  1.5 }, absorption: 0.35 }); // interior partition wall
    let ac_open = audio_acoustics::trace_acoustics(room_boxes[..], float3 { -2.0, 1.5, 0.0 }, float3 { -4.0, 1.5, 0.0 });
    let ac_occ  = audio_acoustics::trace_acoustics(room_boxes[..], float3 { -2.0, 1.5, 0.0 }, float3 {  3.0, 1.5, 0.0 });
    assert(ac_open.hit_rays >= 20 && ac_open.enclosure_ratio >= 0.8 && ac_open.rt60_sec > 0.25 && ac_open.tap_count == 8);
    assert(ac_open.occluded_walls == 0 && ac_occ.occluded_walls == 1 && ac_occ.lpf_cutoff_hz < ac_open.lpf_cutoff_hz);
    assert(ac_occ.direct_gain < ac_open.direct_gain);

    // S5: World Partition OFPA Sharding, 3-Way Concurrent Merge & Prefab Variant Override
    var shard_path: u8[>..] = [];
    world_ofpa::actor_shard_key(0x123456789ABCDEF0, shard_path);
    assert(shard_path.len == 49);
    let a_base = world_ofpa::OfpaActor { guid: 1001, pos: float3 { 0.0, 0.0, 0.0 }, mat_id: 2, data_layer: 0, .. };
    var a_ours = a_base; a_ours.pos = float3 { 5.0, 1.0, -2.0 };
    var a_theirs = a_base; a_theirs.mat_id = 9; a_theirs.data_layer = 2;
    let m_clean = world_ofpa::merge_actor_3way(a_base, a_ours, a_theirs);
    assert(m_clean.clean && m_clean.conflict_mask == 0 && abs(m_clean.merged.pos.x - 5.0) < 0.001 && m_clean.merged.mat_id == 9 && m_clean.merged.data_layer == 2);
    var a_theirs_bad = a_theirs; a_theirs_bad.pos = float3 { -8.0, 0.0, 0.0 };
    let m_conf = world_ofpa::merge_actor_3way(a_base, a_ours, a_theirs_bad);
    assert(!m_conf.clean && (m_conf.conflict_mask & world_ofpa::OFPA_FIELD_POS) != 0);
    let ov = world_ofpa::PrefabOverride { actor_guid: 1001, field_mask: world_ofpa::OFPA_FIELD_SCALE | world_ofpa::OFPA_FIELD_MAT, scale: float3 { 2.0, 2.0, 2.0 }, mat_id: 133, .. };
    let a_ov = world_ofpa::apply_prefab_override(m_clean.merged, ov);
    assert(abs(a_ov.scale.x - 2.0) < 0.001 && a_ov.mat_id == 133 && abs(a_ov.pos.x - 5.0) < 0.001);

    // S6: Asset Dependency Graph BFS Tree-Shaker + Fail-Closed Missing Dependency Check
    var cg = asset_cooker::CookGraph { .. };
    let idx_scene = asset_cooker::add_asset(cg, 1, asset_cooker::ASSET_SCENE, 4096, true, true);
    let idx_mesh  = asset_cooker::add_asset(cg, 2, asset_cooker::ASSET_MESH,  32768, true, false);
    let idx_mat   = asset_cooker::add_asset(cg, 3, asset_cooker::ASSET_MAT,   2048, true, false);
    let idx_tex   = asset_cooker::add_asset(cg, 4, asset_cooker::ASSET_TEX,   65536, true, false);
    let _idx_orp1 = asset_cooker::add_asset(cg, 5, asset_cooker::ASSET_TEX,   131072, true, false); // orphan!
    let _idx_orp2 = asset_cooker::add_asset(cg, 6, asset_cooker::ASSET_AUDIO, 50000, true, false);  // orphan!
    assert(asset_cooker::add_dep(cg, idx_scene, idx_mesh));
    assert(asset_cooker::add_dep(cg, idx_mesh,  idx_mat));
    assert(asset_cooker::add_dep(cg, idx_mat,   idx_tex));
    var cooked_ids: i64[>..] = [];
    let crep = asset_cooker::collect_cooked_indices(cg, cooked_ids);
    assert(crep.ok && crep.reachable_count == 4 && crep.pruned_count == 2 && crep.missing_count == 0 && crep.saved_bytes == 181072 && cooked_ids.len == 4);
    cg.assets[idx_tex].exists = false; // broken texture reference -> MUST fail closed!
    let crep_bad = asset_cooker::collect_cooked_indices(cg, cooked_ids);
    assert(!crep_bad.ok && crep_bad.missing_count == 1 && cooked_ids.len == 0);

    // Incremental cook delta: changing one material dirties its material,
    // direct mesh consumer and scene parent through the reverse closure.
    assert(asset_cooker::set_source_digest(cg, idx_scene, 101));
    assert(asset_cooker::set_source_digest(cg, idx_mesh, 202));
    assert(asset_cooker::set_source_digest(cg, idx_mat, 303));
    assert(asset_cooker::set_source_digest(cg, idx_tex, 404));
    assert(asset_cooker::set_source_digest(cg, 4, 505));
    assert(asset_cooker::set_source_digest(cg, 5, 606));
    var previous_cg = asset_cooker::CookGraph { .. };
    assert(asset_cooker::copy_graph(cg, previous_cg));
    assert(asset_cooker::set_source_digest(cg, idx_mat, 999));
    let delta = asset_cooker::compute_dirty_closure(cg, previous_cg, true);
    assert(delta.valid && delta.dirty_count == 3 && delta.cache_hit_count == 3);
    assert(delta.dirty[idx_scene] && delta.dirty[idx_mesh] && delta.dirty[idx_mat] &&
           !delta.dirty[idx_tex]);
    var cold_graph = asset_cooker::CookGraph { .. };
    let cold = asset_cooker::compute_dirty_closure(cg, cold_graph, false);
    assert(cold.valid && cold.cold_start && cold.dirty_count == 6 && cold.cache_hit_count == 0);
}

// Keep the two suites in disjoint stack lifetimes. One combined K function
// reserves more data regions than the Linux Knix guest can map.
fn ue5_parity_later_waves() {
    // Wave 9 Domain Checks: Two-Level TLAS/BLAS (T1), CameraShake (T2), Smart Objects & ZoneGraph (T3),
    // Gerstner Water Buoyancy (T4), 3D Catmull-Rom Spline Mesh (T5), Replay Killcam & PSO Cache (T6)!
    var unit_blas = bvh_gpu::BvhScene { .. };
    let _ = bvh_gpu::add_box(unit_blas, float3 { -0.5, -0.5, -0.5 }, float3 { 0.5, 0.5, 0.5 }, float3 { 1.0, 1.0, 1.0 }, 0.4, 0.0, 0.0);
    var ts = bvh_gpu::TlasScene { .. };
    let bid0 = bvh_gpu::tlas_register_blas(ts, unit_blas);
    assert(bid0 == 0 && ts.tris.len == 12);
    let ti0 = bvh_gpu::tlas_add_instance(ts, bid0, float3 { -3.0, 0.0, 0.0 }, float3 { 2.0, 2.0, 2.0 }, float3 { 0.9, 0.2, 0.2 });
    let ti1 = bvh_gpu::tlas_add_instance(ts, bid0, float3 {  0.0, 0.0, 0.0 }, float3 { 1.5, 1.5, 1.5 }, float3 { 0.9, 0.8, 0.2 }, 0.9);
    let ti2 = bvh_gpu::tlas_add_instance(ts, bid0, float3 {  3.0, 0.0, 0.0 }, float3 { 2.0, 2.0, 2.0 }, float3 { 0.2, 0.8, 0.9 });
    assert(ti0 == 0 && ti1 == 1 && ti2 == 2 && ts.instances.len == 3 && ts.tris.len == 12); // 3 instances sharing 1 BLAS!
    let th1, td1, tinst1, _ = bvh_gpu::cpu_raycast_tlas(ts, float3 { 0.0, 0.0, 5.0 }, float3 { 0.0, 0.0, -1.0 });
    assert(th1 && tinst1 == 1 && abs(td1 - 4.25) < 0.05);
    let th2, _, tinst2, _ = bvh_gpu::cpu_raycast_tlas(ts, float3 { 3.0, 0.0, 5.0 }, float3 { 0.0, 0.0, -1.0 });
    assert(th2 && tinst2 == 2);

    // T2: 6-DoF Trauma-Squared CameraShake
    var csh = camera_rig::CameraShake { .. };
    camera_rig::add_trauma(csh, 0.85);
    let sh0 = camera_rig::step_camera_shake(csh, 0.016);
    assert(sh0.intensity > 0.7 && length(sh0.pos_offset) > 0.01 && length(sh0.rot_deg) > 0.1);
    for _ in 60 { let _ = camera_rig::step_camera_shake(csh, 0.016); }
    assert(csh.trauma <= 0.001);

    // T3: AI Smart Objects (Atomic Mutual Exclusion + Lease Expiry) & ZoneGraph Multi-Lane
    var soreg = smart_object::Registry { .. };
    let sl0 = smart_object::register_slot(soreg, 10, float3 { 4.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 0x1); // Cover
    let sl1 = smart_object::register_slot(soreg, 11, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 0x2); // Bench
    assert(sl0 == 0 && sl1 == 1 && smart_object::find_best_slot(soreg, float3 { 0.0, 0.0, 0.0 }, 0x1) == sl0);
    assert(smart_object::claim_slot(soreg, sl0, 101, 2.0));
    assert(!smart_object::claim_slot(soreg, sl0, 202, 2.0)); // strict mutual exclusion!
    assert(smart_object::occupy_slot(soreg, sl0, 101) && smart_object::release_slot(soreg, sl0, 101));
    assert(smart_object::claim_slot(soreg, sl0, 202, 0.5) && smart_object::tick_leases(soreg, 0.6) == 1);
    assert(soreg.slots[sl0].state == smart_object::SLOT_FREE);
    var zg = smart_object::ZoneGraph { .. };
    let l0_pts: float3[3] = [float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -10.0 }, float3 { 5.0, 0.0, -20.0 }];
    let l1_pts: float3[3] = [float3 { 3.0, 0.0, 0.0 }, float3 { 3.0, 0.0, -10.0 }, float3 { 8.0, 0.0, -20.0 }];
    let zl0 = smart_object::add_lane(zg, l0_pts[..], 3.0, 8.0, -1, 1);
    let zl1 = smart_object::add_lane(zg, l1_pts[..], 3.0, 8.0, 0, -1);
    assert(zl0 == 0 && zl1 == 1 && smart_object::can_switch_lane(zg, 0, 1));
    let zp, zd = smart_object::sample_lane_pos_dir(zg, 0, 0.5);
    assert(abs(zp.z - (-10.0)) < 0.05 && length(zd) > 0.99);

    // T4: GPU-Matched 4-Wave Gerstner Water Buoyancy Physics
    let wh0, wn0 = water_buoyancy::sample_gerstner_height_normal(2.5, -3.5, 0.0, 1.25, 0.16);
    assert(abs(wh0) <= 0.20 && wn0.y > 0.85);
    let hull = water_buoyancy::default_hull_config(1.0, 1.8, 350.0);
    let b_sub = water_buoyancy::compute_buoyancy_accel(hull, float3 { 0.0, -0.5, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 0.0, 0.5, 0.14);
    let b_air = water_buoyancy::compute_buoyancy_accel(hull, float3 { 0.0,  3.0, 0.0 }, float3 { 0.0,  0.0, 0.0 }, 0.0, 0.5, 0.14);
    assert(b_sub.submerged_count == 4 && b_sub.linear_accel.y > 9.81 && b_air.submerged_count == 0);

    // T5: 3D Catmull-Rom Spline Mesh Deformer + Procedural Road Ribbon
    var sp3 = spline_mesh::Spline3D { .. };
    assert(spline_mesh::add_point(sp3, float3 { 0.0, 0.0, 0.0 }) && spline_mesh::add_point(sp3, float3 { 3.0, 0.5, -5.0 })
        && spline_mesh::add_point(sp3, float3 { -2.0, 1.0, -10.0 }) && spline_mesh::add_point(sp3, float3 { 2.0, 0.0, -15.0 }));
    assert(spline_mesh::approx_length(sp3, 32) > 15.0);
    var road_m = geometry::MeshData { .. };
    assert(spline_mesh::build_spline_road_ribbon(sp3, 16, 1.5, road_m) && road_m.verts.len == 34 && road_m.indices.len == 96);
    var bent_m = geometry::MeshData { .. };
    assert(spline_mesh::deform_mesh_along_spline(road_m, sp3, 0.1, 0.9, 1.0, 1.0, bent_m) && bent_m.verts.len == 34);

    // T6: DemoNetDriver Replay Stream / Slow-Mo Killcam + PSO Pre-Warming Cache Manifest
    var rstr = replay_stream::Stream { .. };
    var af0: replay_stream::ActorFrame[2] = [
        replay_stream::ActorFrame { pos: float3 { 0.0, 0.0, 0.0 }, hp: 100, active: true, .. },
        replay_stream::ActorFrame { pos: float3 { 5.0, 0.0, 0.0 }, hp: 100, active: true, .. },
    ];
    assert(replay_stream::record_keyframe(rstr, 0, af0[..]));
    assert(replay_stream::record_delta(rstr, 500,  0, float3 { 2.0, 0.0, 0.0 }, 0.5, -25));
    assert(replay_stream::record_delta(rstr, 1000, 0, float3 { 4.0, 0.0, 0.0 }, 1.0, -35));
    let sc_mid = replay_stream::seek_time_ms(rstr, 750);
    assert(sc_mid.valid && sc_mid.applied_events == 1 && sc_mid.actors[0].hp == 75 && abs(sc_mid.actors[0].pos.x - 2.0) < 0.01);
    let sc_kc = replay_stream::step_killcam(rstr, 1200, 25); // 1200ms * 0.25x = +300ms -> t=1050ms!
    assert(sc_kc.valid && sc_kc.actors[0].hp == 40 && abs(sc_kc.actors[0].pos.x - 4.0) < 0.01);
    var psoc = pso_cache::Cache { .. };
    let pk1 = pso_cache::PsoKey { vs_hash: 0xAA11, fs_hash: 0xBB22, blend_mode: pso_cache::BLEND_OPAQUE, mrt_mask: 15, .. };
    let pk2 = pso_cache::PsoKey { vs_hash: 0xCC33, fs_hash: 0xDD44, blend_mode: pso_cache::BLEND_ADD, mrt_mask: 1, .. };
    let _, h1 = pso_cache::record_or_hit(psoc, pk1);
    let _, h2 = pso_cache::record_or_hit(psoc, pk2);
    let _, h3 = pso_cache::record_or_hit(psoc, pk1);
    assert(!h1 && !h2 && h3 && pso_cache::pso_hit_rate_pct(psoc.hits, psoc.hits + psoc.misses) == 33);
    var pso_bin: u8[>..] = [];
    assert(pso_cache::serialize_manifest(psoc, pso_bin));
    var psoc_re = pso_cache::Cache { .. };
    assert(pso_cache::deserialize_manifest(pso_bin[..], psoc_re) && psoc_re.count == 2 && psoc_re.entries[1].vs_hash == 0xCC33);

    // Wave 10 Domain Checks: 3x4 Affine Rotated TLAS & Octahedral Impostor (U1), Visual Node-Graph UI (U2),
    // OpenUSD .usda Round-Trip (U3), 3D SH9 Volumetric Lightmap (U4), Tearable Self-Colliding Cloth (U5), GAS Abilities (U6)!
    var ts_rot = bvh_gpu::TlasScene { .. };
    let b_rot = bvh_gpu::tlas_register_blas(ts_rot, unit_blas);
    let _ = bvh_gpu::tlas_add_instance(ts_rot, b_rot, float3 { 0.0, 0.0, 0.0 }, float3 { 2.0, 2.0, 2.0 },
                                       float3 { 0.9, 0.7, 0.2 }, 0.8, 0.0, float3 { 0.0, 45.0, 0.0 });
    let rh_rot, rd_rot, ri_rot, _ = bvh_gpu::cpu_raycast_tlas(ts_rot, float3 { 0.0, 0.0, 5.0 }, float3 { 0.0, 0.0, -1.0 });
    // 2x2x2 cube rotated 45 deg around Y has front corner at z = +sqrt(2) = +1.4142 -> dist = 5.0 - 1.4142 = 3.5858!
    assert(rh_rot && ri_rot == 0 && abs(rd_rot - 3.5858) < 0.05);
    let oct_uv = bvh_gpu::oct_encode(normalize(float3 { 0.3, 0.8, -0.5 }));
    let oct_d  = bvh_gpu::oct_decode(oct_uv);
    assert(dot(oct_d, normalize(float3 { 0.3, 0.8, -0.5 })) > 0.999);
    let ocx, ocy = bvh_gpu::oct_atlas_cell(oct_d, 8);
    assert(bvh_gpu::valid_oct_cell(ocx, 8) && bvh_gpu::valid_oct_cell(ocy, 8));

    // U2: Visual Node-Graph Editor Canvas (drag, pin hit-test, Bezier, DAG cycle rejection, live MaterialGraph compile!)
    var ng_cv = node_graph_ui::Canvas { .. };
    let gn0 = node_graph_ui::add_node(ng_cv, material_graph::OP_CONST_VEC3, 40.0, 60.0, 0.1, 0.85, 0.95, 0, 1);
    let gn1 = node_graph_ui::add_node(ng_cv, material_graph::OP_OUT_ALBEDO, 260.0, 60.0, 0.0, 0.0, 0.0, 1, 0);
    assert(gn0 == 0 && gn1 == 1 && node_graph_ui::move_node(ng_cv, gn1, 20.0, 10.0));
    let pin_out = node_graph_ui::pin_screen_pos(ng_cv, gn0, 0, true);
    let hn, hp = node_graph_ui::hit_test_pin(ng_cv, pin_out, true, 8.0);
    assert(hn == gn0 && hp == 0);
    assert(node_graph_ui::connect_wire(ng_cv, gn0, 0, gn1, 0));
    assert(!node_graph_ui::connect_wire(ng_cv, gn1, 0, gn0, 0)); // cycle strictly rejected!
    let bz_mid = node_graph_ui::eval_bezier_wire(pin_out, node_graph_ui::pin_screen_pos(ng_cv, gn1, 0, false), 0.5);
    assert(bz_mid.x > pin_out.x);
    var ng_mg = material_graph::Graph { .. };
    var ng_prog = material_graph::CompiledProgram { .. };
    assert(node_graph_ui::compile_canvas_to_material_graph(ng_cv, ng_mg) && material_graph::compile(ng_mg, ng_prog));

    // U3: OpenUSD (`.usda`) Export -> Parse Round-Trip + Corrupt Reject
    var ust = usd_ascii::UsdStage { .. };
    let _ = usd_ascii::add_prim(ust, "HeroCube", usd_ascii::USD_CUBE, float3 { 1.5, 2.0, -3.5 }, float3 { 0.0, 45.0, 0.0 }, float3 { 2.0, 2.0, 2.0 });
    let _ = usd_ascii::add_prim(ust, "Orb", usd_ascii::USD_SPHERE, float3 { -2.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
    var usda_buf: u8[>..] = [];
    assert(usd_ascii::export_stage_usda(ust, usda_buf) == 2 && usda_buf.len > 120);
    var ust_re = usd_ascii::UsdStage { .. };
    assert(usd_ascii::parse_usda(usda_buf[..], ust_re) && ust_re.prim_count == 2);
    assert(abs(ust_re.prims[0].pos.x - 1.5) < 0.01 && abs(ust_re.prims[0].rot_deg.y - 45.0) < 0.01 && ust_re.prims[1].kind == usd_ascii::USD_SPHERE);
    assert(!usd_ascii::parse_usda("NOT_USD_HEADER {}", ust_re));
    assert(!usd_ascii::parse_usda("#usda 1.0\ndef Xform \"Bad\" {", ust_re)); // unbalanced braces rejected!

    // U4: 3D SH9 Volumetric Lightmap Probe Grid
    var sh_g = irradiance_probe::IrradianceGrid { .. };
    irradiance_probe::clear_grid(sh_g);
    for pi in irradiance_probe::MAX_PROBES {
        irradiance_probe::sh9_add_hemisphere_sky(sh_g.probes[pi], float3 { 0.4, 0.6, 1.0 }, float3 { 0.1, 0.1, 0.1 });
        irradiance_probe::sh9_add_directional(sh_g.probes[pi], float3 { 0.0, 1.0, 0.0 }, float3 { 3.0, 2.8, 2.4 });
    }
    let irr_up = irradiance_probe::sample_irradiance_grid(sh_g, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0,  1.0, 0.0 });
    let irr_dn = irradiance_probe::sample_irradiance_grid(sh_g, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 });
    assert(irr_up.x > irr_dn.x + 0.5 && irr_up.z > 0.5);

    // U5: Chaos Tearable Cloth & Particle Self-Collision
    var tear_s = verlet_sim::Solver { gravity: float3 { 0.0, -180.0, 0.0 }, self_collision_radius: 0.04, .. };
    let _ = verlet_sim::build_cloth(tear_s, float3 { 0.0, 4.0, 0.0 }, 4, 4, 0.25, true, 1.25);
    for _ in 10 { verlet_sim::step(tear_s, 0.02, 4, 0.0); }
    assert(tear_s.broken_count > 0);

    // U6: Full UE5 GAS Abilities (Cooldown / Cost / Blocked Tags / Periodic DOT)
    var gas = gas_abilities::AbilitySystem { hp: 100, max_hp: 100, resource: 100, max_resource: 100, .. };
    let ab0 = gas_abilities::grant_ability(gas, gas_abilities::AbilitySpec {
        ability_id: 1, blocked_tags: 0x4, grant_tags: 0x2, cost_resource: 40, cooldown_ms: 2000,
        effect_duration_ms: 1500, effect_period_ms: 500, effect_hp_delta: -10, ..
    });
    assert(ab0 == 0 && gas_abilities::try_activate(gas, ab0) && gas.resource == 60);
    assert(!gas_abilities::try_activate(gas, ab0)); // on cooldown!
    let fires = gas_abilities::tick_abilities(gas, 1500);
    assert(fires == 3 && gas.hp == 70 && (gas.active_tags & 0x2) == 0); // 3 periodic DOT ticks + expired!
    let _ = gas_abilities::tick_abilities(gas, 500); // cooldown finishes
    gas.base_tags = 0x4; // Silenced!
    assert(!gas_abilities::try_activate(gas, ab0));
    gas.base_tags = 0;
    assert(gas_abilities::try_activate(gas, ab0) && gas.resource == 20);
    let _ = gas_abilities::tick_abilities(gas, 2000);
    assert(!gas_abilities::try_activate(gas, ab0) && gas.resource == 20); // insufficient mana (20 < 40), never negative!

    // Wave 11 Domain Checks: 24h Time-of-Day Ephemeris (V1), Pose Warping & Foot Lock (V2), Biome Foliage (V3),
    // Narrative Dialogue & Quest DAG (V4), Atomic Inventory/Crafting (V5), Procedural FM/Granular Synth (V6)!
    var tod_clk = time_of_day::Clock { time_sec: 43200, latitude_deg: 38, time_scale: 100.0, .. }; // 12:00 Noon
    let sky_noon = time_of_day::eval_ephemeris(tod_clk);
    tod_clk.time_sec = 82800; // 23:00 Night
    let sky_night = time_of_day::eval_ephemeris(tod_clk);
    assert(sky_noon.phase == time_of_day::PHASE_DAY && sky_night.phase == time_of_day::PHASE_NIGHT);
    assert(sky_noon.sun_intensity > sky_night.sun_intensity + 0.5);
    tod_clk.time_sec = 86350;
    assert(time_of_day::advance_clock(tod_clk, 1.0) == 50); // wraps cleanly past midnight!

    // V2: Pose Warping & Reach-Bounded Foot Lock
    assert(abs(pose_warp::eval_stride_warp(6.0, 4.0) - 1.5) < 0.02);
    let pw_pelv, pw_lo, pw_hi = pose_warp::eval_orientation_warp(0.0, 40.0);
    assert(abs((pw_pelv + pw_lo + pw_hi) - 40.0) < 0.1);
    let sl_deg, pelv_drop = pose_warp::eval_slope_warp(normalize(float3 { 0.0, 0.85, 0.52 }), float3 { 0.0, 0.0, 1.0 });
    assert(sl_deg > 15.0 && pelv_drop > 0.05);
    var fl = pose_warp::FootLockState { .. };
    let _ = pose_warp::step_foot_lock(fl, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 0.9, 1.2, 0.1);
    assert(fl.locked);
    let _ = pose_warp::step_foot_lock(fl, float3 { 0.0, 1.0, 2.5 }, float3 { 0.0, 0.0, 2.5 }, 0.9, 1.2, 0.1); // hip moved > 1.2m -> auto-release!
    assert(!fl.locked);

    // V3: Multi-Species Biome Foliage Ecosystem
    var eco = biome_foliage::Ecosystem { .. };
    let _ = biome_foliage::add_species(eco, biome_foliage::SpeciesRule { species_id: 1, min_alt: 10.0, max_alt: 30.0, opt_moisture: 0.35, canopy_radius: 2.2, sapling_count: 2, .. });
    let _ = biome_foliage::add_species(eco, biome_foliage::SpeciesRule { species_id: 2, min_alt:  0.0, max_alt: 20.0, opt_moisture: 0.70, canopy_radius: 1.8, sapling_count: 2, .. });
    let bio_n = biome_foliage::populate_biome_patch(eco, float2 { -30.0, -30.0 }, float2 { 30.0, 30.0 }, 120, 4242);
    assert(bio_n >= 12);

    // V4: Branching Dialogue Tree & Prerequisite-Enforced Quest Objective DAG
    var nar = narrative_graph::NarrativeState { .. };
    let q0 = narrative_graph::add_quest_objective(nar, 100, -1, 1);
    let q1 = narrative_graph::add_quest_objective(nar, 101, q0, 1);
    assert(q0 == 0 && q1 == 1 && !narrative_graph::advance_objective(nar, q1)); // locked until q0 completes!
    let dn0 = narrative_graph::add_dialogue_node(nar, 1, 10);
    let dn1 = narrative_graph::add_dialogue_node(nar, 1, 11);
    assert(narrative_graph::add_choice(nar, dn0, narrative_graph::DialogueChoice { set_flags: 0x1, next_node: dn1, complete_obj: q0, .. }));
    assert(narrative_graph::start_dialogue(nar, dn0) && narrative_graph::select_choice(nar, 0));
    assert(nar.cur_dlg_node == dn1 && (nar.flags & 0x1) != 0 && nar.objs[q0].state == narrative_graph::OBJ_COMPLETED);
    assert(nar.objs[q1].state == narrative_graph::OBJ_ACTIVE && narrative_graph::advance_objective(nar, q1));
    assert(nar.objs[q1].state == narrative_graph::OBJ_COMPLETED && !narrative_graph::fail_objective(nar, q1)); // terminal monotonic!

    // V5: Stackable Inventory, Equipment Stats & Atomic Two-Phase Crafting
    var inv = inventory_craft::Inventory { .. };
    assert(inventory_craft::add_item(inv, 1, 3) && inventory_craft::add_item(inv, 2, 1)); // 3 Iron, 1 Wood
    let sword_rec = inventory_craft::CraftRecipe {
        in_item: [1, 2, 0], in_count: [2, 2, 0], out_item: 50, out_count: 1, out_max_stk: 1, out_atk: 35, out_def: 5,
    };
    assert(!inventory_craft::try_craft(inv, sword_rec)); // lacks 1 Wood -> MUST NOT consume Iron!
    assert(inventory_craft::count_item(inv, 1) == 3 && inventory_craft::count_item(inv, 2) == 1);
    assert(inventory_craft::add_item(inv, 2, 1) && inventory_craft::try_craft(inv, sword_rec));
    assert(inventory_craft::count_item(inv, 1) == 1 && inventory_craft::count_item(inv, 2) == 0 && inventory_craft::count_item(inv, 50) == 1);
    assert(inventory_craft::equip_from_slot(inv, 1, 0));
    let eq_atk, eq_def = inventory_craft::total_equip_stats(inv);
    assert(eq_atk == 35 && eq_def == 5 && inventory_craft::damage_equip_durability(inv, 0, 200) == 800);

    // V6: Procedural MetaSounds 2-Op FM + ADSR + Hann Granular PCM Audio Synthesizer
    var fm_v = audio_synth::SynthVoice { wave_kind: audio_synth::WAVE_FM_2OP, fm_index: 3.0, .. };
    audio_synth::note_on(fm_v, 330.0);
    var pcm_blk: f32[512] = [0.0; 512];
    let fm_pk, fm_rms = audio_synth::render_pcm_block(fm_v, 48000, pcm_blk[..]);
    assert(fm_pk > 0.1 && fm_pk <= 1.0 && fm_rms > 0.05);
    audio_synth::note_off(fm_v);
    for _ in 16 { let _, _ = audio_synth::render_pcm_block(fm_v, 48000, pcm_blk[..]); }
    assert(fm_v.stage == audio_synth::ADSR_IDLE);
    var gr_v = audio_synth::SynthVoice { wave_kind: audio_synth::WAVE_GRANULAR, grain_hz: 32.0, .. };
    audio_synth::note_on(gr_v, 180.0);
    let gr_pk, gr_rms = audio_synth::render_pcm_block(gr_v, 48000, pcm_blk[..]);
    assert(gr_pk > 0.05 && gr_pk <= 1.0 && gr_rms > 0.01);

    // Wave 12 Domain Checks: Layered AnimMontage (X2), XPBD Breakable Joints (X3), Net Lobby & Host Migration (X4),
    // AI Squad Tactics & Cover (X5), CurveTable / Vose Alias Loot / 3D Lightning Arc (X6)!
    var mtg = anim_montage::MontageInstance { .. };
    let ms0 = anim_montage::add_section(mtg.asset, 1, 0, 400, 1);
    let ms1 = anim_montage::add_section(mtg.asset, 2, 400, 800, -1);
    assert(ms0 == 0 && ms1 == 1);
    assert(anim_montage::add_notify(mtg.asset, 10, 200) == 0);
    assert(anim_montage::add_notify(mtg.asset, 20, 600) == 1);
    assert(anim_montage::play(mtg, 0));
    var mtg_ev: i64[>..] = [];
    assert(anim_montage::step_montage(mtg, 250, mtg_ev) == 1 && mtg_ev[0] == 10);
    assert(anim_montage::step_montage(mtg, 100, mtg_ev) == 0 && mtg.fired_total == 1); // no duplicate fire!
    let _ = anim_montage::step_montage(mtg, 100, mtg_ev); // hits 400ms -> jumps to section 1
    assert(mtg.cur_section == 1 && anim_montage::step_montage(mtg, 250, mtg_ev) == 1 && mtg_ev[0] == 20);
    let ub_mask = anim_montage::make_upper_body_mask(2);
    let base_p: float3[4] = [float3 { 1.0, 0.0, 0.0 }, float3 { 2.0, 0.0, 0.0 }, float3 { 3.0, 0.0, 0.0 }, float3 { 4.0, 0.0, 0.0 }];
    let over_p: float3[4] = [float3 { 9.0, 0.0, 0.0 }, float3 { 9.0, 0.0, 0.0 }, float3 { 10.0, 0.0, 0.0 }, float3 { 10.0, 0.0, 0.0 }];
    var out_p: float3[4] = [float3 { 0.0, 0.0, 0.0 }; 4];
    assert(anim_montage::blend_layered_pose(base_p[..], over_p[..], ub_mask, 1.0, out_p[..]) == 4);
    assert(abs(out_p[0].x - 1.0) < 0.01 && abs(out_p[3].x - 10.0) < 0.01);

    // X3: XPBD Breakable Mechanical Joints (Distance / Spring / HingeLimit)
    var xjs = xpbd_joints::JointSolver { gravity: float3 { 0.0, -140.0, 0.0 }, .. };
    let xb0 = xpbd_joints::add_body(xjs, float3 { 0.0, 5.0, 0.0 }, 0.0, true);
    let xb1 = xpbd_joints::add_body(xjs, float3 { 0.0, 4.0, 0.0 }, 8.0, false);
    let xj0 = xpbd_joints::add_joint(xjs, xpbd_joints::JOINT_DISTANCE, xb0, xb1, 0.0, 4.0, 90.0);
    assert(xj0 == 0);
    for _ in 6 { let _ = xpbd_joints::step_solver(xjs, 0.02, 4); }
    assert(xjs.joints[0].broken && xjs.broken_count == 1 && xpbd_joints::step_solver(xjs, 0.02, 4) == 0);
    var xjh = xpbd_joints::JointSolver { gravity: float3 { 0.0, -9.81, 0.0 }, .. };
    let ha = xpbd_joints::add_body(xjh, float3 { 0.0, 3.0, 0.0 }, 0.0, true);
    let hb = xpbd_joints::add_body(xjh, float3 { 0.0, 2.0, 0.0 }, 1.0, false);
    assert(xpbd_joints::add_joint(xjh, xpbd_joints::JOINT_HINGE_LIMIT, ha, hb, 0.0, 0.0, 45.0) == 0);
    let _ = xpbd_joints::step_solver(xjh, 0.016, 6);
    assert(!xjh.joints[0].broken && abs(length(xjh.bodies[hb].pos - xjh.bodies[ha].pos) - 1.0) < 0.05);

    // X4: Multiplayer Lobby, Team Balance & Deterministic Lowest-ID Host Migration
    var lb = net_lobby::Lobby { .. };
    assert(net_lobby::join_player(lb, 30) >= 0 && net_lobby::join_player(lb, 10) >= 0);
    assert(net_lobby::join_player(lb, 20) >= 0 && net_lobby::join_player(lb, 40) >= 0);
    assert(lb.host_id == 30 && net_lobby::count_hosts(lb) == 1);
    assert(net_lobby::leave_player(lb, 30)); // host drops -> deterministic lowest-ID (10) wins!
    assert(lb.host_id == 10 && lb.migrations == 1 && net_lobby::count_hosts(lb) == 1);
    assert(!net_lobby::start_match(lb, 10)); // not everyone ready yet!
    assert(net_lobby::set_ready(lb, 10, true) && net_lobby::set_ready(lb, 20, true) && net_lobby::set_ready(lb, 40, true));
    assert(!net_lobby::start_match(lb, 20)); // non-host rejected!
    assert(net_lobby::start_match(lb, 10) && lb.state == net_lobby::LOBBY_IN_GAME);

    // X5: AI Tactical Squad Formations, Cover Scoring & Flank Role Assignment
    var sq = squad_tactics::Squad { formation: squad_tactics::FORM_WEDGE, .. };
    for si in 4 { assert(squad_tactics::add_member(sq, 100 + si, float3 { si * 1.5, 0.0, 0.0 }) == si); }
    let f_w = squad_tactics::formation_slot_pos(squad_tactics::FORM_WEDGE, 2, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 2.5);
    let f_c = squad_tactics::formation_slot_pos(squad_tactics::FORM_COLUMN, 2, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, -1.0 }, 2.5);
    assert(abs(f_w.x) > 1.0 && abs(f_c.x) < 0.01 && f_c.z > 4.0);
    let good_c = squad_tactics::score_cover_point(squad_tactics::CoverPoint { pos: float3 { 0.0, 0.0, -4.0 }, normal: float3 { 0.0, 0.0, -1.0 }, height_m: 1.5, .. }, float3 { 0.0, 0.0, -20.0 }, float3 { 0.0, 0.0, 0.0 });
    let bad_c  = squad_tactics::score_cover_point(squad_tactics::CoverPoint { pos: float3 { 0.0, 0.0, -4.0 }, normal: float3 { 0.0, 0.0,  1.0 }, height_m: 1.5, .. }, float3 { 0.0, 0.0, -20.0 }, float3 { 0.0, 0.0, 0.0 });
    assert(good_c > 70 && bad_c == 0);
    assert(squad_tactics::assign_flank_orders(sq, float3 { 0.0, 0.0, -20.0 }, 8.0) == 4);
    assert(sq.members[0].role == squad_tactics::ROLE_POINTMAN && sq.members[2].role == squad_tactics::ROLE_FLANK_LEFT && sq.members[3].role == squad_tactics::ROLE_FLANK_RIGHT);

    // X6: CurveTable + O(1) Vose Alias Weighted Loot Table + 3D Lightning Arc Generator
    var ct = data_curves::CurveTable { mode: data_curves::CURVE_HERMITE, .. };
    assert(data_curves::curve_add_key(ct, 0.0, 0.0, 0.0) && data_curves::curve_add_key(ct, 1.0, 10.0, 0.0));
    assert(abs(data_curves::curve_eval(ct, 0.5) - 5.0) < 0.01);
    var at = data_curves::AliasTable { .. };
    let loot_ids: i64[3] = [100, 200, 300];
    let loot_w:   i64[3] = [80, 15, 5];
    assert(data_curves::build_alias_table(loot_ids[..], loot_w[..], at));
    var c100: i64 = 0; var c300: i64 = 0;
    for row in 20 {
        for col in 50 {
            let rf: f32 = row; let cf: f32 = col;
            let hit = data_curves::sample_alias_o1(at, (rf + 0.5) / 20.0, (cf + 0.5) / 50.0);
            if hit == 100 { c100 += 1; } else if hit == 300 { c300 += 1; }
        }
    }
    assert(c100 > 700 && c300 > 10 && c300 < 120);
    var arc_pts: float3[>..] = [];
    assert(data_curves::build_lightning_arc(float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 10.0, 0.0 }, 4, 1.2, 777, arc_pts) == 17);
    assert(length(arc_pts[0]) < 0.001 && length(arc_pts[16] - float3 { 0.0, 10.0, 0.0 }) < 0.001 && length(float3 { arc_pts[8].x, 0.0, arc_pts[8].z }) > 0.01);

    // Wave 13 Domain Checks: PostProcessVolume Blending (Y1), 3D Mesh Plane Slicing & Cap Triangulation (Y2),
    // Ballistics Ricochet/Penetration (Y3), Voice VAD/JitterBuffer/Proximity (Y4), Hot-Patch Atomic Rollback (Y5),
    // Achievements & InputBuffer/CoyoteTime (Y6)!
    var pvs = post_volume::VolumeStack { .. };
    let _ = post_volume::add_volume(pvs, post_volume::PostVolume {
        unbound: true, priority: 0,
        grade: post_volume::ColorGradeParams { enabled: true, temperature: -0.3, saturation: 0.9, contrast: 1.0, .. }, ..
    });
    let _ = post_volume::add_volume(pvs, post_volume::PostVolume {
        unbound: false, priority: 10, box_min: float3 { -4.0, -4.0, -4.0 }, box_max: float3 { 4.0, 4.0, 4.0 }, blend_radius: 4.0,
        grade: post_volume::ColorGradeParams { enabled: true, temperature: 0.7, saturation: 1.3, contrast: 1.35, gain_rgb: float3 { 1.15, 1.02, 0.9 }, .. }, ..
    });
    var cg_in = post_volume::ColorGradeParams { .. };
    var cg_out = post_volume::ColorGradeParams { .. };
    assert(post_volume::blend_volumes(pvs, float3 { 0.0, 0.0, 0.0 }, cg_in) == 2 && cg_in.temperature > 0.65 && cg_in.contrast > 1.3);
    assert(post_volume::blend_volumes(pvs, float3 { 20.0, 0.0, 0.0 }, cg_out) == 1 && cg_out.temperature < -0.25);

    // Y2: Procedural 3D Mesh Plane Slicing with Watertight Cap Triangulation
    var box_m = mesh_slice::SliceMesh { .. };
    var pos_m = mesh_slice::SliceMesh { .. };
    var neg_m = mesh_slice::SliceMesh { .. };
    mesh_slice::build_box_mesh(float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 }, box_m);
    assert(box_m.tris.len == 12);
    let sl_res = mesh_slice::slice_mesh_plane(box_m, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, true, pos_m, neg_m);
    assert(sl_res.pos_tris >= 14 && sl_res.neg_tris >= 14 && sl_res.cap_tris == 6 && sl_res.cut_edges == 8);

    // Y3: Ballistics Flight + Grazing Ricochet + Material Penetration + Stop
    var proj = ballistics::Projectile { pos: float3 { 0.0, 2.0, 0.0 }, vel: float3 { 0.0, -100.0, -600.0 }, max_bounces: 2, .. };
    let b_env = ballistics::BallisticEnv { wind: float3 { 5.0, 0.0, 0.0 }, .. };
    let v0_spd = length(proj.vel);
    ballistics::step_flight(proj, b_env, 0.01);
    assert(proj.alive && length(proj.vel) < v0_spd);
    let steel = ballistics::BallisticMaterial { mat_id: 1, ricochet_crit_deg: 25, ricochet_restit: 0.75, armor_resist_m: 1500.0 };
    let spd_pre = length(proj.vel);
    assert(ballistics::resolve_surface_impact(proj, float3 { 0.0, 0.0, -6.0 }, float3 { 0.0, 1.0, 0.0 }, steel, 0.2) == ballistics::IMPACT_RICOCHET);
    assert(proj.bounces == 1 && length(proj.vel) < spd_pre && proj.vel.y > 0.0);
    // Direct perpendicular impact through thin wood (0.1m * 1000 = 100 < pen_power ~ 450) -> PENETRATE!
    var p_pen = ballistics::Projectile { pos: float3 { 0.0, 1.5, 0.0 }, vel: float3 { 0.0, 0.0, -500.0 }, mass_kg: 0.01, .. };
    let wood = ballistics::BallisticMaterial { mat_id: 2, ricochet_crit_deg: 15, ricochet_restit: 0.5, armor_resist_m: 1000.0 };
    assert(ballistics::resolve_surface_impact(p_pen, float3 { 0.0, 1.5, -5.0 }, float3 { 0.0, 0.0, 1.0 }, wood, 0.1) == ballistics::IMPACT_PENETRATE);
    assert(p_pen.penetrations == 1 && length(p_pen.vel) < 500.0 && p_pen.pos.z < -5.05);
    // Thick bunker wall (2.0m * 1500 = 3000) -> STOP!
    assert(ballistics::resolve_surface_impact(p_pen, float3 { 0.0, 1.5, -10.0 }, float3 { 0.0, 0.0, 1.0 }, steel, 2.0) == ballistics::IMPACT_STOP && !p_pen.alive);

    // Y4: Voice Chat VAD (Holdover), Out-of-Order Jitter Buffer + PLC & 3D Proximity Routing
    var vad = voice_chat::VadState { rms_threshold: 0.05, holdover_ms: 100, .. };
    let loud_pcm: f32[4] = [0.2, -0.2, 0.2, -0.2];
    let quiet_pcm: f32[4] = [0.001, 0.0, -0.001, 0.0];
    assert(voice_chat::eval_vad(vad, loud_pcm[..], 20) && voice_chat::eval_vad(vad, quiet_pcm[..], 40)); // holdover keeps speaking!
    assert(!voice_chat::eval_vad(vad, quiet_pcm[..], 80)); // holdover expires cleanly!
    var jb = voice_chat::JitterBuffer { .. };
    assert(voice_chat::jitter_push(jb, 2, 0.8) && voice_chat::jitter_push(jb, 0, 0.6)); // out-of-order!
    assert(!voice_chat::jitter_push(jb, 0, 0.6)); // duplicate rejected!
    var v_e: f32 = 0.0;
    assert(voice_chat::jitter_pop(jb, v_e) == voice_chat::POP_FRAME_OK && abs(v_e - 0.6) < 0.01);
    assert(voice_chat::jitter_pop(jb, v_e) == voice_chat::POP_PLC_CONCEAL && v_e > 0.3 && jb.plc_frames == 1); // missing seq 1 concealed!
    assert(voice_chat::jitter_pop(jb, v_e) == voice_chat::POP_FRAME_OK && abs(v_e - 0.8) < 0.01);
    assert(!voice_chat::jitter_push(jb, 1, 0.5) && jb.dropped_late == 1); // late packet rejected!
    let g_near = voice_chat::route_proximity_gain(float3 { 2.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 20.0, false, voice_chat::CHAN_PROXIMITY);
    let g_far  = voice_chat::route_proximity_gain(float3 { 25.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 20.0, false, voice_chat::CHAN_PROXIMITY);
    assert(g_near > 0.7 && g_far == 0.0 && voice_chat::route_proximity_gain(float3 { 99.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 20.0, true, voice_chat::CHAN_SQUAD) == 1.0);

    // Y5: Hot-Patch Chunk Manifest, Delta Diff, Digest Check & Fail-Closed Atomic Rollback
    let p_c1: u8[4] = [11, 22, 33, 44];
    let p_c2: u8[4] = [55, 66, 77, 88];
    let p_bad: u8[4] = [55, 66, 77, 99];
    var m_loc = patch_manifest::Manifest { build_version: 1, .. };
    var m_rem = patch_manifest::Manifest { build_version: 2, .. };
    let _ = patch_manifest::add_chunk(m_loc, 1, 1, 4, patch_manifest::fnv1a_64(p_c1[..]));
    let _ = patch_manifest::add_chunk(m_rem, 1, 1, 4, patch_manifest::fnv1a_64(p_c1[..])); // unchanged
    let _ = patch_manifest::add_chunk(m_rem, 2, 2, 4, patch_manifest::fnv1a_64(p_c2[..])); // new chunk!
    var ps = patch_manifest::PatchSession { .. };
    assert(patch_manifest::begin_patch(ps, m_loc, m_rem) == 1);
    assert(!patch_manifest::stage_chunk_verify(ps, m_rem, 2, p_bad[..])); // tampered digest detected!
    assert(!patch_manifest::commit_or_rollback(ps) && ps.active_version == 1 && ps.rollbacks == 1); // atomic rollback preserves LKG!
    assert(patch_manifest::begin_patch(ps, m_loc, m_rem) == 1 && patch_manifest::stage_chunk_verify(ps, m_rem, 2, p_c2[..]));
    assert(patch_manifest::commit_or_rollback(ps) && ps.active_version == 2 && ps.lkg_version == 2);

    // Y6: Achievement Tracker & Action Input Buffer + Coyote Time Jump Forgiveness
    var atr = gameplay_meta::AchievementTracker { .. };
    assert(gameplay_meta::register_achievement(atr, 1001, 0, 5) == 0);
    assert(gameplay_meta::register_achievement(atr, 1002, 1, 100) == 1);
    assert(gameplay_meta::add_stat(atr, 0, 3, 1000) == 0 && gameplay_meta::add_stat(atr, 0, 2, 2000) == 1);
    assert(atr.achs[0].unlocked && gameplay_meta::completion_pct(atr) == 50);
    var ib = gameplay_meta::ActionInputBuffer { coyote_max_ms: 120, .. };
    gameplay_meta::step_ground_state(ib, false, 80); // 80ms off ledge <= 120ms coyote window!
    assert(gameplay_meta::push_action(ib, 7, 2050));
    assert(gameplay_meta::try_coyote_jump(ib, 7, 2100, 100)); // coyote jump succeeds once!
    assert(!gameplay_meta::try_coyote_jump(ib, 7, 2110, 100)); // double jump strictly blocked!

    // Wave 14 AI-Native Unification & Hardening Checks: .kxworld IR v2 (Z1), AI Self-Diagnostics (Z2),
    // Deterministic Headless Playtest (Z3), Swept CCD Anti-Tunneling & FIR Convolution Reverb (Z5)!
    var w_v2 = world_ir::World { .. };
    let v2_json = "{\"title\":\"ai_v2\",\"cameras\":[{\"name\":\"main\",\"pos\":[0,2,6],\"target\":[0,1,0]}],\"time_of_day\":{\"enabled\":true,\"time_sec\":46800,\"cloud_cover\":0.6,\"cloud_shadow\":0.5},\"post_volumes\":[{\"unbound\":true,\"priority\":5,\"temperature\":0.4,\"contrast\":1.2,\"saturation\":1.1}],\"abilities\":[{\"id\":1,\"cost\":25,\"cooldown_ms\":500,\"duration_ms\":500,\"period_ms\":250,\"hp_delta\":-10}],\"quests\":[{\"id\":1,\"prereq\":-1,\"target\":1},{\"id\":2,\"prereq\":0,\"target\":1}],\"recipes\":[{\"in0\":1,\"cnt0\":2,\"in1\":2,\"cnt1\":1,\"out_item\":50,\"out_count\":1,\"out_atk\":20,\"out_def\":5}],\"squads\":[{\"formation\":0,\"spacing\":2.5,\"members\":4,\"origin\":[0,0,0]}]}";
    assert(world_ir::parse_world(v2_json, w_v2) && w_v2.time_of_day.enabled && w_v2.post_volumes.len == 1);
    assert(w_v2.abilities.len == 1 && w_v2.quests.len == 2 && w_v2.recipes.len == 1 && w_v2.squads.len == 1);

    // Z2: AI Self-Diagnostics (Clean World Pass + Cyclic Quest / Free Recipe / Unpayable GAS / Visual Dark & Bright Detection!)
    var d_ok = ai_diagnostics::DiagReport { .. };
    assert(ai_diagnostics::audit_world_full(w_v2, d_ok) == 0 && d_ok.passed);
    var d_json: u8[>..] = [];
    ai_diagnostics::report_to_json(d_ok, d_json);
    assert(d_json.len > 30);
    var w_bad = world_ir::World { .. };
    assert(world_ir::parse_world("{\"quests\":[{\"id\":1,\"prereq\":1},{\"id\":2,\"prereq\":0}],\"recipes\":[{\"out_item\":9}],\"abilities\":[{\"id\":1,\"cost\":500}]}", w_bad));
    var d_bad = ai_diagnostics::DiagReport { .. };
    assert(ai_diagnostics::audit_world_full(w_bad, d_bad) >= 3 && !d_bad.passed);
    var dark_px: u8[16] = [2, 2, 2, 255, 3, 3, 3, 255, 2, 2, 2, 255, 2, 2, 2, 255];
    var d_vis = ai_diagnostics::DiagReport { .. };
    assert(ai_diagnostics::audit_framebuffer_visual(dark_px[..], d_vis) >= 1 && d_vis.entries[0].code == ai_diagnostics::DIAG_TOO_DARK);

    // Z3: Deterministic Headless AI Playtest Harness (Exact same-seed hash reproducibility!)
    var pt1 = ai_playtest::PlaytestReport { .. };
    var pt2 = ai_playtest::PlaytestReport { .. };
    assert(ai_playtest::run_headless_playtest(w_v2, 64, ai_playtest::SCENARIO_DEFAULT, pt1));
    assert(ai_playtest::run_headless_playtest(w_v2, 64, ai_playtest::SCENARIO_DEFAULT, pt2));
    assert(pt1.passed && pt1.state_hash == pt2.state_hash && pt1.quests_completed == 2 && pt1.crafts_ok == 1 && pt1.squad_flanks == 4);
    var pt_json: u8[>..] = [];
    ai_playtest::playtest_to_json(pt1, pt_json);
    assert(pt_json.len > 40);

    // Z5a: Swept Continuous Collision Detection (500 m/s fast sphere NEVER tunnels through 0.05m thin wall!)
    var ccd_b = physics_ccd::CcdBody { pos: float3 { 0.0, 1.0, 0.0 }, vel: float3 { 0.0, 0.0, -500.0 }, radius: 0.25, restitution: 0.8, .. };
    assert(physics_ccd::advance_ccd_body(ccd_b, float3 { -5.0, 0.0, -2.05 }, float3 { 5.0, 5.0, -2.0 }, 0.016));
    assert(ccd_b.hits == 1 && ccd_b.pos.z >= -2.0 + 0.20 && ccd_b.vel.z > 300.0); // halted in front & bounced!

    // Z5b: Pure-K FIR Room Impulse Response Convolution Reverb DSP
    var ir_k = audio_convolve::IrKernel { .. };
    var cv_st = audio_convolve::ConvolveState { .. };
    audio_convolve::build_room_ir(ir_k, 32, 0.12, 6);
    var dry_imp: f32[32] = [0.0; 32];
    dry_imp[0] = 0.9;
    var wet_out: f32[32] = [0.0; 32];
    let cv_pk = audio_convolve::convolve_block(ir_k, cv_st, dry_imp[..], 0.8, wet_out[..]);
    assert(cv_pk > 0.1 && cv_pk <= 1.0 && abs(wet_out[6]) > 0.02); // early reflection tap audible!

    // Wave 15 Deep UE5.5 + AI-Native Checks: Heterogeneous Smoke/Fire Volume (AA1), MegaLights ReSTIR DI (AA2),
    // OpenUSD v2 UsdPreviewSurface + UsdSkel (AA3), IR v2 Full Round-Trip Serializer + Semantic Scene Diff (AA4),
    // 52-Channel FACS Facial Rig + Audio Lip-Sync + PhysAnim Blend (AA5)!
    var hv = het_volume::VoxelVolume { .. };
    assert(het_volume::inject_fire_emitter(hv, 3, 2, 3, 0.9, 2600.0) && het_volume::inject_fire_emitter(hv, 3, 3, 3, 0.85, 2400.0));
    let hv_d1 = het_volume::step_buoyancy_advect(hv, 0.05);
    assert(hv_d1 > 0.5 && hv.density[het_volume::voxel_linear_idx(3, 4, 3)] > 0.05); // smoke rose via buoyancy!
    let hv_tr, hv_rad = het_volume::march_ray_cpu(hv, float3 { -0.25, 1.25, 2.0 }, float3 { 0.0, 0.0, -1.0 }, 24);
    assert(hv_tr < 0.99 && hv_tr >= 0.0 && hv_rad.x > 0.0);

    // AA2: UE5.5 MegaLights / ReSTIR DI Reservoir Sampling over 512 Dynamic Lights + Temporal/Spatial Merge
    var rl_pool = restir_lights::LightPool { .. };
    for li in 512 {
        let ang: f32 = li;
        let _ = restir_lights::add_light(rl_pool, restir_lights::PointLight {
            pos: float3 { cos(ang * 0.5) * 4.5, 2.0, sin(ang * 0.5) * 4.5 }, intensity: 30.0, radius: 14.0, ..
        });
    }
    var r_a = restir_lights::Reservoir { .. };
    var r_b = restir_lights::Reservoir { .. };
    var r_sd: u32 = 9001;
    assert(restir_lights::sample_candidates_wrs(rl_pool, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 16, r_sd, r_a));
    assert(restir_lights::sample_candidates_wrs(rl_pool, float3 { 0.2, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 16, r_sd, r_b));
    assert(restir_lights::merge_reservoirs(rl_pool, r_a, r_b, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, r_sd));
    assert(r_a.selected >= 0 && r_a.m <= restir_lights::MAX_HIST_M && r_a.unbiased_w > 0.0);

    // AA3: OpenUSD Industrial v2 (`UsdPreviewSurface` PBR Materials + `UsdSkel` Joints Round-Trip)
    var ust2 = usd_ascii::UsdStage { .. };
    let um0 = usd_ascii::add_material(ust2, "GoldMetal", float3 { 0.95, 0.78, 0.32 }, 0.95, 0.18, float3 { 0.1, 0.05, 0.0 });
    let up0 = usd_ascii::add_prim(ust2, "HeroRig", usd_ascii::USD_CUBE, float3 { 1.0, 2.0, 3.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
    ust2.prims[up0].mat_idx = um0;
    let uj0 = usd_ascii::add_joint(ust2, "Root", -1, float3 { 0.0, 0.0, 0.0 });
    let uj1 = usd_ascii::add_joint(ust2, "Spine", uj0, float3 { 0.0, 0.5, 0.0 });
    assert(um0 == 0 && uj0 == 0 && uj1 == 1 && usd_ascii::add_joint(ust2, "BadCycle", 5, float3 { 0.0, 0.0, 0.0 }) == -1);
    var usda2: u8[>..] = [];
    assert(usd_ascii::export_stage_usda(ust2, usda2) == 1);
    var ust2_re = usd_ascii::UsdStage { .. };
    assert(usd_ascii::parse_usda(usda2[..], ust2_re) && ust2_re.mat_count == 1 && ust2_re.joint_count == 2);
    assert(abs(ust2_re.mats[0].metallic - 0.95) < 0.01 && ust2_re.prims[0].mat_idx == 0 && ust2_re.joints[1].parent_idx == 0);

    // AA4: `.kxworld` IR v2 Full Round-Trip Serializer + AI Semantic Scene Diff & Destructive Drop Guard
    var ser_v2: u8[>..] = [];
    world_ir::serialize_world_json(w_v2, ser_v2);
    var w_v2_re = world_ir::World { .. };
    assert(world_ir::parse_world(ser_v2[..], w_v2_re) && w_v2_re.time_of_day.enabled && w_v2_re.post_volumes.len == 1);
    assert(w_v2_re.abilities.len == 1 && w_v2_re.quests.len == 2 && w_v2_re.recipes.len == 1 && w_v2_re.squads.len == 1);
    var w_base = world_ir::World { .. };
    var w_mod  = world_ir::World { .. };
    assert(world_ir::parse_world("{\"nodes\":[{\"id\":\"a\",\"pos\":[0,0,0]},{\"id\":\"b\",\"pos\":[2,0,0]}]}", w_base));
    assert(world_ir::parse_world("{\"nodes\":[{\"id\":\"a\",\"pos\":[1,0,0]},{\"id\":\"c\",\"pos\":[4,0,0]}]}", w_mod));
    var sdiff = ai_scene_diff::SceneDiff { .. };
    assert(ai_scene_diff::diff_worlds(w_base, w_mod, sdiff) == 3 && sdiff.nodes_added == 1 && sdiff.nodes_removed == 1 && sdiff.nodes_moved == 1 && !sdiff.destructive_warn);
    var w_wiped = world_ir::World { .. };
    assert(world_ir::parse_world("{\"nodes\":[]}", w_wiped));
    assert(ai_scene_diff::diff_worlds(w_base, w_wiped, sdiff) == 2 && sdiff.destructive_warn); // >50% nodes dropped -> destructive warning!

    // AA5: 52-Channel FACS Facial Rig, Mutual Exclusion, Audio Lip-Sync & Physical Animation Softening
    var frig = facial_rig::FacialRigState { .. };
    frig.weights[facial_rig::CH_BLINK_L] = 0.8;
    facial_rig::apply_emotion_preset(frig, facial_rig::EMO_SURPRISED, 1.0);
    assert(frig.weights[facial_rig::CH_BLINK_L] + frig.weights[facial_rig::CH_EYE_WIDE_L] <= 1.001); // mutual exclusion holds!
    var loud_v: f32[8] = [0.3, 0.3, 0.25, 0.25, -0.3, -0.3, -0.25, -0.25];
    assert(facial_rig::drive_audio_lipsync(frig, loud_v[..], 1.0) == 1 && frig.weights[facial_rig::CH_JAW_OPEN] > 0.5);
    let pa_p = facial_rig::eval_phys_anim_blend(float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 1.0, 0.5);
    assert(abs(pa_p.y - 1.0) < 0.05);

    // Wave 16 Checks: Lumen 6-Face Surface Cards (AB1), Async Asset Residency Streamer (AB2),
    // Deformable TriMesh BVH Refit + Raycast (AB3), IMA-ADPCM 4:1 Audio Streamer (AB4), AI Director & Auto-Tuner (AB5)!
    var sc_set = surface_cards::MeshCardSet { .. };
    surface_cards::build_mesh_cards(sc_set, float3 { -2.0, 0.0, -2.0 }, float3 { 2.0, 4.0, 2.0 }, float3 { 0.8, 0.75, 0.7 });
    let sc_lit = surface_cards::inject_card_direct_light(sc_set, float3 { 0.3, 0.9, 0.2 }, float3 { 2.6, 2.4, 2.1 }, float3 { 0.2, 0.25, 0.35 });
    let sc_top = surface_cards::sample_surface_card(sc_set, float3 { 0.0, 3.9, 0.0 }, float3 { 0.0, 1.0, 0.0 });
    let sc_bot = surface_cards::sample_surface_card(sc_set, float3 { 0.0, 0.1, 0.0 }, float3 { 0.0, -1.0, 0.0 });
    assert(sc_lit >= 16 && sc_top.x > sc_bot.x && sc_bot.x >= 0.0);

    var apg = asset_stream::StreamPager { max_vram_kb: 512, max_io_kb: 512, .. };
    let ap0 = asset_stream::register_page(apg, 1, 256);
    let ap1 = asset_stream::register_page(apg, 2, 256);
    let ap2 = asset_stream::register_page(apg, 3, 256);
    assert(asset_stream::request_page(apg, ap0, 900, 1) && asset_stream::request_page(apg, ap1, 700, 2));
    assert(asset_stream::step_streaming(apg, 2) == 2 && apg.used_vram_kb == 512);
    assert(asset_stream::pin_page(apg, ap0) && asset_stream::request_page(apg, ap2, 950, 3));
    assert(asset_stream::step_streaming(apg, 3) == 1 && apg.used_vram_kb == 512 && apg.evictions == 1);
    assert(apg.pages[ap0].state == asset_stream::PAGE_RESIDENT && apg.pages[ap1].state == asset_stream::PAGE_UNLOADED && apg.pages[ap2].state == asset_stream::PAGE_RESIDENT);

    var tm_u = trimesh_bvh::TriMeshBvh { .. };
    assert(trimesh_bvh::build_grid_mesh(tm_u, 4, 4, 4.0, 4.0) > 0 && tm_u.tri_count == 32);
    let tm_h0, tm_t0, _ = trimesh_bvh::raycast_trimesh(tm_u, float3 { 0.1, 5.0, 0.1 }, float3 { 0.0, -1.0, 0.0 }, 20.0);
    assert(tm_h0 && abs((5.0 - tm_t0) - 0.0) < 0.05);
    for vi in tm_u.vert_count {
        let vp = tm_u.verts[vi];
        assert(trimesh_bvh::deform_vertex(tm_u, vi, float3 { vp.x, 1.75, vp.z }));
    }
    assert(tm_u.dirty && trimesh_bvh::refit_bvh(tm_u) == tm_u.node_count && !tm_u.dirty && tm_u.refits == 1);
    let tm_h1, tm_t1, _ = trimesh_bvh::raycast_trimesh(tm_u, float3 { 0.1, 5.0, 0.1 }, float3 { 0.0, -1.0, 0.0 }, 20.0);
    assert(tm_h1 && abs((5.0 - tm_t1) - 1.75) < 0.05);

    var ad_in: f32[128] = [0.0; 128];
    for si in 128 { let sf: f32 = si; ad_in[si] = sin(sf * 0.2) * 0.7; }
    var ad_es = audio_stream::AdpcmCodecState { .. };
    var ad_enc_b: u8[>..] = [];
    assert(audio_stream::adpcm_encode_block(ad_es, ad_in[..], ad_enc_b) == 64);
    var ad_ds = audio_stream::AdpcmCodecState { .. };
    var ad_dec_b: f32[128] = [0.0; 128];
    assert(audio_stream::adpcm_decode_block(ad_ds, ad_enc_b[..], ad_dec_b[..]) == 128);
    var ad_err: f32 = 0.0;
    for si in 128 { ad_err += abs(ad_in[si] - ad_dec_b[si]); }
    assert(ad_err / 128.0 < 0.08);
    var ar_u = audio_stream::AudioStreamRing { .. };
    assert(audio_stream::ring_push_pcm(ar_u, ad_dec_b[..]) == 128);
    var ar_out: f32[128] = [0.0; 128];
    assert(audio_stream::ring_pull_pcm(ar_u, ar_out[..]) == 128 && ar_u.underruns == 0);
    var ar_under: f32[32] = [1.0; 32];
    assert(audio_stream::ring_pull_pcm(ar_u, ar_under[..]) == 0 && ar_u.underruns == 1 && ar_under[0] == 0.0 && ar_u.count == 0);

    var dir_u = ai_director::DirectorState { .. };
    var saw_peak = false;
    var saw_relax = false;
    for _ in 12 {
        let _ = ai_director::step_pacing_director(dir_u, 18, 40);
        if dir_u.phase == ai_director::PHASE_PEAK { saw_peak = true; }
        if dir_u.phase == ai_director::PHASE_RELAX { saw_relax = true; }
    }
    assert(saw_peak && saw_relax);
    var tr_u = ai_director::TuneResult { .. };
    assert(ai_director::auto_tune_exposure_and_lod(12, 55, 20000, 16600, 16, tr_u));
    assert(tr_u.final_loss < tr_u.initial_loss && tr_u.ev_delta > 0.0 && tr_u.lod_error_px > 1.5);

    // Wave 17 Checks: Substrate Thin-Film/Layering (AC1), AnimDynamics RBAN Chain (AC2),
    // GameplayCueManager Ref-Count & Burst Throttling (AC3), HPA* Off-Mesh Nav (AC4), Movie Render Queue MRQ (AC5)!
    let s_top = substrate_slab::SlabSpec { base_rgb: float3 { 0.9, 0.92, 0.96 }, film_nm: 460, ior_milli: 1520, trans_milli: 800, .. };
    let s_bot = substrate_slab::SlabSpec { base_rgb: float3 { 0.2, 0.4, 0.85 }, .. };
    let s_rgb1, s_e1 = substrate_slab::eval_substrate_layered(s_top, s_bot, 0.85);
    let s_rgb2, s_e2 = substrate_slab::eval_substrate_layered(s_top, s_bot, 0.20);
    let ax_a, ay_a = substrate_slab::aniso_roughness_axes(400, 600);
    assert(s_e1 <= 1.001 && s_e2 <= 1.001 && ax_a > ay_a && length(s_rgb1 - s_rgb2) > 0.02);

    var dyn_ch = anim_dynamics::DynamicsChain { .. };
    assert(anim_dynamics::build_chain(dyn_ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 8, 0.2, 35, 920) == 8);
    assert(anim_dynamics::add_sphere_collider(dyn_ch, float3 { 0.0, 1.4, 0.0 }, 0.28) == 0);
    var tip_d = float3 { 0.0, 0.0, 0.0 };
    for _ in 12 { tip_d = anim_dynamics::step_chain(dyn_ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 0.016, float3 { 6.0, 0.0, 0.0 }, 2); }
    assert(tip_d.x > 0.02 && dyn_ch.col_pushes >= 1);
    let seg_d = length(dyn_ch.bones[1].pos - dyn_ch.bones[0].pos);
    assert(abs(seg_d - 0.2) < 0.01); // distance constraint preserved!

    var cm_u = gameplay_cues::CueManager { burst_budget: 2, max_dist_m: 40.0, .. };
    assert(gameplay_cues::register_cue(cm_u, 101, 50) == 0);
    assert(gameplay_cues::execute_burst_cue(cm_u, 101, float3 { 5.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 100) == gameplay_cues::CUE_EV_BURST);
    assert(gameplay_cues::execute_burst_cue(cm_u, 101, float3 { 5.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 120) == gameplay_cues::CUE_EV_NONE); // cooldown throttled!
    assert(gameplay_cues::execute_burst_cue(cm_u, 101, float3 { 90.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 200) == gameplay_cues::CUE_EV_NONE); // distance culled!
    assert(gameplay_cues::add_while_active_cue(cm_u, 101) == gameplay_cues::CUE_EV_ACTIVE);
    assert(gameplay_cues::add_while_active_cue(cm_u, 101) == gameplay_cues::CUE_EV_NONE);
    assert(gameplay_cues::remove_while_active_cue(cm_u, 101) == gameplay_cues::CUE_EV_NONE);
    assert(gameplay_cues::remove_while_active_cue(cm_u, 101) == gameplay_cues::CUE_EV_REMOVE);
    assert(cm_u.on_active_cnt == 1 && cm_u.on_remove_cnt == 1 && !cm_u.slots[0].active && cm_u.slots[0].ref_count == 0);

    var hg_u = nav_hpa::HpaGraph { .. };
    let hr0 = nav_hpa::add_region(hg_u, float3 { 0.0, 0.0, 0.0 }, 0);
    let hr1 = nav_hpa::add_region(hg_u, float3 { 10.0, 0.0, 0.0 }, 0);
    let hr2 = nav_hpa::add_region(hg_u, float3 { 20.0, 0.0, 0.0 }, 0);
    let _ = nav_hpa::add_link(hg_u, hr0, hr1, nav_hpa::LINK_WALK, 15, true);
    let _ = nav_hpa::add_link(hg_u, hr1, hr2, nav_hpa::LINK_WALK, 15, true);
    let hzl = nav_hpa::add_link(hg_u, hr0, hr2, nav_hpa::LINK_ZIPLINE, 7, false);
    var hp1 = nav_hpa::HpaPath { .. };
    assert(nav_hpa::find_hpa_path(hg_u, hr0, hr2, 31, hp1) && hp1.total_cost == 7 && hp1.used_offmesh == 1);
    assert(nav_hpa::set_link_enabled(hg_u, hzl, false));
    var hp2 = nav_hpa::HpaPath { .. };
    assert(nav_hpa::find_hpa_path(hg_u, hr0, hr2, 31, hp2) && hp2.total_cost == 30 && hp2.used_offmesh == 0 && hp2.len == 3);

    var mq_u = movie_queue::MovieQueue { .. };
    let mj0 = movie_queue::enqueue_job(mq_u, 7, 2, 2, 2, 15, 24);
    assert(mj0 == 0);
    // Warmup frames must never emit output frames!
    assert(!movie_queue::step_queue_subframe(mq_u) && !movie_queue::step_queue_subframe(mq_u) && mq_u.total_out == 0);
    // 2 frames x 2 temporal subsamples = 4 steps -> 2 emitted frames -> JOB_DONE!
    assert(!movie_queue::step_queue_subframe(mq_u) && movie_queue::step_queue_subframe(mq_u) && mq_u.total_out == 1);
    assert(!movie_queue::step_queue_subframe(mq_u) && movie_queue::step_queue_subframe(mq_u) && mq_u.total_out == 2);
    assert(mq_u.jobs[0].state == movie_queue::JOB_DONE);

    // Wave 18 Checks: Post Accessibility/CVD/WCAG (AD1), Control Rig VM (AD2), Debris Sleep Pool (AD3),
    // GAS Attribute Aggregator (AD4), Replication Graph Spatial/Dormant Scheduler (AD5)!
    let cvd_c = post_accessibility::eval_cvd_rgb(float3 { 0.9, 0.2, 0.1 }, post_accessibility::CVD_DEUTERANOPIA, 1.0);
    let wcag_hi = post_accessibility::eval_wcag_contrast_x10(float3 { 0.95, 0.95, 0.95 }, float3 { 0.05, 0.05, 0.05 });
    let wcag_lo = post_accessibility::eval_wcag_contrast_x10(float3 { 0.5, 0.5, 0.5 }, float3 { 0.45, 0.45, 0.45 });
    assert(abs(cvd_c.x - 0.6375) < 0.02 && post_accessibility::wcag_contrast_passes_aa(wcag_hi) && !post_accessibility::wcag_contrast_passes_aa(wcag_lo));

    var cr_u = control_rig::ControlRigVm { .. };
    let cb0 = control_rig::add_bone(cr_u, float3 { 0.0, -0.4, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 1.2);
    let cb1 = control_rig::add_bone(cr_u, float3 { 2.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 0.0);
    let cb2 = control_rig::add_bone(cr_u, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 0.0);
    let _ = control_rig::add_op(cr_u, control_rig::RigOp { op_kind: control_rig::RIG_OP_GROUND_CLAMP, target_bone: cb0, param0: 0.0, weight: 1.0, .. });
    let _ = control_rig::add_op(cr_u, control_rig::RigOp { op_kind: control_rig::RIG_OP_SPACE_SWITCH, target_bone: cb2, ref_bone: cb0, aux_bone: cb1, weight: 0.5, .. });
    let _ = control_rig::add_op(cr_u, control_rig::RigOp { op_kind: control_rig::RIG_OP_TWIST_DIST, target_bone: cb2, ref_bone: cb0, weight: 0.5, .. });
    let _ = control_rig::add_op(cr_u, control_rig::RigOp { op_kind: control_rig::RIG_OP_AIM, target_bone: cb2, vec_arg: float3 { 1.0, 0.5, 5.0 }, weight: 1.0, .. });
    assert(control_rig::evaluate_rig(cr_u) == 4 && abs(cr_u.bones[cb0].pos.y) < 0.001 && abs(cr_u.bones[cb2].pos.x - 1.0) < 0.01 && abs(cr_u.bones[cb2].twist_rad - 0.6) < 0.02);

    var dp_u = debris_sleep::DebrisPool { max_awake_budget: 3, sleep_thresh: 3, .. };
    for si in 5 {
        let sf: f32 = si;
        let _ = debris_sleep::spawn_debris(dp_u, float3 { sf * 0.4, 0.2, 0.0 }, float3 { 0.05, 0.0, 0.0 });
    }
    assert(dp_u.awake_count == 3);
    for _ in 6 { let _ = debris_sleep::step_debris_pool(dp_u, 0.016, 0.25); }
    assert(dp_u.sleep_count == 3 && dp_u.recycled_total == 2);
    let dw = debris_sleep::wake_in_blast_radius(dp_u, float3 { 1.0, 0.2, 0.0 }, 5.0, 4.0);
    assert(dw >= 1 && dp_u.awake_count <= 3);

    var agg_u = attr_aggregator::AttrAggregator { .. };
    let aid_u = attr_aggregator::define_attr(agg_u, 100000, 0, 500000);
    let _ = attr_aggregator::add_mod(agg_u, aid_u, 1, attr_aggregator::MOD_ADD, 20000, 0);
    let _ = attr_aggregator::add_mod(agg_u, aid_u, 1, attr_aggregator::MOD_MUL_MILLI, 250, 0);
    assert(attr_aggregator::evaluate_attr_milli(agg_u, aid_u) == 150000);
    let _ = attr_aggregator::add_mod(agg_u, aid_u, 2, attr_aggregator::MOD_OVERRIDE, 77000, 10);
    assert(attr_aggregator::evaluate_attr_milli(agg_u, aid_u) == 77000);
    assert(attr_aggregator::remove_mods_by_source(agg_u, 2) == 1 && attr_aggregator::evaluate_attr_milli(agg_u, aid_u) == 150000);
    assert(attr_aggregator::remove_mods_by_source(agg_u, 1) == 2 && attr_aggregator::evaluate_attr_milli(agg_u, aid_u) == 100000);

    var rg_u = rep_graph::RepGraph { .. };
    let _ = rep_graph::register_actor(rg_u, 10, float3 { 90.0, 0.0, 90.0 }, rep_graph::REP_ALWAYS, 100);
    let _ = rep_graph::register_actor(rg_u, 20, float3 { 5.0, 0.0, 5.0 }, rep_graph::REP_SPATIAL, 50);
    let _ = rep_graph::register_actor(rg_u, 30, float3 { 6.0, 0.0, 6.0 }, rep_graph::REP_DORMANT, 50);
    let _ = rep_graph::register_actor(rg_u, 40, float3 { 95.0, 0.0, 95.0 }, rep_graph::REP_SPATIAL, 50);
    var rg_out: i64[8] = [0; 8];
    let rg_n = rep_graph::gather_for_connection(rg_u, float3 { 0.0, 0.0, 0.0 }, 1, 4, rg_out[..]);
    assert(rg_n == 2 && rg_out[0] == 10 && rg_out[1] == 20); // Always + nearby Spatial; Dormant & far Spatial excluded!

    // Wave 19 Checks: Celestial Sky/Aurora (AE1), Geometry Script UV & Mesh QA (AE2),
    // Sidechain Ducking & Voice Steal (AE3), AssetRegistry Tag Index (AE4), Multi-Source Streaming Union (AE5)!
    var cs_night = celestial_sky::CelestialState { .. };
    var cs_day   = celestial_sky::CelestialState { .. };
    celestial_sky::eval_celestial_state(-18.0, 500, 8, cs_night);
    celestial_sky::eval_celestial_state(35.0, 500, 8, cs_day);
    assert(cs_night.aurora_milli > 500 && cs_night.star_vis_milli > 500 && cs_night.moon_lux > 0.25 && cs_day.aurora_milli == 0);

    var qm_u = mesh_uv_check::QaMesh { .. };
    mesh_uv_check::build_closed_box_qa(qm_u, float3 { 1.0, 1.0, 1.0 });
    assert(mesh_uv_check::auto_unwrap_box_uv_and_tangents(qm_u));
    var qr_ok = mesh_uv_check::MeshQaReport { .. };
    assert(mesh_uv_check::audit_mesh_topology(qm_u, qr_ok) && qr_ok.watertight && qr_ok.boundary_edges == 0 && qr_ok.non_manifold_edges == 0);
    qm_u.tri_count -= 1; // punch a hole -> non-watertight!
    var qr_bad = mesh_uv_check::MeshQaReport { .. };
    assert(!mesh_uv_check::audit_mesh_topology(qm_u, qr_bad) && !qr_bad.watertight && qr_bad.boundary_edges == 3);

    var dmx = audio_ducking::DuckingMixer { max_voices: 2, .. };
    assert(audio_ducking::play_voice_with_steal(dmx, 1, 20, 5.0) >= 0);
    assert(audio_ducking::play_voice_with_steal(dmx, 2, 40, 5.0) >= 0);
    assert(audio_ducking::play_voice_with_steal(dmx, 3, 10, 5.0) == -1 && dmx.rejected == 1); // lower prio rejected!
    assert(audio_ducking::play_voice_with_steal(dmx, 4, 90, 2.0) >= 0 && dmx.steals == 1 && dmx.active_voices == 2); // higher prio steals!
    let bgm1 = audio_ducking::step_sidechain_duck(dmx, true, 250, 100);
    let bgm2 = audio_ducking::step_sidechain_duck(dmx, true, 250, 100);
    let bgm3 = audio_ducking::step_sidechain_duck(dmx, false, 250, 100);
    assert(bgm1 == 750 && bgm2 == 500 && bgm3 == 600);

    var areg = asset_registry::AssetRegistry { .. };
    let a0 = asset_registry::register_asset(areg, 101, asset_registry::ASSET_MESH, 3, 2, 400, 1);
    let _  = asset_registry::register_asset(areg, 102, asset_registry::ASSET_MESH, 5, 2, 600, 1);
    let _  = asset_registry::register_asset(areg, 103, asset_registry::ASSET_TEX,  1, 2, 800, 0);
    assert(a0 == 0 && asset_registry::update_asset_tags(areg, a0, 3) && areg.items[a0].version == 2);
    var qids: i64[8] = [0; 8];
    assert(asset_registry::query_assets(areg, asset_registry::ASSET_MESH, 1, 4, qids[..]) == 1 && qids[0] == 101);
    assert(asset_registry::bundle_total_kb(areg, 2) == 1800);

    var sgr = stream_sources::SourceGrid { .. };
    let ss0 = stream_sources::add_source(sgr, float3 { 0.0, 0.0, 0.0 }, 20.0, 50.0);
    let ss1 = stream_sources::add_source(sgr, float3 { 100.0, 0.0, 0.0 }, 20.0, 50.0);
    let sc0 = stream_sources::add_cell(sgr, float3 { 5.0, 0.0, 0.0 });
    let sc1 = stream_sources::add_cell(sgr, float3 { 105.0, 0.0, 0.0 });
    let sc2 = stream_sources::add_cell(sgr, float3 { 40.0, 0.0, 0.0 });
    let sc3 = stream_sources::add_cell(sgr, float3 { 500.0, 0.0, 0.0 });
    assert(stream_sources::evaluate_streaming_union(sgr) == 3 && sgr.cells[sc0].state == stream_sources::CELL_FULL && sgr.cells[sc1].state == stream_sources::CELL_FULL && sgr.cells[sc2].state == stream_sources::CELL_HLOD && sgr.cells[sc3].state == stream_sources::CELL_UNLOADED);
    assert(stream_sources::set_source_enabled(sgr, ss1, false) && ss0 == 0);
    assert(stream_sources::evaluate_streaming_union(sgr) == 2 && sgr.cells[sc1].state == stream_sources::CELL_UNLOADED && sgr.cells[sc0].state == stream_sources::CELL_FULL);

    print("ok ue5-parity domain (NaniteDAG/QEM, PCG, BlueprintVM, PakStack, SaveGame, EnhancedInput, LocTable, ChromeTrace, TLAS3x4/Oct, NodeGraphUI, OpenUSDv2, SH9VolLightmap, TearCloth, GASAbilities, TimeOfDay, PoseWarp, BiomeFoliage, NarrativeDAG, AtomicCraft, FMSynth, AnimMontage, XpbdJoints, NetLobby, SquadTactics, CurveAliasArc, PostVolume, MeshSlice, Ballistics, VoiceJitter, PatchManifest, GameplayMeta, WorldIRv2, AiDiagnostics, AiPlaytest, SweptCCD, ConvReverb, HetVolume, ReSTIR512, SceneDiff, FacialFACS, SurfaceCards, AssetStream, TriMeshBVH, AdpcmStream, AiDirector, SubstrateSlab, AnimDynamics, GameplayCues, NavHPA, MovieQueue, PostAccess, ControlRig, DebrisSleep, AttrAgg, RepGraph, CelestialSky, MeshUvQA, AudioDuck, AssetReg, StreamSources, CineShake, SmartObj/ZoneGraph, WaterBuoyancy, SplineMesh, KillcamReplay, PsoCache, AcousticsRT60, OFPA3Way, AssetCooker, Groom, CDLOD, MassCrowd, StateTree, ChaosVeh/Field, LumenSDF, VSM, SVT, Iris, LagComp)");
}

fn audit_adversarial_regression_tests() {
    // 1. world_ir: escaped strings, bracket-in-string match_bracket safety, malformed vec arrays
    let raw_j = "{\"note\":\"brace { and [ inside \\\"quoted\\\" string\",\"obj\":{\"x\":1},\"p\":\"a\\\\b\\\"c\",\"bad\":[1,,,3],\"good\":[1.5,-2.5,3.5]}";
    let ob0, ob1 = world_ir::match_bracket(raw_j, 0, raw_j.len, '{', '}');
    assert(ob0 == 0 && ob1 == raw_j.len);
    let inner_k = world_ir::find_prop(raw_j, ob0, ob1, "obj");
    assert(inner_k >= 0);
    let io0, io1 = world_ir::match_bracket(raw_j, inner_k, ob1, '{', '}');
    assert(io0 == inner_k && io1 > io0);
    assert(abs(world_ir::prop_f32(raw_j, io0, io1, "x", 0.0) - 1.0) < 0.001);
    let pk = world_ir::find_prop(raw_j, ob0, ob1, "p");
    var unesc: u8[>..] = [];
    assert(pk >= 0 && world_ir::read_str_unescaped(raw_j, pk, ob1, unesc) && unesc == "a\\b\"c");
    let v_bad = world_ir::prop_vec3(raw_j, ob0, ob1, "bad", float3 { 9.0, 9.0, 9.0 });
    assert(abs(v_bad.x - 9.0) < 0.001 && abs(v_bad.z - 9.0) < 0.001);
    let v_good = world_ir::prop_vec3(raw_j, ob0, ob1, "good", float3 { 0.0, 0.0, 0.0 });
    assert(abs(v_good.x - 1.5) < 0.001 && abs(v_good.y + 2.5) < 0.001 && abs(v_good.z - 3.5) < 0.001);

    // 2. ktx2: full 12-byte Khronos magic & block-size mip validation
    var bc7_pay: u8[64] = [0xAA; 64]; // 8x8 BC7 = (8/4)*(8/4)*16 = 64 bytes
    var bad_ktx: u8[>..] = [];
    ktx2::encode_ktx2_mip0(145, 8, 8, bc7_pay[..], bad_ktx);
    let kh_ok = ktx2::parse_ktx2(bad_ktx[..]);
    assert(kh_ok.valid && kh_ok.format == ktx2::FMT_BC7 && kh_ok.mip_count == 1);
    // Corrupt byte 7 of magic (was previously unchecked!)
    var bad_magic: u8[>..] = [];
    bad_magic.append(bad_ktx[..]);
    bad_magic[7] = 0x00;
    assert(!ktx2::parse_ktx2(bad_magic[..]).valid);
    // Truncated 1-byte BC7 mip (smaller than expected BC7 8x8 = 64 bytes)
    var bad_mip: u8[>..] = [];
    ktx2::encode_ktx2_mip0(145, 8, 8, bc7_pay[..1], bad_mip);
    assert(!ktx2::parse_ktx2(bad_mip[..]).valid);

    // 3. usd_ascii: scientific notation, named material:binding roundtrip, identifier sanitization
    var ust_adv = usd_ascii::UsdStage { .. };
    let _ = usd_ascii::add_material(ust_adv, "Chrome\"Mat", float3 { 0.9, 0.85, 0.8 }, 0.15, 0.95);
    let m1 = usd_ascii::add_material(ust_adv, "PaintedRed", float3 { 0.8, 0.1, 0.1 }, 0.4, 0.0);
    assert(m1 == 1);
    let p_id = usd_ascii::add_prim(ust_adv, "Tiny\"Part", usd_ascii::USD_CUBE,
                                   float3 { 1.0e-05, -2.5e+02, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
    assert(p_id == 0);
    ust_adv.prims[p_id].mat_idx = m1;
    var usda_adv: u8[>..] = [];
    assert(usd_ascii::export_stage_usda(ust_adv, usda_adv) == 1);
    var ust_adv_re = usd_ascii::UsdStage { .. };
    assert(usd_ascii::parse_usda(usda_adv[..], ust_adv_re));
    assert(ust_adv_re.prim_count == 1 && ust_adv_re.mat_count == 2);
    assert(ust_adv_re.prims[0].mat_idx == 1);
    assert(abs(ust_adv_re.prims[0].pos.x - 1.0e-05) < 1.0e-06 && abs(ust_adv_re.prims[0].pos.y + 250.0) < 0.05);

    // 4. mesh_obj: scientific notation support & malformed vertex fail-closed
    var obj_ok = mesh_obj::MeshData { .. };
    assert(mesh_obj::parse_obj("v 1.5e-02 -2.5e+01 3.0e0\nv 1.0 0.0 0.0\nv 0.0 1.0 0.0\nf 1 2 3\n", obj_ok));
    assert(obj_ok.positions.len == 3 && abs(obj_ok.positions[0].x - 0.015) < 0.0001 && abs(obj_ok.positions[0].y + 25.0) < 0.01);
    var obj_bad = mesh_obj::MeshData { .. };
    assert(!mesh_obj::parse_obj("v 1.0 2.0\nf 1 1 1\n", obj_bad)); // malformed 2-component vertex fails closed

    // 5. model_pipe: scientific notation numeric literals
    var mp_sc = solid_model::PartScene { .. };
    var mp_er = model_pipe::EvalResult { .. };
    assert(model_pipe::eval_script("w = 1.5e+00\nh = 2.5e-01\nsci_box = box(w, h, 1.0e0)\n", "", mp_sc, mp_er));
    assert(mp_er.ok && mp_sc.parts.len == 1 && abs(mp_sc.parts[0].topo.volume - 0.375) < 0.01);

    // 6. net_bitstream: ZigZag UB-free edge cases (INT32_MIN/MAX) + NaN/Inf/inverted range rejection
    assert(net_bitstream::zigzag_decode(net_bitstream::zigzag_encode(0)) == 0);
    assert(net_bitstream::zigzag_decode(net_bitstream::zigzag_encode(-1)) == -1);
    assert(net_bitstream::zigzag_decode(net_bitstream::zigzag_encode(1)) == 1);
    assert(net_bitstream::zigzag_decode(net_bitstream::zigzag_encode(2147483647)) == 2147483647);
    assert(net_bitstream::zigzag_decode(net_bitstream::zigzag_encode(-2147483648)) == -2147483648);
    var bw_adv = net_bitstream::BitWriter { .. };
    let nan_v: f32 = 0.0 / 0.0;
    let inf_v: f32 = 1.0 / 0.0;
    assert(!net_bitstream::write_quantized_f32(bw_adv, nan_v, -10.0, 10.0, 12));
    assert(!net_bitstream::write_quantized_f32(bw_adv, inf_v, -10.0, 10.0, 12));
    assert(!net_bitstream::write_quantized_f32(bw_adv, 0.0, 10.0, 10.0, 12));
    assert(!net_bitstream::write_quantized_f32(bw_adv, 0.0, 10.0, -10.0, 12));

    // 7. pak_archive: duplicate entry rejection
    var pb_dup = pak_archive::Builder { .. };
    assert(pak_archive::builder_add(pb_dup, "asset/a.bin", "hello"));
    assert(!pak_archive::builder_add(pb_dup, "asset/a.bin", "overwrite"));

    // 8. save_game: non-finite & out-of-range position/score rejection
    var sv_out: u8[>..] = [];
    let sd_nan = save_game::SaveData { slot_id: 0, player_pos: float3 { nan_v, 0.0, 0.0 }, .. };
    assert(!save_game::encode_version(sd_nan, save_game::SAVE_VER_CUR, sv_out));
    let sd_far = save_game::SaveData { slot_id: 0, player_pos: float3 { 3000000.0, 0.0, 0.0 }, .. };
    assert(!save_game::encode_version(sd_far, save_game::SAVE_VER_CUR, sv_out));
    let sd_big_score = save_game::SaveData { slot_id: 0, score: 5000000000, .. };
    assert(!save_game::encode_version(sd_big_score, save_game::SAVE_VER_CUR, sv_out));

    print("ok audit-adversarial-regressions (world_ir, ktx2, usd_ascii, mesh_obj, model_pipe, net_bitstream, pak_archive, save_game)");
}

fn ue5_v2_domain_tests() {
    // 1. RDG: topological scheduling, dead-pass culling, interval-graph transient aliasing, cycle rejection
    var g = rdg_graph::RdgGraph { .. };
    let r_a = rdg_graph::add_resource(g, "a", 640, 360, 6, 3, 8, false);
    let r_b = rdg_graph::add_resource(g, "b", 640, 360, 6, 3, 8, false);
    let r_c = rdg_graph::add_resource(g, "c", 640, 360, 6, 3, 8, false);
    let r_dead = rdg_graph::add_resource(g, "dead", 640, 360, 6, 3, 8, false);
    let r_out = rdg_graph::add_resource(g, "out", 640, 360, 1, 3, 4, true);
    let p0 = rdg_graph::add_pass(g, "p0"); let _ = rdg_graph::pass_write(g, p0, r_a);
    let p1 = rdg_graph::add_pass(g, "p1"); let _ = rdg_graph::pass_read(g, p1, r_a); let _ = rdg_graph::pass_write(g, p1, r_b);
    let p2 = rdg_graph::add_pass(g, "p2"); let _ = rdg_graph::pass_read(g, p2, r_b); let _ = rdg_graph::pass_write(g, p2, r_c);
    let p_dead = rdg_graph::add_pass(g, "dead"); let _ = rdg_graph::pass_read(g, p_dead, r_b); let _ = rdg_graph::pass_write(g, p_dead, r_dead);
    let p3 = rdg_graph::add_pass(g, "out"); let _ = rdg_graph::pass_read(g, p3, r_c); let _ = rdg_graph::pass_write(g, p3, r_out);
    var sc = rdg_graph::RdgSchedule { .. };
    assert(rdg_graph::compile(g, r_out, rdg_graph::QUALITY_ALL, sc));
    assert(sc.culled_passes == 1 && sc.aliased_count >= 1 && rdg_graph::verify_no_aliasing_conflicts(sc, g.resources.len));
    assert(sc.bytes_physical < sc.bytes_logical);

    // 2. Nanite Stream: `.kxnanite` 16-bit pos + 8-bit oct normal round-trip + pinned root fallback
    var npg = nanite_stream::QuantizedClusterPage {
        page_id: 3, lod_level: 1,
        aabb_min: float3 { -2.0, -2.0, -2.0 }, aabb_max: float3 { 2.0, 2.0, 2.0 }, ..
    };
    npg.verts_pos.push(float3 { -1.0, 0.0, 0.0 }); npg.verts_nrm.push(float3 { 0.0, 1.0, 0.0 });
    npg.verts_pos.push(float3 {  1.0, 0.0, 0.0 }); npg.verts_nrm.push(float3 { 0.0, 0.0, 1.0 });
    npg.verts_pos.push(float3 {  0.0, 1.5, 0.0 }); npg.verts_nrm.push(float3 { 1.0, 0.0, 0.0 });
    npg.indices.push(0); npg.indices.push(1); npg.indices.push(2);
    var enc: u8[>..] = [];
    var dec = nanite_stream::QuantizedClusterPage { .. };
    assert(nanite_stream::encode_page(npg, enc) && nanite_stream::decode_page(enc[..], dec));
    assert(dec.verts_pos.len == 3 && abs(dec.verts_pos[2].y - 1.5) < 0.01);

    // 3. Mesh-SDF 8x8x8 Baker + Material Graph Dual-Mode GLSL Codegen
    var bm = geometry::MeshData { .. };
    geometry::build_bevel_box(bm, float3 { 2.0, 2.0, 2.0 }, 0.1, 1);
    var br = mesh_sdf_bake::MdfBrick { .. };
    assert(mesh_sdf_bake::bake_mesh_brick(bm, 0.2, br));
    assert(mesh_sdf_bake::sample_brick_local(br, float3 { 0.0, 0.0, 0.0 }) < 0.0);
    assert(mesh_sdf_bake::sample_brick_local(br, float3 { 4.0, 0.0, 0.0 }) > 1.5);

    var mg = material_graph::Graph { .. };
    let mn0 = material_graph::add_node(mg, material_graph::OP_CONST_VEC3, -1, -1, -1, 0.8, 0.2, 0.1);
    let _ = material_graph::add_node(mg, material_graph::OP_OUT_ALBEDO, mn0);
    var glsl: u8[>..] = [];
    var vhash: u64 = 0;
    assert(material_graph::compile_to_glsl(mg, glsl, vhash) && vhash != 0 && glsl.len > 60);

    // 4. KXLZ Block Compression + Anti-Corruption / Anti-Bomb Guard + DDC Quota LRU
    var src_b: u8[>..] = [];
    for i in 512 { src_b.push(((i % 8) + 97) as u8); }
    var cmp: u8[>..] = [];
    var ucmp: u8[>..] = [];
    assert(compress_lz::compress(src_b[..], cmp) && cmp.len < src_b.len / 2);
    assert(compress_lz::decompress(cmp[..], ucmp) && ucmp[..] == src_b[..]);
    cmp[cmp.len - 1] ^= 255; // flip byte -> FNV-1a checksum must fail closed!
    assert(!compress_lz::decompress(cmp[..], ucmp));
    assert(!compress_lz::decompress(cmp[..], ucmp, 10)); // cap bomb guard!

    var ddc = ddc_cache::DdcIndex { .. };
    ddc_cache::init(ddc, 2048);
    let k1 = ddc_cache::make_key(111, 1, ddc_cache::PLAT_LINUX_X64, 0);
    let k2 = ddc_cache::make_key(222, 1, ddc_cache::PLAT_LINUX_X64, 0);
    assert(ddc_cache::put(ddc, k1, 1500) && ddc_cache::put(ddc, k2, 1500));
    assert(ddc.evictions == 1 && ddc.used_bytes == 1500);

    // 5. HDR/EXR + OpenUSD Multi-Layer Stage + Anim Inertial/FABRIK + Secure Session + Crash Report + Mobile Stick
    var hi = hdr_exr::HdrImage { width: 2, height: 2, .. };
    for _i in 4 { hi.pixels.push(float4 { 2.5, 1.0, 0.25, 1.0 }); }
    var hraw: u8[>..] = [];
    var hdec = hdr_exr::HdrImage { .. };
    assert(hdr_exr::encode_radiance_hdr(hi, hraw) && hdr_exr::decode_radiance_hdr(hraw[..], hdec));
    assert(abs(hdr_exr::half_to_f32(15360) - 1.0) < 0.001); // 0x3C00 == 1.0 in IEEE f16!

    var stg = usd_stage::Stage { .. };
    let r0 = usd_stage::add_layer(stg);
    let r1 = usd_stage::add_layer(stg);
    assert(usd_stage::add_opinion(stg, usd_stage::LayerOpinion { layer_rank: r1, prim_hash: 5, has_mat: true, mat_id: 1, .. }));
    assert(usd_stage::add_opinion(stg, usd_stage::LayerOpinion { layer_rank: r0, prim_hash: 5, has_mat: true, mat_id: 9, .. }));
    assert(usd_stage::compose(stg) == 1 && stg.composed[0].mat_id == 9);

    var srv = net_secure_session::ServerSessions { .. };
    assert(net_secure_session::connect_client(srv, 0, 42, 12345, 67890));
    var cli = srv.clients[0];
    var pkt: u8[>..] = [];
    var plain: u8[>..] = [];
    assert(net_secure_session::seal_packet(cli, "HELLO_AEAD", pkt));
    assert(net_secure_session::open_packet(srv.clients[0], pkt[..], plain) && plain[..] == "HELLO_AEAD");
    assert(!net_secure_session::open_packet(srv.clients[0], pkt[..], plain)); // replay rejected!
    assert(srv.clients[0].replays_drop == 1);

    var cr = crash_report::Report { .. };
    crash_report::set_context(cr, "metal", "test", 4096, 12);
    crash_report::record_breadcrumb(cr, 10, 1, "pass_ok");
    var cjs: u8[>..] = [];
    crash_report::export_json(cr, "none", cjs);
    assert(cjs.len > 40);

    var vs = input_map::VirtualStick { radius_px: 50.0, deadzone: 0.1, .. };
    input_map::touch_stick_begin(vs, 50.0, 50.0);
    input_map::touch_stick_move(vs, 150.0, 50.0);
    assert(abs(input_map::touch_stick_vector(vs).x - 1.0) < 0.001);

    print("ok ue5-v2 domain (RDG, NaniteStream, MDF-Baker, MaterialGLSL, KXLZ, DDC, HDR/EXR, USDStage, AnimInertial+FABRIK, NetSecure64p, CrashReport, MobileStick)");
}

fn ue5_v3_domain_tests() {
    // Wave G: RDG Async-Compute Barriers & Cross-Queue Fences
    var g = rdg_graph::RdgGraph { .. };
    let r0 = rdg_graph::add_resource(g, "a", 320, 180, 6, 3, 8, false);
    let r1 = rdg_graph::add_resource(g, "b", 640, 360, 1, 3, 4, true);
    let p0 = rdg_graph::add_pass(g, "async", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
    let _ = rdg_graph::pass_write(g, p0, r0);
    let p1 = rdg_graph::add_pass(g, "gfx", rdg_graph::QUALITY_ALL, false, rdg_graph::QUEUE_GRAPHICS);
    let _ = rdg_graph::pass_read(g, p1, r0); let _ = rdg_graph::pass_write(g, p1, r1);
    var sc = rdg_graph::RdgSchedule { .. };
    assert(rdg_graph::compile(g, r1, rdg_graph::QUALITY_DESKTOP, sc));
    var bl = rdg_graph::RdgBarrierList { .. };
    assert(rdg_graph::emit_barriers_and_fences(g, sc, bl) >= 2 && bl.fence_count == 1);

    // Wave H: Hillaire 4-LUT Physical Atmosphere & Dual-Lobe Cloud Phase
    let ap = sky_lut::AtmosphereParams { .. };
    let tr_zen = sky_lut::eval_transmittance_cpu(ap, 0.2, 1.0);
    let tr_hor = sky_lut::eval_transmittance_cpu(ap, 0.2, 0.05);
    assert(tr_zen.x > tr_hor.x && tr_zen.z > tr_hor.z && sky_lut::cloud_dual_phase(0.95) > sky_lut::cloud_dual_phase(-0.5));

    // Wave I: Async IO Ring Priority Preemption + ABA Cancel Safety
    var ior = async_io_ring::IoRing { .. };
    let h_lo = async_io_ring::submit(ior, "low.bin", async_io_ring::PRIO_STREAMING);
    let h_hi = async_io_ring::submit(ior, "hi.bin",  async_io_ring::PRIO_CRITICAL);
    assert(async_io_ring::cancel(ior, h_lo) && !async_io_ring::cancel(ior, h_lo));
    let s0 = async_io_ring::claim_next_for_dispatch(ior, 2);
    assert(s0 == h_hi.slot && ior.in_flight == 1);
    assert(async_io_ring::finish_in_flight(ior, s0, true) && async_io_ring::consume_ready(ior, s0) && ior.in_flight == 0);

    // Wave J: Formal 6-Stage UWorld Gameplay Tick DAG + 64p Dedicated Server Kernel
    var tf = gameplay_tick::TickFrame { .. };
    assert(gameplay_tick::begin_frame(tf, 16667, 1));
    assert(!gameplay_tick::advance_stage(tf, gameplay_tick::TG_DURING_PHYSICS)); // skipping stage rejected!
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_START_PHYSICS));
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_DURING_PHYSICS));
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_END_PHYSICS));
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_POST_PHYSICS));
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_POST_UPDATE));
    assert(gameplay_tick::advance_stage(tf, gameplay_tick::TG_COMMITTED));
    assert(gameplay_tick::is_complete(tf));

    var sw = dedicated_server::ServerWorld { .. };
    var ss = net_secure_session::ServerSessions { .. };
    dedicated_server::init(sw, 60, 64);
    assert(dedicated_server::join_client(sw, ss, 0, 777, 111, 222, float3 { 0.0, 0.0, 0.0 }));
    let _ = dedicated_server::add_actor(sw, float3 { 3.0, 0.0, 0.0 }, 0);
    let _ = dedicated_server::add_actor(sw, float3 { 500.0, 0.0, 0.0 }, 1);
    var delta: u8[>..] = [];
    assert(dedicated_server::build_client_delta(sw, 0, 512, delta) == 1 && delta.len == 16);
    assert(dedicated_server::lag_rewind_bounded(100, 10) == 36);
    print("ok ue5-v3 domain (RdgAsyncBarriers, Sky4LUT, AsyncIoRing, GameplayTick6Stage, DedicatedServer64p)");
}

fn runtime_object_domain_tests() {
    var objects = runtime::ObjectRuntime { .. };
    runtime::init_objects(objects);
    assert(runtime::audit_objects(objects));

    let player = runtime::spawn_object(objects, 7, 3);
    let camera = runtime::spawn_object(objects, 8, 5);
    assert(player.generation == 1 && camera.generation == 1);
    assert(runtime::object_is_alive(objects, player));
    assert(runtime::object_is_alive(objects, camera));
    assert(runtime_object::flags(objects.registry, player) == 3);
    assert(runtime_object::live_count(objects.registry) == 2);

    assert(runtime::destroy_object(objects, player));
    assert(!runtime::object_is_alive(objects, player));
    let replacement = runtime::spawn_object(objects, 9, 11);
    assert(replacement.slot == player.slot && replacement.generation != player.generation);
    assert(!runtime::object_is_alive(objects, player));
    assert(runtime::object_is_alive(objects, replacement));
    assert(runtime_object::flags(objects.registry, replacement) == 11);
    assert(runtime_object::audit(objects.registry));

    assert(runtime::destroy_object(objects, camera));
    assert(runtime::destroy_object(objects, replacement));
    assert(runtime_object::is_clean(objects.registry));
    assert(runtime::audit_objects(objects));

    var exhausted = runtime::ObjectRuntime { .. };
    let first = runtime::spawn_object(exhausted, 10);
    assert(runtime::destroy_object(exhausted, first));
    exhausted.registry.slots[first.slot].generation = runtime_object::MAX_OBJECT_GENERATION;
    let after_wrap = runtime::spawn_object(exhausted, 11);
    assert(after_wrap.slot != first.slot && after_wrap.generation == 1);
    assert(runtime::destroy_object(exhausted, after_wrap));
    assert(runtime_object::is_clean(exhausted.registry));
    print("ok runtime object registry (generation, anti-ABA, audit, clean shutdown)");
}

fn ue5_aaa_roadmap_domain_tests() {
    // 1. Bounded binary OpenUSD Crate (.usdc) reader positive + fail-closed negative paths.
    var crate_bytes: u8[>..] = [];
    assert(usdc_reader::encode_minimal_crate(0, 8, 0, 4, crate_bytes));
    var hdr = usdc_reader::UsdcHeader { .. };
    assert(usdc_reader::parse_header(crate_bytes[..], hdr));
    assert(hdr.valid && hdr.major == 0 && hdr.minor == 8 && hdr.section_cnt == 4);

    var stage = usd_stage::Stage { .. };
    var st_hdr = usdc_reader::UsdcHeader { .. };
    assert(usd_stage::import_usdc_header(stage, crate_bytes[..], st_hdr));
    assert(st_hdr.valid && stage.layer_count == 1);

    // Negative: bad magic, zero version, truncated payload, OOB TOC offset.
    var bad_magic = crate_bytes;
    bad_magic[0] = 'X';
    assert(!usdc_reader::parse_header(bad_magic[..], hdr));

    var zero_ver = crate_bytes;
    zero_ver[8] = 0; zero_ver[9] = 0; zero_ver[10] = 0;
    assert(!usdc_reader::parse_header(zero_ver[..], hdr));

    assert(!usdc_reader::parse_header(crate_bytes[..40], hdr));

    var bad_toc = crate_bytes;
    bad_toc[16] = 255; bad_toc[17] = 255;
    assert(!usdc_reader::parse_header(bad_toc[..], hdr));

    // 2. Motion Matching compressed chunk LRU prefetch + single-tick physics blend ownership.
    var pcache = anim_motion_match::ChunkPrefetchCache { count: 12, resident_budget: 4, .. };
    for i in 12 {
        pcache.chunks[i] = anim_motion_match::CompressedPoseChunk {
            chunk_id: i as i32, frame_start: (i * 16) as i32, frame_count: 16, compressed_bytes: 1024, ..
        };
    }
    for i in 10 {
        assert(anim_motion_match::prefetch_chunk(pcache, i, i + 1));
        assert(pcache.resident_count <= 4);
    }
    assert(pcache.evictions == 6 && pcache.prefetches == 10);

    var own = anim_motion_match::PhysicsBlendOwnership { .. };
    assert(anim_motion_match::step_physics_blend_ownership(own, 1, 0) == anim_motion_match::OWNER_ANIMATION);
    assert(anim_motion_match::step_physics_blend_ownership(own, 2, 500) == anim_motion_match::OWNER_BLEND);
    assert(anim_motion_match::step_physics_blend_ownership(own, 3, 1000) == anim_motion_match::OWNER_PHYSICS_RAGDOLL);
    assert(anim_motion_match::step_physics_blend_ownership(own, 4, 0) == anim_motion_match::OWNER_ANIMATION);
    assert(own.transitions == 3 && own.last_tick == 4);

    // 3. 3-in-flight FramePipeline full capacity rejection & fence retirement recovery.
    var fp = frame_pipeline::FramePipeline { .. };
    assert(frame_pipeline::begin_frame(fp, 1024, 256));
    let s1 = frame_pipeline::submit_frame(fp);
    assert(frame_pipeline::begin_frame(fp, 1024, 256));
    let s2 = frame_pipeline::submit_frame(fp);
    assert(frame_pipeline::begin_frame(fp, 1024, 256));
    let s3 = frame_pipeline::submit_frame(fp);
    assert(s1 > 0 && s2 > s1 && s3 > s2 && frame_pipeline::in_flight_count(fp) == 3);
    assert(!frame_pipeline::begin_frame(fp, 1024, 256));
    assert(frame_pipeline::can_retire(fp, s1));
    assert(frame_pipeline::retire_completed(fp, s1));
    assert(frame_pipeline::in_flight_count(fp) == 2);
    assert(frame_pipeline::begin_frame(fp, 1024, 256));
    print("ok UE5 AAA roadmap domain (USDC binary, MotionMatch prefetch/ownership, 3-in-flight FramePipeline)");
}

fn ue5_wave5_g6_g8_tests() {
    // 1. Lumen dynamic surface cache dirty-face update + teleport/material history reset.
    var cards = surface_cards::MeshCardSet { .. };
    surface_cards::build_mesh_cards(cards, float3 { -1.0, 0.0, -1.0 }, float3 { 1.0, 2.0, 1.0 }, float3 { 0.8, 0.8, 0.8 });
    assert(surface_cards::update_dirty_card_faces(cards, float3 { 0.2, 1.0, 0.1 }, float3 { 2.0, 2.0, 2.0 }, float3 { 0.2, 0.2, 0.3 }) == 6);
    assert(cards.dirty_face_mask == 0 && cards.version == 1);
    surface_cards::mark_card_faces_dirty(cards, 5); // faces 0 and 2
    assert(surface_cards::update_dirty_card_faces(cards, float3 { 0.2, 1.0, 0.1 }, float3 { 2.0, 2.0, 2.0 }, float3 { 0.2, 0.2, 0.3 }) == 2);
    assert(cards.version == 2 && cards.dirty_face_mask == 0);

    var lhist = surface_cards::LumenHistoryState { .. };
    assert(!surface_cards::evaluate_history_reset(lhist, 0.5, false));
    assert(lhist.history_epoch == 0 && lhist.reset_count == 0);
    assert(surface_cards::evaluate_history_reset(lhist, 5.0, false));
    assert(surface_cards::evaluate_history_reset(lhist, 0.1, true));
    assert(lhist.history_epoch == 2 && lhist.reset_count == 2);

    // 2. VSM 16k static/dynamic page pool separation & dynamic-only invalidation.
    assert(vsm_pages::valid_static_dynamic_split(768, 256));
    var vp = vsm_pages::Pool { .. };
    vsm_pages::begin_frame(vp);
    let spid, sneed = vsm_pages::request_typed_page(vp, 0, 1, 1, vsm_pages::PAGE_KIND_STATIC);
    let dpid, dneed = vsm_pages::request_typed_page(vp, 0, 2, 2, vsm_pages::PAGE_KIND_DYNAMIC);
    assert(spid >= 0 && sneed && dpid >= 0 && dneed);
    vp.pages[spid].dirty = false;
    vp.pages[dpid].dirty = false;
    let inv = vsm_pages::invalidate_dynamic_pages(vp, 0);
    assert(inv == 1 && !vp.pages[spid].dirty && vp.pages[dpid].dirty);

    // 3. MetaSound audio device hotplug disconnect -> fail-closed mute -> reconnect recovery.
    var ab = audio_metasound::Bank { .. };
    let pid = audio_metasound::register_patch(ab, audio_metasound::PatchDef { .. });
    var dev = audio_metasound::DeviceSession { .. };
    let c0 = audio_metasound::eval_patch_guarded(ab, dev, pid, float3 { 2.0, 0.0, 0.0 },
        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 0.0, 0.0);
    assert(c0.valid);
    audio_metasound::mark_device_lost(dev);
    let c1 = audio_metasound::eval_patch_guarded(ab, dev, pid, float3 { 2.0, 0.0, 0.0 },
        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 0.0, 0.0);
    assert(!c1.valid && dev.muted_drops == 1);
    assert(audio_metasound::begin_reconnect(dev) && audio_metasound::complete_reconnect(dev));
    assert(dev.device_epoch == 2 && dev.reconnects == 1);
    let c2 = audio_metasound::eval_patch_guarded(ab, dev, pid, float3 { 2.0, 0.0, 0.0 },
        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, 0.0, 0.0);
    assert(c2.valid);
    print("ok UE5 Wave 5 G6/G8 (Lumen dirty/history, VSM static/dynamic split, MetaSound reconnect)");
}

fn ue5_wave6_g6_g7_g8_tests() {
    // 1. SVT tile manifest digest/fence admission + corrupt tile coarser-mip fallback.
    var vt = virtual_tex::PageCache { .. };
    virtual_tex::begin_frame(vt, 8);
    let ok_slot, ok_copy = virtual_tex::admit_tile_checked(vt, virtual_tex::TileManifestEntry {
        key: virtual_tex::TileKey { tex_id: 1, mip: 0, tx: 2, ty: 2 },
        source_digest: 0xABCDEF123456, fence_serial: 7, corrupt: false,
    });
    assert(ok_slot >= 0 && ok_copy && vt.slots[ok_slot].fence_serial == 7);
    let fb_slot, fb_copy = virtual_tex::admit_tile_checked(vt, virtual_tex::TileManifestEntry {
        key: virtual_tex::TileKey { tex_id: 1, mip: 0, tx: 4, ty: 4 },
        source_digest: 0, fence_serial: 8, corrupt: true,
    });
    assert(fb_slot >= 0 && fb_copy && vt.slots[fb_slot].key.mip == 1 && vt.corrupt_fallbacks == 1);

    // 2. Substrate multi-layer BSDF incremental PSO permutation key.
    let s1 = substrate_slab::SlabSpec { film_nm: 450, aniso_milli: 250, fog_density: 0.0, trans_milli: 800, .. };
    let s2 = substrate_slab::SlabSpec { film_nm: 100, aniso_milli: 0, fog_density: 0.2, trans_milli: 0, .. };
    let pk1 = substrate_slab::compute_permutation_key(s1, 2);
    let pk2 = substrate_slab::compute_permutation_key(s2, 2);
    assert(substrate_slab::valid_perm_feature_bits(pk1.feature_bits) && pk1.perm_hash != pk2.perm_hash);

    // 3. GAS client prediction & authoritative rollback.
    var gas = gas_abilities::AbilitySystem { hp: 100, max_hp: 100, resource: 80, max_resource: 100, .. };
    let ab_i = gas_abilities::grant_ability(gas, gas_abilities::AbilitySpec {
        ability_id: 1, cost_resource: 30, cooldown_ms: 2000, effect_duration_ms: 1000, grant_tags: 4, ..
    });
    var snap = gas_abilities::PredictionSnapshot { .. };
    assert(gas_abilities::predict_activate(gas, ab_i, 42, snap));
    assert(gas.resource == 50 && gas.abilities[ab_i].cooldown_rem_ms == 2000 && snap.pending);
    assert(gas_abilities::rollback_prediction(gas, snap));
    assert(gas.resource == 80 && gas.abilities[ab_i].cooldown_rem_ms == 0 && !snap.pending && gas.activations == 0);

    // 4. Enhanced Input controller hotplug & runtime key remapping.
    var inp = enhanced_input::Subsystem { .. };
    assert(enhanced_input::set_context(inp, 0, true, 10));
    let bi = enhanced_input::add_binding(inp, 0, 1, 32, enhanced_input::TRIG_PRESSED);
    inp.key_down[32] = true;
    assert(enhanced_input::evaluate(inp, 16) == 1 && enhanced_input::is_action_triggered(inp, 1));
    let _ = enhanced_input::on_controller_hotplug(inp, false);
    assert(!inp.controller_connected && !inp.key_down[32] && !enhanced_input::is_action_triggered(inp, 1));
    assert(enhanced_input::on_controller_hotplug(inp, true) == 2 && inp.controller_connected);
    assert(enhanced_input::remap_binding_key(inp, bi, 65) && inp.binds[bi].key_code == 65 && inp.remap_count == 1);
    print("ok UE5 Wave 6 G6/G7/G8 (SVT fallback, Substrate perm key, GAS rollback, Input hotplug/remap)");
}

fn ue5_wave7_g7_g8_g9_tests() {
    // 1. Sequencer deterministic scrub + 48kHz audio sample sync.
    var tl = sequencer::Timeline { duration: 4.0, .. };
    let tid = sequencer::add_track(tl, 1, 0);
    assert(sequencer::add_key(tl, tid, sequencer::Keyframe { time: 0.0, value: 0.0, .. }));
    assert(sequencer::add_key(tl, tid, sequencer::Keyframe { time: 4.0, value: 100.0, .. }));
    var anchor = sequencer::AudioSyncAnchor { .. };
    let sp = sequencer::scrub_with_audio_sync(tl, 1.5, sequencer::AUDIO_SAMPLE_RATE_48K, anchor);
    assert(sp == 72000 && anchor.audio_sample_pos == 72000 && anchor.scrub_jumps == 1);

    // 2. High-DPI UI layout non-overlap audit (clean + overlap negative test).
    var ui = ui_control::Tree { .. };
    let root = ui_control::reset(ui);
    let p1 = ui_control::add_control(ui, root, "p1", ui_control::Control { kind: ui_control::CTRL_PANEL, .. });
    let p2 = ui_control::add_control(ui, root, "p2", ui_control::Control { kind: ui_control::CTRL_PANEL, .. });
    ui.nodes[p1].rect = ui_control::Rect { x: 10.0, y: 10.0, w: 200.0, h: 80.0 };
    ui.nodes[p2].rect = ui_control::Rect { x: 240.0, y: 10.0, w: 200.0, h: 80.0 };
    var drep = ui_control::DpiAuditReport { .. };
    assert(ui_control::audit_high_dpi_layout(ui, 1280.0, 720.0, 200, drep) && drep.clean && drep.sibling_overlap == 0);
    ui.nodes[p2].rect = ui_control::Rect { x: 50.0, y: 20.0, w: 200.0, h: 80.0 };
    assert(!ui_control::audit_high_dpi_layout(ui, 1280.0, 720.0, 200, drep) && !drep.clean && drep.sibling_overlap == 1);

    // 3. Dedicated Server external admission token + per-client sliding-window rate limit.
    let pol = dedicated_server::AdmissionPolicy {
        required_token_hash: 0x1122334455667788, max_packets_per_window: 2, window_ticks: 10,
    };
    assert(!dedicated_server::verify_admission_token(0, pol));
    assert(!dedicated_server::verify_admission_token(0x9999, pol));
    assert(dedicated_server::verify_admission_token(0x1122334455667788, pol));
    var rw = dedicated_server::RateWindow { .. };
    assert(dedicated_server::allow_client_packet(rw, 1, pol));
    assert(dedicated_server::allow_client_packet(rw, 2, pol));
    assert(!dedicated_server::allow_client_packet(rw, 3, pol) && rw.rate_limited_drops == 1);
    assert(dedicated_server::allow_client_packet(rw, 12, pol) && rw.rx_count == 1);
    print("ok UE5 Wave 7 G7/G8/G9 (Sequencer audio sync, High-DPI UI audit, Server admission/rate-limit)");
}

fn ue5_wave8_g8_g10_tests() {
    // 1. Crash report v2 with GPU marker, deterministic replay anchor, and lock digest.
    var crep = crash_report::Report { .. };
    crash_report::set_context(crep, "Metal", "rain_lane", 1048576, 0);
    crash_report::set_forensics_anchor(crep, 420, 0xCAFEBABE, 17, 0x123456789ABCDEF0);
    crash_report::record_breadcrumb(crep, 420, 1, "rdg_gbuffer");
    var cjson: u8[>..] = [];
    crash_report::export_json_v2(crep, "device_lost", cjson);
    assert(cjson.len > 100 && crep.gpu_marker_id == 17 && crep.replay_tick == 420);

    // 2. Profiler Perfetto JSON export + budget overrun pass attribution.
    var prof = profiler::Tracker { .. };
    let over_sample = profiler::FrameSample {
        total_ms: 11.2, phys_ms: 1.1, shadow_ms: 4.8, gbuf_ms: 3.2, post_ms: 1.5, audio_ms: 0.3, net_ms: 0.3, ..
    };
    profiler::record(prof, over_sample);
    assert(profiler::dominant_overrun_pass(over_sample, 8.33) == profiler::BLAME_SHADOW);
    assert(profiler::dominant_overrun_pass(over_sample, 16.67) == profiler::BLAME_NONE);
    var pjson: u8[>..] = [];
    assert(profiler::export_perfetto_json(prof, pjson) == 4 && pjson.len > 80);

    // 3. Niagara distance LOD spawn throttling & beyond-cull zero rate.
    assert(niagara_fx::lod_spawn_scale_pm(0, 100) == 1000);
    assert(niagara_fx::lod_spawn_scale_pm(50, 100) == 500);
    assert(niagara_fx::lod_spawn_scale_pm(100, 100) == 0);
    let r_near = niagara_fx::effective_spawn_rate(40.0, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 100);
    let r_far = niagara_fx::effective_spawn_rate(40.0, float3 { 150.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 100);
    assert(r_near > 39.0 && r_far == 0.0);
    print("ok UE5 Wave 8 G8/G10 (Crash forensics v2, Perfetto export/blame, Niagara LOD budget)");
}

fn ue5_wave9_world_vehicle_loc_tests() {
    // 1. World hot-unload preserves slot generations and rejects stale handles across reload.
    var reg = runtime_object::Registry { .. };
    let old_a = runtime_object::create(reg, 10, 1);
    let old_b = runtime_object::create(reg, 11, 2);
    assert(runtime_object::validate_id_typed(reg, old_a, 10));
    assert(runtime_object::hot_unload_world(reg) == 2 && runtime_object::is_clean(reg));
    assert(!runtime_object::validate_id(reg, old_a) && !runtime_object::validate_id(reg, old_b));
    let new_a = runtime_object::create(reg, 10, 0);
    assert(new_a.slot == old_a.slot && new_a.generation > old_a.generation);
    assert(!runtime_object::validate_id(reg, old_a) && runtime_object::validate_id_typed(reg, new_a, 10));

    // 2. Chaos Vehicle wet-road TCS torque scaling.
    let dry_tcs = chaos_vehicle::tcs_torque_scale_pm(0, 0);
    let wet_slip_tcs = chaos_vehicle::tcs_torque_scale_pm(800, 1000);
    let extreme_tcs = chaos_vehicle::tcs_torque_scale_pm(2000, 1000);
    assert(dry_tcs == 1000 && wet_slip_tcs == 350 && extreme_tcs == 100);

    // 3. Audited UTF-8 localization lookup (exact zh-CN, fallback en-US, missing key).
    var lt = loc_table::Table { .. };
    assert(loc_table::put(lt, loc_table::LOC_EN_US, "play", "Play"));
    assert(loc_table::put(lt, loc_table::LOC_ZH_CN, "play", "开始游戏"));
    assert(loc_table::put(lt, loc_table::LOC_EN_US, "quit", "Quit"));
    assert(loc_table::set_locale(lt, loc_table::LOC_ZH_CN));
    var lstats = loc_table::LocaleAuditStats { .. };
    var lout: u8[>..] = [];
    assert(loc_table::lookup_audited(lt, "play", lout, lstats) && lout[..] == "开始游戏");
    assert(loc_table::lookup_audited(lt, "quit", lout, lstats) && lout[..] == "Quit");
    assert(!loc_table::lookup_audited(lt, "missing", lout, lstats));
    assert(lstats.exact_hits == 1 && lstats.fallback_hits == 1 && lstats.missing_keys == 1);
    print("ok UE5 Wave 9 (World hot-unload anti-ABA, Vehicle wet TCS, UTF-8 Loc audit)");
}

fn ue5_wave10_restir_tests() {
    var r = restir_lights::Reservoir { selected: 3, weight_sum: 12.5, target_pdf: 1.5, m: 16, unbiased_w: 2.0 };
    assert(restir_lights::valid_reservoir_m(r.m));
    assert(!restir_lights::invalidate_temporal_reservoir(r, false, false) && r.selected == 3 && r.m == 16);
    assert(restir_lights::invalidate_temporal_reservoir(r, true, false));
    assert(r.selected == -1 && r.m == 0 && r.weight_sum == 0.0 && r.unbiased_w == 0.0);
    print("ok UE5 Wave 10 (ReSTIR temporal disocclusion/light-move invalidation)");
}

fn ue5_wave12_ai_crowd_tests() {
    var tb = state_tree::TransitionBudgetState { .. };
    state_tree::begin_frame_budget(tb);
    assert(state_tree::record_transition_checked(tb, 2));
    assert(state_tree::record_transition_checked(tb, 2));
    assert(!state_tree::record_transition_checked(tb, 2) && tb.throttled_total == 1);
    assert(mass_crowd::clamp_tick_budget(10) == 64);
    assert(mass_crowd::effective_tick_cap(10000, 2048) == 2048);
    assert(mass_crowd::effective_tick_cap(500, 2048) == 500);
    print("ok UE5 Wave 12 (StateTree transition budget, Mass Crowd per-frame cap)");
}

fn ue5_wave13_rt_groom_tests() {
    let sched_over = bvh_gpu::plan_blas_refit_budget(20, 6);
    assert(sched_over.dirty_count == 20 && sched_over.refitted_this_frame == 6 && sched_over.deferred_count == 14);
    let sched_under = bvh_gpu::plan_blas_refit_budget(4, 8);
    assert(sched_under.dirty_count == 4 && sched_under.refitted_this_frame == 4 && sched_under.deferred_count == 0);
    let sched_clamped = bvh_gpu::plan_blas_refit_budget(99, 99);
    assert(sched_clamped.dirty_count == bvh_gpu::MAX_BLAS_COUNT && sched_clamped.refitted_this_frame == bvh_gpu::MAX_BLAS_COUNT && sched_clamped.deferred_count == 0);

    assert(groom_hair::groom_lod_strands(128, 5) == 128);
    assert(groom_hair::groom_lod_strands(128, 15) == 64);
    assert(groom_hair::groom_lod_strands(128, 35) == 32);
    assert(groom_hair::groom_lod_strands(128, 55) == 16);
    assert(groom_hair::groom_lod_strands(128, 60) == 0);
    print("ok UE5 Wave 13 (RT BLAS refit budget, Groom distance LOD decimation)");
}

fn ue5_wave14_nanite_acoustics_tests() {
    assert(nanite_stream::stream_budget_under_pressure(8, 50) == 8);
    assert(nanite_stream::stream_budget_under_pressure(8, 80) == 4);
    assert(nanite_stream::stream_budget_under_pressure(1, 80) == 1);
    assert(nanite_stream::stream_budget_under_pressure(8, 95) == 1);

    assert(audio_acoustics::acoustic_probe_budget(0, 16) == 0);
    assert(audio_acoustics::acoustic_probe_budget(12, 16) == 12);
    assert(audio_acoustics::acoustic_probe_budget(40, 16) == 16);
    assert(audio_acoustics::acoustic_probe_budget(120, 120) == audio_acoustics::MAX_ACOUSTIC_PROBES_FRAME);
    print("ok UE5 Wave 14 (Nanite VRAM pressure budget, Audio acoustics probe budget)");
}

fn ue5_wave15_pcg_bp_patch_tests() {
    assert(pcg_graph::clamp_pcg_spawn_budget(0, 256) == 0);
    assert(pcg_graph::clamp_pcg_spawn_budget(120, 256) == 120);
    assert(pcg_graph::clamp_pcg_spawn_budget(900, 256) == 256);
    assert(pcg_graph::clamp_pcg_spawn_budget(5000, 5000) == pcg_graph::MAX_PCG_POINTS);

    assert(blueprint_vm::frame_bp_exec_budget(0, 32) == 0);
    assert(blueprint_vm::frame_bp_exec_budget(16, 32) == 16);
    assert(blueprint_vm::frame_bp_exec_budget(64, 32) == 32);
    assert(blueprint_vm::frame_bp_exec_budget(500, 500) == blueprint_vm::MAX_BP_GRAPHS_FRAME);

    assert(patch_manifest::allow_patch_download_kb(0, 2048) == 0);
    assert(patch_manifest::allow_patch_download_kb(512, 2048) == 512);
    assert(patch_manifest::allow_patch_download_kb(4096, 2048) == 2048);
    print("ok UE5 Wave 15 (PCG spawn budget, Blueprint frame budget, Patch bandwidth cap)");
}

fn ue5_wave16_vol_water_nav_replay_xpbd_tests() {
    assert(het_volume::volumetric_ray_steps(10, 32) == 32);
    assert(het_volume::volumetric_ray_steps(25, 32) == 16);
    assert(het_volume::volumetric_ray_steps(80, 32) == 8);
    assert(het_volume::volumetric_ray_steps(80, 8) == 4);

    assert(water_buoyancy::buoyancy_substeps(40, 4) == 1);
    assert(water_buoyancy::buoyancy_substeps(150, 4) == 2);
    assert(water_buoyancy::buoyancy_substeps(300, 4) == 4);
    assert(water_buoyancy::buoyancy_substeps(300, 2) == 2);

    assert(nav_hpa::nav_query_budget(0, 16) == 0);
    assert(nav_hpa::nav_query_budget(10, 16) == 10);
    assert(nav_hpa::nav_query_budget(40, 16) == 16);
    assert(nav_hpa::nav_query_budget(200, 200) == nav_hpa::MAX_HPA_REGIONS);

    assert(replay_stream::clamp_scrub_ms(100, 500, 5000) == 500);
    assert(replay_stream::clamp_scrub_ms(2500, 500, 5000) == 2500);
    assert(replay_stream::clamp_scrub_ms(9999, 500, 5000) == 5000);

    assert(xpbd_joints::lod_xpbd_iters(10, 8) == 8);
    assert(xpbd_joints::lod_xpbd_iters(35, 8) == 4);
    assert(xpbd_joints::lod_xpbd_iters(80, 8) == 1);
    print("ok UE5 Wave 16 (HetVolume steps, Buoyancy substeps, HPA* nav, Replay scrub, XPBD LOD)");
}

fn ue5_wave17_sky_io_tick_rep_asset_tests() {
    assert(sky_lut::sky_lut_update_stride(60) == 1);
    assert(sky_lut::sky_lut_update_stride(-20) == 2);
    assert(sky_lut::sky_lut_update_stride(3) == 4);
    assert(sky_lut::sky_lut_update_stride(0) == 8);

    assert(async_io_ring::drain_completions_budget(0, 8) == 0);
    assert(async_io_ring::drain_completions_budget(5, 8) == 5);
    assert(async_io_ring::drain_completions_budget(20, 8) == 8);
    assert(async_io_ring::drain_completions_budget(99, 99) == async_io_ring::MAX_IO_SLOTS);

    assert(gameplay_tick::adaptive_physics_substeps(8333, 4) == 1);
    assert(gameplay_tick::adaptive_physics_substeps(16667, 4) == 2);
    assert(gameplay_tick::adaptive_physics_substeps(33333, 4) == 4);
    assert(gameplay_tick::adaptive_physics_substeps(33333, 2) == 2);

    assert(rep_graph::connection_rep_budget(32, false) == 32);
    assert(rep_graph::connection_rep_budget(32, true) == 16);
    assert(rep_graph::connection_rep_budget(1, true) == 1);

    assert(asset_registry::incremental_scan_batch(0, 16) == 0);
    assert(asset_registry::incremental_scan_batch(10, 16) == 10);
    assert(asset_registry::incremental_scan_batch(64, 16) == 16);
    assert(asset_registry::incremental_scan_batch(300, 300) == asset_registry::MAX_REG_ASSETS);
    print("ok UE5 Wave 17 (Sky LUT stride, AsyncIO drain, Tick substeps, RepGraph throttle, Asset scan)");
}

fn ue5_wave18_facs_rig_mrq_so_voice_tests() {
    assert(facial_rig::facs_lod_channels(5) == facial_rig::MAX_FACS_CH);
    assert(facial_rig::facs_lod_channels(12) == 16);
    assert(facial_rig::facs_lod_channels(25) == 4);
    assert(facial_rig::facs_lod_channels(40) == 0);

    assert(control_rig::rig_op_budget(0, 16) == 0);
    assert(control_rig::rig_op_budget(12, 16) == 12);
    assert(control_rig::rig_op_budget(40, 16) == 16);
    assert(control_rig::rig_op_budget(200, 200) == control_rig::MAX_RIG_OPS);

    assert(movie_queue::mrq_subframe_budget(4, 1) == 4);
    assert(movie_queue::mrq_subframe_budget(4, 3) == 12);
    assert(movie_queue::mrq_subframe_budget(16, 5) == 80);

    assert(smart_object::so_claim_budget(0, 32) == 0);
    assert(smart_object::so_claim_budget(18, 32) == 18);
    assert(smart_object::so_claim_budget(60, 32) == 32);
    assert(smart_object::so_claim_budget(999, 999) == smart_object::MAX_SO_SLOTS);

    assert(voice_chat::active_speaker_cap(0, 8) == 0);
    assert(voice_chat::active_speaker_cap(5, 8) == 5);
    assert(voice_chat::active_speaker_cap(12, 8) == 8);
    assert(voice_chat::active_speaker_cap(64, 64) == voice_chat::MAX_ACTIVE_SPEAKERS);
    print("ok UE5 Wave 18 (FACS LOD, ControlRig budget, MRQ AOV budget, SmartObject cap, Voice mix cap)");
}

fn ue5_wave19_ofpa_ddc_pak_save_access_tests() {
    assert(world_ofpa::ofpa_flush_batch(0, 16) == 0);
    assert(world_ofpa::ofpa_flush_batch(10, 16) == 10);
    assert(world_ofpa::ofpa_flush_batch(50, 16) == 16);
    assert(world_ofpa::ofpa_flush_batch(999, 999) == world_ofpa::MAX_OFPA_ACTORS);

    assert(ddc_cache::ddc_evict_budget(0, 8) == 0);
    assert(ddc_cache::ddc_evict_budget(5, 8) == 5);
    assert(ddc_cache::ddc_evict_budget(20, 8) == 8);

    assert(pak_archive::pak_readahead_chunks(0, 8) == 0);
    assert(pak_archive::pak_readahead_chunks(6, 8) == 6);
    assert(pak_archive::pak_readahead_chunks(50, 50) == 32);

    assert(save_game::next_autosave_slot(0, 4) == 1);
    assert(save_game::next_autosave_slot(3, 4) == 0);
    assert(save_game::next_autosave_slot(5, 4) == 0);

    assert(post_accessibility::accessible_motion_milli(800, false) == 800);
    assert(post_accessibility::accessible_motion_milli(800, true) == 150);
    assert(post_accessibility::accessible_motion_milli(100, true) == 100);
    assert(post_accessibility::accessible_motion_milli(-20, true) == 0);
    print("ok UE5 Wave 19 (OFPA flush, DDC evict, Pak readahead, Save ring, Accessibility motion cap)");
}

fn ue5_wave20_ccd_duck_foliage_squad_lobby_tests() {
    assert(physics_ccd::ccd_sweep_budget(0, 16) == 0);
    assert(physics_ccd::ccd_sweep_budget(10, 16) == 10);
    assert(physics_ccd::ccd_sweep_budget(40, 16) == 16);
    assert(physics_ccd::ccd_sweep_budget(200, 200) == physics_ccd::MAX_CCD_BODIES);

    assert(audio_ducking::ducking_floor_milli(800, 250) == 550);
    assert(audio_ducking::ducking_floor_milli(800, 900) == 0);

    assert(biome_foliage::foliage_wind_lod(10) == 2);
    assert(biome_foliage::foliage_wind_lod(40) == 1);
    assert(biome_foliage::foliage_wind_lod(70) == 0);

    assert(squad_tactics::cover_eval_budget(0, 12) == 0);
    assert(squad_tactics::cover_eval_budget(8, 12) == 8);
    assert(squad_tactics::cover_eval_budget(24, 12) == 12);

    assert(net_lobby::lobby_backfill_slots(6, 12, net_lobby::LOBBY_OPEN) == 6);
    assert(net_lobby::lobby_backfill_slots(6, 12, net_lobby::LOBBY_LOCKED) == 0);
    assert(net_lobby::lobby_backfill_slots(12, 12, net_lobby::LOBBY_IN_GAME) == 0);
    print("ok UE5 Wave 20 (CCD sweep budget, Audio duck floor, Foliage wind LOD, Squad cover, Lobby backfill)");
}

fn ue5_wave21_ik_warp_field_sdf_probe_tests() {
    assert(anim_inertial::ik_lod_iters(10, 8) == 8);
    assert(anim_inertial::ik_lod_iters(25, 8) == 4);
    assert(anim_inertial::ik_lod_iters(60, 8) == 1);

    assert(!pose_warp::foot_lock_release_mm(120, 150));
    assert(pose_warp::foot_lock_release_mm(180, 150));

    assert(chaos_field::field_eval_budget(0, 8) == 0);
    assert(chaos_field::field_eval_budget(6, 8) == 6);
    assert(chaos_field::field_eval_budget(20, 8) == 8);

    assert(mesh_sdf_bake::mdf_bake_budget(0, 4) == 0);
    assert(mesh_sdf_bake::mdf_bake_budget(3, 4) == 3);
    assert(mesh_sdf_bake::mdf_bake_budget(20, 4) == 4);

    assert(irradiance_probe::probe_relight_budget(0, 8) == 0);
    assert(irradiance_probe::probe_relight_budget(5, 8) == 5);
    assert(irradiance_probe::probe_relight_budget(32, 8) == 8);
    print("ok UE5 Wave 21 (IK LOD, FootLock release, ChaosField budget, MDF bake, SH9 probe relight)");
}

fn ue5_wave22_dyn_ballistics_slice_spline_land_tests() {
    assert(anim_dynamics::dynamics_lod_substeps(10, 4) == 4);
    assert(anim_dynamics::dynamics_lod_substeps(30, 4) == 2);
    assert(anim_dynamics::dynamics_lod_substeps(50, 4) == 0);

    assert(ballistics::ballistic_step_budget(0, 64) == 0);
    assert(ballistics::ballistic_step_budget(40, 64) == 40);
    assert(ballistics::ballistic_step_budget(200, 64) == 64);

    assert(mesh_slice::slice_ops_budget(0, 4) == 0);
    assert(mesh_slice::slice_ops_budget(3, 4) == 3);
    assert(mesh_slice::slice_ops_budget(20, 4) == 4);

    assert(spline_mesh::spline_lod_samples(10, 32) == 32);
    assert(spline_mesh::spline_lod_samples(40, 32) == 16);
    assert(spline_mesh::spline_lod_samples(90, 32) == 8);
    assert(spline_mesh::spline_lod_samples(90, 4) == 2);

    assert(landscape_lod::landscape_chunk_upload_budget(0, 8) == 0);
    assert(landscape_lod::landscape_chunk_upload_budget(5, 8) == 5);
    assert(landscape_lod::landscape_chunk_upload_budget(20, 8) == 8);
    print("ok UE5 Wave 22 (AnimDynamics LOD, Ballistics cap, MeshSlice cap, Spline LOD, Landscape upload)");
}

fn ue5_wave23_century_100_tests() {
    assert(post_volume::post_volume_blend_budget(10, 4) == 4);
    assert(anim_montage::notify_dispatch_budget(12, 6) == 6);
    assert(trimesh_bvh::trimesh_refit_budget(100, 32) == 32);
    assert(ai_director::step_intensity_bounded(20, 80, 15) == 35);
    assert(ai_director::step_intensity_bounded(80, 20, 15) == 65);
    assert(audio_convolve::ir_lod_taps(10, 32) == 32 && audio_convolve::ir_lod_taps(25, 32) == 16 && audio_convolve::ir_lod_taps(60, 32) == 8);
    assert(stream_sources::cell_promote_budget(20, 8) == 8);
    assert(gameplay_cues::cue_burst_budget(24, 12) == 12);
    assert(celestial_sky::celestial_quality_tier(1200) == 2 && celestial_sky::celestial_quality_tier(600) == 1 && celestial_sky::celestial_quality_tier(300) == 0);
    assert(attr_aggregator::attr_mod_budget(30, 16) == 16);
    assert(mesh_uv_check::qa_tri_budget(200, 64) == 64);
    print("ok UE5 Wave 23 (100/100 Century Milestone: PostVol, Montage, TriMeshBVH, Director, Convolve, Stream, Cues, Sky, Attr, UV-QA)");
}

fn main() {
    let pause = timing::Hold { at: 105, duration: 35 };
    assert(timing::local(pause, 100) == 100 && timing::local(pause, 121) == 105);
    assert(timing::local(pause, 140) == 105 && timing::local(pause, 141) == 106);
    assert(timing::resume(40, 80, 400) == 0 && timing::resume(240, 80, 400) == 200);
    assert(timing::resume(400, 80, 400) == 400 && timing::ease(75, 150) == 50);
    frost_domain();
    voyager_v2_domain();
    voyager_v5_domain();
    godot_core_domain();
    godot_v7_deep_domain();
    solid_model_pipe_domain();
    phase1_core_and_perf();
    phase2_to_5_ai_native();
    ws1_to_7_vnext_tests();
    wave_b_deep_soak_tests();
    wave_c_production_tests();
    ue5_parity_domain_tests();
    ue5_parity_later_waves();
    audit_adversarial_regression_tests();
    ue5_v2_domain_tests();
    ue5_v3_domain_tests();
    runtime_object_domain_tests();
    ue5_aaa_roadmap_domain_tests();
    ue5_wave5_g6_g8_tests();
    ue5_wave6_g6_g7_g8_tests();
    ue5_wave7_g7_g8_g9_tests();
    ue5_wave8_g8_g10_tests();
    ue5_wave9_world_vehicle_loc_tests();
    ue5_wave10_restir_tests();
    ue5_wave12_ai_crowd_tests();
    ue5_wave13_rt_groom_tests();
    ue5_wave14_nanite_acoustics_tests();
    ue5_wave15_pcg_bp_patch_tests();
    ue5_wave16_vol_water_nav_replay_xpbd_tests();
    ue5_wave17_sky_io_tick_rep_asset_tests();
    ue5_wave18_facs_rig_mrq_so_voice_tests();
    ue5_wave19_ofpa_ddc_pak_save_access_tests();
    ue5_wave20_ccd_duck_foliage_squad_lobby_tests();
    ue5_wave21_ik_warp_field_sdf_probe_tests();
    ue5_wave22_dyn_ballistics_slice_spline_land_tests();
    ue5_wave23_century_100_tests();
    engine_pipeline();
    sessions();
    graphics();
    rollback();
    storage();
    timing();
    space();
    packets();
}
