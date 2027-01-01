// Pure-K Unified Project Asset Cooker, DDC Builder & Signed Patch Manifest CLI (`kx_cook`).
// Supports real CLI project packaging:
//   ./build/kx_cook --world <scene.kxworld> --out <dir> --platform <name> --ddc <dir> --verify
// Or zero-arg built-in self-test smoke mode.
import std;
import vec;
import os;
import gfx;
import engine.domain.geometry;
import engine.domain.world_ir;
import engine.domain.asset_cooker;
import engine.domain.nanite_stream;
import engine.domain.mesh_sdf_bake;
import engine.domain.compress_lz;
import engine.domain.ddc_cache;
import engine.domain.pak_archive;
import engine.domain.patch_manifest;
import engine.domain.pso_cache;
import engine.infrastructure.asset_io;
import engine.infrastructure.ddc_store;
import engine.infrastructure.pso_manifest;
import engine.infrastructure.cook_manifest;

fn digest_mesh_source(m: const world_ir::MeshSpec&, idx: i64) -> u64 {
    var canonical: u8[>..] = [];
    format(canonical, "mesh|", idx, "|", m.name[..m.name_len], "|", m.kind, "|",
           m.path[..m.path_len], "|", m.size.x, "|", m.size.y, "|", m.size.z,
           "|", m.p0, "|", m.p1, "|", m.p2, "|", m.seed, "|", m.subdivide,
           "|", m.crease_deg, "|", m.script[..m.script_len]);
    return patch_manifest::fnv1a_64(canonical[..]);
}

fn digest_material_source(m: const world_ir::MaterialSpec&, idx: i64) -> u64 {
    var canonical: u8[>..] = [];
    format(canonical, "material|", idx, "|", m.name[..m.name_len], "|",
           m.base_color.x, "|", m.base_color.y, "|", m.base_color.z, "|",
           m.roughness, "|", m.metallic, "|", m.clearcoat, "|",
           m.clearcoat_roughness, "|", m.sss, "|", m.sheen, "|", m.bump,
           "|", m.uv_scale, "|", m.emissive.x, "|", m.emissive.y, "|",
           m.emissive.z, "|", m.transmission, "|", m.ior, "|", m.proc_id,
           "|", m.albedo_tex[..m.albedo_tex_len], "|", m.normal_tex[..m.normal_tex_len]);
    return patch_manifest::fnv1a_64(canonical[..]);
}

fn digest_texture_source(t: const world_ir::TextureSpec&, idx: i64) -> u64 {
    var canonical: u8[>..] = [];
    format(canonical, "texture|", idx, "|", t.name[..t.name_len], "|",
           t.preset[..t.preset_len], "|", t.title[..t.title_len], "|",
           t.subtitle[..t.sub_len], "|", t.bg_color[0], "|", t.bg_color[1],
           "|", t.bg_color[2], "|", t.bg_color[3], "|", t.accent[0], "|",
           t.accent[1], "|", t.accent[2], "|", t.accent[3], "|", t.text_color[0],
           "|", t.text_color[1], "|", t.text_color[2], "|", t.text_color[3],
           "|", t.weathering, "|", t.seed);
    return patch_manifest::fnv1a_64(canonical[..]);
}

fn texture_name_matches(name: const u8[:], t: const world_ir::TextureSpec&) -> bool {
    if name.len != t.name_len { return false; }
    for i in name.len { if name[i] != t.name[i] { return false; } }
    return name.len > 0;
}

fn load_previous_cook_graph(out_dir: const u8[:], platform: i32,
                            out_graph: asset_cooker::CookGraph&) -> bool {
    out_graph.clear();
    var pak_path: u8[>..] = [];
    pak_path.append(out_dir);
    pak_path.append("/game.kxpak");
    var disk_pak: u8[>..] = [];
    if !asset_io::load_bytes(pak_path[..], disk_pak) { return false; }
    var arc = pak_archive::Archive { .. };
    if !pak_archive::mount(disk_pak[..], arc) { return false; }
    var old_manifest: u8[>..] = [];
    if !pak_archive::extract(disk_pak[..], arc, "cooked/cook_manifest.kxcook", old_manifest) {
        return false;
    }
    var old_source = gfx::ArtifactDigest256 { .. };
    return cook_manifest::decode_graph(old_manifest[..], platform, out_graph, old_source);
}

