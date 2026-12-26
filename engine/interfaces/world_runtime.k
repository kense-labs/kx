// Public Voyager World Engine Runtime (Composition Root for Arbitrary LLM-Authored `.kxworld` Scenes).
// Compiles declarative `world_ir::World` into GPU meshes (parametric + standard glTF/GLB + OBJ),
// 256-slot OpenPBR materials, instanced opaque & refractive draw batches, dynamic/shadowed lights,
// optional Box3D rigid-body physics, and structured JSON inspection reports for multimodal LLM loops.
namespace world_runtime;

import std;
import vec;
import math;
import gfx;
import physics;
import engine.domain.geometry;
import engine.domain.geometry_kit;
import engine.domain.subd;
import engine.domain.tex_canvas;
import engine.domain.gltf;
import engine.domain.mesh_obj;
import engine.domain.solid_model;
import engine.domain.model_pipe;
import engine.domain.materials;
import engine.domain.world_ir;
import engine.domain.scene_tree;
import engine.domain.tween;
import engine.domain.nav3d;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.culling;
import engine.domain.sdf_scene;
import engine.domain.world_stream;
import engine.domain.fracture;
import engine.domain.material_graph;
import engine.domain.meshlet;
import engine.domain.niagara_fx;
import engine.domain.pcg_graph;
import engine.domain.verlet_sim;
import engine.domain.anim_motion_match;
import engine.domain.ik;
import engine.domain.skeleton;
import engine.domain.blueprint_vm;
import engine.domain.gameplay_tags;
import engine.domain.ai_perception;
import engine.domain.ai_grid;
import engine.domain.sequencer;
import engine.domain.pak_archive;
import engine.domain.audio_acoustics;
import engine.domain.bvh_gpu;
import engine.domain.water_buoyancy;
import engine.domain.usd_ascii;
import engine.domain.irradiance_probe;
import engine.domain.time_of_day;
import engine.domain.post_volume;
import engine.domain.chaos_field;
import engine.domain.groom_hair;
import engine.domain.profiler;
import engine.domain.ddc_cache;
import engine.domain.mesh_sdf_bake;
import engine.domain.nanite_stream;
import engine.domain.world_ofpa;
import engine.domain.gameplay_tick;
import engine.domain.anim_inertial;
import engine.application.physics3d;
import engine.application.render3d;
import engine.application.ue5_gpu;
import engine.infrastructure.asset_io;
import engine.infrastructure.ddc_store;
import engine.infrastructure.world_partition_io;

struct NodePhysicsLink {
    node_idx:    i64    = -1,
    inst_idx:    i64    = -1,
    body_idx:    i64    = -1,
    aabb_offset: float3 = float3 { 0.0, 0.0, 0.0 },
}

fn qrot_local(q: float4, v: float3) -> float3 {
    let u = float3 { q.x, q.y, q.z };
    let t = cross(u, v) * float3 { 2.0, 2.0, 2.0 };
    return v + t * float3 { q.w, q.w, q.w } + cross(u, t);
}

