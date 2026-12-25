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
    engine_pipeline();
    sessions();
    graphics();
    rollback();
    storage();
    timing();
    space();
    packets();
}