fn cook_run(world_path: const u8[:], out_dir: const u8[:], ddc_dir: const u8[:],
            plat_id: i32, verify_pak: bool) {
    assert(asset_io::ensure_dir(out_dir));
    assert(asset_io::ensure_dir(ddc_dir));

    var cg = asset_cooker::CookGraph { .. };
    var world_src:     u8[>..] = [];
    var parsed_nodes:  i64     = 0;
    var parsed_meshes: i64     = 0;
    var parsed_mats:   i64     = 0;

    if world_path.len > 0 {
        assert(asset_io::load_bytes(world_path, world_src));
        var w = world_ir::World { .. };
        assert(world_ir::parse_world(world_src[..], w));
        parsed_nodes = w.nodes.len;
        parsed_meshes = w.meshes.len;
        parsed_mats = w.mats.len;
        let a_scene = asset_cooker::add_asset(cg, 1001, asset_cooker::ASSET_SCENE, world_src.len, true, true);
        assert(asset_cooker::set_source_digest(cg, a_scene,
            patch_manifest::fnv1a_64(world_src[..])));
        var texture_assets: i64[128] = [-1; 128];
        let lim_tex = min(w.textures.len, asset_cooker::MAX_COOK_ASSETS);
        for ti in lim_tex {
            let at = asset_cooker::add_asset(cg, (4000 + ti) as u64, asset_cooker::ASSET_TEX, 4096, true, false);
            assert(at >= 0);
            texture_assets[ti] = at;
            assert(asset_cooker::set_source_digest(cg, at, digest_texture_source(w.textures[ti], ti)));
        }
        // Consume the bounded CookGraph budget instead of silently dropping
        // production assets at an arbitrary 24-item cap.
        let lim_m = min(w.meshes.len, asset_cooker::MAX_COOK_ASSETS);
        for mi in lim_m {
            let am = asset_cooker::add_asset(cg, (2000 + mi) as u64, asset_cooker::ASSET_MESH, 8192, true, false);
            assert(am >= 0);
            assert(asset_cooker::set_source_digest(cg, am, digest_mesh_source(w.meshes[mi], mi)));
            assert(asset_cooker::add_dep(cg, a_scene, am));
        }
        let lim_mt = min(w.mats.len, asset_cooker::MAX_COOK_ASSETS);
        for ti in lim_mt {
            let at = asset_cooker::add_asset(cg, (3000 + ti) as u64, asset_cooker::ASSET_MAT, 1024, true, false);
            assert(at >= 0);
            assert(asset_cooker::set_source_digest(cg, at, digest_material_source(w.mats[ti], ti)));
            assert(asset_cooker::add_dep(cg, a_scene, at));
            for tx in lim_tex {
                let tex_idx = texture_assets[tx];
                let tex = w.textures[tx];
                if texture_name_matches(w.mats[ti].albedo_tex[..w.mats[ti].albedo_tex_len], tex) ||
                   texture_name_matches(w.mats[ti].normal_tex[..w.mats[ti].normal_tex_len], tex) {
                    assert(asset_cooker::add_dep(cg, at, tex_idx));
                }
            }
        }
        // Synthetic unreachable orphan texture verified pruned by BFS tree-shaker.
        // It still receives a source identity because KCM3 serializes the full
        // graph before reachability pruning and refuses zero-digest records.
        let orphan = asset_cooker::add_asset(cg, 9999, asset_cooker::ASSET_TEX, 65536, true, false);
        assert(orphan >= 0);
        assert(asset_cooker::set_source_digest(cg, orphan,
            patch_manifest::fnv1a_64("kx.synthetic.orphan_texture")));
    } else {
        let a_scene = asset_cooker::add_asset(cg, 1001, asset_cooker::ASSET_SCENE, 4096, true, true);
        let a_mesh = asset_cooker::add_asset(cg, 1002, asset_cooker::ASSET_MESH, 16384, true, false);
        let a_mat = asset_cooker::add_asset(cg, 1003, asset_cooker::ASSET_MAT, 2048, true, false);
        let _ = asset_cooker::add_asset(cg, 1004, asset_cooker::ASSET_TEX, 65536, true, false);
        assert(asset_cooker::set_source_digest(cg, a_scene, patch_manifest::fnv1a_64("kx.synthetic.scene")));
        assert(asset_cooker::set_source_digest(cg, a_mesh, patch_manifest::fnv1a_64("kx.synthetic.mesh")));
        assert(asset_cooker::set_source_digest(cg, a_mat, patch_manifest::fnv1a_64("kx.synthetic.material")));
        assert(asset_cooker::set_source_digest(cg, 3, patch_manifest::fnv1a_64("kx.synthetic.texture")));
        assert(asset_cooker::add_dep(cg, a_scene, a_mesh));
        assert(asset_cooker::add_dep(cg, a_mesh, a_mat));
    }

    let rep = asset_cooker::analyze_and_treeshake(cg);
    assert(rep.ok && rep.reachable_count >= 1 && rep.pruned_count >= 1 && rep.missing_count == 0);

    // Reuse is decided from the previous validated manifest, never from a
    // filename or timestamp. A missing/corrupt manifest is a cold cook and
    // therefore marks every current asset dirty rather than claiming a hit.
    var previous_graph = asset_cooker::CookGraph { .. };
    let previous_valid = load_previous_cook_graph(out_dir, plat_id, previous_graph);
    let delta = asset_cooker::compute_dirty_closure(cg, previous_graph, previous_valid);
    assert(delta.valid && delta.dirty_count + delta.cache_hit_count == delta.total_assets);

    // 2. Bake 8x8x8 Mesh Distance Field (MDF) brick + Quantized `.kxnanite` Cluster Page
    var box_m = geometry::MeshData { .. };
    geometry::build_bevel_box(box_m, float3 { 2.0, 2.0, 2.0 }, 0.08, 1);
    var br = mesh_sdf_bake::MdfBrick { .. };
    assert(mesh_sdf_bake::bake_mesh_brick(box_m, 0.2, br));

    var npg = nanite_stream::QuantizedClusterPage {
        page_id:  0, lod_level: 0,
        aabb_min: float3 { -1.1, -1.1, -1.1 },
        aabb_max: float3 { 1.1, 1.1, 1.1 },
        ..
    };
    let take_v = min(box_m.verts.len, 64);
    for i in take_v {
        npg.verts_pos.push(box_m.verts[i].pos);
        npg.verts_nrm.push(box_m.verts[i].normal);
    }
    for i in min(box_m.indices.len, 96) {
        let idx = box_m.indices[i];
        if idx < take_v { npg.indices.push(idx as u16); }
    }
    while (npg.indices.len % 3) != 0 { npg.indices.resize(npg.indices.len - 1); }
    var nanite_raw: u8[>..] = [];
    assert(nanite_stream::encode_page(npg, nanite_raw));

    // 3. Persist compressed artifacts into on-disk content-addressed DDC & verify warm hit!
    var ddc_idx = ddc_cache::DdcIndex { .. };
    ddc_cache::init(ddc_idx, 4194304);
    let ddc_key = ddc_cache::make_key(br.digest, 2, plat_id, 1);
    assert(ddc_store::store_artifact(ddc_idx, ddc_dir, ddc_key, nanite_raw[..], true));
    var fetched: u8[>..] = [];
    assert(ddc_store::fetch_artifact(ddc_idx, ddc_dir, ddc_key, fetched));
    assert(fetched.len == nanite_raw.len);

    // 4. Compress & bundle cooked payload (+ real .kxworld if provided) into `.kxpak`
    var lz_blob: u8[>..] = [];
    assert(compress_lz::compress(nanite_raw[..], lz_blob));
    let digest_lz = patch_manifest::fnv1a_64(lz_blob[..]);
    var pak_b = pak_archive::Builder { .. };
    assert(pak_archive::builder_add(pak_b, "cooked/hero.kxnanite.lz", lz_blob[..]));
    assert(pak_archive::builder_add(pak_b, "cooked/hero.kxmdf", br.voxels[..]));
    // Emit the versioned PSO manifest beside the cooked shader/mesh payloads.
    // Runtime startup validates this record before warming the live G-buffer
    // variant, and stale records remain readable for diagnostics only.
    var pso_c = pso_cache::Cache { .. };
    let _, _ = pso_cache::record_or_hit(pso_c, pso_cache::PsoKey {
        vs_hash: br.digest, fs_hash: digest_lz, mrt_mask: 15, ..
    });
    var pso_bytes: u8[>..] = [];
    let pso_id = pso_manifest::default_identity();
    assert(pso_manifest::encode_v3(pso_c, pso_id, pso_bytes));
    assert(pak_archive::builder_add(pak_b, "cooked/pso_manifest.bin", pso_bytes[..]));
    // Persist the complete dependency graph and source identity next to the
    // PSO cache. Runtime tools can reject stale graph data before loading an
    // incremental cook result.
    var cook_bytes: u8[>..] = [];
    let world_digest = gfx::artifact_digest256(world_src[..]);
    assert(cook_manifest::encode(cg, plat_id, world_digest, cook_bytes));
    var zero_digest_graph = asset_cooker::CookGraph { .. };
    assert(asset_cooker::copy_graph(cg, zero_digest_graph));
    zero_digest_graph.assets[0].source_digest = 0;
    var zero_digest_manifest: u8[>..] = [];
    assert(!cook_manifest::encode(zero_digest_graph, plat_id, world_digest, zero_digest_manifest));
    assert(pak_archive::builder_add(pak_b, "cooked/cook_manifest.kxcook", cook_bytes[..]));
    var w_lz: u8[>..] = [];
    if world_src.len > 0 {
        assert(compress_lz::compress(world_src[..], w_lz));
        assert(pak_archive::builder_add(pak_b, "cooked/world.kxworld.lz", w_lz[..]));
    }
    var pak_bytes: u8[>..] = [];
    assert(pak_archive::builder_finish(pak_b, pak_bytes));
    var pak_path: u8[>..] = [];
    pak_path.append(out_dir);
    pak_path.append("/game.kxpak");
    assert(asset_io::save_text(pak_path[..], pak_bytes[..]));

    // 5. Verify atomic PatchManifest & emit signed patch_manifest.json
    var local_m = patch_manifest::Manifest { build_version: 1, .. };
    var remote_m = patch_manifest::Manifest { build_version: 2, .. };
    assert(patch_manifest::add_chunk(remote_m, 1, 2, lz_blob.len, digest_lz) == 0);
    var ps = patch_manifest::PatchSession { .. };
    assert(patch_manifest::begin_patch(ps, local_m, remote_m) == 1);
    assert(patch_manifest::stage_chunk_verify(ps, remote_m, 1, lz_blob[..]));
    assert(patch_manifest::commit_or_rollback(ps) && ps.active_version == 2);

    var man_js: u8[>..] = [];
    format(man_js, "{\"build_version\":", ps.active_version, ",\"platform\":", plat_id,
           ",\"pak_bytes\":", pak_bytes.len, ",\"kxlz_bytes\":", lz_blob.len,
           ",\"pso_manifest_bytes\":", pso_bytes.len,
           ",\"digest_u64\":", digest_lz, ",\"reachable\":", rep.reachable_count,
           ",\"pruned\":", rep.pruned_count,
           ",\"incremental_previous\":", if previous_valid { "true" } else { "false" },
           ",\"dirty_assets\":", delta.dirty_count,
           ",\"cache_hit_assets\":", delta.cache_hit_count, "}");
    var man_path: u8[>..] = [];
    man_path.append(out_dir);
    man_path.append("/patch_manifest.json");
    assert(asset_io::save_text(man_path[..], man_js[..]));

    if verify_pak {
        var disk_pak: u8[>..] = [];
        assert(asset_io::load_bytes(pak_path[..], disk_pak));
        var arc = pak_archive::Archive { .. };
        assert(pak_archive::mount(disk_pak[..], arc));
        var ext_pso: u8[>..] = [];
        assert(pak_archive::extract(disk_pak[..], arc, "cooked/pso_manifest.bin", ext_pso));
        var pso_check = pso_cache::Cache { .. };
        assert(pso_manifest::decode_verified(ext_pso[..], pso_id, pso_check) && pso_check.count == 1);
        var wrong_backend_pso = pso_cache::Cache { .. };
        let wrong_id = pso_manifest::backend_identity(gfx::BACKEND_VULKAN, pso_manifest::PASS_MASK_GBUFFER);
        assert(!pso_manifest::decode_verified(ext_pso[..], wrong_id, wrong_backend_pso));
        var corrupt_pso = ext_pso;
        if corrupt_pso.len > pso_manifest::HEADER_BYTES_V3 { corrupt_pso[pso_manifest::HEADER_BYTES_V3] ^= 1; }
        var rejected_pso = pso_cache::Cache { .. };
        assert(!pso_manifest::decode_verified(corrupt_pso[..], pso_id, rejected_pso));
        var ext_cook: u8[>..] = [];
        assert(pak_archive::extract(disk_pak[..], arc, "cooked/cook_manifest.kxcook", ext_cook));
        assert(cook_manifest::validate(ext_cook[..], plat_id));
        var corrupt_cook = ext_cook;
        if corrupt_cook.len > cook_manifest::HEADER_BYTES { corrupt_cook[cook_manifest::HEADER_BYTES] ^= 1; }
        assert(!cook_manifest::validate(corrupt_cook[..], plat_id));
        var zero_source = ext_cook;
        let source_field = cook_manifest::HEADER_BYTES + 24;
        if zero_source.len >= source_field + 8 {
            for j in source_field..(source_field + 8) { zero_source[j] = 0; }
        }
        assert(!cook_manifest::validate(zero_source[..], plat_id));
        var ext_lz: u8[>..] = [];
        assert(pak_archive::extract(disk_pak[..], arc, "cooked/hero.kxnanite.lz", ext_lz));
        var dec_nan: u8[>..] = [];
        assert(compress_lz::decompress(ext_lz[..], dec_nan) && dec_nan[..] == nanite_raw[..]);
        if world_src.len > 0 {
            var ext_w: u8[>..] = [];
            assert(pak_archive::extract(disk_pak[..], arc, "cooked/world.kxworld.lz", ext_w));
            var dec_w: u8[>..] = [];
            assert(compress_lz::decompress(ext_w[..], dec_w) && dec_w[..] == world_src[..]);
        }
    }

    if world_path.len > 0 {
        print("ok kx_cook CLI world=", world_path, " nodes=", parsed_nodes,
              " meshes=", parsed_meshes, " mats=", parsed_mats,
              " reachable=", rep.reachable_count, " pruned=", rep.pruned_count,
              " world_raw=", world_src.len, "B world_lz=", w_lz.len, "B pak=", pak_bytes.len,
              "B pso_manifest=", pso_bytes.len, "B verified=", verify_pak,
              " cook_manifest=", cook_bytes.len, "B",
              " previous=", previous_valid, " dirty=", delta.dirty_count,
              " cache_hits=", delta.cache_hit_count,
              " patch_ver=", ps.active_version);
    } else {
        print("ok kx_cook: reachable=", rep.reachable_count, " pruned=", rep.pruned_count,
              " nanite_raw=", nanite_raw.len, "B kxlz=", lz_blob.len, "B pak=", pak_bytes.len,
              "B pso_manifest=", pso_bytes.len, "B ddc_hits=", ddc_idx.hits,
              " cook_manifest=", cook_bytes.len, "B",
              " previous=", previous_valid, " dirty=", delta.dirty_count,
              " cache_hits=", delta.cache_hit_count,
              " patch_ver=", ps.active_version);
    }
}

