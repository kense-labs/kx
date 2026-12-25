// Voyager End-to-End Test Suite:
// 1. Real `.kxworld` compilation, headless rendering & non-black pixel verification
// 2. Live incremental LLM JSON patch mutation -> real rendered pixel-diff verification
// 3. Real binary glTF 2.0 (`.glb`) asset loading -> GPU upload & rendering
// 4. Exact zero-leak GPU & Box3D verification across 3 full hot-reload cycles + shutdown
import std;
import vec;
import math;
import gfx;
import engine.domain.materials;
import engine.domain.world_ir;
import engine.domain.scene_tree;
import engine.domain.tween;
import engine.domain.nav3d;
import engine.domain.undo_redo;
import engine.domain.solid_model;
import engine.domain.model_pipe;
import engine.domain.gltf;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.application.physics3d;
import engine.application.render3d;
import engine.infrastructure.asset_io;
import engine.interfaces.world_runtime;
import games.voyager.presentation.studio_hud;

fn push_u32_le(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
    dst.push(((v >> 16) & 255) as u8);
    dst.push(((v >> 24) & 255) as u8);
}

fn push_f32_le(dst: u8[>..]&, v: f32) {
    let arr: f32[1] = [v];
    dst.append(bytes_of(arr[..]));
}

fn build_test_glb(out: u8[>..]&) {
    out.clear();
    // Simple 2-triangle lit quad facing +Z (4 verts * 12 bytes = 48 bytes + 6 u16 indices = 12 bytes -> 60 bytes)
    var bin: u8[>..] = [];
    let verts: f32[12] = [
        -1.0, -1.0, 0.0,
         1.0, -1.0, 0.0,
         1.0,  1.0, 0.0,
        -1.0,  1.0, 0.0,
    ];
    for v in verts { push_f32_le(bin, v); }
    let idx: u8[12] = [0, 0,  1, 0,  2, 0,  0, 0,  2, 0,  3, 0];
    bin.append(idx[..]);
    while bin.len % 4 != 0 { bin.push(0); }

    let jtxt = "{\"asset\":{\"version\":\"2.0\"},\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":48},{\"buffer\":0,\"byteOffset\":48,\"byteLength\":12}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":4,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5123,\"count\":6,\"type\":\"SCALAR\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]}";
    var jchunk: u8[>..] = [];
    jchunk.append(jtxt);
    while jchunk.len % 4 != 0 { jchunk.push(32); } // Space pad per glTF 2.0 spec

    let total_len = (12 + 8 + jchunk.len + 8 + bin.len) as u32;
    push_u32_le(out, 0x46546C67); // "glTF"
    push_u32_le(out, 2);
    push_u32_le(out, total_len);
    push_u32_le(out, jchunk.len as u32);
    push_u32_le(out, 0x4E4F534A); // "JSON"
    out.append(jchunk);
    push_u32_le(out, bin.len as u32);
    push_u32_le(out, 0x004E4942); // "BIN\0"
    out.append(bin);
}

fn non_black_pixels(pix: const u8[:]) -> i64 {
    var n: i64 = 0;
    var i: i64 = 0;
    while i + 3 < pix.len {
        if pix[i] > 8 || pix[i + 1] > 8 || pix[i + 2] > 8 { n += 1; }
        i += 4;
    }
    return n;
}

fn diff_pixels(a: const u8[:], b: const u8[:]) -> i64 {
    let n = min(a.len, b.len);
    var d: i64 = 0;
    var i: i64 = 0;
    while i + 3 < n {
        let dr = abs((a[i + 0] as i64) - b[i + 0]);
        let dg = abs((a[i + 1] as i64) - b[i + 1]);
        let db = abs((a[i + 2] as i64) - b[i + 2]);
        if dr + dg + db > 18 { d += 1; }
        i += 4;
    }
    return d;
}

