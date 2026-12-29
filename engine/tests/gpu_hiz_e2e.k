// Managed compute, indirect draw and actual output bytes on Metal and D3D12.
import std;
import vec;
import gfx;
import engine.domain.geometry;
import engine.domain.terrain;
import engine.domain.particles;
import engine.application.render3d;
import engine.application.shaders_hiz;

import engine.domain.morph_target;
import engine.domain.skeleton;

fn read_probe(r: const render3d::Renderer3D&, cube: u8[>..]&) {
    let n = 256*256*8;
    cube.resize(6*n, 0);
    for face in 6 {
        assert(gfx::read_texture(r.env_cube, gfx::Region { layer: face as i32, .. },
                                 cube[face*n..(face+1)*n]));
    }
}

fn changed_faces(a: const u8[:], b: const u8[:]) -> i64 {
    let n = 256*256*8;
    assert(a.len == 6*n && b.len == 6*n);
    var changed: i64 = 0;
    for face in 6 {
        if a[face*n..(face+1)*n] != b[face*n..(face+1)*n] { changed += 1; }
    }
    changed
}

fn probe_frame(r: render3d::Renderer3D&, tf: terrain::Field&, pool: particles::Pool&,
               instances: const render3d::MeshInstance[:], batches: const render3d::MeshDrawBatch[:],
               time: f32, cube: u8[>..]&) {
    let cfg = render3d::RenderSettings { taa_enabled: false, quality_tier: 1, draw_terrain: false,
        draw_mountains: false, use_scene_probe: true, .. };
    let serial = r.frame_pipeline.frames_submitted;
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances, batches, tf, pool,
        float3 { 0,2,16 }, float3 { 0,2,0 }, time, 0.016, [], cfg);
    assert(r.probe_captured && r.frame_pipeline.frames_submitted == serial + 1);
    read_probe(r, cube);
}