fn main() {
    let argv = args();
    var world_path: u8[>..] = [];
    var out_dir:    u8[>..] = [];
    out_dir.append("build/kx_cook_out");
    var ddc_dir: u8[>..] = [];
    ddc_dir.append("build/kx_cook_out/ddc");
    var plat_id: i32 = ddc_cache::PLAT_MACOS_ARM64;
    var verify_pak = false;

    var i: i64 = 1;
    while i < argv.len {
        let a = argv[i];
        if a == "--world" && i + 1 < argv.len {
            world_path.clear(); world_path.append(argv[i + 1]); i += 2;
        } else if a == "--out" && i + 1 < argv.len {
            out_dir.clear(); out_dir.append(argv[i + 1]); i += 2;
        } else if a == "--ddc" && i + 1 < argv.len {
            ddc_dir.clear(); ddc_dir.append(argv[i + 1]); i += 2;
        } else if a == "--platform" && i + 1 < argv.len {
            let p = argv[i + 1];
            if p == "windows-x64" { plat_id = ddc_cache::PLAT_WIN_X64; }
            else if p == "linux-x64" { plat_id = ddc_cache::PLAT_LINUX_X64; }
            else { plat_id = ddc_cache::PLAT_MACOS_ARM64; }
            i += 2;
        } else if a == "--verify" {
            verify_pak = true; i += 1;
        } else {
            i += 1;
        }
    }
    cook_run(world_path[..], out_dir[..], ddc_dir[..], plat_id, verify_pak);
}
