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

    print("ok destruction, particles, HDR audio, terrain, OBJ, glTF/GLB, skeleton/IK, materials, Voronoi, net_udp, world_stream, culling, profiler & lifecycle");
}

fn main() {
    let pause = timing::Hold { at: 105, duration: 35 };
    assert(timing::local(pause, 100) == 100 && timing::local(pause, 121) == 105);
    assert(timing::local(pause, 140) == 105 && timing::local(pause, 141) == 106);
    assert(timing::resume(40, 80, 400) == 0 && timing::resume(240, 80, 400) == 200);
    assert(timing::resume(400, 80, 400) == 400 && timing::ease(75, 150) == 50);
    frost_domain();
    engine_pipeline();
    sessions();
    graphics();
    rollback();
    storage();
    timing();
    space();
    packets();
}