fn check_probe_streams(r: render3d::Renderer3D&, tf: terrain::Field&, pool: particles::Pool&,
                       mesh: const geometry::MeshData&, id: i64) {
    let n = render3d::MAX_MESH_INST;
    var src: render3d::MeshInstance[>..] = [];
    let one = render3d::MeshInstance { position: float3 { 4,2,0 }, scale: float3 { 5,5,5 }, .. };
    src.resize(n, one);
    var batches: render3d::MeshDrawBatch[>..] = [];
    batches.push(render3d::MeshDrawBatch { mesh_id: id, start: n-1, count: 1, cast_shadow: false, .. });
    var original: u8[>..] = [];
    var live: u8[>..] = [];
    var forced: u8[>..] = [];
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, original);
    assert(r.last_probe_refreshed);
    let initial_passes = r.last_gpu_stats.render_passes;
    let initial_upload = r.last_gpu_stats.bytes_uploaded;
    src[0].position.z += 3;
    src[0].mat_flags.z = 1;
    src[n-1].prev_pos.x = 12;
    src[n-1].prev_rot.y = 0.5;
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, live);
    let unnecessary = r.last_probe_refreshed;
    assert(changed_faces(original[..], live[..]) == 0);
    print("probe history refreshed=", unnecessary, " initial_passes=", initial_passes,
          " reused_passes=", r.last_gpu_stats.render_passes, " initial_upload=", initial_upload,
          " reused_upload=", r.last_gpu_stats.bytes_uploaded);
    assert(r.probe_meshes.len == 1 && r.probe_sources.len == 1 && r.probe_sources[0] == n-1);
    assert(r.probe_ranges.len == 1 && r.probe_ranges[0].packed_first == 0);
    assert(initial_passes == r.last_gpu_stats.render_passes+42);
    assert(initial_upload == r.last_gpu_stats.bytes_uploaded+88);
    // Change only the vertex buffer, as with a cloth stream. The instance
    // stays on +X while its geometry now belongs on -X.
    var moved: geometry::MeshVertex[>..] = [];
    moved.append(mesh.verts[..]);
    for i in moved.len { moved[i].pos.x -= 1.6; }
    assert(render3d::update_custom_mesh_verts(r, id, moved[..]));
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, live);
    let updated = r.last_probe_refreshed;
    render3d::invalidate_probe(r);
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, forced);
    let different = changed_faces(original[..], forced[..]);
    print("probe vertex refreshed=", updated, " changed_faces=", different,
          " stale_faces=", changed_faces(live[..], forced[..]));
    assert(different == 2 && live[..] == forced[..] && updated);
    assert(!unnecessary);
    assert(render3d::update_custom_mesh_verts(r, id, mesh.verts[..]));
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, live);
    assert(r.last_probe_refreshed && live[..] == original[..]);
    // Three out-of-order overlapping draws, one ignored transparent draw.
    src[10].position = float3 { -4,2,0 };
    src[11].position = float3 { 0,2,-4 };
    src[12].position = float3 { 0,2,4 };
    batches.push(render3d::MeshDrawBatch { mesh_id: id, start: 10, count: 3, .. });
    batches.push(render3d::MeshDrawBatch { mesh_id: id, start: 11, count: 2, .. });
    batches.push(render3d::MeshDrawBatch { mesh_id: id, start: 0, count: 1, transparent: true, .. });
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, live);
    assert(r.last_probe_refreshed && r.probe_meshes.len == 4 && r.probe_ranges.len == 3);
    assert(r.probe_ranges[0].packed_first == 3 && r.probe_ranges[1].packed_first == 0 &&
           r.probe_ranges[2].packed_first == 1);
    assert(changed_faces(original[..], live[..]) == 3);
    src[0].color[1] = 0;
    probe_frame(r, tf, pool, src[..], batches[..], 2.0, forced);
    assert(!r.last_probe_refreshed && forced[..] == live[..]);
    let dense: render3d::MeshInstance[6] = [one, src[10], src[11], src[12], src[11], src[12]];
    var draws: render3d::MeshDrawBatch[3] = [batches[0], batches[1], batches[2]];
    draws[0].start = 0;
    draws[1].start = 1;
    draws[2].start = 4;
    probe_frame(r, tf, pool, dense[..], draws[..], 1.0, forced);
    assert(r.last_probe_refreshed && r.probe_meshes.len == 6 && forced[..] == live[..]);
    src[11].position.z = 4;
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, forced);
    assert(changed_faces(live[..], forced[..]) == 1);
    src[11].position.z = -4;
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, forced);
    assert(r.last_probe_refreshed && forced[..] == live[..]);
    src[12].mat_flags.z = 1;
    probe_frame(r, tf, pool, src[..], batches[..], 1.0, forced);
    assert(r.last_probe_refreshed && r.probe_scene.animated);
    probe_frame(r, tf, pool, src[..], batches[..], 2.0, forced);
    assert(r.last_probe_refreshed);
    print("ok sparse probe union=4 draws=3 dense=6 faces=6 transparent ignored, active wind refresh");

    let handles = render3d::live_handles(r);
    var ms = morph_target::MorphSet { .. };
    let slot, mid = render3d::register_skinned_mesh(r, mesh, ms, 2);
    assert(slot >= 0 && mid >= 0);
    var bones: skeleton::Mat4[2] = [skeleton::mat4_identity(), skeleton::mat4_identity()];
    render3d::update_skinned_pose(r, slot, bones[..], [], true);
    assert(r.probe_captured);
    batches[0].mesh_id = mid;
    probe_frame(r, tf, pool, src[..], batches[..1], 1.0, original);
    assert(r.last_probe_refreshed);
    assert(render3d::update_custom_mesh_verts(r, id, moved[..]));
    assert(r.probe_captured);
    bones[0].c3 = float4 { -1.6,0,0,1 };
    bones[1] = bones[0];
    render3d::update_skinned_pose(r, slot, bones[..], [], true);
    assert(!r.probe_captured);
    probe_frame(r, tf, pool, src[..], batches[..1], 1.0, live);
    assert(r.last_probe_refreshed && changed_faces(original[..], live[..]) == 2);
    render3d::invalidate_probe(r);
    probe_frame(r, tf, pool, src[..], batches[..1], 1.0, forced);
    assert(forced[..] == live[..]);
    render3d::release_mesh(r, mid);
    assert(!r.probe_captured && !r.ue5_deforms[slot].used && !r.custom_meshes[mid].used);
    assert(render3d::live_handles(r) == handles);
    render3d::release_mesh(r, mid);
    for i in render3d::MAX_DEFORM_SLOTS {
        let si, mi = render3d::register_skinned_mesh(r, mesh, ms, 2);
        assert(si == slot+i && mi == mid+i);
    }
    let full = render3d::live_handles(r);
    let extra, denied = render3d::register_skinned_mesh(r, mesh, ms, 2);
    assert(extra == -1 && denied == -1 && render3d::live_handles(r) == full);
    render3d::update_skinned_pose(r, slot, bones[..], [], true);
    probe_frame(r, tf, pool, src[..], batches[..1], 1.0, forced);
    assert(r.last_probe_refreshed && forced[..] == live[..]);
    render3d::clear_skinned_meshes(r);
    assert(!r.probe_captured && render3d::live_handles(r) == handles);
    assert(render3d::update_custom_mesh_verts(r, id, mesh.verts[..]));
    print("ok probe skin faces=2 stale=0 slots=", render3d::MAX_DEFORM_SLOTS,
          " full_handles=", full, " recovered=", handles);
}