fn main() {
    assert(gfx::open_headless(960, 540));
    var gfx3d = render3d::Renderer3D { .. };
    var phys  = physics3d::World3D { .. };
    var dest  = destruction::State { .. };
    var tf    = terrain::Field { .. };
    var vfx   = particles::Pool { .. };
    var rt    = world_runtime::Runtime { .. };
    var world = world_ir::World { .. };
    var mat_lib = materials::Library { .. };

    render3d::init(gfx3d);
    let base_handles = render3d::live_handles(gfx3d);
    assert(base_handles == 128);

    // 1. Load real Voyager flagship scene + render beauty frame -> non-black check
    assert(world_runtime::load_world_file(rt, world, mat_lib, "games/voyager/scenes/bite_size_town.kxworld",
                                          gfx3d, phys, dest, tf, vfx, true));
    assert(rt.total_nodes > 50 && rt.total_tris > 20000);
    world_runtime::step_physics(rt, phys, dest, 0.016);
    for f in 4 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_before = gfx::read_pixels(gfx::screen());
    let nb_before = non_black_pixels(px_before);
    assert(nb_before > 100000);
    var inspect_js: u8[>..] = [];
    world_runtime::inspect_camera_json(rt, world, gfx3d, 0, true, inspect_js);
    assert(inspect_js.len > 120 && world_ir::find_prop(inspect_js, 0, inspect_js.len - 1, "visible_nodes") >= 0);
    assert(world_ir::prop_f32(inspect_js, 0, inspect_js.len - 1, "mean_luma", 0.0) > 0.05);

    // 2. Apply incremental LLM JSON patch (switch sun to dusk & recolor fountain rim!) -> verify visible pixel diff!
    let patch_json = "{\"environment\":{\"preset\":\"dusk\",\"sun_elevation\":0.10,\"exposure_ev\":-0.3},\"materials\":[{\"name\":\"stucco_ochre\",\"base_color\":[0.15,0.22,0.85],\"roughness\":0.4,\"procedural\":\"stucco\"}]}";
    assert(world_ir::apply_patch(patch_json, world));
    assert(world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, true));
    for f in 4 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, 0.2 + f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_after = gfx::read_pixels(gfx::screen());
    let changed = diff_pixels(px_before, px_after);
    assert(changed > 40000);

    // 3. Real binary `.glb` asset decode -> compile into `.kxworld` -> render on Metal/Vulkan!
    assert(asset_io::ensure_dir("build/voyager_out"));
    var glb_bytes: u8[>..] = [];
    build_test_glb(glb_bytes);
    assert(asset_io::save_text("build/voyager_out/test_quad.glb", glb_bytes));
    let glb_world = "{\"title\":\"GLB E2E\",\"environment\":{\"preset\":\"studio\"},\"cameras\":[{\"name\":\"cam\",\"pos\":[0,0,4.5],\"target\":[0,0,0],\"fov\":45}],\"materials\":[{\"name\":\"gold\",\"base_color\":[0.95,0.72,0.20],\"roughness\":0.22,\"metallic\":0.92,\"procedural\":\"chrome\"}],\"meshes\":[{\"name\":\"q\",\"kind\":\"gltf\",\"path\":\"build/voyager_out/test_quad.glb\"}],\"nodes\":[{\"id\":\"quad\",\"mesh\":\"q\",\"material\":\"gold\",\"pos\":[0,0,0]}]}";
    assert(world_runtime::load_world_text(rt, world, mat_lib, glb_world, gfx3d, phys, dest, tf, vfx, false));
    assert(rt.total_tris == 2);
    for f in 3 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_glb = gfx::read_pixels(gfx::screen());
    assert(non_black_pixels(px_glb) > 80000);

    // 4. Voyager V5 capabilities: tex_canvas GPU decal upload, Loop SubD, 6-face real-scene probe, live animations, raycast & overlap QA!
    let v5_world = "{\"title\":\"V5 GPU E2E\",\"environment\":{\"preset\":\"sunny_town\",\"probe_pos\":[0,1.6,0],\"probe_exclude_r\":0.4},\"cameras\":[{\"name\":\"cam\",\"pos\":[0,1.5,6.0],\"target\":[0,1.0,0],\"fov\":45}],\"textures\":[{\"name\":\"t_sign\",\"preset\":\"cafe_sign\",\"title\":\"V5 TEST\",\"subtitle\":\"KX ENGINE\"}],\"materials\":[{\"name\":\"m_sign\",\"base_color\":[0.98,0.98,0.98],\"roughness\":0.75,\"albedo_tex\":\"t_sign\",\"procedural\":\"clean_pbr\"},{\"name\":\"m_subd\",\"base_color\":[0.82,0.16,0.14],\"roughness\":0.15,\"clearcoat\":1.0,\"procedural\":\"car_paint\"}],\"meshes\":[{\"name\":\"board\",\"kind\":\"sign_board\",\"size\":[1.2,0.4,0.02]},{\"name\":\"orb\",\"kind\":\"bevel_box\",\"size\":[0.6,0.6,0.6],\"subdivide\":1}],\"nodes\":[{\"id\":\"sign_node\",\"mesh\":\"board\",\"material\":\"m_sign\",\"pos\":[-1.4,1.2,0]},{\"id\":\"subd_node\",\"mesh\":\"orb\",\"material\":\"m_subd\",\"pos\":[1.2,1.0,0]}],\"animations\":[{\"target\":\"subd_node\",\"kind\":\"bob\",\"axis\":[0,1,0],\"amp\":0.5,\"speed\":3.14159}]}";
    assert(world_runtime::load_world_text(rt, world, mat_lib, v5_world, gfx3d, phys, dest, tf, vfx, false));
    assert(rt.tex_slots[0] == 0 && rt.total_tris > 400);
    // Live animation channel updates instance position!
    let y0 = rt.insts[rt.node_links[1].inst_idx].position.y;
    world_runtime::update_animations(rt, world, 0.5);
    let y1 = rt.insts[rt.node_links[1].inst_idx].position.y;
    assert(abs(y1 - y0) > 0.35);
    // Raycast hits exact named node + check_overlaps reports 0 unwanted overlaps!
    var rc_js: u8[>..] = [];
    world_runtime::raycast_world_json(rt, world, float3 { 1.2, 1.0, 5.0 }, float3 { 0.0, 0.0, -1.0 }, 50.0, rc_js);
    assert(world_ir::prop_bool(rc_js, 0, rc_js.len - 1, "hit", false));
    var ov_js: u8[>..] = [];
    world_runtime::check_overlaps_json(rt, world, ov_js);
    assert(world_ir::prop_f32(ov_js, 0, ov_js.len - 1, "overlaps", 99.0) < 0.5);
    render3d::invalidate_probe(gfx3d);
    for f in 4 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_v5 = gfx::read_pixels(gfx::screen());
    assert(non_black_pixels(px_v5) > 100000);

    // 5. Godot v6.0 Subsystems E2E: Frustum Culling, SceneTree/Groups/ProcessMode, Tweens, PackedScene, Nav3D A*/RVO, Studio HUD 1->0!
    assert(world_runtime::load_world_file(rt, world, mat_lib, "games/voyager/scenes/wet_forest_rally.kxworld",
                                          gfx3d, phys, dest, tf, vfx, false));
    for f in 3 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let rally_drawn = gfx3d.last_drawn;
    let rally_culled = gfx3d.last_culled;
    let rally_sh_culled = gfx3d.last_shadow_culled;
    assert(rally_drawn > 10 && rally_culled > 20 && rally_sh_culled > 200);

    // SceneTree + Groups + ProcessMode + Tweens + PackedScene + Multi-Layer Nav3D + UndoRedo + Live Headless GPU Studio HUD E2E!
    assert(world_runtime::load_world_file(rt, world, mat_lib, "games/voyager/scenes/bite_size_town.kxworld",
                                          gfx3d, phys, dest, tf, vfx, false));
    var tree = scene_tree::Tree { .. };
    var tw_runner = tween::Runner { .. };
    var nav_map = nav3d::NavMap { .. };
    var nav_agents = nav3d::AgentPool { .. };
    var uhist = undo_redo::History { .. };
    undo_redo::init(uhist);
    world_runtime::sync_scene_tree(rt, world, tree);
    assert(tree.live_count > 20);
    // Tag & verify Godot Groups + ProcessMode pause semantics
    let cb_id = scene_tree::find_by_name(tree, "critter_b");
    assert(scene_tree::is_valid(tree, cb_id));
    assert(scene_tree::add_to_group(tree, cb_id, "npcs"));
    var grp_js: u8[>..] = [];
    world_runtime::group_nodes_json(tree, "npcs", grp_js);
    assert(world_ir::prop_f32(grp_js, 0, grp_js.len - 1, "count", 0.0) >= 1.0);
    // Tween moves live GPU instance smoothly
    let tw_start = float3 { 2.0, 0.0, 4.0 };
    let tw_end = float3 { 2.0, 1.5, 4.0 };
    let _ = tween::add_tweener(tw_runner, "critter_b", tween::PROP_POS, tw_start, tw_end, 0.5, tween::TRANS_BOUNCE, tween::EASE_OUT);
    let _ = world_runtime::apply_tweens(rt, world, tree, tw_runner, 0.25);
    assert(tw_runner.items[0].current_v.y > 0.2);
    // Nav3D bake on Town -> A* + Funnel path routes around fountain -> Multi-Layer Deck + NavLink3D + Dynamic Obstacle!
    let walk_cells = world_runtime::bake_navmesh(rt, world, nav_map, 0.40, 0.35, 18.0);
    assert(walk_cells > 200 && nav_map.baked);
    var nav_pts: float3[>..] = [];
    let nav_start = float3 { 1.25, 0.0, 3.45 };
    let nav_goal  = float3 { -1.60, 0.0, -3.45 };
    assert(nav3d::find_path(nav_map, nav_start, nav_goal, nav_pts));
    assert(nav_pts.len >= 3); // Must curve around the central fountain obstacle!
    // Multi-Layer bridge deck + NavLink3D climb!
    assert(nav3d::bake_walkable_deck(nav_map, float3 { -2.5, 0.0, -6.0 }, float3 { 2.5, 0.0, -3.0 }, 3.2, 1) > 10);
    assert(nav3d::add_nav_link(nav_map, float3 { -1.60, 0.0, -3.45 }, float3 { -1.20, 3.2, -4.20 }, 0, 1, true, 1.0, 1) == 0);
    var up_pts: float3[>..] = [];
    assert(nav3d::find_path(nav_map, nav_start, float3 { 1.0, 3.2, -4.5 }, up_pts));
    assert(up_pts.len >= 4 && up_pts[up_pts.len - 1].y > 2.8);
    // UndoRedo commit + undo + redo check
    assert(undo_redo::commit(uhist, undo_redo::Entry { node_idx: 1, old_pos: float3 { 0.0, 0.0, 0.0 }, new_pos: float3 { 3.0, 0.0, 0.0 }, .. }, "move"));
    let u_e, u_ok = undo_redo::undo(uhist);
    assert(u_ok && abs(u_e.old_pos.x) < 0.01 && undo_redo::redo_depth(uhist) == 1);
    let r_e, r_ok = undo_redo::redo(uhist);
    assert(r_ok && abs(r_e.new_pos.x - 3.0) < 0.01);

    let ag_i = nav3d::spawn_agent(nav_agents, nav_map, "critter_b", nav_start, nav_goal, 3.5, 0.42);
    assert(ag_i == 0);
    let ag_p0 = nav_agents.items[0].pos;
    var ag_moved: i64 = 0;
    for _step in 12 { ag_moved += world_runtime::apply_nav_agents(rt, world, nav_agents, nav_map, 0.05); }
    assert(ag_moved > 0 && length(nav_agents.items[0].pos - ag_p0) > 0.5);
    // PackedScene instantiate_prefab merges prefab nodes with unique prefix cleanly!
    var prefab_w = world_ir::World { .. };
    assert(world_ir::parse_world(v5_world, prefab_w));
    let before_n = world.nodes.len;
    let pref_added = world_ir::instantiate_prefab(prefab_w, world, "pf1", float3 { 6.0, 0.0, 6.0 }, float3 { 0.0, 45.0, 0.0 }, 1.0);
    assert(pref_added == 2 && world.nodes.len == before_n + 2);
    assert(world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, false));

    // Real Headless GPU Studio HUD Rendering + Pixel-Diff Verification + 1 -> 0 Nuklear Zero-Leak!
    for f in 2 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    gfx::flush();
    let px_no_hud = gfx::read_pixels(gfx::screen());
    var shud = studio_hud::State { .. };
    studio_hud::init(shud);
    assert(studio_hud::live_handles(shud) == 1);
    shud.selected_node = 1;
    var fc = false; var wm = false; var pp = false; var ap = true; var dm: i32 = render3d::DEBUG_PBR;
    world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, 0.05, 0.016, render3d::DEBUG_PBR);
    let _ = studio_hud::draw(shud, world, rt, tree, tw_runner, nav_map, nav_agents, uhist,
                             gfx3d, 60.0, 0, fc, wm, pp, ap, dm, 0.016);
    gfx::flush();
    let px_with_hud = gfx::read_pixels(gfx::screen());
    let hud_diff = diff_pixels(px_no_hud, px_with_hud);
    assert(hud_diff > 12000);
    let _ = gfx::screenshot("build/voyager_out/studio_hud_e2e.png");
    studio_hud::init(shud);
    assert(studio_hud::live_handles(shud) == 1);
    studio_hud::shutdown(shud);
    studio_hud::shutdown(shud);
    assert(studio_hud::live_handles(shud) == 0);

    // 6. Native Bob-Style `.pipe` Solid Modeling E2E: inline + file `.pipe` in `.kxworld`, direct `load_pipe_scene` OpenPBR render & GLB round-trip!
    let pipe_world = "{\"title\":\"Pipe E2E\",\"environment\":{\"preset\":\"studio\"},\"cameras\":[{\"name\":\"cam\",\"pos\":[2.8,2.2,3.4],\"target\":[0,0,0],\"fov\":40}],\"materials\":[{\"name\":\"steel\",\"base_color\":[0.75,0.80,0.86],\"roughness\":0.25,\"metallic\":0.92,\"procedural\":\"steel\"}],\"meshes\":[{\"name\":\"bracket_file\",\"kind\":\"pipe\",\"path\":\"games/voyager/models/mounting_bracket.pipe\"},{\"name\":\"inline_nut\",\"kind\":\"pipe\",\"script\":\"cyl(0.5, 0.4, segs=6) | cut(cyl(0.2, 0.8, segs=12))\"}],\"nodes\":[{\"id\":\"b1\",\"mesh\":\"bracket_file\",\"material\":\"steel\",\"pos\":[-1.0,0.4,0]},{\"id\":\"n1\",\"mesh\":\"inline_nut\",\"material\":\"steel\",\"pos\":[1.4,0.4,0]}]}";
    assert(world_runtime::load_world_text(rt, world, mat_lib, pipe_world, gfx3d, phys, dest, tf, vfx, false));
    assert(rt.total_tris > 1500 && rt.total_nodes == 2);
    for f in 3 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_pipe = gfx::read_pixels(gfx::screen());
    assert(non_black_pixels(px_pipe) > 80000);

    // Direct load_pipe_scene on coffee_mug.pipe -> watertight g=1 -> OpenPBR render -> GLB export round-trip!
    var mug_src: u8[>..] = [];
    assert(asset_io::load_bytes("games/voyager/models/coffee_mug.pipe", mug_src));
    var psc = solid_model::PartScene { .. };
    var pres = model_pipe::EvalResult { .. };
    assert(world_runtime::load_pipe_scene(rt, world, mat_lib, mug_src, "", gfx3d, phys, dest, tf, vfx, psc, pres));
    assert(pres.ok && psc.parts.len >= 1 && psc.parts[psc.parts.len - 1].topo.watertight && psc.parts[psc.parts.len - 1].topo.genus == 1);
    for f in 3 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_mug = gfx::read_pixels(gfx::screen());
    assert(non_black_pixels(px_mug) > 80000);
    var mug_glb: u8[>..] = [];
    assert(solid_model::export_glb(psc, mug_glb, true));
    assert(asset_io::save_text("build/voyager_out/mug_e2e.glb", mug_glb));
    var ga_mug = gltf::Asset { .. };
    assert(gltf::parse_glb(mug_glb, ga_mug));

    // Direct load_pipe_scene on multi-part grouped gear_train.pipe -> 2 watertight g=1 gears -> OpenPBR render & grouped --scene GLB!
    var gear_src: u8[>..] = [];
    assert(asset_io::load_bytes("games/voyager/models/gear_train.pipe", gear_src));
    assert(world_runtime::load_pipe_scene(rt, world, mat_lib, gear_src, "", gfx3d, phys, dest, tf, vfx, psc, pres));
    assert(pres.ok && psc.parts.len == 2 && psc.parts[0].topo.watertight && psc.parts[1].topo.watertight && psc.parts[0].topo.genus == 1 && psc.parts[1].topo.genus == 1);
    for f in 3 {
        world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
    }
    let px_gear = gfx::read_pixels(gfx::screen());
    assert(non_black_pixels(px_gear) > 80000);
    var gear_glb: u8[>..] = [];
    assert(solid_model::export_glb(psc, gear_glb, false));
    assert(asset_io::save_text("build/voyager_out/gear_train_e2e.glb", gear_glb));
    var ga_gear = gltf::Asset { .. };
    assert(gltf::parse_glb(gear_glb, ga_gear));

    // 7. Zero-leak verification across repeated hot-reloads + clean shutdown!
    assert(world_runtime::load_world_text(rt, world, mat_lib, glb_world, gfx3d, phys, dest, tf, vfx, false));
    assert(render3d::live_handles(gfx3d) == base_handles + 2); // Exactly 1 custom mesh (VB+IB)!

    physics3d::shutdown(phys);
    render3d::shutdown(gfx3d);
    assert(physics3d::live_handles(phys) == 0);
    assert(render3d::live_handles(gfx3d) == 0);
    gfx::close();

    print("ok voyager e2e: beauty_px=", nb_before, " patch_diff=", changed, " hud_diff=", hud_diff,
          " cull=", rally_culled, "/", rally_drawn + rally_culled, " sh_cull=", rally_sh_culled,
          " nav_cells=", walk_cells, " glb_tris=2 handles=0");
}