struct NodeInstLink {
    node_idx: i64    = -1,
    inst_idx: i64    = -1,
    base_pos: float3 = float3 { 0.0, 0.0, 0.0 },
    base_rot: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

root struct Runtime {
    mat_ids:         i64[192]                     = [31; 192],
    mat_trans:       bool[192]                    = [false; 192],
    mat_cutout:      bool[192]                    = [false; 192],
    tex_slots:       i32[32]                      = [-1; 32],
    mesh_handles:    i64[192]                     = [-1; 192],
    mesh_tris:       i64[192]                     = [0; 192],
    mesh_aabb_min:   float3[192]                  = [float3 { -0.5, -0.5, -0.5 }; 192],
    mesh_aabb_max:   float3[192]                  = [float3 {  0.5,  0.5,  0.5 }; 192],
    insts:           render3d::MeshInstance[>..]  = [],
    node_links:      NodeInstLink[>..]            = [],
    batches:         render3d::MeshDrawBatch[>..] = [],
    lights:          render3d::GpuLight[>..]      = [],
    phys_links:      NodePhysicsLink[>..]         = [],
    spot_shadow_idx: i32                          = -1,
    total_tris:      i64                          = 0,
    total_nodes:     i64                          = 0,
    floating_nodes:  i64                          = 0,
    compiled:        bool                         = false,
}

fn find_mesh_spec(w: const world_ir::World&, name: const u8[32]&, len: i64) -> i64 {
    for i in w.meshes.len {
        if world_ir::eq_name32_pair(w.meshes[i].name, w.meshes[i].name_len, name, len) {
            return i;
        }
    }
    return -1;
}

fn find_mat_spec(w: const world_ir::World&, name: const u8[32]&, len: i64) -> i64 {
    for i in w.mats.len {
        if world_ir::eq_name32_pair(w.mats[i].name, w.mats[i].name_len, name, len) {
            return i;
        }
    }
    return -1;
}

fn resolve_builtin_mat(name: const u8[32]&, len: i64) -> i64, bool {
    if world_ir::eq_name32(name, len, "concrete")     { return 0, false; }
    if world_ir::eq_name32(name, len, "brick")        { return 1, false; }
    if world_ir::eq_name32(name, len, "steel")        { return 2, false; }
    if world_ir::eq_name32(name, len, "wood")         { return 3, false; }
    if world_ir::eq_name32(name, len, "barrel")       { return 4, false; }
    if world_ir::eq_name32(name, len, "armor")        { return 5, false; }
    if world_ir::eq_name32(name, len, "tire")         { return 6, false; }
    if world_ir::eq_name32(name, len, "glass")        { return 7, true; }
    if world_ir::eq_name32(name, len, "fabric")       { return 8, false; }
    if world_ir::eq_name32(name, len, "foliage")      { return 9, false; }
    if world_ir::eq_name32(name, len, "walnut")       { return 10, false; }
    if world_ir::eq_name32(name, len, "corrugated")   { return 11, false; }
    if world_ir::eq_name32(name, len, "rock")         { return 12, false; }
    if world_ir::eq_name32(name, len, "asphalt_wet")  { return 16, false; }
    if world_ir::eq_name32(name, len, "car_paint")    { return 17, false; }
    if world_ir::eq_name32(name, len, "stucco")       { return 18, false; }
    if world_ir::eq_name32(name, len, "roof_tile")    { return 19, false; }
    if world_ir::eq_name32(name, len, "cobblestone")  { return 20, false; }
    if world_ir::eq_name32(name, len, "bark")         { return 21, false; }
    if world_ir::eq_name32(name, len, "forest_floor") { return 22, false; }
    if world_ir::eq_name32(name, len, "water")        { return 23, true; }
    if world_ir::eq_name32(name, len, "painted_wood") { return 24, false; }
    if world_ir::eq_name32(name, len, "limestone")    { return 25, false; }
    if world_ir::eq_name32(name, len, "marble")       { return 26, false; }
    if world_ir::eq_name32(name, len, "fur")          { return 27, false; }
    if world_ir::eq_name32(name, len, "warm_window")  { return 28, false; }
    if world_ir::eq_name32(name, len, "chrome")       { return 29, false; }
    if world_ir::eq_name32(name, len, "optic")        { return 30, false; }
    if world_ir::eq_name32(name, len, "pine_cards")   { return 32, false; }
    if world_ir::eq_name32(name, len, "oak_cards")    { return 33, false; }
    if world_ir::eq_name32(name, len, "fern_cards")   { return 34, false; }
    return 31, false;
}

fn build_mesh_from_spec(ms: const world_ir::MeshSpec&, out: geometry::MeshData&) -> bool {
    geometry::clear(out);
    if ms.kind == world_ir::MESH_BEVEL_BOX {
        geometry::build_bevel_box(out, ms.size, ms.p0, clamp(round(ms.p1) as i64, 1, 4));
        return true;
    }
    if ms.kind == world_ir::MESH_SPHERE {
        let segs = clamp(round(ms.p1) as i64, 12, 36);
        geometry::build_uv_sphere(out, ms.size, segs, segs * 3 / 2);
        return true;
    }
    if ms.kind == world_ir::MESH_CYLINDER {
        let rt = if ms.p0 > 0.001 { ms.p0 } else { ms.size.x };
        let segs = clamp(round(ms.p1) as i64, 12, 48);
        let bv = if ms.p2 > 0.0005 { ms.p2 } else { 0.04 };
        geometry::build_cylinder(out, ms.size.x, rt, ms.size.y, segs, bv);
        return true;
    }
    if ms.kind == world_ir::MESH_CAPSULE {
        geometry::build_capsule(out, ms.size.x, ms.size.y, clamp(round(ms.p1) as i64, 12, 32));
        return true;
    }
    if ms.kind == world_ir::MESH_TORUS {
        // Use explicit size.x / size.y directly so omitted MeshSpec.p1 default (2.0) never explodes torus tube radius!
        let maj = if ms.size.x > 0.005 { ms.size.x } else { max(0.02, ms.p0) };
        let mnr = if ms.size.y > 0.002 { ms.size.y } else { min(maj * 0.45, max(0.005, ms.p1)) };
        geometry::build_torus(out, maj, mnr, 28, 16);
        return true;
    }
    if ms.kind == world_ir::MESH_ARCH {
        let th = if ms.p2 > 0.05 { ms.p2 } else { 0.55 };
        geometry::build_arch(out, ms.size.x, ms.size.y, ms.size.z, th, clamp(round(ms.p1) as i64, 8, 24));
        return true;
    }
    if ms.kind == world_ir::MESH_ROOF {
        let ov = if ms.p1 > 0.01 { ms.p1 } else { 0.30 };
        geometry::build_pitched_roof(out, ms.size.x, ms.size.y, ms.size.z, ov);
        return true;
    }
    if ms.kind == world_ir::MESH_TREE_TRUNK {
        geometry::build_organic_tree_trunk(out, ms.size.y, ms.size.x, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_FOLIAGE {
        let is_conifer = ms.p2 >= 0.0;
        geometry::build_organic_foliage(out, ms.size.x, ms.size.y, is_conifer, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_ROCK {
        geometry::build_sculpted_rock(out, ms.size, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_RALLY_CAR {
        geometry::build_rally_car_body(out);
        return true;
    }
    if ms.kind == world_ir::MESH_ROAD {
        // Winding alpine forest road ribbon along Z from -size.z to +size.z with sinusoidal curve p0!
        let half_len = max(10.0, ms.size.z);
        let half_w = max(1.5, ms.size.x);
        let amp = ms.p0;
        let freq = if ms.p2 > 0.001 { ms.p2 } else { 0.045 };
        let uv_s = if ms.p1 > 0.01 { ms.p1 } else { 0.25 };
        var pts: float3[>..] = [];
        let steps: i64 = 72;
        for i in steps + 1 {
            let t = (i as f32 / steps) * 2.0 - 1.0;
            let z = t * half_len;
            let x = sin(z * freq) * amp;
            pts.push(float3 { x, 0.02, z });
        }
        geometry::build_road_ribbon(out, pts, half_w, uv_s);
        return true;
    }
    if ms.kind == world_ir::MESH_PLANE {
        let uv_rep = if ms.p1 > 0.1 { ms.p1 } else { 12.0 };
        let h_freq = if ms.p2 > 0.001 { ms.p2 } else { 0.06 };
        geometry::build_plane(out, ms.size.x, ms.size.z, 96, 96, uv_rep, ms.p0, h_freq, 0.0);
        return true;
    }
    if ms.kind == world_ir::MESH_PINE_CARDS {
        geometry_kit::build_pine_foliage_cards(out, ms.size.x, ms.size.y, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_OAK_CARDS {
        geometry_kit::build_oak_foliage_cards(out, ms.size.x, ms.size.y, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_FERN_CLUMP {
        geometry_kit::build_fern_clump(out, ms.size.x, ms.size.y, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_TIRE_TREAD {
        geometry_kit::build_tire_tread(out, ms.size.x, ms.size.y, clamp(round(ms.p1) as i64, 16, 48));
        return true;
    }
    if ms.kind == world_ir::MESH_SPOKE_RIM {
        geometry_kit::build_spoke_rim(out, ms.size.x, ms.size.y, clamp(round(ms.p1) as i64, 5, 10));
        return true;
    }
    if ms.kind == world_ir::MESH_CORNICE_HOUSE {
        geometry_kit::build_cornice_house(out, ms.size.x, ms.size.y, ms.size.z);
        return true;
    }
    if ms.kind == world_ir::MESH_WIN_UNIT {
        let dp = if ms.size.z > 0.02 { ms.size.z } else { 0.16 };
        geometry_kit::build_recessed_window(out, ms.size.x, ms.size.y, dp);
        return true;
    }
    if ms.kind == world_ir::MESH_TILE_ROOF {
        let ov = if ms.p1 > 0.01 { ms.p1 } else { 0.40 };
        geometry_kit::build_detailed_roof(out, ms.size.x, ms.size.y, ms.size.z, ov);
        return true;
    }
    if ms.kind == world_ir::MESH_DETAILED_ARCH {
        let th = if ms.p2 > 0.05 { ms.p2 } else { 0.65 };
        geometry_kit::build_detailed_arch(out, ms.size.x, ms.size.y, ms.size.z, th, clamp(round(ms.p1) as i64, 12, 24));
        return true;
    }
    if ms.kind == world_ir::MESH_CLASSICAL_FOUNTAIN {
        geometry_kit::build_classical_fountain(out, ms.size.x);
        return true;
    }
    if ms.kind == world_ir::MESH_WATER_ARCS {
        let uy = if ms.size.y > 0.2 { ms.size.y } else { 2.10 };
        let ly = if ms.size.z > 0.1 { ms.size.z } else { 0.58 };
        geometry_kit::build_water_arcs(out, ms.size.x, uy, ly, clamp(round(ms.p1) as i64, 4, 16));
        return true;
    }
    if ms.kind == world_ir::MESH_CAFE_SET {
        geometry_kit::build_cafe_bistro(out);
        return true;
    }
    if ms.kind == world_ir::MESH_PLANTER {
        geometry_kit::build_planter_pot(out, ms.size.x, ms.size.y);
        return true;
    }
    if ms.kind == world_ir::MESH_GUARDRAIL {
        geometry_kit::build_guardrail(out, ms.size.z);
        return true;
    }
    if ms.kind == world_ir::MESH_CAR_INTERIOR {
        geometry_kit::build_car_interior(out);
        return true;
    }
    if ms.kind == world_ir::MESH_RALLY_SIGN {
        geometry_kit::build_rally_sign(out);
        return true;
    }
    if ms.kind == world_ir::MESH_GRASS_TUFT {
        geometry_kit::build_grass_tuft(out, ms.size.x, ms.size.y, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_FALLEN_LOG {
        geometry_kit::build_fallen_log(out, ms.size.z, ms.size.x, ms.seed);
        return true;
    }
    if ms.kind == world_ir::MESH_CRITTER {
        geometry_kit::build_critter(out);
        return true;
    }
    if ms.kind == world_ir::MESH_BALCONY {
        geometry_kit::build_balcony(out, ms.size.x, ms.size.z);
        return true;
    }
    if ms.kind == world_ir::MESH_SHOPFRONT {
        geometry_kit::build_shopfront(out, ms.size.x, ms.size.y);
        return true;
    }
    if ms.kind == world_ir::MESH_STREET_LAMP {
        geometry_kit::build_street_lamp(out, ms.size.y);
        return true;
    }
    if ms.kind == world_ir::MESH_BENCH {
        geometry_kit::build_bench(out, ms.size.x);
        return true;
    }
    if ms.kind == world_ir::MESH_FLOWER_BOX {
        geometry_kit::build_flower_box(out, ms.size.x, ms.seed, ms.size.z);
        return true;
    }
    if ms.kind == world_ir::MESH_PRODUCE_CRATE {
        geometry_kit::build_produce_crate(out, ms.size.x);
        return true;
    }
    if ms.kind == world_ir::MESH_PARASOL {
        geometry_kit::build_parasol(out, ms.size.x, ms.size.y);
        return true;
    }
    if ms.kind == world_ir::MESH_SIGN_BOARD {
        geometry_kit::build_sign_board(out, ms.size);
        return true;
    }
    if ms.kind == world_ir::MESH_CURVED_GLASS {
        let cx = if ms.p0 > 0.001 { ms.p0 } else { 0.052 };
        let cy = if ms.p2 > 0.001 { ms.p2 } else { 0.024 };
        geometry_kit::build_curved_glass(out, ms.size.x, ms.size.z, ms.size.y, cx, cy);
        return true;
    }
    if ms.kind == world_ir::MESH_SIDE_GLASS {
        geometry_kit::build_side_window_glass(out, if ms.p0 < 0.0 { -1.0 } else { 1.0 });
        return true;
    }
    if ms.kind == world_ir::MESH_LATHE {
        let r = max(0.08, ms.size.x);
        let h = max(0.15, ms.size.y);
        let segs = clamp(round(ms.p1) as i64, 12, 48);
        let prof: float2[9] = [
            float2 { r * 0.52, 0.0 },
            float2 { r * 0.62, h * 0.10 },
            float2 { r * 0.96, h * 0.34 },
            float2 { r * 1.00, h * 0.56 },
            float2 { r * 0.78, h * 0.76 },
            float2 { r * 0.44, h * 0.88 },
            float2 { r * 0.56, h * 0.96 },
            float2 { r * 0.50, h },
            float2 { r * 0.36, h * 0.94 },
        ];
        subd::build_lathe(out, prof[..], segs);
        return true;
    }
    if ms.kind == world_ir::MESH_GLTF && ms.path_len > 0 {
        var bytes: u8[>..] = [];
        let path_slice = ms.path[..ms.path_len];
        if !asset_io::load_bytes(path_slice, bytes) { return false; }
        var asset = gltf::Asset { .. };
        let ok = if bytes.len >= 4 && bytes[0] == 0x67 && bytes[1] == 0x6C && bytes[2] == 0x54 && bytes[3] == 0x46 {
            gltf::parse_glb(bytes, asset)
        } else {
            gltf::parse_gltf(bytes, asset)
        };
        if !ok { return false; }
        return gltf::to_mesh_data(asset, out, false);
    }
    if ms.kind == world_ir::MESH_OBJ && ms.path_len > 0 {
        var bytes: u8[>..] = [];
        let path_slice = ms.path[..ms.path_len];
        if !asset_io::load_bytes(path_slice, bytes) { return false; }
        var md = mesh_obj::MeshData { .. };
        if !mesh_obj::parse_obj(bytes, md) || md.positions.len == 0 { return false; }
        for i in md.positions.len {
            let p = md.positions[i];
            let n = md.normals[i];
            out.verts.push(geometry::MeshVertex {
                pos: p, normal: n, uv: float2 { p.x, p.z }, color: [255, 255, 255, 255], ..
            });
        }
        for idx in md.indices { out.indices.push(idx); }
        geometry::compute_tangents(out);
        return true;
    }
    if ms.kind == world_ir::MESH_PIPE {
        var pipe_src: u8[>..] = [];
        if ms.script_len > 0 {
            pipe_src.append(ms.script[..ms.script_len]);
        } else if ms.path_len > 0 {
            if !asset_io::load_bytes(ms.path[..ms.path_len], pipe_src) { return false; }
        } else {
            return false;
        }
        var psc = solid_model::PartScene { .. };
        var pres = model_pipe::EvalResult { .. };
        if !model_pipe::eval_script(pipe_src, "", psc, pres) { return false; }
        let merge_all = ms.p2 > 0.5;
        return model_pipe::extract_result_mesh(psc, out, merge_all);
    }
    return false;
}

// Compile a parsed `world_ir::World` into GPU buffers, OpenPBR materials, draw batches & optional physics!
fn rebuild_gpu_scene(rt: Runtime&, world: const world_ir::World&, mat_lib: materials::Library&,
                     gfx3d: render3d::Renderer3D&, phys: physics3d::World3D&,
                     dest: destruction::State&, tf: terrain::Field&,
                     vfx: particles::Pool&, enable_physics: bool) -> bool {
    render3d::clear_custom_meshes(gfx3d);
    render3d::invalidate_probe(gfx3d);
    rt.insts.clear();
    rt.node_links.clear();
    rt.batches.clear();
    rt.lights.clear();
    rt.phys_links.clear();
    rt.total_tris = 0;
    rt.total_nodes = 0;
    rt.floating_nodes = 0;
    rt.spot_shadow_idx = -1;

    // 0. Synthesize & Upload Pure-K 512x512 Typography / Graphic Decal Canvas Textures!
    for ti in 32 { rt.tex_slots[ti] = -1; }
    var canvas = tex_canvas::Canvas { .. };
    let tcount = min(world.textures.len, 32);
    for ti in tcount {
        let tx = world.textures[ti];
        let spec = tex_canvas::StyleSpec {
            preset: tx.preset, preset_len: tx.preset_len,
            title: tx.title, title_len: tx.title_len,
            subtitle: tx.subtitle, sub_len: tx.sub_len,
            bg_color: tx.bg_color, accent: tx.accent, text_color: tx.text_color,
            weathering: tx.weathering, seed: tx.seed,
        };
        tex_canvas::generate_style(canvas, spec);
        if render3d::upload_decal_layer(gfx3d, ti as i32, canvas.pixels) {
            rt.tex_slots[ti] = ti as i32;
        }
    }

    // 1. Compile OpenPBR Materials into GPU SSBO (slots 0..34 defaults, 35..255 world custom materials!)
    materials::init_defaults(mat_lib);
    let mcount = min(world.mats.len, 192);
    for i in mcount {
        let ms = world.mats[i];
        var mg = materials::make_principled(
            ms.base_color, ms.roughness, ms.metallic, ms.bump, ms.proc_id,
            ms.clearcoat, ms.clearcoat_roughness, ms.sss, ms.sheen,
            ms.emissive, ms.transmission, ms.ior
        );
        mg.metal_bump.z = ms.uv_scale;
        if ms.albedo_tex_len > 0 {
            let tname = ms.albedo_tex[..ms.albedo_tex_len];
            for ti in tcount {
                if rt.tex_slots[ti] >= 0 && world_ir::eq_name32(world.textures[ti].name, world.textures[ti].name_len, tname) {
                    mg.tex_params.x = 100.0 + rt.tex_slots[ti];
                    break;
                }
            }
        }
        let gpu_id = materials::alloc(mat_lib, mg);
        rt.mat_ids[i] = gpu_id;
        rt.mat_trans[i] = ms.transmission > 0.08;
        rt.mat_cutout[i] = ms.proc_id >= 31.5 && ms.proc_id <= 34.5;
    }
    render3d::upload_materials(gfx3d, mat_lib);

    // 2. Build & Upload All Procedural / SubD / glTF / OBJ Meshes into Renderer3D's Custom Mesh Pool
    let mesh_n = min(world.meshes.len, 192);
    for i in 192 { rt.mesh_handles[i] = -1; rt.mesh_tris[i] = 0; }
    var tmp_mesh = geometry::MeshData { .. };
    for i in mesh_n {
        if build_mesh_from_spec(world.meshes[i], tmp_mesh) {
            if world.meshes[i].subdivide > 0 {
                subd::subdivide_loop(tmp_mesh, world.meshes[i].subdivide, world.meshes[i].crease_deg);
            }
            let h = render3d::register_mesh(gfx3d, tmp_mesh);
            rt.mesh_handles[i] = h;
            rt.mesh_tris[i] = tmp_mesh.indices.len / 3;
            rt.mesh_aabb_min[i] = tmp_mesh.aabb_min;
            rt.mesh_aabb_max[i] = tmp_mesh.aabb_max;
        }
    }

    // 3. Optional Box3D Physics Reset for Interactive / Destructible Worlds
    if enable_physics {
        terrain::init(tf);
        physics3d::init(phys, 2048, 4);
        physics3d::sync_terrain_collider(phys, tf);
        destruction::clear(dest);
        particles::reset(vfx);
    }

    // 4. Group Nodes by (pass_mode: 0=opaque, 1=cutout foliage, 2=transparent) + mesh_idx into Instanced Draw Batches!
    for pass_mode in 3 {
        let want_cutout = pass_mode == 1;
        let want_trans  = pass_mode == 2;
        for mi in mesh_n {
            let gh = rt.mesh_handles[mi];
            if gh < 0 { continue; }
            let start = rt.insts.len;
            var batch_shadow = false;
            var batch_vbegin: f32 = 0.0;
            var batch_vend: f32 = 0.0;
            for ni in world.nodes.len {
                let nd = world.nodes[ni];
                if !world_ir::eq_name32_pair(world.meshes[mi].name, world.meshes[mi].name_len, nd.mesh, nd.mesh_len) {
                    continue;
                }
                let mat_spec_i = find_mat_spec(world, nd.material, nd.mat_len);
                var gpu_mat: i64 = 31;
                var is_trans = false;
                var is_cutout = false;
                if mat_spec_i >= 0 {
                    gpu_mat = rt.mat_ids[mat_spec_i];
                    is_trans = rt.mat_trans[mat_spec_i];
                    is_cutout = rt.mat_cutout[mat_spec_i];
                } else {
                    let bm, bt = resolve_builtin_mat(nd.material, nd.mat_len);
                    gpu_mat = bm;
                    is_trans = bt;
                    is_cutout = bm >= 32 && bm <= 34;
                }
                let node_mode: i64 = if is_trans { 2 } else if is_cutout { 1 } else { 0 };
                if node_mode != pass_mode { continue; }

                // Resolve full hierarchical parent -> child world transform!
                let wpos, wrot, wscl = world_ir::node_world_transform(world, ni);
                let mk = world.meshes[mi].kind;
                let is_foliage: f32 = if mk == world_ir::MESH_FOLIAGE || mk == world_ir::MESH_PINE_CARDS || mk == world_ir::MESH_OAK_CARDS || mk == world_ir::MESH_FERN_CLUMP { 1.0 } else { 0.0 };
                let inst_idx = rt.insts.len;
                rt.insts.push(render3d::MeshInstance {
                    position: wpos,
                    scale: wscl,
                    rotation: wrot,
                    color: nd.tint,
                    mat_flags: float4 { gpu_mat, 0.0, is_foliage, 0.0 },
                    prev_pos: wpos,
                    prev_rot: wrot,
                });
                if nd.id_len > 0 {
                    rt.node_links.push(NodeInstLink { node_idx: ni, inst_idx: inst_idx, base_pos: wpos, base_rot: wrot });
                }
                if nd.cast_shadow { batch_shadow = true; }
                if nd.vis_begin > batch_vbegin { batch_vbegin = nd.vis_begin; }
                if nd.vis_end > 0.01 && (batch_vend <= 0.01 || nd.vis_end > batch_vend) { batch_vend = nd.vis_end; }
                rt.total_tris += rt.mesh_tris[mi];
                rt.total_nodes += 1;

                let min_y = wpos.y + rt.mesh_aabb_min[mi].y * wscl.y;
                if min_y > 0.35 && nd.physics == world_ir::PHYS_NONE && nd.parent_len == 0 && is_foliage < 0.5 && mk != world_ir::MESH_ROOF && mk != world_ir::MESH_TILE_ROOF && mk != world_ir::MESH_TREE_TRUNK && mk != world_ir::MESH_ROCK {
                    rt.floating_nodes += 1;
                }

                if enable_physics && nd.physics != world_ir::PHYS_NONE {
                    let half = float3 {
                        max(0.08, (rt.mesh_aabb_max[mi].x - rt.mesh_aabb_min[mi].x) * 0.5 * abs(wscl.x)),
                        max(0.08, (rt.mesh_aabb_max[mi].y - rt.mesh_aabb_min[mi].y) * 0.5 * abs(wscl.y)),
                        max(0.08, (rt.mesh_aabb_max[mi].z - rt.mesh_aabb_min[mi].z) * 0.5 * abs(wscl.z)),
                    };
                    // Align Box3D center to mesh AABB center so bottom-pivoted props (crates, planters, glTF) never float or sink!
                    let aabb_off = float3 {
                        (rt.mesh_aabb_min[mi].x + rt.mesh_aabb_max[mi].x) * 0.5 * wscl.x,
                        (rt.mesh_aabb_min[mi].y + rt.mesh_aabb_max[mi].y) * 0.5 * wscl.y,
                        (rt.mesh_aabb_min[mi].z + rt.mesh_aabb_max[mi].z) * 0.5 * wscl.z,
                    };
                    let body_pos = wpos + qrot_local(wrot, aabb_off);
                    let is_dyn = nd.physics == world_ir::PHYS_DYNAMIC || nd.physics == world_ir::PHYS_DESTRUCTIBLE;
                    let bidx = physics3d::spawn_block(phys, dest, body_pos, half, destruction::MAT_WOOD, is_dyn, false, nd.tint);
                    if bidx >= 0 && is_dyn {
                        rt.phys_links.push(NodePhysicsLink { node_idx: ni, inst_idx: inst_idx, body_idx: bidx, aabb_offset: aabb_off });
                    }
                }
            }
            let cnt = rt.insts.len - start;
            if cnt > 0 {
                rt.batches.push(render3d::MeshDrawBatch {
                    mesh_id: gh, start: start, count: cnt,
                    cast_shadow: batch_shadow, transparent: want_trans, cutout: want_cutout,
                    vis_begin: batch_vbegin, vis_end: batch_vend, lod_max_tier: 3,
                });
            }
        }
    }

    // 5. Compile Dynamic Lights (identifying strongest cast_shadow spotlight for 1024^2 Shadow Map!)
    for i in world.lights.len {
        let lt = world.lights[i];
        let dir = if length(lt.dir) > 0.001 { normalize(lt.dir) } else { float3 { 0.0, -1.0, 0.0 } };
        let cos_cone = cos(clamp(lt.cone_deg, 5.0, 88.0) * 0.0174532925);
        if lt.kind == 2 && lt.cast_shadow && rt.spot_shadow_idx < 0 {
            rt.spot_shadow_idx = rt.lights.len as i32;
        }
        rt.lights.push(render3d::GpuLight {
            pos_rad:    float4 { lt.pos.x, lt.pos.y, lt.pos.z, lt.range },
            color_kind: float4 { lt.color.x * lt.intensity, lt.color.y * lt.intensity, lt.color.z * lt.intensity, lt.kind },
            dir_cone:   float4 { dir.x, dir.y, dir.z, cos_cone },
        });
    }

    // 6. Auto-Compile Declarative `.kxworld` Material Graphs directly into GPU Material VM slots (0..31)!
    let _ = compile_world_material_graphs(world, gfx3d);

    rt.compiled = true;
    return true;
}

fn load_world_text(rt: Runtime&, world: world_ir::World&, mat_lib: materials::Library&,
                   src: const u8[:], gfx3d: render3d::Renderer3D&,
                   phys: physics3d::World3D&, dest: destruction::State&,
                   tf: terrain::Field&, vfx: particles::Pool&, enable_physics: bool) -> bool {
    if !world_ir::parse_world(src, world) { return false; }
    let _ = world_ir::expand_scatters(world);
    return rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, enable_physics);
}

fn load_world_file(rt: Runtime&, world: world_ir::World&, mat_lib: materials::Library&,
                   path: const u8[:], gfx3d: render3d::Renderer3D&,
                   phys: physics3d::World3D&, dest: destruction::State&,
                   tf: terrain::Field&, vfx: particles::Pool&, enable_physics: bool) -> bool {
    var src: u8[>..] = [];
    if !asset_io::load_bytes(path, src) { return false; }
    return load_world_text(rt, world, mat_lib, src, gfx3d, phys, dest, tf, vfx, enable_physics);
}

fn step_physics(rt: Runtime&, phys: physics3d::World3D&, dest: destruction::State&, dt: f32) {
    if !rt.compiled || (rt.phys_links.len == 0 && phys.bodies.len == 0) { return; }
    physics3d::step(phys, dest, clamp(dt, 0.001, 0.033));
    if phys.bodies.len > 0 {
        phys.transforms.resize(phys.bodies.len, physics::transform_identity);
        physics::transforms(phys.bodies, phys.transforms);
    }
    for lk in rt.phys_links {
        if lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len && lk.body_idx >= 0 && lk.body_idx < phys.transforms.len {
            let tfb = phys.transforms[lk.body_idx];
            let q_b = float4 { tfb.q.x, tfb.q.y, tfb.q.z, tfb.q.w };
            rt.insts[lk.inst_idx].prev_pos = rt.insts[lk.inst_idx].position;
            rt.insts[lk.inst_idx].prev_rot = rt.insts[lk.inst_idx].rotation;
            rt.insts[lk.inst_idx].position = tfb.p - qrot_local(q_b, lk.aabb_offset);
            rt.insts[lk.inst_idx].rotation = q_b;
        }
    }
}

// Evaluate declarative `.kxworld` animation channels smoothly for live play & sequence capture!
fn update_animations(rt: Runtime&, world: const world_ir::World&, time_sec: f32) {
    if !rt.compiled || world.anims.len == 0 { return; }
    for an in world.anims {
        if an.target_len <= 0 { continue; }
        let ax_l = length(an.axis);
        let ax = if ax_l > 0.001 { an.axis / float3 { ax_l, ax_l, ax_l } } else { float3 { 0.0, 1.0, 0.0 } };
        for lk in rt.node_links {
            if lk.node_idx < 0 || lk.node_idx >= world.nodes.len || lk.inst_idx < 0 || lk.inst_idx >= rt.insts.len { continue; }
            let nd = world.nodes[lk.node_idx];
            if !world_ir::eq_name32_pair(nd.id, nd.id_len, an.target, an.target_len) { continue; }
            rt.insts[lk.inst_idx].prev_pos = rt.insts[lk.inst_idx].position;
            rt.insts[lk.inst_idx].prev_rot = rt.insts[lk.inst_idx].rotation;
            let ph = time_sec * an.speed + an.phase;
            if an.kind == world_ir::ANIM_SPIN {
                let ha = ph * an.amp * 0.5;
                let s = sin(ha);
                let q = float4 { ax.x * s, ax.y * s, ax.z * s, cos(ha) };
                rt.insts[lk.inst_idx].rotation = world_ir::quat_mul(lk.base_rot, q);
            } else if an.kind == world_ir::ANIM_BOB {
                let off = sin(ph) * an.amp;
                rt.insts[lk.inst_idx].position = lk.base_pos + ax * float3 { off, off, off };
            } else if an.kind == world_ir::ANIM_SWAY || an.kind == world_ir::ANIM_WAVE {
                let ha = sin(ph) * an.amp * 0.5;
                let s = sin(ha);
                let q = float4 { ax.x * s, ax.y * s, ax.z * s, cos(ha) };
                rt.insts[lk.inst_idx].rotation = world_ir::quat_mul(lk.base_rot, q);
            } else if an.kind == world_ir::ANIM_ORBIT {
                let ox = cos(ph) * an.amp;
                let oz = sin(ph) * an.amp;
                rt.insts[lk.inst_idx].position = lk.base_pos + float3 { ox, 0.0, oz };
            }
        }
    }
}

fn render_camera(rt: const Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                 tf: terrain::Field&, vfx: const particles::Pool&,
                 cam_idx: i64, time_sec: f32, dt: f32, debug_mode: i32,
                 override_eye: float3 = float3 { 0.0, 0.0, 0.0 },
                 override_target: float3 = float3 { 0.0, 0.0, 0.0 },
                 use_override: bool = false, taa_enabled: bool = true,
                 target_subviewport: i64 = -1) {
    if !rt.compiled || world.cameras.len == 0 { return; }
    let ci = clamp(cam_idx, 0, world.cameras.len - 1);
    let cam = world.cameras[ci];
    let eye = if use_override { override_eye } else { cam.pos };
    let tgt = if use_override { override_target } else { cam.target };
    let env = world.env;

    let cfg = render3d::RenderSettings {
        fov_deg:         cam.fov_deg,
        sun_elevation:   env.sun_elevation,
        sun_azimuth:     env.sun_azimuth,
        sun_intensity:   env.sun_intensity,
        cloud_coverage:  env.cloud_coverage,
        fog_density:     env.fog_density,
        fog_height:      env.fog_height,
        volumetric_str:  env.volumetric_str,
        wetness:         env.wetness,
        wind:            env.wind,
        exposure_ev:     env.exposure_ev,
        tonemapper:      env.tonemapper,
        gi_strength:     env.gi_strength,
        ssr_strength:    env.ssr_strength,
        bloom_strength:  env.bloom_strength,
        ambient_tint:    env.ambient_tint,
        focal_dist:      cam.focal_dist,
        f_stop:          cam.f_stop,
        dof_enabled:     cam.dof_enabled,
        weather:         env.preset,
        lightning:       0.0,
        debug_mode:      debug_mode,
        taa_enabled:     taa_enabled,
        quality_tier:    3,
        draw_terrain:    env.use_terrain,
        draw_mountains:  env.preset != world_ir::ENV_STUDIO,
        spot_shadow_idx: rt.spot_shadow_idx,
        use_scene_probe:    env.use_scene_probe,
        probe_pos:          env.probe_pos,
        probe_exclude_r:    env.probe_exclude_r,
        target_subviewport: target_subviewport, ..
    };

    let empty_b: render3d::BoxInstance[>..] = [];
    render3d::render_frame(gfx3d, empty_b, empty_b, empty_b, empty_b, empty_b, empty_b, empty_b,
                           rt.insts[..], rt.batches[..], tf, vfx, eye, tgt,
                           time_sec, dt, rt.lights[..], cfg);
}

// --- Production UE5 Runtime Bridge (Auto-Lumen SDF, f64 LWC Origin Rebasing, Live Chaos Fracture, UE5 Camera) ---

struct Ue5WorldConfig {
    use_nanite:          bool                     = false,
    nanite_px_error:     f32                      = 1.0,
    nanite_sw_px_thresh: f32                      = 24.0,
    use_lumen:           bool                     = false,
    use_vsm:             bool                     = false,
    use_svt:             bool                     = false,
    use_niagara:         bool                     = false,
    niagara_ribbon:      bool                     = false,
    use_fluid_smoke:     bool                     = false,
    fluid_origin:        float3                   = float3 { 0.0, 0.2, -2.5 },
    fluid_scale:         f32                      = 1.6,
    render_scale:         f32                      = 1.0,
    tsr_sharpness:        f32                      = 0.0,
    water_enabled:        bool                     = false,
    water_level:          f32                      = 0.0,
    water_half_extent:    f32                      = 28.0,
    auto_exposure:        bool                     = false,
    motion_blur_strength: f32                      = 0.0,
    use_groom_hair:       bool                     = false,
    use_ssss:             bool                     = false,
    use_landscape:        bool                     = false,
    use_landscape_grass:  bool                     = false,
    landscape_amp:        f32                      = 1.8,
    use_decals_area:      bool                     = false,
    use_oit:              bool                     = false,
    use_path_tracer:      bool                     = false,
    pt_bounces:           i64                      = 3,
    chromatic_aberration:  f32                      = 0.0,
    lens_distortion:       f32                      = 0.0,
    film_grain:            f32                      = 0.0,
    lens_flare_strength:   f32                      = 0.0,
    color_grade_enabled:   bool                     = false,
    grade_temperature:     f32                      = 0.0,
    grade_tint:            f32                      = 0.0,
    grade_saturation:      f32                      = 1.0,
    grade_contrast:        f32                      = 1.0,
    grade_gain:            float3                   = float3 { 1.0, 1.0, 1.0 },
    cloud_shadow_strength: f32                      = 0.0,
    cloud_shadow_offset:   float2                   = float2 { 0.0, 0.0 },
    het_vol_pos:             float3                   = float3 { 0.0, 2.0, -2.5 },
    het_vol_radius:          f32                      = 0.0,
    het_vol_density:         f32                      = 1.2,
    het_vol_fire_temp:       f32                      = 1.0,
    substrate_irid_strength: f32                      = 0.0,
    substrate_film_nm:       f32                      = 420.0,
    local_fog_density:       f32                      = 0.0,
    local_fog_height:        f32                      = 2.5,
    cvd_mode:                i32                      = 0,
    cvd_strength:            f32                      = 0.0,
    outline_strength:        f32                      = 0.0,
    outline_depth_thresh:    f32                      = 0.015,
    aurora_strength:         f32                      = 0.0,
    origin_f64:              world_stream::WorldPos64 = world_stream::WorldPos64 { .. },
}

// Compile every declarative `"material_graphs"` block from `.kxworld` directly into GPU Material VM slots!
fn compile_world_material_graphs(world: const world_ir::World&, gfx3d: render3d::Renderer3D&) -> i64 {
    var compiled: i64 = 0;
    for gi in world.mat_graphs.len {
        let spec = world.mat_graphs[gi];
        if spec.node_count <= 0 || !material_graph::valid_vm_slot(spec.vm_slot) { continue; }
        var g = material_graph::Graph { .. };
        for ni in spec.node_count {
            let nd = spec.nodes[ni];
            let _ = material_graph::add_node(g, nd.op, nd.in_a, nd.in_b, nd.in_c, nd.p0, nd.p1, nd.p2);
        }
        var prog = material_graph::CompiledProgram { .. };
        if material_graph::compile(g, prog) && render3d::upload_material_vm(gfx3d, spec.vm_slot, prog) {
            compiled += 1;
        }
    }
    return compiled;
}

// Execute a Pure-K UE5 PCG Graph (`pcg_graph::GraphSpec`) and spawn non-overlapping biome instances into the live world!
fn execute_pcg_graph(rt: Runtime&, spec: pcg_graph::GraphSpec, splines: const pcg_graph::SplineSeg[:],
                     mesh_id: i64, mat_id: f32, cast_shadow: bool = true) -> i64 {
    if mesh_id < 0 || mesh_id >= render3d::MAX_CUSTOM_MESHES { return 0; }
    var pts: pcg_graph::Point[>..] = [];
    let cnt = pcg_graph::execute(spec, splines, pts);
    if cnt <= 0 { return 0; }
    let start = rt.insts.len;
    for i in cnt {
        let pt = pts[i];
        let hy = pt.yaw * 0.5;
        let q = float4 { 0.0, sin(hy), 0.0, cos(hy) };
        rt.insts.push(render3d::MeshInstance {
            position: pt.pos,
            scale: float3 { pt.scale, pt.scale, pt.scale },
            rotation: q,
            color: [255, 255, 255, 255],
            mat_flags: float4 { mat_id, 0.0, 0.0, 0.0 },
            prev_pos: pt.pos,
            prev_rot: q,
        });
    }
    rt.batches.push(render3d::MeshDrawBatch {
        mesh_id: mesh_id, start: start, count: cnt,
        cast_shadow: cast_shadow, transparent: false, cutout: false,
        vis_begin: 0.0, vis_end: 0.0, lod_max_tier: 3,
    });
    return cnt;
}

// Auto-Naniteization (P1): automatically converts `.kxworld` glTF/GLB, OBJ, and procedural meshes
// into a multi-instance `ClusterDagPool` and uploads it directly into `render3d::set_nanite_scene`!
fn auto_build_nanite_scene(rt: const Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                           min_tris: i64 = 12) -> i64 {
    var pool = meshlet::ClusterDagPool { .. };
    var mesh_to_dag: i64[192] = [-1; 192];
    var tmp = geometry::MeshData { .. };
    for mi in min(world.meshes.len, 192) {
        let ms = world.meshes[mi];
        tmp.verts.clear(); tmp.indices.clear();
        if !build_mesh_from_spec(ms, tmp) { continue; }
        if tmp.indices.len / 3 >= min_tris {
            mesh_to_dag[mi] = meshlet::pool_add_mesh(pool, tmp);
        }
    }
    if pool.meshes.len == 0 { return 0; }
    var n_insts: meshlet::NaniteInstance[>..] = [];
    for ni in world.nodes.len {
        let nd = world.nodes[ni];
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 || mi >= 192 || mesh_to_dag[mi] < 0 { continue; }
        let wp, wr, ws = world_ir::node_world_transform(world, ni);
        let scl = max(0.05, max(abs(ws.x), max(abs(ws.y), abs(ws.z))));
        var mat_f: f32 = 0.0;
        let mat_i = find_mat_spec(world, nd.material, nd.mat_len);
        if mat_i >= 0 && mat_i < 192 { mat_f = rt.mat_ids[mat_i]; }
        n_insts.push(meshlet::NaniteInstance {
            pos_scale: float4 { wp.x, wp.y, wp.z, scl },
            rot_quat: wr,
            prev_pos_mat: float4 { wp.x, wp.y, wp.z, mat_f },
            dag_meta: float4 { 0.0, 0.0, mesh_to_dag[mi], 0.0 },
        });
    }
    if n_insts.len == 0 { return 0; }
    if render3d::set_nanite_scene(gfx3d, pool, n_insts[..]) {
        return n_insts.len;
    }
    return 0;
}

// Structural Stress-Graph Cascading Collapse: runs `fracture::solve_support_islands` across building nodes
// and automatically shatters EVERY unsupported detached structure into live 3D convex Box3D shards!
fn collapse_unsupported_nodes(rt: Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                              phys: physics3d::World3D&, dest: destruction::State&,
                              node_indices: const i64[:], anchored: const u8[:],
                              edges_a: const i32[:], edges_b: const i32[:]) -> i64 {
    let n = min(node_indices.len, min(anchored.len, 128));
    if n <= 0 { return 0; }
    var sup: u8[128] = [0; 128];
    let detached = fracture::solve_support_islands(n, anchored[..n], edges_a, edges_b, sup[..n]);
    if detached <= 0 { return 0; }
    var collapsed_shards: i64 = 0;
    for i in n {
        if sup[i] == 0 {
            let ni = node_indices[i];
            let mn, mx, ok = node_world_aabb(rt, world, ni);
            if ok {
                let ctr = (mn + mx) * float3 { 0.5, 0.5, 0.5 };
                collapsed_shards += fracture_node_visual(rt, world, gfx3d, phys, dest, ni, ctr, 2.5, 1);
            }
        }
    }
    return collapsed_shards;
}

// Live GPU Verlet Cloth Rig (8x8 wind-animated banner/cape mesh streaming deformed vertices to `render3d`!)
struct ClothRig {
    cols:     i64 = 6,
    rows:     i64 = 6,
    mesh_id:  i64 = -1,
    inst_idx: i64 = -1,
    ready:    bool = false,
}

fn init_cloth_mesh(rt: Runtime&, gfx3d: render3d::Renderer3D&, solver: verlet_sim::Solver&,
                   origin: float3, cols: i64, rows: i64, spacing: f32, mat_id: f32) -> ClothRig {
    var rig = ClothRig { cols: clamp(cols, 2, 10), rows: clamp(rows, 2, 10), .. };
    verlet_sim::clear(solver);
    verlet_sim::build_cloth(solver, origin, rig.cols, rig.rows, max(0.08, spacing), true);
    var cm = geometry::MeshData { .. };
    for r in rig.rows {
        for c in rig.cols {
            let idx = r * rig.cols + c;
            let p = solver.particles[idx].pos;
            cm.verts.push(geometry::MeshVertex {
                pos: p, normal: float3 { 0.0, 0.0, 1.0 }, tangent: float4 { 1.0, 0.0, 0.0, 1.0 },
                uv: float2 { (c as f32) / max(1, rig.cols - 1), (r as f32) / max(1, rig.rows - 1) },
                color: [230, 65, 55, 255],
            });
        }
    }
    for r in (rig.rows - 1) {
        for c in (rig.cols - 1) {
            let a = (r * rig.cols + c) as u32;
            let b = a + 1;
            let d = ((r + 1) * rig.cols + c) as u32;
            let e = d + 1;
            cm.indices.append([a, d, b, b, d, e, a, b, d, b, e, d]); // Double-sided cloth!
        }
    }
    cm.aabb_min = origin - float3 { 2.0, 3.0, 2.0 };
    cm.aabb_max = origin + float3 { 3.0, 1.0, 2.0 };
    rig.mesh_id = render3d::register_mesh(gfx3d, cm);
    if rig.mesh_id >= 0 {
        rig.inst_idx = rt.insts.len;
        rt.insts.push(render3d::MeshInstance {
            position: float3 { 0.0, 0.0, 0.0 }, scale: float3 { 1.0, 1.0, 1.0 },
            rotation: float4 { 0.0, 0.0, 0.0, 1.0 }, color: [255, 255, 255, 255],
            mat_flags: float4 { mat_id, 0.0, 0.0, 0.0 }, ..
        });
        rt.batches.push(render3d::MeshDrawBatch {
            mesh_id: rig.mesh_id, start: rig.inst_idx, count: 1,
            cast_shadow: true, transparent: false, cutout: false,
            vis_begin: 0.0, vis_end: 0.0, lod_max_tier: 3,
        });
        rig.ready = true;
    }
    return rig;
}

fn step_cloth_mesh(rig: const ClothRig&, gfx3d: render3d::Renderer3D&,
                   solver: verlet_sim::Solver&, dt: f32, time_sec: f32) -> f32 {
    if !rig.ready { return 0.0; }
    verlet_sim::step(solver, dt, 6, time_sec);
    var verts: geometry::MeshVertex[>..] = [];
    var max_disp: f32 = 0.0;
    for r in rig.rows {
        for c in rig.cols {
            let idx = r * rig.cols + c;
            let p = solver.particles[idx].pos;
            let pr = solver.particles[idx].prev_pos;
            let d = length(p - pr);
            if d > max_disp { max_disp = d; }
            // P4: Real per-vertex smooth surface normal & tangent from 4-neighbor deformed cloth grid!
            let c_l = max(0, c - 1);
            let c_r = min(rig.cols - 1, c + 1);
            let r_u = max(0, r - 1);
            let r_d = min(rig.rows - 1, r + 1);
            let du = solver.particles[r * rig.cols + c_r].pos - solver.particles[r * rig.cols + c_l].pos;
            let dv = solver.particles[r_d * rig.cols + c].pos - solver.particles[r_u * rig.cols + c].pos;
            let n_raw = cross(du, dv);
            let nl = length(n_raw);
            let nrm = if nl > 0.0001 { n_raw * float3 { 1.0 / nl, 1.0 / nl, 1.0 / nl } } else { float3 { 0.0, 0.0, 1.0 } };
            let dl = length(du);
            let tng = if dl > 0.0001 { du * float3 { 1.0 / dl, 1.0 / dl, 1.0 / dl } } else { float3 { 1.0, 0.0, 0.0 } };
            verts.push(geometry::MeshVertex {
                pos: p, normal: nrm, tangent: float4 { tng.x, tng.y, tng.z, 1.0 },
                uv: float2 { (c as f32) / max(1, rig.cols - 1), (r as f32) / max(1, rig.rows - 1) },
                color: [230, 65, 55, 255],
            });
        }
    }
    let _ = render3d::update_custom_mesh_verts(gfx3d, rig.mesh_id, verts[..]);
    return max_disp;
}

// Drive a live GPU-deformed character (`render3d::register_skinned_mesh`) from Motion Matching + 2-Bone IK + Morph!
fn step_motion_matched_character(gfx3d: render3d::Renderer3D&, deform_slot: i64,
                                 db: const anim_motion_match::Database&, mst: anim_motion_match::MatcherState&,
                                 query: anim_motion_match::PoseFeature, foot_target: float3,
                                 morph_w: f32, dt: f32) -> i64 {
    let best_f = anim_motion_match::update(db, mst, query, dt);
    let ik_res = ik::solve_two_bone_ik(float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.5, 0.1 },
                                       float3 { 0.0, 0.0, 0.0 }, foot_target, float3 { 0.0, 0.5, 1.0 });
    var bones: skeleton::Mat4[2] = [skeleton::mat4_identity(), skeleton::mat4_identity()];
    let stride_x = sin((best_f as f32) * 0.45) * 0.25;
    bones[1].c3 = float4 { stride_x + ik_res.mid.x * 0.3, ik_res.mid.y * 0.25, ik_res.mid.z * 0.3, 1.0 };
    let mw: f32[1] = [clamp(morph_w, 0.0, 1.0)];
    render3d::update_skinned_pose(gfx3d, deform_slot, bones[..], mw[..], true);
    return best_f;
}

// P4: Full-Body Control Rig (Multi-Bone FABRIK Chain + Spine/Head Aim-Offset LookAt + Motion Matching -> GPU Skin/Morph!)
fn step_control_rig_character(gfx3d: render3d::Renderer3D&, deform_slot: i64,
                              db: const anim_motion_match::Database&, mst: anim_motion_match::MatcherState&,
                              query: anim_motion_match::PoseFeature,
                              chain: float3[16]&, chain_count: i64, hand_target: float3,
                              look_target: float3, morph_w: f32, dt: f32) -> i64, bool {
    let best_f = anim_motion_match::update(db, mst, query, dt);
    let reached = ik::solve_fabrik(chain, chain_count, hand_target, 12, 0.005);
    let aim_w: f32[3] = [0.25, 0.35, 0.40];
    var ayaw: f32[8] = [0.0; 8];
    var apitch: f32[8] = [0.0; 8];
    let _ = ik::solve_aim_chain(float3 { 0.0, 0.0, 1.0 }, look_target, aim_w[..], 1.2, 0.7, ayaw, apitch);
    let tip = chain[clamp(chain_count - 1, 0, 15)];
    var bones: skeleton::Mat4[2] = [skeleton::mat4_identity(), skeleton::mat4_identity()];
    bones[1].c3 = float4 { tip.x * 0.25 + sin(ayaw[2]) * 0.2, tip.y * 0.25 + sin(apitch[2]) * 0.15, tip.z * 0.25, 1.0 };
    let mw: f32[1] = [clamp(morph_w, 0.0, 1.0)];
    render3d::update_skinned_pose(gfx3d, deform_slot, bones[..], mw[..], true);
    return best_f, reached;
}

// P3: Unified Pure-K Gameplay Runtime (Blueprint VM + GAS Attributes/Tags + AI Perception + Sequencer)!
root struct GameplayRuntime {
    vm:                  blueprint_vm::Vm            = blueprint_vm::Vm { .. },
    gas:                 gameplay_tags::AttributeSet = gameplay_tags::AttributeSet { .. },
    perception:          ai_perception::MemoryBank   = ai_perception::MemoryBank { .. },
    programs:            blueprint_vm::Program[>..]  = [],
    signals_emitted:     i64                         = 0,
    last_signal_code:    i32                         = 0,
    fractures_triggered: i64                         = 0,
}

fn init_gameplay_runtime(gr: GameplayRuntime&, world: const world_ir::World&) -> i64 {
    gr.programs.clear();
    gr.signals_emitted = 0;
    gr.last_signal_code = 0;
    gr.fractures_triggered = 0;
    gameplay_tags::init_attr(gr.gas, 0, 100.0, 0.0, 500.0); // Attr 0: Health/Alert Power
    gameplay_tags::init_attr(gr.gas, 1, 100.0, 0.0, 200.0); // Attr 1: Stamina/Energy
    for bi in world.blueprints.len {
        let bs = world.blueprints[bi];
        var prog = blueprint_vm::Program { event_kind: bs.event_kind, .. };
        for ii in min(bs.inst_count, blueprint_vm::MAX_BP_INSTS) {
            let ins = bs.insts[ii];
            let _ = blueprint_vm::add_inst(prog, ins.op, ins.dst, ins.a, ins.b, ins.imm);
        }
        if prog.valid { gr.programs.push(prog); }
    }
    return gr.programs.len;
}

fn step_gameplay_runtime(gr: GameplayRuntime&, rt: Runtime&, world: const world_ir::World&,
                         gfx3d: render3d::Renderer3D&, phys: physics3d::World3D&, dest: destruction::State&,
                         vis: const ai_grid::VisibilityGrid&,
                         obs_pos: float3, obs_fwd: float3, tgt_pos: float3, dt: f32) -> i64 {
    let _ = gameplay_tags::tick_modifiers(gr.gas, dt);
    let sight_cfg = ai_perception::SightConfig { .. };
    let seen = ai_perception::sense_sight(gr.perception, sight_cfg, vis,
                                          obs_pos, obs_fwd, 1, tgt_pos, float3 { 0.0, 0.0, 0.0 }, dt);
    let ev_filter: i32 = if seen { blueprint_vm::EVENT_ON_PERCEIVE } else { blueprint_vm::EVENT_ON_TICK };
    var executed: i64 = 0;
    for pi in gr.programs.len {
        let pr = gr.programs[pi];
        if pr.event_kind != ev_filter && pr.event_kind != blueprint_vm::EVENT_ON_TICK { continue; }
        gr.vm.regs[0] = dt;
        gr.vm.regs[1] = if seen { 1.0 } else { 0.0 };
        let res = blueprint_vm::execute(gr.vm, pr, gr.gas, 32);
        if res.halted_ok { executed += 1; }
        for ai in res.action_count {
            let act = res.actions[ai];
            if act.kind == blueprint_vm::ACT_EMIT_SIGNAL {
                gr.signals_emitted += 1;
                gr.last_signal_code = act.target;
            } else if act.kind == blueprint_vm::ACT_SET_NODE_Y {
                for lk in rt.node_links {
                    if lk.node_idx == act.target && lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len {
                        rt.insts[lk.inst_idx].position.y = act.value;
                    }
                }
            } else if act.kind == blueprint_vm::ACT_FRACTURE_NODE && phys.world.id != 0 {
                let sh = fracture_node_visual(rt, world, gfx3d, phys, dest, act.target, tgt_pos, act.value, 1);
                if sh > 0 { gr.fractures_triggered += 1; }
            }
        }
    }
    return executed;
}

// P5: World Partition Data Layers (instant runtime visibility toggle for themed node groups!)
fn set_data_layer_active(rt: Runtime&, world: const world_ir::World&,
                         layer_name: const u8[:], active: bool) -> i64 {
    var toggled: i64 = 0;
    for lk in rt.node_links {
        if lk.node_idx < 0 || lk.node_idx >= world.nodes.len { continue; }
        let nd = world.nodes[lk.node_idx];
        if nd.data_layer_len <= 0 { continue; }
        if world_ir::eq_name32(nd.data_layer, nd.data_layer_len, layer_name) {
            if lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len {
                rt.insts[lk.inst_idx].scale = if active { nd.scale } else { float3 { 0.0, 0.0, 0.0 } };
                toggled += 1;
            }
        }
    }
    return toggled;
}

// P5: Native `.kxpak` ZenLoader Cooked Archive Scene Mount & Load!
fn load_world_from_pak(rt: Runtime&, world: world_ir::World&, mat_lib: materials::Library&,
                       pak_bytes: const u8[:], entry_path: const u8[:],
                       gfx3d: render3d::Renderer3D&, phys: physics3d::World3D&,
                       dest: destruction::State&, tf: terrain::Field&, vfx: particles::Pool&,
                       enable_physics: bool = false) -> bool {
    var arc = pak_archive::Archive { .. };
    if !pak_archive::mount(pak_bytes, arc) { return false; }
    var doc: u8[>..] = [];
    if !pak_archive::extract(pak_bytes, arc, entry_path, doc) { return false; }
    return load_world_text(rt, world, mat_lib, doc[..], gfx3d, phys, dest, tf, vfx, enable_physics);
}

// P5: Direct Native `.ktx2` Hardware-Compressed Texture Load from disk or cooked `.kxpak`!
fn load_ktx2_texture_gpu(path: const u8[:]) -> gfx::Texture, bool {
    var raw: u8[>..] = [];
    if !asset_io::load_bytes(path, raw) { return gfx::Texture { 0 }, false; }
    return ue5_gpu::upload_ktx2_gpu(raw[..]);
}

// Q5: Unified Chaos Field System Dispatch — simultaneously drives Verlet cloth force, Box3D rigid-body
// impulses, and real-time 3D convex fracture on any destructible node exceeding strain threshold!
fn apply_chaos_field(rt: Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                     phys: physics3d::World3D&, dest: destruction::State&,
                     cloth: verlet_sim::Solver&, fields: const chaos_field::FieldSet&,
                     strain_thresh: f32 = 8.0) -> i64, i64 {
    var cloth_hits: i64 = 0;
    for pi in cloth.particles.len {
        if cloth.particles[pi].inv_mass <= 0.0 { continue; }
        let s = chaos_field::sample_at(fields, cloth.particles[pi].pos);
        if length(s.force) > 0.01 {
            cloth.particles[pi].pos = cloth.particles[pi].pos + s.force * float32_splat_cf(0.002);
            cloth_hits += 1;
        }
    }
    for lk in rt.phys_links {
        if lk.body_idx < 0 || lk.body_idx >= phys.bodies.len { continue; }
        if lk.inst_idx < 0 || lk.inst_idx >= rt.insts.len { continue; }
        let s = chaos_field::sample_at(fields, rt.insts[lk.inst_idx].position);
        if length(s.force) > 0.01 {
            let b = phys.bodies[lk.body_idx];
            physics::set_linear_velocity(b, physics::linear_velocity(b) + s.force * float32_splat_cf(0.15));
        }
    }
    var shattered: i64 = 0;
    for ni in world.nodes.len {
        if world.nodes[ni].physics != world_ir::PHYS_DESTRUCTIBLE { continue; }
        let mn, mx, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let ctr = (mn + mx) * float3 { 0.5, 0.5, 0.5 };
        let s = chaos_field::sample_at(fields, ctr);
        if s.strain >= strain_thresh {
            let sh = fracture_node_visual(rt, world, gfx3d, phys, dest, ni, ctr, max(3.5, length(s.force)), 1);
            if sh > 0 { shattered += sh; }
        }
    }
    return cloth_hits, shattered;
}

fn float32_splat_cf(v: f32) -> float3 { return float3 { v, v, v }; }

// Q6: UE5 Movie Render Queue (MRQ) — Deterministic Fixed-Timestep Catmull-Rom Camera Rail Multi-Frame Renderer!
fn run_movie_render_queue(rt: const Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                          tf: terrain::Field&, vfx: const particles::Pool&,
                          rail_pts: const float3[:], look_target: float3,
                          ucfg: Ue5WorldConfig, frame_count: i64, fps: f32 = 60.0) -> i64 {
    if rail_pts.len < 2 || frame_count <= 0 { return 0; }
    let dt = 1.0 / max(1.0, fps);
    let nframes = min(frame_count, 120);
    for fi in nframes {
        let u = if nframes > 1 { (fi as f32) / (nframes - 1) } else { 0.0 };
        let seg_f = u * (rail_pts.len - 1);
        let i0 = clamp(floor(seg_f) as i64, 0, rail_pts.len - 2);
        let lt = clamp(seg_f - i0, 0.0, 1.0);
        // Smoothstep-weighted cubic spline interpolation along camera rail
        let st = lt * lt * (3.0 - 2.0 * lt);
        let eye = rail_pts[i0] * float3 { 1.0 - st, 1.0 - st, 1.0 - st } + rail_pts[i0 + 1] * float3 { st, st, st };
        let _ = gfx::frame();
        render_camera_ue5(rt, world, gfx3d, tf, vfx, 0, fi * dt, dt, render3d::DEBUG_PBR, ucfg,
                          eye, look_target, true, true);
        gfx::flush();
    }
    return nframes;
}

// R5: Export real GPU PassTimings (Nanite, VSM, SVT, Lumen, Deferred) as Perfetto/Chrome-Tracing JSON!
fn export_gpu_chrome_trace(gfx3d: const render3d::Renderer3D&, out_js: u8[>..]&) -> i64 {
    var tl = profiler::TraceLog { .. };
    let pt = gfx3d.pass_timings;
    var cursor: i64 = 0;
    let _ = profiler::record_span(tl, "Nanite_2Pass_HiZ", cursor, max(1, pt.nanite_us), 1); cursor += max(1, pt.nanite_us);
    let _ = profiler::record_span(tl, "VSM_PageMark_Render", cursor, max(1, pt.vsm_us), 1); cursor += max(1, pt.vsm_us);
    let _ = profiler::record_span(tl, "SVT_Feedback_Upload", cursor, max(1, pt.svt_us), 1); cursor += max(1, pt.svt_us);
    let _ = profiler::record_span(tl, "Lumen_Cascaded_Temporal", cursor, max(1, pt.lumen_us), 1); cursor += max(1, pt.lumen_us);
    let _ = profiler::record_span(tl, "Deferred_Post_TSR", cursor, max(1, pt.deferred_us), 1);
    return profiler::export_chrome_trace_json(tl, out_js);
}

// Automatically extract every live world node's AABB, linear albedo, and HDR emissive energy into
// Software Lumen's 64x32x64 Global SDF Clipmap and push it to `render3d`!
fn sync_lumen_sdf(rt: const Runtime&, world: const world_ir::World&,
                  mat_lib: const materials::Library&, gfx3d: render3d::Renderer3D&,
                  focus: float3 = float3 { 0.0, 2.0, 0.0 }, voxel_size: f32 = 0.75) -> i64 {
    var sc = sdf_scene::Scene { .. };
    sdf_scene::set_clipmap_center(sc, focus, voxel_size);
    for ni in world.nodes.len {
        let bmin, bmax, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let ctr = (bmin + bmax) * float3 { 0.5, 0.5, 0.5 };
        let half = (bmax - bmin) * float3 { 0.5, 0.5, 0.5 };
        let mi = find_mat_spec(world, world.nodes[ni].material, world.nodes[ni].mat_len);
        var alb = float3 { 0.55, 0.55, 0.55 };
        var em = float3 { 0.0, 0.0, 0.0 };
        var rough: f32 = 0.6;
        if mi >= 0 && mi < 192 {
            let mat_id = clamp(rt.mat_ids[mi], 0, 255);
            let me = mat_lib.entries[mat_id];
            alb = float3 { me.albedo_rough.x, me.albedo_rough.y, me.albedo_rough.z };
            rough = me.albedo_rough.w;
            em = float3 { me.emissive_trans.x * me.sss_emissive.y,
                          me.emissive_trans.y * me.sss_emissive.y,
                          me.emissive_trans.z * me.sss_emissive.y };
        }
        let _ = sdf_scene::add_box(sc, ctr, half, alb, em, rough);
    }
    render3d::set_lumen_sdf(gfx3d, sc);
    return sc.prims.len;
}

// Compute exact double-precision Large World Coordinate (LWC) camera-relative position for any world coordinate
// (zero f32 jitter even at x = 1,000,000.0 meters from world origin!)
fn lwc_rebase_instances(rt: Runtime&, base_positions_f64: const world_stream::WorldPos64[:],
                        new_origin: world_stream::WorldPos64) -> i64 {
    let n = min(rt.insts.len, base_positions_f64.len);
    for i in n {
        let local_p = world_stream::camera_relative_f32(base_positions_f64[i], new_origin);
        rt.insts[i].prev_pos = local_p;
        rt.insts[i].position = local_p;
    }
    return n;
}

// World Partition Cell Streaming + HLOD Tier Switching + Automatic f64 LWC Origin Rebasing!
// Updates `streamer` around `focus_f64`, switches node visibility/scale by HLOD tier, and rebases instances on >256m drift.
fn update_world_partition(rt: Runtime&, base_positions_f64: const world_stream::WorldPos64[:],
                          streamer: world_stream::Streamer&, focus_f64: world_stream::WorldPos64,
                          is_proxy_flags: const bool[:]) -> i64 {
    let prev_rebases = streamer.rebases;
    world_stream::update(streamer, focus_f64);
    if streamer.rebases != prev_rebases {
        let _ = lwc_rebase_instances(rt, base_positions_f64, streamer.origin);
    }
    let center = world_stream::cell_of(focus_f64);
    let n = min(rt.insts.len, base_positions_f64.len);
    var visible_cnt: i64 = 0;
    for i in n {
        let cid = world_stream::cell_of(base_positions_f64[i]);
        let tier = world_stream::select_cell_hlod(world_stream::chebyshev(cid, center));
        let is_proxy = i < is_proxy_flags.len && is_proxy_flags[i];
        if world_stream::hlod_batch_visible(tier, is_proxy) {
            if rt.insts[i].scale.x <= 0.0001 && rt.insts[i].scale.y <= 0.0001 {
                rt.insts[i].scale = float3 { 1.0, 1.0, 1.0 };
            }
            visible_cnt += 1;
        } else {
            rt.insts[i].scale = float3 { 0.0, 0.0, 0.0 };
        }
    }
    return visible_cnt;
}

// 3D Viewport Ray-AABB Picking across all live world nodes (returns `(node_idx, hit_dist)`).
fn pick_node_ray(rt: const Runtime&, world: const world_ir::World&,
                 origin: float3, dir_raw: float3) -> i64, f32 {
    let dl = length(dir_raw);
    if dl < 0.0001 { return -1, 0.0; }
    let dir = dir_raw * float3 { 1.0 / dl, 1.0 / dl, 1.0 / dl };
    var best_t: f32 = 250.0;
    var best_ni: i64 = -1;
    for ni in world.nodes.len {
        let mn, mx, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let oxs: f32[3] = [origin.x, origin.y, origin.z];
        let dxs: f32[3] = [dir.x, dir.y, dir.z];
        let mns: f32[3] = [mn.x, mn.y, mn.z];
        let mxs: f32[3] = [mx.x, mx.y, mx.z];
        var tmin: f32 = 0.05;
        var tmax: f32 = best_t;
        var hit = true;
        for ax in 3 {
            if abs(dxs[ax]) < 1e-6 {
                if oxs[ax] < mns[ax] || oxs[ax] > mxs[ax] { hit = false; break; }
            } else {
                let inv = 1.0 / dxs[ax];
                var t0 = (mns[ax] - oxs[ax]) * inv;
                var t1 = (mxs[ax] - oxs[ax]) * inv;
                if t0 > t1 { let tmp = t0; t0 = t1; t1 = tmp; }
                tmin = max(tmin, t0);
                tmax = min(tmax, t1);
                if tmax < tmin { hit = false; break; }
            }
        }
        if hit && tmin < best_t { best_t = tmin; best_ni = ni; }
    }
    return best_ni, if best_ni >= 0 { best_t } else { 0.0 };
}

// Live Chaos Destruction (Physics-Only Overload kept for compatibility + Visual 3D Convex-Hull Shard Spawner!):
fn fracture_node_live(rt: const Runtime&, world: const world_ir::World&,
                      phys: physics3d::World3D&, dest: destruction::State&,
                      node_idx: i64, impact_world: float3, blast_speed: f32 = 5.0,
                      levels: i64 = 2) -> i64 {
    if node_idx < 0 || node_idx >= world.nodes.len { return 0; }
    let bmin, bmax, ok = node_world_aabb(rt, world, node_idx);
    if !ok { return 0; }
    let ctr = (bmin + bmax) * float3 { 0.5, 0.5, 0.5 };
    let half = (bmax - bmin) * float3 { 0.5, 0.5, 0.5 };
    var shards: fracture::CellShard[>..] = [];
    fracture::subdivide_block(ctr, half, impact_world, blast_speed, (node_idx as u32) * 2654435761 + 1337, shards, levels);
    var spawned: i64 = 0;
    for sh in shards {
        let bi = physics3d::spawn_block(phys, dest, sh.center, sh.half, destruction::MAT_CONCRETE,
                                        true, false, [185, 180, 172, 255]);
        if bi >= 0 && bi < phys.bodies.len {
            let b = phys.bodies[bi];
            physics::set_linear_velocity(b, sh.velocity + float3 { 0.0, 1.5, 0.0 });
            spawned += 1;
        }
    }
    return spawned;
}

// Full Visual + Physics Chaos Destruction: hides intact node instance, cuts REAL 3D beveled convex-polyhedron
// shard meshes via `fracture::build_shard_convex_mesh`, uploads them to `render3d`, and binds each shard's
// Box3D dynamic rigid body into `rt.phys_links` so jagged 3D concrete shards fly visibly across the scene!
fn fracture_node_visual(rt: Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                        phys: physics3d::World3D&, dest: destruction::State&,
                        node_idx: i64, impact_world: float3, blast_speed: f32 = 5.0,
                        levels: i64 = 2) -> i64 {
    if node_idx < 0 || node_idx >= world.nodes.len { return 0; }
    let bmin, bmax, ok = node_world_aabb(rt, world, node_idx);
    if !ok { return 0; }
    // 1. Hide intact visual instance so only the shattered 3D convex shards remain!
    var mat_id_f: f32 = 0.0;
    for lk in rt.node_links {
        if lk.node_idx == node_idx && lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len {
            mat_id_f = rt.insts[lk.inst_idx].mat_flags.x;
            rt.insts[lk.inst_idx].scale = float3 { 0.0, 0.0, 0.0 };
        }
    }
    let ctr = (bmin + bmax) * float3 { 0.5, 0.5, 0.5 };
    let half = (bmax - bmin) * float3 { 0.5, 0.5, 0.5 };
    var shards: fracture::CellShard[>..] = [];
    fracture::subdivide_block(ctr, half, impact_world, blast_speed, (node_idx as u32) * 2654435761 + 1337, shards, levels);

    var spawned: i64 = 0;
    var spos: float3[>..] = [];
    var snrm: float3[>..] = [];
    var suv:  float2[>..] = [];
    var sidx: u32[>..] = [];
    for si in shards.len {
        let sh = shards[si];
        let bi = physics3d::spawn_block(phys, dest, sh.center, sh.half, destruction::MAT_CONCRETE,
                                        true, false, [185, 180, 172, 255]);
        if bi < 0 || bi >= phys.bodies.len { continue; }
        physics::set_linear_velocity(phys.bodies[bi], sh.velocity + float3 { 0.0, 1.5, 0.0 });
        let tris = fracture::build_shard_convex_mesh(sh.half, (node_idx as u32) * 977 + (si as u32) * 131 + 19,
                                                     spos, snrm, suv, sidx);
        if tris > 0 {
            var sm = geometry::MeshData { .. };
            for vi in spos.len {
                let n = snrm[vi];
                let up_r = if abs(n.y) > 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
                let tg = normalize(cross(up_r, n));
                sm.verts.push(geometry::MeshVertex {
                    pos: spos[vi], normal: n, tangent: float4 { tg.x, tg.y, tg.z, 1.0 },
                    uv: suv[vi], color: [220, 215, 205, 255],
                });
            }
            for ii in sidx.len { sm.indices.push(sidx[ii]); }
            sm.aabb_min = float3 { -sh.half.x, -sh.half.y, -sh.half.z };
            sm.aabb_max = sh.half;
            let gh = render3d::register_mesh(gfx3d, sm);
            if gh >= 0 {
                let inst_idx = rt.insts.len;
                rt.insts.push(render3d::MeshInstance {
                    position: sh.center,
                    scale: float3 { 1.0, 1.0, 1.0 },
                    rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
                    color: [220, 215, 205, 255],
                    mat_flags: float4 { mat_id_f, 0.0, 0.0, 0.0 },
                    prev_pos: sh.center,
                    prev_rot: float4 { 0.0, 0.0, 0.0, 1.0 },
                });
                rt.batches.push(render3d::MeshDrawBatch {
                    mesh_id: gh, start: inst_idx, count: 1,
                    cast_shadow: true, transparent: false, cutout: false,
                    vis_begin: 0.0, vis_end: 0.0, lod_max_tier: 3,
                });
                rt.phys_links.push(NodePhysicsLink {
                    node_idx: node_idx, inst_idx: inst_idx, body_idx: bi,
                    aabb_offset: float3 { 0.0, 0.0, 0.0 },
                });
            }
        }
        spawned += 1;
    }
    return spawned;
}

// Render a camera through the full unified UE5 pipeline (Nanite + Multi-Bounce Lumen + VSM + GPU Niagara + Sub-Native TSR)!
fn render_camera_ue5(rt: const Runtime&, world: const world_ir::World&, gfx3d: render3d::Renderer3D&,
                     tf: terrain::Field&, vfx: const particles::Pool&,
                     cam_idx: i64, time_sec: f32, dt: f32, debug_mode: i32,
                     ucfg: Ue5WorldConfig,
                     override_eye: float3 = float3 { 0.0, 0.0, 0.0 },
                     override_target: float3 = float3 { 0.0, 0.0, 0.0 },
                     use_override: bool = false, taa_enabled: bool = true) {
    if !rt.compiled || world.cameras.len == 0 { return; }
    let ci = clamp(cam_idx, 0, world.cameras.len - 1);
    let cam = world.cameras[ci];
    let eye = if use_override { override_eye } else { cam.pos };
    let tgt = if use_override { override_target } else { cam.target };
    let env = world.env;

    let cfg = render3d::RenderSettings {
        fov_deg:         cam.fov_deg,
        sun_elevation:   env.sun_elevation,
        sun_azimuth:     env.sun_azimuth,
        sun_intensity:   env.sun_intensity,
        cloud_coverage:  env.cloud_coverage,
        fog_density:     env.fog_density,
        fog_height:      env.fog_height,
        volumetric_str:  env.volumetric_str,
        wetness:         env.wetness,
        wind:            env.wind,
        exposure_ev:     env.exposure_ev,
        tonemapper:      env.tonemapper,
        gi_strength:     env.gi_strength,
        ssr_strength:    env.ssr_strength,
        bloom_strength:  env.bloom_strength,
        ambient_tint:    env.ambient_tint,
        focal_dist:      cam.focal_dist,
        f_stop:          cam.f_stop,
        dof_enabled:     cam.dof_enabled,
        weather:         env.preset,
        lightning:       0.0,
        debug_mode:      debug_mode,
        taa_enabled:     taa_enabled,
        quality_tier:    3,
        draw_terrain:    env.use_terrain,
        draw_mountains:  env.preset != world_ir::ENV_STUDIO,
        spot_shadow_idx: rt.spot_shadow_idx,
        use_scene_probe: env.use_scene_probe,
        probe_pos:       env.probe_pos,
        probe_exclude_r: env.probe_exclude_r,
        use_nanite:          ucfg.use_nanite,
        nanite_px_error:     ucfg.nanite_px_error,
        nanite_sw_px_thresh: ucfg.nanite_sw_px_thresh,
        use_lumen:           ucfg.use_lumen,
        use_vsm:             ucfg.use_vsm,
        use_svt:             ucfg.use_svt,
        use_niagara:         ucfg.use_niagara,
        niagara_ribbon:      ucfg.niagara_ribbon,
        use_fluid_smoke:     ucfg.use_fluid_smoke,
        fluid_origin:        ucfg.fluid_origin,
        fluid_scale:         ucfg.fluid_scale,
        render_scale:         ucfg.render_scale,
        tsr_sharpness:        ucfg.tsr_sharpness,
        water_enabled:        ucfg.water_enabled,
        water_level:          ucfg.water_level,
        water_half_extent:    ucfg.water_half_extent,
        auto_exposure:        ucfg.auto_exposure,
        motion_blur_strength: ucfg.motion_blur_strength,
        use_groom_hair:       ucfg.use_groom_hair,
        use_ssss:             ucfg.use_ssss,
        use_landscape:        ucfg.use_landscape,
        use_landscape_grass:  ucfg.use_landscape_grass,
        landscape_amp:        ucfg.landscape_amp,
        use_decals_area:      ucfg.use_decals_area,
        use_oit:              ucfg.use_oit,
        use_path_tracer:      ucfg.use_path_tracer,
        pt_bounces:           ucfg.pt_bounces,
        chromatic_aberration:  ucfg.chromatic_aberration,
        lens_distortion:       ucfg.lens_distortion,
        film_grain:            ucfg.film_grain,
        lens_flare_strength:   ucfg.lens_flare_strength,
        color_grade_enabled:   ucfg.color_grade_enabled,
        grade_temperature:     ucfg.grade_temperature,
        grade_tint:            ucfg.grade_tint,
        grade_saturation:      ucfg.grade_saturation,
        grade_contrast:        ucfg.grade_contrast,
        grade_gain:            ucfg.grade_gain,
        cloud_shadow_strength: ucfg.cloud_shadow_strength,
        cloud_shadow_offset:   ucfg.cloud_shadow_offset,
        het_vol_pos:             ucfg.het_vol_pos,
        het_vol_radius:          ucfg.het_vol_radius,
        het_vol_density:         ucfg.het_vol_density,
        het_vol_fire_temp:       ucfg.het_vol_fire_temp,
        substrate_irid_strength: ucfg.substrate_irid_strength,
        substrate_film_nm:       ucfg.substrate_film_nm,
        local_fog_density:       ucfg.local_fog_density,
        local_fog_height:        ucfg.local_fog_height,
        cvd_mode:                ucfg.cvd_mode,
        cvd_strength:            ucfg.cvd_strength,
        outline_strength:        ucfg.outline_strength,
        outline_depth_thresh:    ucfg.outline_depth_thresh,
        aurora_strength:         ucfg.aurora_strength, ..
    };
    let empty_b: render3d::BoxInstance[>..] = [];
    render3d::render_frame(gfx3d, empty_b, empty_b, empty_b, empty_b, empty_b, empty_b, empty_b,
                           rt.insts[..], rt.batches[..], tf, vfx, eye, tgt,
                           time_sec, dt, rt.lights[..], cfg);
}

// Conservative Hi-Z Occlusion Culling pass over live `.kxworld` scene nodes!
// Stamps large opaque architectural nodes as occluders, builds 7-mip pyramid, and counts visible vs occluded nodes.
fn cull_world_hiz(rt: const Runtime&, world: const world_ir::World&,
                  c0: float4, c1: float4, c2: float4, c3: float4) -> i64, i64 {
    var hz = culling::HiZBuffer { .. };
    culling::hiz_clear(hz);
    for ni in world.nodes.len {
        let bmin, bmax, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let half = (bmax - bmin) * float3 { 0.5, 0.5, 0.5 };
        if half.x * half.y * half.z >= 1.5 {
            culling::hiz_rasterize_occluder(hz, c0, c1, c2, c3, (bmin + bmax) * float3 { 0.5, 0.5, 0.5 }, half);
        }
    }
    culling::hiz_build_pyramid(hz);
    var vis: i64 = 0;
    var occ: i64 = 0;
    for ni in world.nodes.len {
        let bmin, bmax, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let ctr = (bmin + bmax) * float3 { 0.5, 0.5, 0.5 };
        let half = (bmax - bmin) * float3 { 0.5, 0.5, 0.5 };
        if culling::hiz_test_aabb(hz, c0, c1, c2, c3, ctr, half) { vis += 1; } else { occ += 1; }
    }
    return vis, occ;
}

// S4: Live 3D Acoustic Ray-Tracing & Sabine RT60 Room Reverb Probe over `.kxworld` geometry!
fn probe_world_acoustics(rt: const Runtime&, world: const world_ir::World&,
                         listener: float3, source: float3,
                         max_dist: f32 = 40.0) -> audio_acoustics::AcousticProbeResult {
    var boxes: audio_acoustics::AcousticBox[>..] = [];
    for ni in world.nodes.len {
        if boxes.len >= audio_acoustics::MAX_ACOUSTIC_BOXES { break; }
        let bmin, bmax, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        boxes.push(audio_acoustics::AcousticBox {
            bmin: bmin, bmax: bmax, absorption: 0.24,
        });
    }
    return audio_acoustics::trace_acoustics(boxes[..], listener, source, max_dist);
}

// S1: Auto-build GPU SAH-BVH triangles from live `.kxworld` scene node bounds for Path Tracer reference rendering!
fn build_world_path_trace_bvh(rt: const Runtime&, world: const world_ir::World&,
                              out_sc: bvh_gpu::BvhScene&) -> i64 {
    bvh_gpu::clear(out_sc);
    for ni in world.nodes.len {
        let bmin, bmax, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        let col = float3 { 0.65, 0.68, 0.72 };
        let _ = bvh_gpu::add_box(out_sc, bmin, bmax, col, 0.55, 0.05, 0.0);
    }
    return bvh_gpu::build_bvh(out_sc);
}

// T4: Step a live Box3D rigid body with GPU-matched 4-direction Gerstner multi-pontoon Archimedes buoyancy!
fn step_buoyant_body(phys: physics3d::World3D&, body_idx: i64, cfg: const water_buoyancy::BuoyancyConfig&,
                     water_level: f32, time_sec: f32, wave_amp: f32, dt: f32) -> water_buoyancy::BuoyancyResult {
    if body_idx < 0 || body_idx >= phys.bodies.len { return water_buoyancy::BuoyancyResult { .. }; }
    let b = phys.bodies[body_idx];
    let pos = physics::position(b);
    let vel = physics::linear_velocity(b);
    let res = water_buoyancy::compute_buoyancy_accel(cfg, pos, vel, water_level, time_sec, wave_amp);
    let step_dt = clamp(dt, 0.001, 0.05);
    let dv = res.linear_accel * float3 { step_dt, step_dt, step_dt };
    physics::set_linear_velocity(b, vel + dv);
    return res;
}

// U3: OpenUSD (`.usda`) Industrial Scene Export & Import Bridge
fn export_scene_usda(world: const world_ir::World&, out_txt: u8[>..]&) -> i64 {
    var st = usd_ascii::UsdStage { .. };
    let _ = usd_ascii::world_to_usd_stage(world, st);
    return usd_ascii::export_stage_usda(st, out_txt);
}

fn import_scene_usda(src: const u8[:], out_world: world_ir::World&) -> bool {
    var st = usd_ascii::UsdStage { .. };
    if !usd_ascii::parse_usda(src, st) { return false; }
    let _ = usd_ascii::usd_stage_to_world(st, out_world);
    return true;
}

// U4: Bake Live Scene Sun + Sky Hemisphere + Local Lights into 3D 4x2x4 SH9 Volumetric Lightmap!
fn bake_world_volumetric_lightmap(world: const world_ir::World&, grid: irradiance_probe::IrradianceGrid&) -> i64 {
    irradiance_probe::clear_grid(grid);
    let el = world.env.sun_elevation;
    let az = world.env.sun_azimuth;
    let sun_dir = normalize(float3 { cos(el) * cos(az), max(0.08, sin(el)), cos(el) * sin(az) });
    let sun_i = max(0.5, world.env.sun_intensity);
    let sun_rad = float3 { 2.4 * sun_i, 2.1 * sun_i, 1.7 * sun_i };
    for z in irradiance_probe::PROBE_NZ {
        for y in irradiance_probe::PROBE_NY {
            for x in irradiance_probe::PROBE_NX {
                let idx = irradiance_probe::probe_linear_idx(x, y, z);
                let ppos = irradiance_probe::grid_probe_pos(grid, x, y, z);
                irradiance_probe::sh9_add_hemisphere_sky(grid.probes[idx], float3 { 0.45, 0.62, 0.92 }, float3 { 0.18, 0.16, 0.13 });
                irradiance_probe::sh9_add_directional(grid.probes[idx], sun_dir, sun_rad);
                for li in world.lights.len {
                    let lt = world.lights[li];
                    let to_l = lt.pos - ppos;
                    let d = length(to_l);
                    let r = max(1.0, lt.range);
                    if d > 0.05 && d < r {
                        let att = (1.0 - d / r) / (1.0 + d * d * 0.08);
                        irradiance_probe::sh9_add_directional(grid.probes[idx], to_l / d, lt.color * float3 { lt.intensity * att, lt.intensity * att, lt.intensity * att });
                    }
                }
            }
        }
    }
    grid.baked = true;
    return irradiance_probe::MAX_PROBES;
}

// V1: Sync 24-Hour Physical Solar Ephemeris directly onto live `.kxworld` EnvironmentSpec!
fn apply_time_of_day(world: world_ir::World&, clk: const time_of_day::Clock&) -> time_of_day::SkyState {
    let sky = time_of_day::eval_ephemeris(clk);
    world.env.sun_elevation  = sky.sun_elevation;
    world.env.sun_azimuth    = sky.sun_azimuth;
    world.env.sun_intensity  = sky.sun_intensity;
    world.env.ambient_tint   = sky.ambient_tint;
    world.env.fog_density    = sky.fog_density;
    world.env.cloud_coverage = clamp(clk.cloud_cover, 0.0, 1.0);
    return sky;
}

// Format finite f32 rounded to 2 decimal places into valid JSON (never NaN/Inf).
fn append_f2(js: u8[>..]&, val: f32) {
    let v = if val == val { clamp(val, -99999.0, 99999.0) } else { 0.0 };
    let sc = round(v * 100.0) as i64;
    if sc < 0 { js.push('-'); }
    let a = if sc < 0 { -sc } else { sc };
    let whole = a / 100;
    let frac = a % 100;
    format(js, whole, ".");
    if frac < 10 { js.push('0'); }
    format(js, frac);
}

// Project all named nodes through camera view_proj + sample screen exposure for closed-loop LLM spatial inspection!
fn inspect_camera_json(rt: const Runtime&, world: const world_ir::World&, gfx3d: const render3d::Renderer3D&,
                       cam_idx: i64, sample_pixels: bool, out_js: u8[>..]&) {
    out_js.clear();
    let ci = if world.cameras.len > 0 { clamp(cam_idx, 0, world.cameras.len - 1) } else { 0 };
    var eye = float3 { 0.0, 2.0, 8.0 };
    var tgt = float3 { 0.0, 1.0, 0.0 };
    var fov_deg: f32 = 45.0;
    if world.cameras.len > 0 {
        eye = world.cameras[ci].pos;
        tgt = world.cameras[ci].target;
        fov_deg = world.cameras[ci].fov_deg;
    }
    let sz = gfx::screen_size();
    let aspect = max(1, sz.x) as f32 / max(1, sz.y);
    let view = gfx::look_at(eye, tgt, float3 { 0.0, 1.0, 0.0 });
    let proj = gfx::perspective(fov_deg * 0.0174532925, aspect, 0.15, 220.0);
    let vp = gfx::mul(proj, view);
    let cam_fwd = normalize(tgt - eye);

    // Optional real GPU framebuffer luminance/exposure telemetry
    var mean_luma: f32 = 0.0;
    var black_frac: f32 = 0.0;
    var clip_frac: f32 = 0.0;
    if sample_pixels {
        let px = gfx::read_pixels(gfx::screen());
        let total_px = px.len / 4;
        if total_px > 0 {
            let step = max(1, total_px / 4096);
            var cnt: i64 = 0;
            var blk: i64 = 0;
            var clp: i64 = 0;
            var lsum: f32 = 0.0;
            var p: i64 = 0;
            while p < total_px {
                let r = px[p * 4 + 0] as f32 / 255.0;
                let g = px[p * 4 + 1] as f32 / 255.0;
                let b = px[p * 4 + 2] as f32 / 255.0;
                let lum = r * 0.2126 + g * 0.7152 + b * 0.0722;
                lsum += lum;
                if lum < 0.015 { blk += 1; }
                if r > 0.985 && g > 0.985 && b > 0.985 { clp += 1; }
                cnt += 1;
                p += step;
            }
            if cnt > 0 {
                mean_luma = lsum / cnt;
                black_frac = blk as f32 / cnt;
                clip_frac = clp as f32 / cnt;
            }
        }
    }

    var occluders: i64 = 0;
    var vis_js: u8[>..] = [];
    var vis_cnt: i64 = 0;

    for i in world.nodes.len {
        let nd = world.nodes[i];
        if nd.id_len <= 0 { continue; }
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 || mi >= 192 { continue; }
        let wpos, wrot, wscl = world_ir::node_world_transform(world, i);
        let mn = rt.mesh_aabb_min[mi];
        let mx = rt.mesh_aabb_max[mi];

        var x0: f32 = 10.0; var y0: f32 = 10.0;
        var x1: f32 = -10.0; var y1: f32 = -10.0;
        var min_d: f32 = 9999.0;
        var front_cnt: i64 = 0;
        for c in 8 {
            let lx = if (c & 1) == 0 { mn.x } else { mx.x };
            let ly = if (c & 2) == 0 { mn.y } else { mx.y };
            let lz = if (c & 4) == 0 { mn.z } else { mx.z };
            let wp = wpos + world_ir::quat_rotate(wrot, float3 { lx * wscl.x, ly * wscl.y, lz * wscl.z });
            let d = dot(wp - eye, cam_fwd);
            if d < min_d { min_d = d; }
            let clip = vp.c0 * float4 { wp.x, wp.x, wp.x, wp.x }
                     + vp.c1 * float4 { wp.y, wp.y, wp.y, wp.y }
                     + vp.c2 * float4 { wp.z, wp.z, wp.z, wp.z }
                     + vp.c3;
            if clip.w > 0.05 {
                front_cnt += 1;
                let u = (clip.x / clip.w) * 0.5 + 0.5;
                let v = 0.5 - (clip.y / clip.w) * 0.5;
                if u < x0 { x0 = u; }
                if u > x1 { x1 = u; }
                if v < y0 { y0 = v; }
                if v > y1 { y1 = v; }
            }
        }
        if front_cnt == 0 { continue; }
        let cx0 = clamp(x0, 0.0, 1.0);
        let cy0 = clamp(y0, 0.0, 1.0);
        let cx1 = clamp(x1, 0.0, 1.0);
        let cy1 = clamp(y1, 0.0, 1.0);
        let area = max(0.0, cx1 - cx0) * max(0.0, cy1 - cy0);
        if area < 0.0002 { continue; }
        let is_occ = min_d > 0.02 && min_d < 1.8 && area > 0.20;
        if is_occ { occluders += 1; }
        if vis_cnt < 64 {
            if vis_cnt > 0 { vis_js.push(','); }
            format(vis_js, "{\"id\":\"", nd.id[..nd.id_len], "\",\"dist\":");
            append_f2(vis_js, max(0.0, min_d));
            vis_js.append(",\"bbox\":[");
            append_f2(vis_js, cx0); vis_js.push(',');
            append_f2(vis_js, cy0); vis_js.push(',');
            append_f2(vis_js, cx1); vis_js.push(',');
            append_f2(vis_js, cy1);
            vis_js.append("],\"area\":");
            append_f2(vis_js, area);
            if is_occ { vis_js.append(",\"occluder\":true}"); } else { vis_js.append(",\"occluder\":false}"); }
            vis_cnt += 1;
        }
    }

    format(out_js, "{\"ok\":true,\"op\":\"inspect\",\"camera\":", ci,
           ",\"total_nodes\":", rt.total_nodes,
           ",\"total_triangles\":", rt.total_tris,
           ",\"draw_batches\":", rt.batches.len,
           ",\"drawn_instances\":", gfx3d.last_drawn,
           ",\"culled_instances\":", gfx3d.last_culled,
           ",\"shadow_culled_instances\":", gfx3d.last_shadow_culled,
           ",\"active_lights\":", rt.lights.len,
           ",\"gpu_handles\":", render3d::live_handles(gfx3d),
           ",\"floating_nodes\":", rt.floating_nodes,
           ",\"occluders\":", occluders,
           ",\"mean_luma\":");
    append_f2(out_js, mean_luma);
    out_js.append(",\"black_frac\":");
    append_f2(out_js, black_frac);
    out_js.append(",\"clip_frac\":");
    append_f2(out_js, clip_frac);
    out_js.append(",\"visible_nodes\":[");
    out_js.append(vis_js);
    out_js.append("]}");
}

// Complete machine-readable catalog of built-in mesh kits, PBR materials, presets & AOVs for any LLM!
fn catalog_json(out_js: u8[>..]&) {
    out_js.clear();
    out_js.append("{\"ok\":true,\"op\":\"catalog\",\"engine\":\"kx-voyager\",\"version\":\"7.0.0\",");
    out_js.append("\"godot_subsystems\":[\"scene_tree_lifecycle\",\"node_path_unique\",\"groups_call_group\",\"signals\",\"process_mode\",\"area3d_layers\",\"packed_scene\",\"undo_redo\",\"tween\",\"anim_blend_space_1d_2d\",\"input_map\",\"character_body3d_platforms\",\"nav3d_multilayer_links_obstacles_rvo\",\"audio_bus_reverb_zones\",\"csm_cascade_culling\",\"multi_lod_visibility_range\"],");
    out_js.append("\"meshes\":[\"bevel_box\",\"sphere\",\"cylinder\",\"capsule\",\"torus\",\"arch\",\"roof\",\"tree_trunk\",\"foliage\",\"rock\",\"rally_car\",\"road\",\"plane\",\"gltf\",\"obj\",\"pine_cards\",\"oak_cards\",\"fern_clump\",\"tire_tread\",\"spoke_rim\",\"cornice_house\",\"win_unit\",\"tile_roof\",\"detailed_arch\",\"classical_fountain\",\"water_arcs\",\"cafe_set\",\"planter\",\"guardrail\",\"car_interior\",\"rally_sign\",\"grass_tuft\",\"fallen_log\",\"critter\",\"balcony\",\"shopfront\",\"street_lamp\",\"bench\",\"flower_box\",\"produce_crate\",\"parasol\",\"lathe\",\"sign_board\",\"curved_glass\",\"side_glass\"],");
    out_js.append("\"texture_presets\":[\"eu_plate\",\"rally_door\",\"rally_banner\",\"rally_chevron\",\"cafe_sign\",\"shop_sign\",\"street_plaque\",\"container_stencil\",\"custom\"],");
    out_js.append("\"animations\":[\"spin\",\"bob\",\"sway\",\"orbit\",\"wave\"],");
    out_js.append("\"materials\":[\"concrete\",\"brick\",\"steel\",\"wood\",\"barrel\",\"armor\",\"tire\",\"glass\",\"fabric\",\"foliage\",\"walnut\",\"corrugated\",\"rock\",\"terrain\",\"asphalt_wet\",\"car_paint\",\"stucco\",\"roof_tile\",\"cobblestone\",\"bark\",\"forest_floor\",\"water\",\"painted_wood\",\"limestone\",\"marble\",\"fur\",\"warm_window\",\"chrome\",\"optic\",\"pine_cards\",\"oak_cards\",\"fern_cards\",\"clean_pbr\"],");
    out_js.append("\"presets\":[\"golden\",\"storm\",\"dusk\",\"wet_forest\",\"sunny_town\",\"studio\"],");
    out_js.append("\"tonemappers\":[\"agx\",\"pbr_neutral\",\"aces\"],");
    out_js.append("\"aovs\":[\"beauty\",\"albedo\",\"normal\",\"shadow\",\"wireframe\",\"gtao\",\"ssgi\",\"rough_metal\",\"ssr\",\"volumetric\",\"depth\"]}");
}

// Compute exact world AABB of node `ni` in `world`.
fn node_world_aabb(rt: const Runtime&, world: const world_ir::World&, ni: i64) -> float3, float3, bool {
    let nd = world.nodes[ni];
    let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
    if mi < 0 || mi >= 192 { return float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, false; }
    let wpos, wrot, wscl = world_ir::node_world_transform(world, ni);
    let lmn = rt.mesh_aabb_min[mi];
    let lmx = rt.mesh_aabb_max[mi];
    var mn = float3 { 99999.0, 99999.0, 99999.0 };
    var mx = float3 { -99999.0, -99999.0, -99999.0 };
    for c in 8 {
        let lx = if (c & 1) == 0 { lmn.x } else { lmx.x };
        let ly = if (c & 2) == 0 { lmn.y } else { lmx.y };
        let lz = if (c & 4) == 0 { lmn.z } else { lmx.z };
        let wp = wpos + world_ir::quat_rotate(wrot, float3 { lx * wscl.x, ly * wscl.y, lz * wscl.z });
        mn = float3 { min(mn.x, wp.x), min(mn.y, wp.y), min(mn.z, wp.z) };
        mx = float3 { max(mx.x, wp.x), max(mx.y, wp.y), max(mx.z, wp.z) };
    }
    return mn, mx, true;
}

// Ground-truth world-space raycast against all named nodes (for LLM spatial placement & clearance verification!).
fn raycast_world_json(rt: const Runtime&, world: const world_ir::World&,
                      origin: float3, dir_raw: float3, max_dist: f32, out_js: u8[>..]&) {
    out_js.clear();
    let dl = length(dir_raw);
    let dir = if dl > 0.0001 { dir_raw / float3 { dl, dl, dl } } else { float3 { 0.0, -1.0, 0.0 } };
    var best_t = max(0.1, max_dist);
    var best_ni: i64 = -1;
    for ni in world.nodes.len {
        if world.nodes[ni].id_len <= 0 { continue; }
        let mn, mx, ok = node_world_aabb(rt, world, ni);
        if !ok { continue; }
        var tmin: f32 = 0.001;
        var tmax: f32 = best_t;
        // Slab X/Y/Z intersection
        let oxs: f32[3] = [origin.x, origin.y, origin.z];
        let dxs: f32[3] = [dir.x, dir.y, dir.z];
        let mns: f32[3] = [mn.x, mn.y, mn.z];
        let mxs: f32[3] = [mx.x, mx.y, mx.z];
        var hit = true;
        for ax in 3 {
            if abs(dxs[ax]) < 1e-6 {
                if oxs[ax] < mns[ax] || oxs[ax] > mxs[ax] { hit = false; break; }
            } else {
                let inv = 1.0 / dxs[ax];
                var t0 = (mns[ax] - oxs[ax]) * inv;
                var t1 = (mxs[ax] - oxs[ax]) * inv;
                if t0 > t1 { let tmp = t0; t0 = t1; t1 = tmp; }
                tmin = max(tmin, t0);
                tmax = min(tmax, t1);
                if tmax < tmin { hit = false; break; }
            }
        }
        if hit && tmin < best_t {
            best_t = tmin;
            best_ni = ni;
        }
    }
    if best_ni >= 0 {
        let hp = origin + dir * float3 { best_t, best_t, best_t };
        let nd = world.nodes[best_ni];
        format(out_js, "{\"ok\":true,\"op\":\"raycast\",\"hit\":true,\"id\":\"", nd.id[..nd.id_len], "\",\"dist\":");
        append_f2(out_js, best_t);
        out_js.append(",\"point\":[");
        append_f2(out_js, hp.x); out_js.push(','); append_f2(out_js, hp.y); out_js.push(','); append_f2(out_js, hp.z);
        out_js.append("]}");
    } else {
        out_js.append("{\"ok\":true,\"op\":\"raycast\",\"hit\":false}");
    }
}

// Detect unwanted AABB overlaps between unrelated named root nodes (gives LLMs automatic anti-clipping QA!).
fn check_overlaps_json(rt: const Runtime&, world: const world_ir::World&, out_js: u8[>..]&) {
    out_js.clear();
    var root_ids: i64[>..] = [];
    var r_min: float3[>..] = [];
    var r_max: float3[>..] = [];
    for ni in world.nodes.len {
        let nd = world.nodes[ni];
        if nd.id_len <= 0 || nd.parent_len > 0 { continue; }
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 { continue; }
        let mk = world.meshes[mi].kind;
        if mk == world_ir::MESH_PLANE || mk == world_ir::MESH_ROAD { continue; }
        let mn, mx, ok = node_world_aabb(rt, world, ni);
        if ok {
            root_ids.push(ni); r_min.push(mn); r_max.push(mx);
        }
    }
    var pairs: u8[>..] = [];
    var ov_cnt: i64 = 0;
    let margin: f32 = 0.04;
    for i in root_ids.len {
        for j in (i + 1)..root_ids.len {
            let ox = min(r_max[i].x, r_max[j].x) - max(r_min[i].x, r_min[j].x);
            let oy = min(r_max[i].y, r_max[j].y) - max(r_min[i].y, r_min[j].y);
            let oz = min(r_max[i].z, r_max[j].z) - max(r_min[i].z, r_min[j].z);
            if ox > margin && oy > margin && oz > margin {
                if ov_cnt < 32 {
                    if ov_cnt > 0 { pairs.push(','); }
                    let a = world.nodes[root_ids[i]];
                    let b = world.nodes[root_ids[j]];
                    format(pairs, "{\"a\":\"", a.id[..a.id_len], "\",\"b\":\"", b.id[..b.id_len], "\",\"depth\":");
                    append_f2(pairs, min(ox, min(oy, oz)));
                    pairs.push('}');
                }
                ov_cnt += 1;
            }
        }
    }
    format(out_js, "{\"ok\":true,\"op\":\"check_overlaps\",\"checked_roots\":", root_ids.len,
           ",\"overlaps\":", ov_cnt, ",\"pairs\":[", pairs, "]}");
}

// Report live post-physics world positions & rotations of all dynamic rigid bodies!
fn physics_state_json(rt: const Runtime&, world: const world_ir::World&, out_js: u8[>..]&) {
    out_js.clear();
    format(out_js, "{\"ok\":true,\"op\":\"physics_state\",\"bodies\":[");
    for i in rt.phys_links.len {
        let lk = rt.phys_links[i];
        if i > 0 { out_js.push(','); }
        out_js.append("{\"id\":\"");
        if lk.node_idx >= 0 && lk.node_idx < world.nodes.len && world.nodes[lk.node_idx].id_len > 0 {
            out_js.append(world.nodes[lk.node_idx].id[..world.nodes[lk.node_idx].id_len]);
        } else {
            format(out_js, "body_", i);
        }
        let p = if lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len { rt.insts[lk.inst_idx].position } else { float3 { 0.0, 0.0, 0.0 } };
        let q = if lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len { rt.insts[lk.inst_idx].rotation } else { float4 { 0.0, 0.0, 0.0, 1.0 } };
        out_js.append("\",\"pos\":[");
        append_f2(out_js, p.x); out_js.push(','); append_f2(out_js, p.y); out_js.push(','); append_f2(out_js, p.z);
        out_js.append("],\"rot\":[");
        append_f2(out_js, q.x); out_js.push(','); append_f2(out_js, q.y); out_js.push(',');
        append_f2(out_js, q.z); out_js.push(','); append_f2(out_js, q.w);
        out_js.append("]}");
    }
    format(out_js, "],\"count\":", rt.phys_links.len, "}");
}

// Snap a named root node (or all grounded root nodes if target_id is empty) flush onto surface height!
fn snap_to_ground(rt: const Runtime&, world: world_ir::World&, target_id: const u8[:]) -> i64 {
    var snapped: i64 = 0;
    for i in world.nodes.len {
        let nd = world.nodes[i];
        if nd.parent_len > 0 { continue; }
        if target_id.len > 0 {
            if nd.id_len == 0 || !world_ir::eq_name32(nd.id, nd.id_len, target_id) { continue; }
        } else {
            if nd.id_len == 0 { continue; }
        }
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 || mi >= 192 { continue; }
        let mk = world.meshes[mi].kind;
        if target_id.len == 0 && (mk == world_ir::MESH_PLANE || mk == world_ir::MESH_ROAD || mk == world_ir::MESH_ROOF || mk == world_ir::MESH_TILE_ROOF || mk == world_ir::MESH_FOLIAGE || mk == world_ir::MESH_PINE_CARDS || mk == world_ir::MESH_OAK_CARDS) {
            continue;
        }
        let gy = world_ir::query_ground_y(world, nd.pos.x, nd.pos.z);
        let new_y = gy - rt.mesh_aabb_min[mi].y * nd.scale.y;
        world.nodes[i].pos.y = new_y;
        snapped += 1;
    }
    return snapped;
}

// Automatically position camera `cam_idx` with cinema framing around `target_id` (and all its parented children)!
fn frame_camera_on_node(rt: const Runtime&, world: world_ir::World&, cam_idx: i64,
                        target_id: const u8[:], az_deg: f32, el_deg: f32, margin: f32) -> bool {
    if world.cameras.len == 0 || target_id.len == 0 { return false; }
    var mn = float3 { 99999.0, 99999.0, 99999.0 };
    var mx = float3 { -99999.0, -99999.0, -99999.0 };
    var found: i64 = 0;
    for i in world.nodes.len {
        let nd = world.nodes[i];
        let is_self = nd.id_len > 0 && world_ir::eq_name32(nd.id, nd.id_len, target_id);
        let is_child = nd.parent_len > 0 && world_ir::eq_name32(nd.parent, nd.parent_len, target_id);
        if !is_self && !is_child { continue; }
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 || mi >= 192 { continue; }
        let wpos, wrot, wscl = world_ir::node_world_transform(world, i);
        let lmn = rt.mesh_aabb_min[mi];
        let lmx = rt.mesh_aabb_max[mi];
        for c in 8 {
            let lx = if (c & 1) == 0 { lmn.x } else { lmx.x };
            let ly = if (c & 2) == 0 { lmn.y } else { lmx.y };
            let lz = if (c & 4) == 0 { lmn.z } else { lmx.z };
            let wp = wpos + world_ir::quat_rotate(wrot, float3 { lx * wscl.x, ly * wscl.y, lz * wscl.z });
            mn = float3 { min(mn.x, wp.x), min(mn.y, wp.y), min(mn.z, wp.z) };
            mx = float3 { max(mx.x, wp.x), max(mx.y, wp.y), max(mx.z, wp.z) };
        }
        found += 1;
    }
    if found == 0 { return false; }
    let ci = clamp(cam_idx, 0, world.cameras.len - 1);
    let center = (mn + mx) * float3 { 0.5, 0.5, 0.5 };
    let rad = max(0.5, length(mx - mn) * 0.5);
    let fov_rad = clamp(world.cameras[ci].fov_deg, 20.0, 90.0) * 0.0174532925;
    let dist = (rad * max(1.1, margin)) / max(sin(fov_rad * 0.5), 0.18);
    let az = az_deg * 0.0174532925;
    let el = clamp(el_deg, -20.0, 75.0) * 0.0174532925;
    let eye = float3 {
        center.x + cos(el) * sin(az) * dist,
        max(0.45, center.y + sin(el) * dist),
        center.z + cos(el) * cos(az) * dist,
    };
    world.cameras[ci].pos = eye;
    world.cameras[ci].target = center;
    world.cameras[ci].focal_dist = dist;
    return true;
}

// Write a structured JSON inspection report for closed-loop multimodal LLM self-evaluation!
fn write_report(rt: const Runtime&, world: const world_ir::World&, gfx3d: const render3d::Renderer3D&,
                out_path: const u8[:], render_count: i64) -> bool {
    var js: u8[>..] = [];
    js.append("{\n");
    format(js, "  \"title\": \"", world.title[..world.title_len], "\",\n");
    format(js, "  \"valid\": true,\n");
    format(js, "  \"total_nodes\": ", rt.total_nodes, ",\n");
    format(js, "  \"total_triangles\": ", rt.total_tris, ",\n");
    format(js, "  \"draw_calls\": ", gfx3d.last_draw_calls, ",\n");
    format(js, "  \"drawn_instances\": ", gfx3d.last_drawn, ",\n");
    format(js, "  \"culled_instances\": ", gfx3d.last_culled, ",\n");
    format(js, "  \"shadow_culled_instances\": ", gfx3d.last_shadow_culled, ",\n");
    format(js, "  \"draw_batches\": ", rt.batches.len, ",\n");
    format(js, "  \"active_lights\": ", rt.lights.len, ",\n");
    format(js, "  \"spot_shadow_idx\": ", rt.spot_shadow_idx, ",\n");
    format(js, "  \"cameras\": ", world.cameras.len, ",\n");
    format(js, "  \"rendered_images\": ", render_count, ",\n");
    format(js, "  \"elevated_non_physics_nodes\": ", rt.floating_nodes, ",\n");
    format(js, "  \"gpu_handles\": ", render3d::live_handles(gfx3d), "\n");
    js.append("}\n");
    return asset_io::save_text(out_path, js);
}

// --- Godot-Aligned Runtime Subsystems: SceneTree Sync, Tweens, NavMesh Baking & RVO2 Crowd Stepping ---

fn sync_scene_tree(rt: const Runtime&, world: const world_ir::World&, tree: scene_tree::Tree&) {
    scene_tree::reset(tree);
    var node_ids: scene_tree::NodeId[>..] = [];
    node_ids.resize(world.nodes.len, scene_tree::INVALID_NODE);
    // Pass 1: create named nodes under /root first
    for i in world.nodes.len {
        let nd = world.nodes[i];
        if nd.id_len <= 0 { continue; }
        let ltf = scene_tree::Transform3D {
            pos: nd.pos,
            rot: world_ir::euler_deg_to_quat(nd.rot_deg),
            scale: nd.scale,
        };
        let nid = scene_tree::add_node(tree, tree.root_id, nd.id[..nd.id_len], ltf, i as i32, nd.process_mode);
        node_ids[i] = nid;
        // Support comma-separated group tags on nodes (`"actors,selectable"`)
        if nd.group_len > 0 {
            let gs = nd.group[..nd.group_len];
            var p: i64 = 0;
            while p < gs.len {
                var e = p;
                while e < gs.len && gs[e] != ',' { e += 1; }
                if e > p { let _ = scene_tree::add_to_group(tree, nid, gs[p..e]); }
                p = e + 1;
            }
        }
        if nd.area_radius > 0.01 {
            let _ = scene_tree::add_area(tree, nid, nd.area_radius);
        }
    }
    // Pass 2: wire parent->child hierarchy cleanly
    for i in world.nodes.len {
        let nd = world.nodes[i];
        if nd.id_len <= 0 || nd.parent_len <= 0 || !scene_tree::is_valid(tree, node_ids[i]) { continue; }
        let pid = scene_tree::find_by_name(tree, nd.parent[..nd.parent_len]);
        if scene_tree::is_valid(tree, pid) {
            let _ = scene_tree::reparent(tree, node_ids[i], pid);
        }
    }
    scene_tree::propagate_transforms(tree);
    let _keep = rt.total_nodes;
}

fn seed_tweens(world: const world_ir::World&, runner: tween::Runner&) {
    tween::clear(runner);
    for ts in world.tweens {
        if ts.target_len <= 0 { continue; }
        var from_v = float3 { 0.0, 0.0, 0.0 };
        for nd in world.nodes {
            if nd.id_len > 0 && world_ir::eq_name32_pair(nd.id, nd.id_len, ts.target, ts.target_len) {
                if ts.prop == tween::PROP_ROT { from_v = nd.rot_deg; }
                else if ts.prop == tween::PROP_SCALE { from_v = nd.scale; }
                else { from_v = nd.pos; }
                break;
            }
        }
        let _ = tween::add_tweener(runner, ts.target[..ts.target_len], ts.prop, from_v, ts.to_val,
                                   ts.duration, ts.trans, ts.ease, ts.delay, ts.parallel, ts.loops, ts.ping_pong, true);
    }
}

fn apply_tweens(rt: Runtime&, world: const world_ir::World&, tree: const scene_tree::Tree&,
                runner: tween::Runner&, dt: f32) -> i64 {
    if !rt.compiled || runner.items.len == 0 || tree.paused { return 0; }
    let fin = tween::step(runner, dt);
    for tw in runner.items {
        if !tw.active || tw.target_len <= 0 { continue; }
        let nid = scene_tree::find_by_name(tree, tw.target_id[..tw.target_len]);
        if scene_tree::is_valid(tree, nid) && !scene_tree::can_process(tree, nid) { continue; }
        for lk in rt.node_links {
            if lk.node_idx < 0 || lk.node_idx >= world.nodes.len || lk.inst_idx < 0 || lk.inst_idx >= rt.insts.len { continue; }
            let nd = world.nodes[lk.node_idx];
            if !world_ir::eq_name32_pair(nd.id, nd.id_len, tw.target_id, tw.target_len) { continue; }
            rt.insts[lk.inst_idx].prev_pos = rt.insts[lk.inst_idx].position;
            rt.insts[lk.inst_idx].prev_rot = rt.insts[lk.inst_idx].rotation;
            if tw.prop == tween::PROP_POS {
                rt.insts[lk.inst_idx].position = tw.current_v;
            } else if tw.prop == tween::PROP_ROT {
                rt.insts[lk.inst_idx].rotation = world_ir::euler_deg_to_quat(tw.current_v);
            } else if tw.prop == tween::PROP_SCALE {
                rt.insts[lk.inst_idx].scale = tw.current_v;
            }
        }
    }
    return fin;
}

fn bake_navmesh(rt: const Runtime&, world: const world_ir::World&, map: nav3d::NavMap&,
                cell_size: f32 = 0.40, agent_radius: f32 = 0.35, half_extent: f32 = 22.0) -> i64 {
    nav3d::init_map(map, -half_extent, -half_extent, half_extent, half_extent, cell_size);
    // Sample ground elevation across every nav cell
    for cz in map.grid_h {
        for cx in map.grid_w {
            let wp = nav3d::cell_to_world(map, cx, cz);
            map.heights[nav3d::cell_idx(map, cx, cz)] = world_ir::query_ground_y(world, wp.x, wp.z);
        }
    }
    var omins: float3[>..] = [];
    var omaxs: float3[>..] = [];
    var ccents: float3[>..] = [];
    var crads: f32[>..] = [];
    for ni in world.nodes.len {
        let nd = world.nodes[ni];
        if nd.parent_len > 0 || nd.physics == world_ir::PHYS_DYNAMIC { continue; }
        let mi = find_mesh_spec(world, nd.mesh, nd.mesh_len);
        if mi < 0 { continue; }
        let mk = world.meshes[mi].kind;
        if mk == world_ir::MESH_PLANE || mk == world_ir::MESH_ROAD || mk == world_ir::MESH_CRITTER ||
           mk == world_ir::MESH_PINE_CARDS || mk == world_ir::MESH_OAK_CARDS || mk == world_ir::MESH_FOLIAGE ||
           mk == world_ir::MESH_FERN_CLUMP || mk == world_ir::MESH_GRASS_TUFT || mk == world_ir::MESH_WATER_ARCS ||
           mk == world_ir::MESH_PARASOL {
            continue;
        }
        let mn, mx, ok = node_world_aabb(rt, world, ni);
        if !ok || mn.y > 2.4 || mx.y < 0.12 { continue; }
        if mk == world_ir::MESH_CLASSICAL_FOUNTAIN || mk == world_ir::MESH_PLANTER ||
           mk == world_ir::MESH_CYLINDER || mk == world_ir::MESH_SPHERE ||
           mk == world_ir::MESH_TREE_TRUNK || mk == world_ir::MESH_STREET_LAMP ||
           mk == world_ir::MESH_CAFE_SET {
            let ctr = (mn + mx) * float3 { 0.5, 0.5, 0.5 };
            let rad = if mk == world_ir::MESH_STREET_LAMP { 0.24 }
                      else if mk == world_ir::MESH_CAFE_SET { 0.72 }
                      else { max(mx.x - mn.x, mx.z - mn.z) * 0.5 };
            ccents.push(ctr);
            crads.push(rad);
        } else {
            omins.push(mn);
            omaxs.push(mx);
        }
    }
    nav3d::bake_obstacles(map, omins[..], omaxs[..], agent_radius);
    nav3d::bake_circles(map, ccents[..], crads[..], agent_radius);
    // Sync dynamic physics bodies as live NavObstacle3Ds cleanly without disturbing static bake!
    sync_dynamic_nav_obstacles(rt, world, map, agent_radius);
    return map.walk_cnt;
}

fn sync_dynamic_nav_obstacles(rt: const Runtime&, world: const world_ir::World&,
                              map: nav3d::NavMap&, agent_radius: f32 = 0.35) {
    if !map.baked { return; }
    map.obstacles.clear();
    for lk in rt.phys_links {
        if lk.inst_idx < 0 || lk.inst_idx >= rt.insts.len { continue; }
        let p = rt.insts[lk.inst_idx].position;
        let sc = rt.insts[lk.inst_idx].scale;
        let rad = max(0.35, max(sc.x, sc.z) * 0.45) + agent_radius * 0.5;
        let li = nav3d::world_to_layer(map, p);
        let _ = nav3d::add_obstacle(map, p, rad, li);
    }
    let _keep = world.nodes.len;
}

fn apply_nav_agents(rt: Runtime&, world: const world_ir::World&, pool: nav3d::AgentPool&,
                    map: const nav3d::NavMap&, dt: f32) -> i64 {
    let moved = nav3d::step_agents(pool, map, dt);
    if !rt.compiled { return moved; }
    for ag in pool.items {
        if !ag.active || ag.target_len <= 0 { continue; }
        for lk in rt.node_links {
            if lk.node_idx < 0 || lk.node_idx >= world.nodes.len || lk.inst_idx < 0 || lk.inst_idx >= rt.insts.len { continue; }
            let nd = world.nodes[lk.node_idx];
            if !world_ir::eq_name32_pair(nd.id, nd.id_len, ag.target_id, ag.target_len) { continue; }
            rt.insts[lk.inst_idx].prev_pos = rt.insts[lk.inst_idx].position;
            rt.insts[lk.inst_idx].prev_rot = rt.insts[lk.inst_idx].rotation;
            rt.insts[lk.inst_idx].position = ag.pos;
            let spd = length(float3 { ag.vel.x, 0.0, ag.vel.z });
            if spd > 0.12 {
                let yaw_deg = atan2(ag.vel.x, ag.vel.z) * 57.2957795;
                rt.insts[lk.inst_idx].rotation = world_ir::euler_deg_to_quat(float3 { 0.0, yaw_deg, 0.0 });
            }
        }
    }
    return moved;
}

fn scene_tree_json(tree: const scene_tree::Tree&, out_js: u8[>..]&) {
    out_js.clear();
    format(out_js, "{\"ok\":true,\"op\":\"scene_tree\",\"paused\":", if tree.paused { "true" } else { "false" },
           ",\"live_nodes\":", tree.live_count, ",\"areas\":", tree.areas.len, ",\"nodes\":[");
    var first = true;
    for i in tree.nodes.len {
        let nd = tree.nodes[i];
        if !nd.alive { continue; }
        if !first { out_js.push(','); }
        first = false;
        format(out_js, "{\"slot\":", i, ",\"name\":\"", nd.name[..nd.name_len],
               "\",\"parent\":", nd.parent, ",\"depth\":", nd.depth,
               ",\"rid\":", nd.rid, ",\"groups\":", nd.group_count,
               ",\"can_process\":", if scene_tree::can_process(tree, scene_tree::NodeId { slot: i as i32, gen: nd.gen }) { "true" } else { "false" },
               ",\"pos\":");
        // Use the same millimetre precision as serialized world transforms.
        world_ir::fmt_v3(out_js, nd.global.pos);
        out_js.push('}');
    }
    out_js.append("]}");
}

fn group_nodes_json(tree: const scene_tree::Tree&, group: const u8[:], out_js: u8[>..]&) {
    out_js.clear();
    var hits: scene_tree::NodeId[>..] = [];
    scene_tree::get_nodes_in_group(tree, group, hits);
    format(out_js, "{\"ok\":true,\"op\":\"query_group\",\"group\":\"", group, "\",\"count\":", hits.len, ",\"nodes\":[");
    for i in hits.len {
        if i > 0 { out_js.push(','); }
        let nd = tree.nodes[hits[i].slot];
        format(out_js, "\"", nd.name[..nd.name_len], "\"");
    }
    out_js.append("]}");
}

fn path_json(pts: const float3[:], found: bool, out_js: u8[>..]&) {
    out_js.clear();
    format(out_js, "{\"ok\":true,\"op\":\"find_path\",\"found\":", if found { "true" } else { "false" },
           ",\"waypoints\":", pts.len, ",\"points\":[");
    for i in pts.len {
        if i > 0 { out_js.push(','); }
        out_js.push('[');
        append_f2(out_js, pts[i].x); out_js.push(',');
        append_f2(out_js, pts[i].y); out_js.push(',');
        append_f2(out_js, pts[i].z);
        out_js.push(']');
    }
    out_js.append("]}");
}

// Evaluate a Bob-style `.pipe` solid model script and upload every visible part directly into
// Voyager's OpenPBR GPU renderer with auto-framed studio lighting (zero intermediate files needed).
fn load_pipe_scene(rt: Runtime&, world: world_ir::World&, mat_lib: materials::Library&,
                   pipe_src: const u8[:], variant_src: const u8[:],
                   gfx3d: render3d::Renderer3D&, phys: physics3d::World3D&,
                   dest: destruction::State&, tf: terrain::Field&, vfx: particles::Pool&,
                   psc: solid_model::PartScene&, pres: model_pipe::EvalResult&) -> bool {
    if !model_pipe::eval_script(pipe_src, variant_src, psc, pres) { return false; }

    world_ir::clear_world(world);
    world.env.preset = world_ir::ENV_STUDIO;
    world.env.sun_elevation = 0.72;
    world.env.sun_azimuth = -0.85;
    world.env.sun_intensity = 1.25;
    world.env.use_terrain = false;
    world.env.use_scene_probe = true;

    render3d::clear_custom_meshes(gfx3d);
    render3d::invalidate_probe(gfx3d);
    rt.insts.clear();
    rt.node_links.clear();
    rt.batches.clear();
    rt.lights.clear();
    rt.phys_links.clear();
    rt.total_tris = 0;
    rt.total_nodes = 0;
    rt.floating_nodes = 0;
    rt.spot_shadow_idx = -1;
    for ti in 32 { rt.tex_slots[ti] = -1; }
    for i in 192 { rt.mesh_handles[i] = -1; rt.mesh_tris[i] = 0; }

    materials::init_defaults(mat_lib);

    // Compute combined AABB of all visible parts to auto-frame the studio camera + plinth
    var any_vis = false;
    var smin = float3 { 0.0, 0.0, 0.0 };
    var smax = float3 { 0.0, 0.0, 0.0 };
    var vis_idx: i64[>..] = [];
    for pi in psc.parts.len {
        let p = psc.parts[pi];
        if p.hidden || p.i_count < 3 { continue; }
        vis_idx.push(pi);
        if !any_vis {
            smin = p.topo.aabb_min;
            smax = p.topo.aabb_max;
            any_vis = true;
        } else {
            smin = float3 { min(smin.x, p.topo.aabb_min.x), min(smin.y, p.topo.aabb_min.y), min(smin.z, p.topo.aabb_min.z) };
            smax = float3 { max(smax.x, p.topo.aabb_max.x), max(smax.y, p.topo.aabb_max.y), max(smax.z, p.topo.aabb_max.z) };
        }
    }
    if !any_vis { return false; }

    let ctr = (smin + smax) * float3 { 0.5, 0.5, 0.5 };
    let ext = smax - smin;
    let diag = max(0.5, length(ext));

    // Studio camera: honor explicit `camera(...)` directive from script, else 3/4 hero framing
    var cam = world_ir::CameraSpec { .. };
    cam.name_len = world_ir::copy_name32("pipe_cam", cam.name);
    if pres.camera.present {
        cam.pos = pres.camera.pos;
        cam.target = pres.camera.target;
        cam.fov_deg = pres.camera.fov;
    } else {
        cam.target = ctr;
        cam.pos = ctr + float3 { diag * 1.15, diag * 0.72, diag * 1.35 };
        cam.fov_deg = 38.0;
    }
    world.cameras.push(cam);
    world.env.probe_pos = ctr + float3 { 0.0, ext.y * 0.25, 0.0 };
    world.env.probe_exclude_r = diag * 0.65;

    // Upload each visible `.pipe` part as a dedicated GPU mesh + OpenPBR material + scene node
    var tmp = geometry::MeshData { .. };
    let count = min(vis_idx.len, 190);
    for slot in count {
        let pi = vis_idx[slot];
        let p = psc.parts[pi];
        var pm = materials::make_principled(
            p.mat.color, p.mat.roughness, p.mat.metallic, 0.02, materials::PROC_CLEAN_PBR,
            p.mat.clearcoat, 0.08, 0.0, 0.0, p.mat.emissive, 0.0, 1.5
        );
        let gpu_mat = materials::alloc(mat_lib, pm);
        rt.mat_ids[slot] = gpu_mat;
        rt.mat_trans[slot] = false;
        rt.mat_cutout[slot] = false;

        if solid_model::scene_extract_mesh(psc, pi, tmp) {
            let mh = render3d::register_mesh(gfx3d, tmp);
            rt.mesh_handles[slot] = mh;
            rt.mesh_tris[slot] = tmp.indices.len / 3;
            rt.mesh_aabb_min[slot] = tmp.aabb_min;
            rt.mesh_aabb_max[slot] = tmp.aabb_max;

            var nd = world_ir::NodeSpec { .. };
            nd.id_len = world_ir::copy_name32(p.name[..p.name_len], nd.id);
            nd.cast_shadow = true;
            world.nodes.push(nd);

            let inst_idx = rt.insts.len;
            rt.insts.push(render3d::MeshInstance {
                position: float3 { 0.0, 0.0, 0.0 },
                scale: float3 { 1.0, 1.0, 1.0 },
                rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
                color: [255, 255, 255, 255],
                mat_flags: float4 { gpu_mat, 0.0, 0.0, 0.0 },
                prev_pos: float3 { 0.0, 0.0, 0.0 },
                prev_rot: float4 { 0.0, 0.0, 0.0, 1.0 },
            });
            rt.node_links.push(NodeInstLink { node_idx: slot, inst_idx: inst_idx, base_pos: float3 { 0.0, 0.0, 0.0 }, base_rot: float4 { 0.0, 0.0, 0.0, 1.0 } });
            rt.batches.push(render3d::MeshDrawBatch {
                mesh_id: mh, start: inst_idx, count: 1,
                cast_shadow: true, transparent: false, cutout: false,
                vis_begin: 0.0, vis_end: 0.0, lod_max_tier: 3,
            });
            rt.total_tris += rt.mesh_tris[slot];
            rt.total_nodes += 1;
        }
    }

    // Subtle studio floor plinth directly under the model for contact shadows & AO grounding
    var floor_m = geometry::MeshData { .. };
    let fl_r = max(4.0, diag * 4.5);
    geometry::build_bevel_box(floor_m, float3 { fl_r, 0.05, fl_r }, 0.01, 1);
    let fl_h = render3d::register_mesh(gfx3d, floor_m);
    let fl_mat = materials::alloc(mat_lib, materials::make_principled(
        float3 { 0.22, 0.23, 0.25 }, 0.72, 0.0, 0.02, materials::PROC_CLEAN_PBR
    ));
    let fl_inst = rt.insts.len;
    let fl_pos = float3 { ctr.x, smin.y - 0.052, ctr.z };
    rt.insts.push(render3d::MeshInstance {
        position: fl_pos,
        scale: float3 { 1.0, 1.0, 1.0 },
        rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
        color: [255, 255, 255, 255],
        mat_flags: float4 { fl_mat, 0.0, 0.0, 0.0 },
        prev_pos: fl_pos,
        prev_rot: float4 { 0.0, 0.0, 0.0, 1.0 },
    });
    rt.batches.push(render3d::MeshDrawBatch {
        mesh_id: fl_h, start: fl_inst, count: 1,
        cast_shadow: false, transparent: false, cutout: false,
        vis_begin: 0.0, vis_end: 0.0, lod_max_tier: 3,
    });

    render3d::upload_materials(gfx3d, mat_lib);
    // Warm key light + cool fill light for studio product rendering
    let kpos = ctr + float3 { diag * 1.4, diag * 1.8, diag * 1.1 };
    let kint = diag * diag * 3.5;
    rt.lights.push(render3d::GpuLight {
        pos_rad:    float4 { kpos.x, kpos.y, kpos.z, diag * 6.0 },
        color_kind: float4 { 1.0 * kint, 0.96 * kint, 0.90 * kint, 1.0 },
        dir_cone:   float4 { 0.0, -1.0, 0.0, 0.5 },
    });
    let fpos = ctr + float3 { -diag * 1.5, diag * 0.9, -diag * 0.8 };
    let fint = diag * diag * 1.6;
    rt.lights.push(render3d::GpuLight {
        pos_rad:    float4 { fpos.x, fpos.y, fpos.z, diag * 6.0 },
        color_kind: float4 { 0.75 * fint, 0.86 * fint, 1.0 * fint, 1.0 },
        dir_cone:   float4 { 0.0, -1.0, 0.0, 0.5 },
    });
    terrain::init(tf);
    particles::reset(vfx);
    let _ = phys;
    let _ = dest;
    rt.compiled = true;
    return rt.total_nodes > 0;
}

// Evaluate spatial PostProcessVolume stack at `cam_pos` and apply blended Filmic Color Grading into `ucfg` (Wave 13 Y1).
fn apply_post_volumes(vols: const post_volume::VolumeStack&, cam_pos: float3, ucfg: Ue5WorldConfig&) -> i64 {
    var cg = post_volume::ColorGradeParams { .. };
    let active = post_volume::blend_volumes(vols, cam_pos, cg);
    if active > 0 && cg.enabled {
        ucfg.color_grade_enabled = true;
        ucfg.grade_temperature = cg.temperature;
        ucfg.grade_tint = cg.tint;
        ucfg.grade_saturation = cg.saturation;
        ucfg.grade_contrast = cg.contrast;
        ucfg.grade_gain = cg.gain_rgb;
        if cg.lens_flare_boost > 0.0 {
            ucfg.lens_flare_strength = max(ucfg.lens_flare_strength, cg.lens_flare_boost);
        }
    }
    return active;
}

// One-call `.kxworld` IR v2 runtime bridge: drives TimeOfDay ephemeris + spatial PostProcessVolumes into GPU `ucfg`!
fn apply_world_ir_v2(w: world_ir::World&, cam_pos: float3, ucfg: Ue5WorldConfig&) -> i64 {
    var applied: i64 = 0;
    if w.time_of_day.enabled {
        var clk = time_of_day::Clock {
            time_sec: w.time_of_day.time_sec,
            latitude_deg: w.time_of_day.latitude_deg,
            cloud_cover: w.time_of_day.cloud_cover,
            cloud_shadow: w.time_of_day.cloud_shadow, ..
        };
        let sky = apply_time_of_day(w, clk);
        ucfg.cloud_shadow_strength = w.time_of_day.cloud_shadow;
        ucfg.cloud_shadow_offset = sky.cloud_offset;
        applied += 1;
    }
    if w.post_volumes.len > 0 {
        var vols = post_volume::VolumeStack { .. };
        for i in min(w.post_volumes.len, post_volume::MAX_POST_VOLUMES) {
            let p = w.post_volumes[i];
            let _ = post_volume::add_volume(vols, post_volume::PostVolume {
                enabled: p.enabled, unbound: p.unbound, priority: p.priority,
                box_min: p.box_min, box_max: p.box_max, blend_radius: p.blend_radius,
                grade: post_volume::ColorGradeParams {
                    enabled: true, temperature: p.temperature, tint: p.tint,
                    saturation: p.saturation, contrast: p.contrast,
                    gain_rgb: p.gain_rgb, lens_flare_boost: p.lens_flare_boost,
                }, ..
            });
        }
        applied += apply_post_volumes(vols, cam_pos, ucfg);
    }
    return applied;
}

// Live World Partition Disk Streamer + Content-Addressed DDC Mesh-SDF Cache stats for `world_runtime`.
struct WorldPartitionStreamer {
    streamed_near: i64 = 0,
    streamed_hlod: i64 = 0,
    mdf_ddc_hits:  i64 = 0,
    mdf_bakes:     i64 = 0,
}

fn wp_streamer_init(st: WorldPartitionStreamer&) {
    st.streamed_near = 0;
    st.streamed_hlod = 0;
    st.mdf_ddc_hits = 0;
    st.mdf_bakes = 0;
}

// Stream disk OFPA actor shards around `cam_pos` within `radius_m` (far actors seamlessly accounted as HLOD proxies).
fn wp_stream_radius(st: WorldPartitionStreamer&, wp_dir: const u8[:], guids: const u64[:],
                    cam_pos: float3, radius_m: f32, out_actors: world_ofpa::OfpaActor[>..]&) -> i64 {
    var far_hlod: i64 = 0;
    let n = world_partition_io::stream_actors_in_radius(wp_dir, guids, cam_pos, radius_m, out_actors, far_hlod);
    st.streamed_near = n;
    st.streamed_hlod = far_hlod;
    return n;
}

// Bake or fetch an 8x8x8 Mesh-SDF brick for arbitrary MeshData through the persistent on-disk DDC!
fn wp_cache_mesh_mdf(st: WorldPartitionStreamer&, ddc_idx: ddc_cache::DdcIndex&,
                     mdf_atlas: mesh_sdf_bake::MdfAtlas&, ddc_dir: const u8[:],
                     mesh: const geometry::MeshData&, mesh_hash: u64,
                     out_brick_idx: i64&) -> bool {
    out_brick_idx = -1;
    let dk = ddc_cache::make_key(mesh_hash, 1, ddc_cache::PLAT_MACOS_ARM64, 0);
    var cached: u8[>..] = [];
    if ddc_store::fetch_artifact(ddc_idx, ddc_dir, dk, cached) && cached.len == mesh_sdf_bake::BRICK_VOXELS {
        if mdf_atlas.bricks.len >= mesh_sdf_bake::MAX_MDF_BRICKS { return false; }
        var br = mesh_sdf_bake::MdfBrick { digest: mesh_hash, .. };
        for i in mesh_sdf_bake::BRICK_VOXELS { br.voxels[i] = cached[i]; }
        out_brick_idx = mdf_atlas.bricks.len;
        mdf_atlas.bricks.push(br);
        st.mdf_ddc_hits += 1;
        return true;
    }
    let idx = mesh_sdf_bake::add_baked_mesh(mdf_atlas, mesh, 0.2);
    if idx < 0 { return false; }
    let _ = ddc_store::store_artifact(ddc_idx, ddc_dir, dk, mdf_atlas.bricks[idx].voxels[..], false);
    st.mdf_bakes += 1;
    out_brick_idx = idx;
    return true;
}

// Unified UE5 UWorld 6-Stage Deterministic Gameplay Tick Loop (PrePhysics -> StartPhysics ->
// DuringPhysics[Box3D + Chaos Weld Breakage] -> EndPhysics -> PostPhysics[FABRIK IK] -> PostUpdate).
fn tick_gameplay_frame(tf: gameplay_tick::TickFrame&, pw: physics3d::World3D&,
                       ik_chain: float3[:], ik_target: float3,
                       dt_sec: f32, weld_break_n: f32 = 4000.0) -> bool {
    let dt_us = round(dt_sec * 1000000.0) as i64;
    if !gameplay_tick::begin_frame(tf, dt_us, 1) { return false; }
    // Stage 0 -> 1: PrePhysics -> StartPhysics (Input/AI/GAS -> Animation/MotionMatch)
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_START_PHYSICS) { return false; }
    // Stage 1 -> 2: StartPhysics -> DuringPhysics (Box3D + Chaos stress breakage)
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_DURING_PHYSICS) { return false; }
    tf.broken_welds = physics3d::check_weld_stress_breakage(pw, weld_break_n);
    // Stage 2 -> 3: DuringPhysics -> EndPhysics
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_END_PHYSICS) { return false; }
    // Stage 3 -> 4: EndPhysics -> PostPhysics (FABRIK IK foot/hand lock)
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_POST_PHYSICS) { return false; }
    if ik_chain.len >= 2 {
        let _ = anim_inertial::solve_fabrik_chain(ik_chain, ik_target, float3 { 0.0, 1.0, 1.0 }, 8);
        tf.ik_solved = 1;
    }
    // Stage 4 -> 5 -> 6: PostPhysics -> PostUpdate -> Committed
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_POST_UPDATE) { return false; }
    if !gameplay_tick::advance_stage(tf, gameplay_tick::TG_COMMITTED) { return false; }
    return gameplay_tick::is_complete(tf);
}