fn main() {
    assert(gfx::open_headless(320, 180));
    defer gfx::close();
    print("managed GPU driver=", gfx::driver(), " shader_format=", gfx::shader_format_active());
    var r = render3d::Renderer3D { .. };
    render3d::init(r);
    assert(r.ready && !r.rhi_native_frame_path && r.gpu_cull_comp.id != 0);
    var tf = terrain::Field { .. };
    terrain::init(tf);
    var pool = particles::Pool { .. };
    var mesh = geometry::MeshData { .. };
    geometry::build_bevel_box(mesh, float3 { 0.15, 0.15, 0.15 }, 0.01, 1);
    geometry::compute_bounds(mesh);
    let id = render3d::register_mesh(r, mesh);
    assert(id >= 0);
    let handles = render3d::live_handles(r);
    var cfg = render3d::RenderSettings { taa_enabled: false, quality_tier: 1,
        draw_terrain: false, draw_mountains: false, use_scene_probe: false, .. };
    cfg.gpu_driven_cull = true;
    let eye = float3 { 0, 2, 16 };
    let aim = float3 { 0, 2, 0 };
    var instances: render3d::MeshInstance[>..] = [];
    for i in render3d::MAX_MESH_INST {
        // Every fourth record is behind the eye. prev_pos labels each survivor.
        let z: f32 = if i % 4 == 0 { 26.0 } else { 11.0 };
        instances.push(render3d::MeshInstance {
            position: float3 { 0, 2, z }, scale: float3 { 0.04, 0.04, 0.04 },
            prev_pos: float3 { i, 0, z }, ..
        });
    }
    var batches: render3d::MeshDrawBatch[>..] = [];
    var commands: gfx::IndexedIndirectDrawCmd[>..] = [];
    var expected: render3d::MeshInstance[>..] = [];
    // Overlapping sources must use distinct destinations. Include partial
    // tiles, a fully rejected batch and a rejected last lane.
    for slot in shaders_hiz::MAX_INDIRECT_BATCHES {
        let start = if slot < 2 { 0 } else { slot * 3 };
        let count = if slot == 0 { instances.len } else if slot == 1 { 1 } else { 62 + slot % 6 };
        batches.push(render3d::MeshDrawBatch { mesh_id: id, start: start, count: count, cast_shadow: false, .. });
        let dst = expected.len;
        for j in count {
            if (start + j) % 4 != 0 { expected.push(instances[start + j]); }
        }
        commands.push(gfx::IndexedIndirectDrawCmd {
            num_indices: mesh.indices.len as u32, num_instances: (expected.len - dst) as u32,
            first_index: 0, vertex_offset: 0, first_instance: dst as u32,
        });
        expected.resize(dst + count, render3d::MeshInstance { .. });
    }
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances[..], batches[..],
                           tf, pool, eye, aim, 0.0, 0.016, [], cfg);
    assert(r.last_gpu_indirect_batches == batches.len && r.last_gpu_stats.indirect_draws == batches.len);
    var raw: u8[>..] = [];
    raw.resize(bytes_of(commands).len, 0);
    assert(gfx::read_buffer(r.gpu_indirect_cmd_buf, 0, raw[..]));
    assert(raw[..] == bytes_of(commands));
    let reference = bytes_of(expected);
    raw.resize(reference.len, 0);
    assert(gfx::read_buffer(r.gpu_cull_dst_vb, 0, raw[..]));
    var checked: i64 = 0;
    for cmd in commands {
        let a = (cmd.first_instance as i64) * 88;
        let b = a + (cmd.num_instances as i64) * 88;
        assert(raw[a..b] == reference[a..b]);
        checked += cmd.num_instances;
    }
    print("ok stable GPU compaction batches=", batches.len, " records=", checked);
    // Populate all Hi-Z levels with a wall, then mix visible, occluded and
    // behind-camera records in the same groups. The last record is rejected.
    let wall: render3d::BoxInstance[1] = [render3d::BoxInstance {
        position: float3 { 0, 2, 8 }, half: float3 { 6, 5, 0.6 },
        rotation: float4 { 0, 0, 0, 1 }, color: [160,160,165,0],
        material: float4 { 0,0.85,0,0 },
    }];
    assert(gfx::frame());
    render3d::render_frame(r, wall[..], [], [], [], [], [], [], [], [],
                           tf, pool, eye, aim, 0.1, 0.016, [], cfg);
    assert(r.hiz_valid);
    for n in 900 {
        instances[n].position.z = if n % 3 == 0 { 11.0 } else if n % 3 == 1 { 0.0 } else { 26.0 };
    }
    batches[0].count = 900;
    assert(gfx::frame());
    render3d::render_frame(r, wall[..], [], [], [], [], [], [], instances[..900], batches[..1],
                           tf, pool, eye, aim, 0.2, 0.016, [], cfg);
    assert(r.last_gpu_indirect_batches == 1 && r.last_gpu_stats.indirect_draws == 1);
    commands[0].num_instances = 300;
    assert(gfx::read_buffer(r.gpu_indirect_cmd_buf, 0, raw[..20]));
    assert(raw[..20] == bytes_of(commands[..1]));
    assert(gfx::read_buffer(r.gpu_cull_dst_vb, 0, raw[..26400]));
    for n in 300 { assert(raw[n*88..n*88+88] == bytes_of(instances[n*3..n*3+1])); }
    // Cloud-only invalidation must use current raw mesh records, even when
    // the main view has overwritten mesh_inst_vb with a culled permutation.
    cfg.gpu_driven_cull = false;
    cfg.use_scene_probe = true;
    batches[0].count = 1;
    instances[0] = render3d::MeshInstance {
        position: float3 { -4, 2, 0 }, scale: float3 { 5, 5, 5 }, ..
    };
    var faces: u8[>..] = [];
    var current: u8[>..] = [];
    current.resize(256 * 256 * 8, 0);
    // Steps 4..7 vary exactly one input or hold everything still. Never
    // manually dirty the cache for those steps.
    for step in 8 {
        if step == 1 {
            cfg.cloud_coverage += 0.1;
            instances[0].position.x = 4;
        }
        if step == 2 || step == 3 { render3d::invalidate_probe(r); }
        if step == 3 { instances[0].position.x = -4; }
        if step == 4 { instances[0].position.x = 4; }
        if step == 6 { cfg.probe_exclude_r = 10; }
        if step == 7 { cfg.probe_exclude_r = 2.65; }
        assert(gfx::frame());
        render3d::render_frame(r, [], [], [], [], [], [], [], instances[..1], batches[..1],
                               tf, pool, eye, aim, 0.3, 0.016, [], cfg);
        assert(r.probe_captured && r.ibl_clouds == cfg.cloud_coverage);
        assert(r.last_probe_refreshed == (step != 5));
        if step == 0 { continue; }
        var different: i64 = 0;
        for face in 6 {
            assert(gfx::read_texture(r.env_cube, gfx::Region { layer: face as i32, .. }, current[..]));
            if step == 1 { faces.append(current); }
            else if faces[face*current.len..(face+1)*current.len] != current[..] { different += 1; }
        }
        if step == 2 { assert(different == 0); }
        if step == 3 { assert(different == 2); }
        if step == 4 || step == 5 || step == 7 { assert(different == 0); }
        if step == 6 { assert(different == 1); }
    }
    print("ok cloud-only refresh matches forced capture, moving mesh changes both X faces");
    // Keep the VB byte-identical. Selecting a different batch range is
    // sufficient to change two faces and restoring it must restore all six.
    instances[1] = instances[0];
    instances[1].position.x = -4;
    for step in 4 {
        batches[0].start = if step == 1 { 1 } else { 0 };
        assert(gfx::frame());
        render3d::render_frame(r, [], [], [], [], [], [], [], instances[..2], batches[..1],
                               tf, pool, eye, aim, 0.3, 0.016, [], cfg);
        assert(r.last_probe_refreshed == (step != 3));
        var different: i64 = 0;
        for face in 6 {
            assert(gfx::read_texture(r.env_cube, gfx::Region { layer: face as i32, .. }, current[..]));
            if faces[face*current.len..(face+1)*current.len] != current[..] { different += 1; }
        }
        assert(different == (if step == 1 { 2 } else { 0 }));
    }
    // Negative counts must fail even with a warm cube. An invalid terrain
    // field must not be committed or leave a recording context behind.
    let before_bad = r.frame_pipeline.frames_started;
    batches[0].count = -1;
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances[..2], batches[..1],
                           tf, pool, eye, aim, 0.3, 0.016, [], cfg);
    assert(!r.last_probe_refreshed && !r.ibl_baked && r.frame_pipeline.frames_started == before_bad);
    batches[0].count = 1;
    tf.scorch.clear();
    cfg.draw_terrain = true;
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances[..2], batches[..1],
                           tf, pool, eye, aim, 0.3, 0.016, [], cfg);
    assert(tf.dirty && !r.ibl_baked && r.frame_pipeline.frames_started == before_bad);
    terrain::init(tf);
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances[..2], batches[..1],
                           tf, pool, eye, aim, 0.3, 0.016, [], cfg);
    assert(!tf.dirty && r.last_probe_refreshed && r.frame_pipeline.frames_started == before_bad+1);
    cfg.draw_terrain = false;
    print("ok automatic probe motion, unchanged reuse, exclusion, batch selection and terrain repair");
    // A disabled probe must not retain geometry and a bad range must not
    // start a frame or poison the following valid upload.
    cfg.use_scene_probe = false;
    assert(gfx::frame());
    render3d::render_frame(r, [], [], [], [], [], [], [], instances[..1], batches[..1],
                           tf, pool, eye, aim, 0.3, 0.016, [], cfg);
    assert(!r.probe_captured && r.ibl_baked && r.probe_ranges.len == 0 && r.probe_meshes.len == 0);
    cfg.use_scene_probe = true;
    let started = r.frame_pipeline.frames_started;
    for bad in 2 {
        batches[0].start = if bad == 0 { -1 } else { 1 };
        assert(gfx::frame());
        render3d::render_frame(r, [], [], [], [], [], [], [], instances[..1], batches[..1],
                               tf, pool, eye, aim, 0.3, 0.016, [], cfg);
        assert(!r.ibl_baked && !r.probe_captured && r.frame_pipeline.frames_started == started);
    }
    // Reuse the same indirect buffer first for box runs, then for Hi-Z
    // compaction. Check the final command and all six earlier faces.
    batches[0].start = 0;
    instances[0].position.x = 4;
    var distant: render3d::BoxInstance[>..] = [];
    for n in 256 {
        let x: f32 = if (n / 16) % 2 == 0 { 500.0 } else { 0.0 };
        distant.push(render3d::BoxInstance {
            position: float3 { x, 1.45, 0 }, half: float3 { 0.05, 0.05, 0.05 },
            rotation: float4 { 0,0,0,1 }, color: [120,120,120,0], material: float4 { 0,0,0,0 },
        });
    }
    cfg.gpu_driven_cull = true;
    assert(gfx::frame());
    render3d::render_frame(r, distant[..], [], [], [], [], [], [], instances[..1], batches[..1],
                           tf, pool, eye, aim, 0.3, 0.016, [], cfg);
    assert(r.probe_captured && r.frame_pipeline.frames_started == started + 1);
    assert(r.last_gpu_indirect_batches == 1 && r.last_box_multi_calls > 0);
    assert(r.last_gpu_stats.indirect_draws == r.last_box_multi_draws + 1);
    commands[0].num_instances = 1;
    assert(gfx::read_buffer(r.gpu_indirect_cmd_buf, 0, raw[..20]));
    assert(raw[..20] == bytes_of(commands[..1]));
    for face in 6 {
        assert(gfx::read_texture(r.env_cube, gfx::Region { layer: face as i32, .. }, current[..]));
        assert(faces[face*current.len..(face+1)*current.len] == current[..]);
    }
    print("ok probe disable, invalid ranges, shared indirect buffer and six-face recovery");
    check_probe_streams(r, tf, pool, mesh, id);
    assert(render3d::live_handles(r) == handles);
    render3d::shutdown(r);
    assert(render3d::live_handles(r) == 0);
    print("ok GPU Hi-Z 900 -> 300 handles=0");
}
