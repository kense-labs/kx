// KX Voyager Studio & Headless LLM 3D World Engine CLI.
// Gives ANY LLM a closed-loop, Voyager-class 3D world creation, live hot-reload, physics simulation,
// and multi-camera / multi-AOV photorealistic rendering substrate in pure K.
//
// Usage:
//   Headless LLM batch render:
//     ./build/kx_world --world games/voyager/scenes/wet_forest_rally.kxworld \
//       --render-all --out-dir out --width 1280 --height 720 --warmup 16 \
//       --aovs beauty,normal,gtao,ssgi,ssr --report out/report.json
//   Interactive Live-Reload Studio (auto hot-reloads on .kxworld file edits!):
//     ./build/kx_world --world games/voyager/scenes/wet_forest_rally.kxworld
import std;
import vec;
import math;
import os;
import gfx;
import physics;
import engine.domain.destruction;
import engine.domain.particles;
import engine.domain.terrain;
import engine.domain.materials;
import engine.domain.world_ir;
import engine.domain.scene_tree;
import engine.domain.tween;
import engine.domain.nav3d;
import engine.domain.input_map;
import engine.domain.char_body;
import engine.domain.undo_redo;
import engine.domain.audio_bus;
import engine.domain.geometry;
import engine.domain.gltf;
import engine.domain.mesh_obj;
import engine.domain.solid_model;
import engine.domain.model_pipe;
import engine.application.physics3d;
import engine.application.render3d;
import engine.infrastructure.asset_io;
import engine.interfaces.world_runtime;
import engine.domain.type_registry;
import engine.domain.ui_control;
import engine.domain.material_graph;
import engine.domain.pcg_graph;
import engine.domain.ai_grid;
import engine.domain.frame_pipeline;
import games.voyager.presentation.studio_hud;
import games.voyager.presentation.editor_panel;

fn camera_basis(yaw: f32, pitch: f32) -> float3, float3 {
    let cp = cos(pitch);
    let fwd = normalize(float3 { cos(yaw) * cp, sin(pitch), sin(yaw) * cp });
    let right = normalize(cross(fwd, float3 { 0.0, 1.0, 0.0 }));
    return fwd, right;
}

fn aov_mode_from_name(name: const u8[:]) -> i32 {
    if name == "beauty"     { return render3d::DEBUG_PBR; }
    if name == "albedo"     { return render3d::DEBUG_ALBEDO; }
    if name == "normal"     { return render3d::DEBUG_NORMAL; }
    if name == "shadow"     { return render3d::DEBUG_SHADOW; }
    if name == "wireframe"  { return render3d::DEBUG_WIREFRAME; }
    if name == "gtao" || name == "ao" { return render3d::DEBUG_SSAO; }
    if name == "ssgi" || name == "gi" { return render3d::DEBUG_GI; }
    if name == "rough_metal"{ return render3d::DEBUG_ROUGH_METAL; }
    if name == "ssr"        { return render3d::DEBUG_SSR; }
    if name == "volumetric" || name == "vol" { return render3d::DEBUG_VOLUMETRIC; }
    if name == "depth"      { return render3d::DEBUG_DEPTH; }
    if name == "lumen_gi"   { return render3d::DEBUG_LUMEN_GI; }
    if name == "lumen_dfao" { return render3d::DEBUG_LUMEN_DFAO; }
    if name == "nanite_clusters" { return render3d::DEBUG_NANITE_CLUSTERS; }
    return -1;
}

fn append_json_escaped(out: u8[>..]&, s: const u8[:]) {
    for c in s {
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c >= 32 { out.push(c); }
    }
}

// Extract raw JSON-RPC `id` token (integer or quoted string) verbatim for exact MCP 2.0 response correlation!
fn extract_rpc_id(src: const u8[:], r0: i64, r1: i64, out_id: u8[>..]&) -> bool {
    out_id.clear();
    let ik = world_ir::find_prop(src, r0, r1, "id");
    if ik < 0 { return false; }
    var p = ik;
    while p < r1 && (src[p] == ' ' || src[p] == '\t' || src[p] == '\n' || src[p] == '\r') { p += 1; }
    if p >= r1 { return false; }
    if src[p] == '"' {
        let s = p;
        p += 1;
        while p < r1 && !(src[p] == '"' && src[p - 1] != '\\') { p += 1; }
        if p < r1 { out_id.append(src[s..p + 1]); return true; }
        return false;
    }
    let s = p;
    while p < r1 && src[p] != ',' && src[p] != '}' && src[p] != ' ' && src[p] != '\t' && src[p] != '\n' && src[p] != '\r' {
        p += 1;
    }
    if p > s { out_id.append(src[s..p]); return true; }
    return false;
}

let MCP_TOOLS_JSON = "[{\"name\":\"catalog\",\"description\":\"List all 45 built-in mesh kits, 9 typography/canvas texture presets, 5 animation kinds, 35 procedural OpenPBR materials, 6 environment presets, 3 filmic tonemappers, 12 diagnostic AOVs, and 14 Godot-aligned runtime subsystems.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"load_world\",\"description\":\"Load a declarative `.kxworld` JSON file from disk into the persistent GPU session.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\",\"description\":\"Path to .kxworld file\"},\"physics\":{\"type\":\"number\",\"description\":\"1 to enable Box3D rigid-body physics, 0 otherwise\",\"default\":0}},\"required\":[\"path\"]}},{\"name\":\"load_world_inline\",\"description\":\"Load an inline `.kxworld` JSON world object directly without writing a file.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"world\":{\"type\":\"object\",\"description\":\"Complete .kxworld scene object\"},\"physics\":{\"type\":\"number\",\"default\":0}},\"required\":[\"world\"]}},{\"name\":\"patch_world\",\"description\":\"Apply a Turing-complete incremental JSON patch (partial-field upsert of environment/cameras/textures/materials/meshes/nodes/animations + cascading `remove_nodes` + `clear_scatters`) and rebuild GPU instances in <25ms.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"patch\":{\"type\":\"object\",\"description\":\"Partial .kxworld patch object\"},\"physics\":{\"type\":\"number\",\"default\":0}},\"required\":[\"patch\"]}},{\"name\":\"create_texture\",\"description\":\"Generate and upload a live 512x512 anti-aliased vector & typography canvas decal texture on GPU (`eu_plate`, `rally_door`, `rally_banner`, `rally_chevron`, `cafe_sign`, `shop_sign`, `street_plaque`, `container_stencil`, `custom`).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"preset\":{\"type\":\"string\",\"enum\":[\"eu_plate\",\"rally_door\",\"rally_banner\",\"rally_chevron\",\"cafe_sign\",\"shop_sign\",\"street_plaque\",\"container_stencil\",\"custom\"]},\"title\":{\"type\":\"string\"},\"subtitle\":{\"type\":\"string\"},\"bg_color\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"},\"minItems\":4,\"maxItems\":4},\"accent\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"},\"minItems\":4,\"maxItems\":4},\"text_color\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"},\"minItems\":4,\"maxItems\":4},\"weathering\":{\"type\":\"number\",\"default\":0.08},\"seed\":{\"type\":\"integer\",\"default\":1337}},\"required\":[\"name\",\"preset\"]}},{\"name\":\"add_node\",\"description\":\"Add or replace a named 3D scene node.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"},\"parent\":{\"type\":\"string\"},\"mesh\":{\"type\":\"string\"},\"material\":{\"type\":\"string\"},\"pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"rot\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"scale\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"physics\":{\"type\":\"string\",\"enum\":[\"none\",\"static\",\"dynamic\",\"destructible\"]},\"group\":{\"type\":\"string\",\"description\":\"Optional comma-separated Godot SceneTree group tags\"},\"process_mode\":{\"type\":\"string\",\"enum\":[\"inherit\",\"pausable\",\"when_paused\",\"always\",\"disabled\"]},\"area_radius\":{\"type\":\"number\",\"description\":\"Optional Area3D trigger sphere radius (>0 enables body_entered/exited signals)\"},\"cast_shadow\":{\"type\":\"boolean\",\"default\":true}},\"required\":[\"id\",\"mesh\",\"material\"]}},{\"name\":\"update_node\",\"description\":\"Partially update transform, material, parent, or physics of an existing named node while preserving omitted fields.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"},\"parent\":{\"type\":\"string\"},\"mesh\":{\"type\":\"string\"},\"material\":{\"type\":\"string\"},\"pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"rot\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"scale\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"physics\":{\"type\":\"string\",\"enum\":[\"none\",\"static\",\"dynamic\",\"destructible\"]},\"cast_shadow\":{\"type\":\"boolean\"}},\"required\":[\"id\"]}},{\"name\":\"delete_node\",\"description\":\"Cascadingly remove a named node and all of its parented children.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\"}},\"required\":[\"id\"]}},{\"name\":\"set_material\",\"description\":\"Create or partially update an OpenPBR material (base_color, roughness, metallic, clearcoat, sss, sheen, emissive, transmission, ior, procedural, albedo_tex).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"base_color\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"roughness\":{\"type\":\"number\"},\"metallic\":{\"type\":\"number\"},\"clearcoat\":{\"type\":\"number\"},\"sss\":{\"type\":\"number\"},\"sheen\":{\"type\":\"number\"},\"emissive\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"transmission\":{\"type\":\"number\"},\"ior\":{\"type\":\"number\"},\"procedural\":{\"type\":\"string\"},\"albedo_tex\":{\"type\":\"string\"}},\"required\":[\"name\"]}},{\"name\":\"set_environment\",\"description\":\"Update atmosphere preset, sun angle, fog, wetness, wind, exposure, filmic tonemapper, GI/SSR/bloom, or reflection probe position.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"preset\":{\"type\":\"string\",\"enum\":[\"golden\",\"storm\",\"dusk\",\"wet_forest\",\"sunny_town\",\"studio\"]},\"sun_elevation\":{\"type\":\"number\"},\"sun_azimuth\":{\"type\":\"number\"},\"sun_intensity\":{\"type\":\"number\"},\"fog_density\":{\"type\":\"number\"},\"wetness\":{\"type\":\"number\"},\"wind\":{\"type\":\"number\"},\"exposure_ev\":{\"type\":\"number\"},\"tonemapper\":{\"type\":\"string\",\"enum\":[\"agx\",\"pbr_neutral\",\"aces\"]},\"probe_pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"probe_exclude_r\":{\"type\":\"number\"}}}},{\"name\":\"set_animation\",\"description\":\"Attach or update a live procedural animation channel (`spin`, `bob`, `sway`, `orbit`, `wave`) on a named node.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"},\"kind\":{\"type\":\"string\",\"enum\":[\"spin\",\"bob\",\"sway\",\"orbit\",\"wave\"],\"default\":\"spin\"},\"axis\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"amp\":{\"type\":\"number\",\"default\":1.0},\"speed\":{\"type\":\"number\",\"default\":1.0},\"phase\":{\"type\":\"number\",\"default\":0.0}},\"required\":[\"target\"]}},{\"name\":\"capture_probe\",\"description\":\"Re-capture the live 6-face 256x256 3D scene local reflection probe and 5-mip GGX PMREM cubemap.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"exclude_r\":{\"type\":\"number\"}}}},{\"name\":\"raycast\",\"description\":\"Cast a ground-truth world-space ray against all named scene nodes to verify clearance, placement, and surface hits.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"origin\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"dir\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"max_dist\":{\"type\":\"number\",\"default\":200.0}},\"required\":[\"origin\",\"dir\"]}},{\"name\":\"check_overlaps\",\"description\":\"Detect unwanted 3D AABB overlaps between unrelated named root nodes for automatic anti-clipping QA.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"snap_to_ground\",\"description\":\"Snap a named root node (or all grounded root nodes when id is omitted) flush onto exact terrain/road surface elevation.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\",\"description\":\"Optional root node id; omit to snap all grounded root nodes\"}}}},{\"name\":\"frame_nodes\",\"description\":\"Automatically position a camera around a target node and its parented children using exact bounding-sphere cinema framing.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"string\",\"description\":\"Target root node id\"},\"camera\":{\"type\":\"integer\",\"minimum\":0,\"default\":0},\"azimuth\":{\"type\":\"number\",\"default\":35.0},\"elevation\":{\"type\":\"number\",\"default\":18.0},\"margin\":{\"type\":\"number\",\"default\":1.35}},\"required\":[\"id\"]}},{\"name\":\"step_physics\",\"description\":\"Advance Box3D rigid-body dynamics for dynamic/destructible nodes.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":600,\"default\":10},\"dt\":{\"type\":\"number\",\"minimum\":0.002,\"maximum\":0.033,\"default\":0.01667}}}},{\"name\":\"physics_state\",\"description\":\"Read back exact live post-physics 3D world positions and quaternion rotations of every dynamic Box3D body.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"render_view\",\"description\":\"Render a camera viewpoint and AOV (`beauty`, `albedo`, `normal`, `shadow`, `gtao`, `ssgi`, `ssr`, `volumetric`, `depth`, `rough_metal`, `wireframe`) to a PNG file.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"camera\":{\"type\":\"integer\",\"minimum\":0,\"default\":0},\"aov\":{\"type\":\"string\",\"enum\":[\"beauty\",\"albedo\",\"normal\",\"shadow\",\"gtao\",\"ssgi\",\"ssr\",\"volumetric\",\"depth\",\"rough_metal\",\"wireframe\"],\"default\":\"beauty\"},\"warmup\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":64,\"default\":12},\"out\":{\"type\":\"string\",\"description\":\"Output PNG path\"}},\"required\":[\"out\"]}},{\"name\":\"render_sequence\",\"description\":\"Advance live procedural animations, Godot Tweens, NavigationAgent3D RVO2 agents, and optional Box3D physics across N keyframes and save `seq_0..N.png` for multimodal LLM motion verification.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"camera\":{\"type\":\"integer\",\"minimum\":0,\"default\":0},\"frames\":{\"type\":\"integer\",\"minimum\":2,\"maximum\":12,\"default\":4},\"step_dt\":{\"type\":\"number\",\"minimum\":0.016,\"maximum\":2.0,\"default\":0.25},\"physics\":{\"type\":\"boolean\",\"default\":false},\"out_dir\":{\"type\":\"string\"}},\"required\":[\"out_dir\"]}},{\"name\":\"inspect_camera\",\"description\":\"Project all named scene nodes into normalized 2D camera screen bounds `[x0,y0,x1,y1]`, detect near-camera occluders, and measure live framebuffer exposure (`mean_luma`, `black_frac`, `clip_frac`) plus frustum culling (`drawn_instances`, `culled_instances`).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"camera\":{\"type\":\"integer\",\"minimum\":0,\"default\":0}}}},{\"name\":\"render_turntable\",\"description\":\"Render an N-view 360-degree orbital turntable around a 3D target point.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"radius\":{\"type\":\"number\",\"minimum\":1.0,\"default\":8.0},\"height\":{\"type\":\"number\",\"default\":2.6},\"views\":{\"type\":\"integer\",\"minimum\":2,\"maximum\":16,\"default\":6},\"out_dir\":{\"type\":\"string\"}},\"required\":[\"out_dir\"]}},{\"name\":\"export_world\",\"description\":\"Export the live patched `.kxworld` scene cleanly back to a portable JSON file on disk.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"out\":{\"type\":\"string\",\"description\":\"Output .kxworld JSON path\"}},\"required\":[\"out\"]}},{\"name\":\"scene_tree\",\"description\":\"Inspect the live Godot-style SceneTree hierarchy (generational slots, parent links, depths, RIDs, group counts, ProcessMode status, global transforms, and Area3D count).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"query_group\",\"description\":\"Query all live SceneTree nodes belonging to a named Godot group tag.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"group\":{\"type\":\"string\"}},\"required\":[\"group\"]}},{\"name\":\"set_pause\",\"description\":\"Toggle SceneTree.paused (respecting per-node ProcessMode: inherit, pausable, when_paused, always, disabled).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"paused\":{\"type\":\"boolean\"}},\"required\":[\"paused\"]}},{\"name\":\"emit_signal\",\"description\":\"Optionally connect an observer target node and emit a Godot Signal on a named SceneTree node.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"emitter\":{\"type\":\"string\"},\"signal\":{\"type\":\"string\"},\"connect_target\":{\"type\":\"string\"},\"handler\":{\"type\":\"integer\",\"default\":1},\"arg_i64\":{\"type\":\"integer\",\"default\":0},\"arg_f32\":{\"type\":\"number\",\"default\":0.0}},\"required\":[\"emitter\",\"signal\"]}},{\"name\":\"add_tween\",\"description\":\"Add a Godot Tweener with 12 TransitionTypes x 4 EaseTypes (`bounce`, `back`, `elastic`, `spring`, `cubic`, ...) targeting a node pos/rot/scale.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"},\"prop\":{\"type\":\"string\",\"enum\":[\"pos\",\"rot\",\"scale\"],\"default\":\"pos\"},\"from\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"to\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"duration\":{\"type\":\"number\",\"default\":1.0},\"trans\":{\"type\":\"string\",\"enum\":[\"linear\",\"sine\",\"quint\",\"quart\",\"quad\",\"expo\",\"elastic\",\"cubic\",\"circ\",\"bounce\",\"back\",\"spring\"],\"default\":\"cubic\"},\"ease\":{\"type\":\"string\",\"enum\":[\"in\",\"out\",\"in_out\",\"out_in\"],\"default\":\"out\"},\"delay\":{\"type\":\"number\",\"default\":0.0},\"loops\":{\"type\":\"integer\",\"default\":1},\"ping_pong\":{\"type\":\"boolean\",\"default\":false},\"parallel\":{\"type\":\"boolean\",\"default\":true}},\"required\":[\"target\",\"to\"]}},{\"name\":\"bake_navmesh\",\"description\":\"Bake a 2.5D walkable NavigationServer3D NavMap grid from all static scene obstacles (exact cell-center AABBs + circular obstacles).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"cell_size\":{\"type\":\"number\",\"default\":0.4},\"agent_radius\":{\"type\":\"number\",\"default\":0.35},\"half_extent\":{\"type\":\"number\",\"default\":22.0}}}},{\"name\":\"find_path\",\"description\":\"Compute a funnel-smoothed A* navigation path around baked static obstacles from start to goal.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"start\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"goal\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3}},\"required\":[\"start\",\"goal\"]}},{\"name\":\"spawn_agent\",\"description\":\"Spawn a NavigationAgent3D with RVO2 reciprocal crowd avoidance bound to a named scene node.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"},\"start\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"goal\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"speed\":{\"type\":\"number\",\"default\":3.2},\"radius\":{\"type\":\"number\",\"default\":0.45}},\"required\":[\"target\",\"goal\"]}},{\"name\":\"step_agents\",\"description\":\"Advance all RVO2 NavigationAgent3D agents along their A* funnel paths and update live GPU transforms.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"steps\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":300,\"default\":10},\"dt\":{\"type\":\"number\",\"minimum\":0.005,\"maximum\":0.2,\"default\":0.05}}}},{\"name\":\"instantiate_prefab\",\"description\":\"Instantiate a `.kxworld` PackedScene prefab into the live world under a unique prefix and offset transform.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"prefix\":{\"type\":\"string\"},\"pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"rot\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"scale\":{\"type\":\"number\",\"default\":1.0}},\"required\":[\"path\",\"prefix\"]}},{\"name\":\"undo\",\"description\":\"Revert the most recent recorded node transform mutation via Godot UndoRedo transaction history.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"redo\",\"description\":\"Re-apply the most recently undone node transform mutation via Godot UndoRedo transaction history.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"add_nav_link\",\"description\":\"Add a Godot NavigationLink3D off-mesh transition (and optional Layer-1 elevated walkable deck) between 3D coordinates.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"from\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"to\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"from_layer\":{\"type\":\"integer\",\"default\":-1},\"to_layer\":{\"type\":\"integer\",\"default\":-1},\"bidirectional\":{\"type\":\"boolean\",\"default\":true},\"cost_mul\":{\"type\":\"number\",\"default\":1.0},\"deck_min\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"deck_max\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"deck_y\":{\"type\":\"number\",\"default\":3.0}},\"required\":[\"from\",\"to\"]}},{\"name\":\"add_nav_obstacle\",\"description\":\"Dynamically carve or remove a live NavigationObstacle3D without rebaking the static NavMesh.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"center\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"radius\":{\"type\":\"number\",\"default\":1.0},\"layer\":{\"type\":\"integer\",\"default\":0},\"remove_idx\":{\"type\":\"integer\",\"default\":-1}}}},{\"name\":\"set_state_machine\",\"description\":\"Configure and cross-fade a Godot AnimationTree StateMachine clip on a named node and apply its blended pose live on GPU.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"},\"from_pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"to_pos\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"duration\":{\"type\":\"number\",\"default\":1.0},\"blend_sec\":{\"type\":\"number\",\"default\":0.25},\"step_dt\":{\"type\":\"number\",\"default\":0.25}},\"required\":[\"target\",\"to_pos\"]}},{\"name\":\"query_overlap_sphere\",\"description\":\"Execute a PhysicsDirectSpaceState3D 3D sphere overlap query against all named scene nodes and Box3D rigid bodies.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"center\":{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":3,\"maxItems\":3},\"radius\":{\"type\":\"number\",\"default\":2.0}},\"required\":[\"center\"]}},{\"name\":\"set_audio_bus\",\"description\":\"Configure Godot AudioServer bus dB gain, mute, solo, cycle-safe send routing, and live DSP (`reverb_wet`, `lp_cutoff_hz`).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"bus\":{\"type\":\"string\",\"default\":\"SFX\"},\"volume_db\":{\"type\":\"number\"},\"mute\":{\"type\":\"boolean\"},\"solo\":{\"type\":\"boolean\"},\"send_to\":{\"type\":\"string\"},\"reverb_wet\":{\"type\":\"number\"},\"lp_cutoff_hz\":{\"type\":\"number\"}}}},{\"name\":\"pipe_spec\",\"description\":\"Return the concise Bob/Sculta-compatible .pipe procedural solid modeling language reference for AI agents.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}},{\"name\":\"eval_pipe\",\"description\":\"Evaluate a .pipe solid modeling script from inline text or a local file, with optional variant overrides, export, and OpenPBR render.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"script\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"variant\":{\"type\":\"string\"},\"out\":{\"type\":\"string\"},\"scene\":{\"type\":\"boolean\",\"default\":false},\"strict_stl\":{\"type\":\"boolean\",\"default\":false},\"render_out\":{\"type\":\"string\"},\"warmup\":{\"type\":\"integer\",\"default\":10}}}},{\"name\":\"export_model\",\"description\":\"Compile a .pipe solid model from inline text or a local file and export .glb, .stl, or .obj.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"script\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"},\"variant\":{\"type\":\"string\"},\"out\":{\"type\":\"string\"},\"scene\":{\"type\":\"boolean\",\"default\":false},\"strict_stl\":{\"type\":\"boolean\",\"default\":false}},\"required\":[\"out\"]}},{\"name\":\"inspect_model\",\"description\":\"Inspect a local .glb or .obj model for watertightness, manifold edges, shells, genus, volume, area, and bounds.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}}]";

fn ends_with_ci(s: const u8[:], suffix: const u8[:]) -> bool {
    if s.len < suffix.len { return false; }
    let off = s.len - suffix.len;
    for i in suffix.len {
        var a = s[off + i];
        let b = suffix[i];
        if a >= 'A' && a <= 'Z' { a += 32; }
        if a != b { return false; }
    }
    return true;
}

fn export_pipe_by_ext(sc: const solid_model::PartScene&, out_path: const u8[:],
                      export_scene: bool, strict_stl: bool) -> bool {
    if out_path.len == 0 { return false; }
    var bytes: u8[>..] = [];
    let only_last = !export_scene;
    var ok = false;
    if ends_with_ci(out_path, ".glb") {
        ok = solid_model::export_glb(sc, bytes, only_last);
    } else if ends_with_ci(out_path, ".stl") {
        ok = solid_model::export_stl_binary(sc, bytes, strict_stl, only_last);
    } else if ends_with_ci(out_path, ".obj") {
        ok = solid_model::export_obj(sc, bytes, only_last);
    }
    if !ok { return false; }
    return asset_io::save_text(out_path, bytes);
}

fn inspect_mesh_file_json(path: const u8[:], out_js: u8[>..]&) -> bool {
    out_js.clear();
    var bytes: u8[>..] = [];
    if !asset_io::load_bytes(path, bytes) {
        out_js.append("{\"ok\":false,\"error\":\"cannot_read_model\"}");
        return false;
    }
    var m = geometry::MeshData { .. };
    var ok = false;
    if bytes.len >= 4 && bytes[0] == 0x67 && bytes[1] == 0x6C && bytes[2] == 0x54 && bytes[3] == 0x46 {
        var a = gltf::Asset { .. };
        if gltf::parse_glb(bytes, a) { ok = gltf::to_mesh_data(a, m, false); }
    } else if ends_with_ci(path, ".obj") {
        var md = mesh_obj::MeshData { .. };
        if mesh_obj::parse_obj(bytes, md) && md.positions.len > 0 {
            for i in md.positions.len {
                let p = md.positions[i];
                m.verts.push(geometry::MeshVertex { pos: p, normal: md.normals[i], uv: float2 { p.x, p.z }, color: [255, 255, 255, 255], .. });
            }
            for idx in md.indices { m.indices.push(idx); }
            ok = true;
        }
    } else {
        var a = gltf::Asset { .. };
        if gltf::parse_gltf(bytes, a) { ok = gltf::to_mesh_data(a, m, false); }
    }
    if !ok {
        out_js.append("{\"ok\":false,\"error\":\"unsupported_or_invalid_model\"}");
        return false;
    }
    var topo = solid_model::TopologyReport { .. };
    let _ = solid_model::inspect_topology(m, topo);
    model_pipe::format_topology_json(path, topo, out_js);
    return true;
}

fn apply_node_transform_live(rt: world_runtime::Runtime&, world: world_ir::World&,
                             tree: scene_tree::Tree&, ni: i64) {
    if ni < 0 || ni >= world.nodes.len { return; }
    let wp, wr, ws = world_ir::node_world_transform(world, ni);
    for lk in rt.node_links {
        if lk.node_idx == ni && lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len {
            rt.insts[lk.inst_idx].prev_pos = rt.insts[lk.inst_idx].position;
            rt.insts[lk.inst_idx].prev_rot = rt.insts[lk.inst_idx].rotation;
            rt.insts[lk.inst_idx].position = wp;
            rt.insts[lk.inst_idx].rotation = wr;
            rt.insts[lk.inst_idx].scale = ws;
        }
    }
    world_runtime::sync_scene_tree(rt, world, tree);
}

fn find_world_node_idx(world: const world_ir::World&, id_str: const u8[:]) -> i64 {
    if id_str.len == 0 { return -1; }
    for i in world.nodes.len {
        if world.nodes[i].id_len > 0 && world_ir::eq_name32(world.nodes[i].id, world.nodes[i].id_len, id_str) {
            return i;
        }
    }
    return -1;
}

fn pick_node_by_ray(rt: const world_runtime::Runtime&, world: const world_ir::World&,
                    origin: float3, dir_raw: float3) -> i64 {
    let dl = length(dir_raw);
    if dl < 0.0001 { return -1; }
    let dir = dir_raw * float3 { 1.0 / dl, 1.0 / dl, 1.0 / dl };
    var best_t: f32 = 200.0;
    var best_ni: i64 = -1;
    for ni in world.nodes.len {
        if world.nodes[ni].id_len <= 0 { continue; }
        let mn, mx, ok = world_runtime::node_world_aabb(rt, world, ni);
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
    return best_ni;
}

fn sync_godot_state(rt: const world_runtime::Runtime&, world: const world_ir::World&,
                    tree: scene_tree::Tree&, tw_runner: tween::Runner&,
                    nav_map: nav3d::NavMap&, nav_agents: nav3d::AgentPool&, reset_sim: bool) {
    world_runtime::sync_scene_tree(rt, world, tree);
    if reset_sim {
        world_runtime::seed_tweens(world, tw_runner);
        nav_agents.items.clear();
        nav_map.baked = false;
    } else if world.tweens.len > 0 && tw_runner.items.len == 0 {
        world_runtime::seed_tweens(world, tw_runner);
    }
}

fn find_live_node_vec(rt: const world_runtime::Runtime&, world: const world_ir::World&,
                      target: const u8[:], prop: i32) -> float3, bool {
    if rt.compiled && prop == tween::PROP_POS {
        for lk in rt.node_links {
            if lk.node_idx >= 0 && lk.node_idx < world.nodes.len && lk.inst_idx >= 0 && lk.inst_idx < rt.insts.len {
                let nd = world.nodes[lk.node_idx];
                if nd.id_len > 0 && world_ir::eq_name32(nd.id, nd.id_len, target) {
                    return rt.insts[lk.inst_idx].position, true;
                }
            }
        }
    }
    for nd in world.nodes {
        if nd.id_len > 0 && world_ir::eq_name32(nd.id, nd.id_len, target) {
            if prop == tween::PROP_ROT { return nd.rot_deg, true; }
            if prop == tween::PROP_SCALE { return nd.scale, true; }
            return nd.pos, true;
        }
    }
    return float3 { 0.0, 0.0, 0.0 }, false;
}

// Shared executor for both `--session` NDJSON and native `--mcp` JSON-RPC 2.0 tool calls!
fn exec_voyager_op(op_name: const u8[:], line: const u8[:], a0: i64, a1: i64,
                   rt: world_runtime::Runtime&, world: world_ir::World&, mat_lib: materials::Library&,
                   gfx3d: render3d::Renderer3D&, phys: physics3d::World3D&, dest: destruction::State&,
                   tf: terrain::Field&, vfx: particles::Pool&,
                   tree: scene_tree::Tree&, tw_runner: tween::Runner&,
                   nav_map: nav3d::NavMap&, nav_agents: nav3d::AgentPool&,
                   undo_hist: undo_redo::History&, anim_sm: tween::StateMachine&,
                   bus_rack: audio_bus::Rack&,
                   sim_t: f32&, out_js: u8[>..]&) -> bool {
    out_js.clear();
    var s_buf: u8[>..] = [];
    if op_name == "render_sequence" || op_name == "render" || op_name == "render_view" ||
       op_name == "inspect" || op_name == "inspect_camera" || op_name == "frame_nodes" {
        let camera = world_ir::prop_f32(line, a0, a1, "camera", 0.0);
        if camera < 0 || camera >= world.cameras.len || camera != round(camera) {
            out_js.append("{\"ok\":false,\"error\":\"invalid_camera\"}");
            return true;
        }
    }
    if op_name == "quit" {
        out_js.append("{\"ok\":true,\"op\":\"quit\"}");
        return false;
    } else if op_name == "catalog" {
        world_runtime::catalog_json(out_js);
    } else if op_name == "load" || op_name == "load_world" {
        let pk = world_ir::find_prop(line, a0, a1, "path");
        let ph = world_ir::prop_bool(line, a0, a1, "physics", false) || world_ir::prop_f32(line, a0, a1, "physics", 0.0) > 0.5;
        if pk >= 0 && world_ir::read_str_val(line, pk, a1, s_buf) &&
           world_runtime::load_world_file(rt, world, mat_lib, s_buf, gfx3d, phys, dest, tf, vfx, ph) {
            undo_redo::clear(undo_hist);
            sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"load\",\"nodes\":", rt.total_nodes,
                   ",\"tris\":", rt.total_tris, ",\"cameras\":", world.cameras.len,
                   ",\"scene_tree_nodes\":", tree.live_count,
                   ",\"gpu_handles\":", render3d::live_handles(gfx3d), "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"load\",\"error\":\"load_failed\"}");
        }
    } else if op_name == "load_inline" || op_name == "load_world_inline" {
        let wk = world_ir::find_prop(line, a0, a1, "world");
        let ph = world_ir::prop_bool(line, a0, a1, "physics", false) || world_ir::prop_f32(line, a0, a1, "physics", 0.0) > 0.5;
        var w0: i64 = -1; var w1: i64 = -1;
        if wk >= 0 { w0, w1 = world_ir::match_bracket(line, wk, a1, '{', '}'); }
        if w0 >= 0 && world_runtime::load_world_text(rt, world, mat_lib, line[w0..w1], gfx3d, phys, dest, tf, vfx, ph) {
            undo_redo::clear(undo_hist);
            sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"load_inline\",\"nodes\":", rt.total_nodes,
                   ",\"tris\":", rt.total_tris, ",\"cameras\":", world.cameras.len,
                   ",\"scene_tree_nodes\":", tree.live_count,
                   ",\"gpu_handles\":", render3d::live_handles(gfx3d), "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"load_inline\",\"error\":\"parse_failed\"}");
        }
    } else if op_name == "patch" || op_name == "patch_world" {
        let pk = world_ir::find_prop(line, a0, a1, "patch");
        let ph = world_ir::prop_bool(line, a0, a1, "physics", rt.phys_links.len > 0) || world_ir::prop_f32(line, a0, a1, "physics", 0.0) > 0.5;
        var p0: i64 = a0; var p1: i64 = a1;
        if pk >= 0 { p0, p1 = world_ir::match_bracket(line, pk, a1, '{', '}'); }
        // History entries address node slots. Removal may shift every later slot.
        let removes_nodes = p0 >= 0 && world_ir::find_prop(line, p0, p1, "remove_nodes") >= 0;
        if p0 >= 0 && world_ir::apply_patch(line[p0..p1], world) &&
           world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, ph) {
            if removes_nodes { undo_redo::clear(undo_hist); }
            sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, false);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"patch\",\"nodes\":", rt.total_nodes,
                   ",\"tris\":", rt.total_tris, ",\"gpu_handles\":", render3d::live_handles(gfx3d), "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"patch\",\"error\":\"patch_failed\"}");
        }
    } else if op_name == "create_texture" {
        var wrap: u8[>..] = [];
        wrap.append("{\"textures\":[");
        wrap.append(line[a0..a1]);
        wrap.append("]}");
        if world_ir::apply_patch(wrap, world) &&
           world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0) {
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"create_texture\",\"textures\":", world.textures.len,
                   ",\"gpu_handles\":", render3d::live_handles(gfx3d), "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"create_texture\",\"error\":\"texture_failed\"}");
        }
    } else if op_name == "add_node" || op_name == "update_node" {
        var prev_ni: i64 = -1;
        var old_p = float3 { 0.0, 0.0, 0.0 };
        var old_r = float3 { 0.0, 0.0, 0.0 };
        var old_s = float3 { 1.0, 1.0, 1.0 };
        let idk = world_ir::find_prop(line, a0, a1, "id");
        if idk < 0 || !world_ir::read_str_val(line, idk, a1, s_buf) || s_buf.len == 0 || s_buf.len > 32 {
            out_js.append("{\"ok\":false,\"error\":\"invalid_node_id\"}");
            return true;
        }
        prev_ni = find_world_node_idx(world, s_buf);
        if op_name == "update_node" {
            if prev_ni < 0 {
                out_js.append("{\"ok\":false,\"error\":\"unknown_node\"}");
                return true;
            }
            old_p = world.nodes[prev_ni].pos;
            old_r = world.nodes[prev_ni].rot_deg;
            old_s = world.nodes[prev_ni].scale;
        } else if prev_ni >= 0 {
            out_js.append("{\"ok\":false,\"error\":\"duplicate_node\"}");
            return true;
        }
        var wrap: u8[>..] = [];
        wrap.append("{\"nodes\":[");
        wrap.append(line[a0..a1]);
        wrap.append("]}");
        if world_ir::apply_patch(wrap, world) &&
           world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0) {
            if prev_ni >= 0 && prev_ni < world.nodes.len {
                let _ = undo_redo::commit(undo_hist, undo_redo::Entry {
                    action_id: 1, merge_mode: undo_redo::MERGE_DISABLE, node_idx: prev_ni,
                    old_pos: old_p, old_rot: old_r, old_scale: old_s,
                    new_pos: world.nodes[prev_ni].pos, new_rot: world.nodes[prev_ni].rot_deg,
                    new_scale: world.nodes[prev_ni].scale, ..
                }, "update_node");
            }
            sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, false);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"", op_name, "\",\"nodes\":", rt.total_nodes,
                   ",\"tris\":", rt.total_tris, ",\"undo_depth\":", undo_redo::undo_depth(undo_hist), "}");
        } else {
            format(out_js, "{\"ok\":false,\"op\":\"", op_name, "\",\"error\":\"node_update_failed\"}");
        }
    } else if op_name == "delete_node" {
        let idk = world_ir::find_prop(line, a0, a1, "id");
        if idk >= 0 && world_ir::read_str_val(line, idk, a1, s_buf) && s_buf.len > 0 {
            if find_world_node_idx(world, s_buf) < 0 {
                out_js.append("{\"ok\":false,\"error\":\"unknown_node\"}");
                return true;
            }
            var wrap: u8[>..] = [];
            wrap.append("{\"remove_nodes\":[\"");
            append_json_escaped(wrap, s_buf);
            wrap.append("\"]}");
            if world_ir::apply_patch(wrap, world) &&
               world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0) {
                undo_redo::clear(undo_hist);
                sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, false);
                gfx3d.has_history = false;
                format(out_js, "{\"ok\":true,\"op\":\"delete_node\",\"nodes\":", rt.total_nodes, "}");
            } else {
                out_js.append("{\"ok\":false,\"op\":\"delete_node\",\"error\":\"delete_failed\"}");
            }
        } else {
            out_js.append("{\"ok\":false,\"op\":\"delete_node\",\"error\":\"missing_id\"}");
        }
    } else if op_name == "set_material" {
        var wrap: u8[>..] = [];
        wrap.append("{\"materials\":[");
        wrap.append(line[a0..a1]);
        wrap.append("]}");
        if world_ir::apply_patch(wrap, world) &&
           world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0) {
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"set_material\",\"materials\":", world.mats.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"set_material\",\"error\":\"material_failed\"}");
        }
    } else if op_name == "set_environment" {
        var wrap: u8[>..] = [];
        wrap.append("{\"environment\":");
        wrap.append(line[a0..a1]);
        wrap.push('}');
        if world_ir::apply_patch(wrap, world) &&
           world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0) {
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"set_environment\",\"preset\":\"", world_ir::preset_name(world.env.preset), "\"}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"set_environment\",\"error\":\"environment_failed\"}");
        }
    } else if op_name == "set_animation" {
        var wrap: u8[>..] = [];
        wrap.append("{\"animations\":[");
        wrap.append(line[a0..a1]);
        wrap.append("]}");
        if world_ir::apply_patch(wrap, world) {
            format(out_js, "{\"ok\":true,\"op\":\"set_animation\",\"animations\":", world.anims.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"set_animation\",\"error\":\"animation_failed\"}");
        }
    } else if op_name == "capture_probe" {
        if rt.compiled {
            if world_ir::find_prop(line, a0, a1, "pos") >= 0 {
                world.env.probe_pos = world_ir::prop_vec3(line, a0, a1, "pos", world.env.probe_pos);
            }
            if world_ir::find_prop(line, a0, a1, "exclude_r") >= 0 {
                world.env.probe_exclude_r = max(0.0, world_ir::prop_f32(line, a0, a1, "exclude_r", world.env.probe_exclude_r));
            }
            render3d::invalidate_probe(gfx3d);
            gfx3d.has_history = false;
            for _pf in 2 {
                if !gfx::frame() { break; }
                world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, sim_t, 1.0 / 60.0, render3d::DEBUG_PBR);
                sim_t += 1.0 / 60.0;
            }
            gfx::flush();
            out_js.append("{\"ok\":true,\"op\":\"capture_probe\",\"pos\":");
            world_ir::fmt_v3(out_js, world.env.probe_pos);
            out_js.append(",\"captured\":true}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"capture_probe\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "raycast" {
        if rt.compiled {
            let orig = world_ir::prop_vec3(line, a0, a1, "origin", float3 { 0.0, 2.0, 0.0 });
            let dir  = world_ir::prop_vec3(line, a0, a1, "dir", float3 { 0.0, -1.0, 0.0 });
            let mxd  = max(0.1, world_ir::prop_f32(line, a0, a1, "max_dist", 200.0));
            world_runtime::raycast_world_json(rt, world, orig, dir, mxd, out_js);
        } else {
            out_js.append("{\"ok\":false,\"op\":\"raycast\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "check_overlaps" {
        if rt.compiled {
            world_runtime::check_overlaps_json(rt, world, out_js);
        } else {
            out_js.append("{\"ok\":false,\"op\":\"check_overlaps\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "render_sequence" {
        let ci = max(0, round(world_ir::prop_f32(line, a0, a1, "camera", 0.0)) as i64);
        let nf = clamp(round(world_ir::prop_f32(line, a0, a1, "frames", 4.0)) as i64, 2, 12);
        let sdt = clamp(world_ir::prop_f32(line, a0, a1, "step_dt", 0.25), 0.016, 2.0);
        let do_phys = world_ir::prop_bool(line, a0, a1, "physics", false);
        let dk = world_ir::find_prop(line, a0, a1, "out_dir");
        if rt.compiled && dk >= 0 && world_ir::read_str_val(line, dk, a1, s_buf) {
            let _ = asset_io::ensure_dir(s_buf);
            var cnt: i64 = 0;
            var paths_js: u8[>..] = [];
            for kf in nf {
                if !tree.paused { world_runtime::update_animations(rt, world, sim_t); }
                if kf > 0 && !tree.paused {
                    let sub_t = clamp(round(sdt / 0.0333) as i64, 1, 30);
                    let dt_t = sdt / sub_t;
                    for _st in sub_t {
                        let _ = world_runtime::apply_tweens(rt, world, tree, tw_runner, dt_t);
                        let _ = world_runtime::apply_nav_agents(rt, world, nav_agents, nav_map, dt_t);
                    }
                }
                if do_phys && rt.phys_links.len > 0 {
                    let sub = clamp(round(sdt / 0.01667) as i64, 1, 60);
                    for _s in sub { world_runtime::step_physics(rt, phys, dest, sdt / sub); }
                }
                gfx3d.has_history = false;
                for _w in 6 {
                    if !gfx::frame() { break; }
                    world_runtime::render_camera(rt, world, gfx3d, tf, vfx, ci, sim_t, 1.0 / 60.0, render3d::DEBUG_PBR);
                }
                gfx::flush();
                var pbuf: u8[>..] = [];
                format(pbuf, s_buf, "/seq_", kf, ".png");
                if gfx::screenshot(pbuf) {
                    if cnt > 0 { paths_js.push(','); }
                    paths_js.push('"');
                    append_json_escaped(paths_js, pbuf);
                    paths_js.push('"');
                    cnt += 1;
                }
                sim_t += sdt;
            }
            format(out_js, "{\"ok\":true,\"op\":\"render_sequence\",\"frames\":", cnt,
                   ",\"out_dir\":\"", s_buf, "\",\"files\":[", paths_js, "]}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"render_sequence\",\"error\":\"not_ready_or_missing_out_dir\"}");
        }
    } else if op_name == "snap_to_ground" {
        s_buf.clear();
        let idk = world_ir::find_prop(line, a0, a1, "id");
        if idk >= 0 { let _ = world_ir::read_str_val(line, idk, a1, s_buf); }
        let cnt = world_runtime::snap_to_ground(rt, world, s_buf);
        let _ = world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0);
        sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, false);
        gfx3d.has_history = false;
        format(out_js, "{\"ok\":true,\"op\":\"snap_to_ground\",\"snapped\":", cnt, "}");
    } else if op_name == "frame_nodes" {
        let idk = world_ir::find_prop(line, a0, a1, "id");
        let ci = max(0, round(world_ir::prop_f32(line, a0, a1, "camera", 0.0)) as i64);
        let az = world_ir::prop_f32(line, a0, a1, "azimuth", 35.0);
        let el = world_ir::prop_f32(line, a0, a1, "elevation", 18.0);
        let mg = world_ir::prop_f32(line, a0, a1, "margin", 1.35);
        if idk >= 0 && world_ir::read_str_val(line, idk, a1, s_buf) &&
           world_runtime::frame_camera_on_node(rt, world, ci, s_buf, az, el, mg) {
            gfx3d.has_history = false;
            let cam = world.cameras[clamp(ci, 0, world.cameras.len - 1)];
            format(out_js, "{\"ok\":true,\"op\":\"frame_nodes\",\"camera\":", ci, ",\"pos\":");
            world_ir::fmt_v3(out_js, cam.pos);
            out_js.append(",\"target\":");
            world_ir::fmt_v3(out_js, cam.target);
            out_js.push('}');
        } else {
            out_js.append("{\"ok\":false,\"op\":\"frame_nodes\",\"error\":\"node_not_found\"}");
        }
    } else if op_name == "step_physics" {
        let fr = clamp(round(world_ir::prop_f32(line, a0, a1, "frames", 10.0)) as i64, 1, 600);
        let dt = clamp(world_ir::prop_f32(line, a0, a1, "dt", 0.01667), 0.002, 0.033);
        for _sf in fr { world_runtime::step_physics(rt, phys, dest, dt); }
        format(out_js, "{\"ok\":true,\"op\":\"step_physics\",\"frames\":", fr, ",\"bodies\":", rt.phys_links.len, "}");
    } else if op_name == "physics_state" {
        world_runtime::physics_state_json(rt, world, out_js);
    } else if op_name == "render" || op_name == "render_view" {
        let ci = max(0, round(world_ir::prop_f32(line, a0, a1, "camera", 0.0)) as i64);
        let wu = clamp(round(world_ir::prop_f32(line, a0, a1, "warmup", 12.0)) as i64, 1, 64);
        var dm: i32 = render3d::DEBUG_PBR;
        let ak = world_ir::find_prop(line, a0, a1, "aov");
        if ak >= 0 && world_ir::read_str_val(line, ak, a1, s_buf) {
            let parsed = aov_mode_from_name(s_buf);
            if parsed < 0 {
                out_js.append("{\"ok\":false,\"error\":\"invalid_aov\"}");
                return true;
            }
            dm = parsed;
        }
        let ok_k = world_ir::find_prop(line, a0, a1, "out");
        if rt.compiled && ok_k >= 0 && world_ir::read_str_val(line, ok_k, a1, s_buf) {
            gfx3d.has_history = false;
            for _f in wu {
                if !gfx::frame() { break; }
                world_runtime::render_camera(rt, world, gfx3d, tf, vfx, ci, sim_t, 1.0 / 60.0, dm);
                sim_t += 1.0 / 60.0;
            }
            gfx::flush();
            let saved = gfx::screenshot(s_buf);
            format(out_js, "{\"ok\":", if saved { "true" } else { "false" },
                   ",\"op\":\"render\",\"camera\":", ci, ",\"out\":\"", s_buf, "\"}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"render\",\"error\":\"not_ready_or_missing_out\"}");
        }
    } else if op_name == "inspect" || op_name == "inspect_camera" {
        let ci = max(0, round(world_ir::prop_f32(line, a0, a1, "camera", 0.0)) as i64);
        if rt.compiled {
            gfx3d.has_history = false;
            for _f in 4 {
                if !gfx::frame() { break; }
                world_runtime::render_camera(rt, world, gfx3d, tf, vfx, ci, sim_t, 1.0 / 60.0, render3d::DEBUG_PBR);
                sim_t += 1.0 / 60.0;
            }
            gfx::flush();
            world_runtime::inspect_camera_json(rt, world, gfx3d, ci, true, out_js);
        } else {
            out_js.append("{\"ok\":false,\"op\":\"inspect\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "turntable" || op_name == "render_turntable" {
        let views = clamp(round(world_ir::prop_f32(line, a0, a1, "views", 6.0)) as i64, 2, 16);
        let rad = max(1.0, world_ir::prop_f32(line, a0, a1, "radius", 8.0));
        let h_y = world_ir::prop_f32(line, a0, a1, "height", 2.6);
        let tgt = world_ir::prop_vec3(line, a0, a1, "target", float3 { 0.0, 1.0, 0.0 });
        let dk = world_ir::find_prop(line, a0, a1, "out_dir");
        if rt.compiled && dk >= 0 && world_ir::read_str_val(line, dk, a1, s_buf) {
            let _ = asset_io::ensure_dir(s_buf);
            var cnt: i64 = 0;
            for v in views {
                let ang = (v as f32 / views) * 6.2831853;
                let eye = float3 { tgt.x + cos(ang) * rad, tgt.y + h_y, tgt.z + sin(ang) * rad };
                gfx3d.has_history = false;
                for _f in 8 {
                    if !gfx::frame() { break; }
                    world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, sim_t, 1.0 / 60.0,
                                                 render3d::DEBUG_PBR, eye, tgt, true, true);
                    sim_t += 1.0 / 60.0;
                }
                gfx::flush();
                var pbuf: u8[>..] = [];
                format(pbuf, s_buf, "/turn_", v, ".png");
                if gfx::screenshot(pbuf) { cnt += 1; }
            }
            format(out_js, "{\"ok\":true,\"op\":\"turntable\",\"views\":", cnt, ",\"out_dir\":\"", s_buf, "\"}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"turntable\",\"error\":\"missing_out_dir\"}");
        }
    } else if op_name == "export_world" {
        let ok_k = world_ir::find_prop(line, a0, a1, "out");
        if world.valid && ok_k >= 0 && world_ir::read_str_val(line, ok_k, a1, s_buf) {
            var wjs: u8[>..] = [];
            world_ir::serialize_world_json(world, wjs);
            let saved = asset_io::save_text(s_buf, wjs);
            format(out_js, "{\"ok\":", if saved { "true" } else { "false" },
                   ",\"op\":\"export_world\",\"out\":\"", s_buf, "\",\"bytes\":", wjs.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"export_world\",\"error\":\"no_world_or_missing_out\"}");
        }
    } else if op_name == "scene_tree" {
        world_runtime::scene_tree_json(tree, out_js);
    } else if op_name == "query_group" {
        let gk = world_ir::find_prop(line, a0, a1, "group");
        if gk >= 0 && world_ir::read_str_val(line, gk, a1, s_buf) && s_buf.len > 0 {
            world_runtime::group_nodes_json(tree, s_buf, out_js);
        } else {
            out_js.append("{\"ok\":false,\"op\":\"query_group\",\"error\":\"missing_group\"}");
        }
    } else if op_name == "set_pause" {
        tree.paused = world_ir::prop_bool(line, a0, a1, "paused", !tree.paused);
        var proc_cnt: i64 = 0;
        for i in tree.nodes.len {
            if tree.nodes[i].alive && scene_tree::can_process(tree, scene_tree::NodeId { slot: i as i32, gen: tree.nodes[i].gen }) {
                proc_cnt += 1;
            }
        }
        format(out_js, "{\"ok\":true,\"op\":\"set_pause\",\"paused\":", if tree.paused { "true" } else { "false" },
               ",\"processable_nodes\":", proc_cnt, ",\"live_nodes\":", tree.live_count, "}");
    } else if op_name == "emit_signal" {
        let ek = world_ir::find_prop(line, a0, a1, "emitter");
        let sk = world_ir::find_prop(line, a0, a1, "signal");
        var sig_buf: u8[>..] = [];
        if ek >= 0 && sk >= 0 && world_ir::read_str_val(line, ek, a1, s_buf) && world_ir::read_str_val(line, sk, a1, sig_buf) {
            let em_id = scene_tree::find_by_name(tree, s_buf);
            if scene_tree::is_valid(tree, em_id) {
                let tk = world_ir::find_prop(line, a0, a1, "connect_target");
                var tbuf: u8[>..] = [];
                if tk >= 0 && world_ir::read_str_val(line, tk, a1, tbuf) && tbuf.len > 0 {
                    let tid = scene_tree::find_by_name(tree, tbuf);
                    let hnd = round(world_ir::prop_f32(line, a0, a1, "handler", 1.0)) as i64;
                    if scene_tree::is_valid(tree, tid) {
                        let _ = scene_tree::connect(tree, em_id, sig_buf, tid, hnd, false);
                    }
                }
                let ai = round(world_ir::prop_f32(line, a0, a1, "arg_i64", 0.0)) as i64;
                let af = world_ir::prop_f32(line, a0, a1, "arg_f32", 0.0);
                let av = world_ir::prop_vec3(line, a0, a1, "arg_vec", float3 { 0.0, 0.0, 0.0 });
                let deliv = scene_tree::emit_signal(tree, em_id, sig_buf, ai, af, av);
                format(out_js, "{\"ok\":true,\"op\":\"emit_signal\",\"emitter\":\"", s_buf,
                       "\",\"signal\":\"", sig_buf, "\",\"delivered\":", deliv, ",\"queued\":", tree.sig_queue.len, "}");
            } else {
                out_js.append("{\"ok\":false,\"op\":\"emit_signal\",\"error\":\"emitter_not_found\"}");
            }
        } else {
            out_js.append("{\"ok\":false,\"op\":\"emit_signal\",\"error\":\"missing_emitter_or_signal\"}");
        }
    } else if op_name == "add_tween" {
        let tk = world_ir::find_prop(line, a0, a1, "target");
        if tk >= 0 && world_ir::read_str_val(line, tk, a1, s_buf) && s_buf.len > 0 {
            var pbuf: u8[>..] = [];
            var prop: i32 = tween::PROP_POS;
            let pk = world_ir::find_prop(line, a0, a1, "prop");
            if pk >= 0 && world_ir::read_str_val(line, pk, a1, pbuf) { prop = tween::prop_from_name(pbuf); }
            let cur_v, _found = find_live_node_vec(rt, world, s_buf, prop);
            let from_v = if world_ir::find_prop(line, a0, a1, "from") >= 0 {
                world_ir::prop_vec3(line, a0, a1, "from", cur_v)
            } else { cur_v };
            let to_v = world_ir::prop_vec3(line, a0, a1, "to", cur_v);
            let dur = max(0.01, world_ir::prop_f32(line, a0, a1, "duration", 1.0));
            let del = max(0.0, world_ir::prop_f32(line, a0, a1, "delay", 0.0));
            let lps = round(world_ir::prop_f32(line, a0, a1, "loops", 1.0)) as i32;
            let pp  = world_ir::prop_bool(line, a0, a1, "ping_pong", false);
            let par = world_ir::prop_bool(line, a0, a1, "parallel", true);
            var tr: i32 = tween::TRANS_CUBIC;
            var ea: i32 = tween::EASE_OUT;
            let trk = world_ir::find_prop(line, a0, a1, "trans");
            if trk >= 0 && world_ir::read_str_val(line, trk, a1, pbuf) { tr = tween::trans_from_name(pbuf); }
            let eak = world_ir::find_prop(line, a0, a1, "ease");
            if eak >= 0 && world_ir::read_str_val(line, eak, a1, pbuf) { ea = tween::ease_from_name(pbuf); }
            let idx = tween::add_tweener(tw_runner, s_buf, prop, from_v, to_v, dur, tr, ea, del, par, lps, pp, true);
            format(out_js, "{\"ok\":true,\"op\":\"add_tween\",\"index\":", idx, ",\"target\":\"", s_buf,
                   "\",\"tweens\":", tw_runner.items.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"add_tween\",\"error\":\"missing_target\"}");
        }
    } else if op_name == "bake_navmesh" {
        if rt.compiled {
            let cs = clamp(world_ir::prop_f32(line, a0, a1, "cell_size", 0.40), 0.25, 4.0);
            let ar = clamp(world_ir::prop_f32(line, a0, a1, "agent_radius", 0.35), 0.1, 2.5);
            let he = clamp(world_ir::prop_f32(line, a0, a1, "half_extent", 22.0), 4.0, 80.0);
            let walk = world_runtime::bake_navmesh(rt, world, nav_map, cs, ar, he);
            format(out_js, "{\"ok\":true,\"op\":\"bake_navmesh\",\"walkable_cells\":", walk,
                   ",\"grid_w\":", nav_map.grid_w, ",\"grid_h\":", nav_map.grid_h, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"bake_navmesh\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "find_path" {
        if rt.compiled {
            if !nav_map.baked { let _ = world_runtime::bake_navmesh(rt, world, nav_map); }
            let st = world_ir::prop_vec3(line, a0, a1, "start", float3 { 0.0, 0.0, 0.0 });
            let gl = world_ir::prop_vec3(line, a0, a1, "goal", float3 { 4.0, 0.0, 4.0 });
            var pts: float3[>..] = [];
            let ok = nav3d::find_path(nav_map, st, gl, pts);
            world_runtime::path_json(pts, ok, out_js);
        } else {
            out_js.append("{\"ok\":false,\"op\":\"find_path\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "spawn_agent" {
        let tk = world_ir::find_prop(line, a0, a1, "target");
        if rt.compiled && tk >= 0 && world_ir::read_str_val(line, tk, a1, s_buf) && s_buf.len > 0 {
            if !nav_map.baked { let _ = world_runtime::bake_navmesh(rt, world, nav_map); }
            let cur_p, _found = find_live_node_vec(rt, world, s_buf, tween::PROP_POS);
            let st = if world_ir::find_prop(line, a0, a1, "start") >= 0 {
                world_ir::prop_vec3(line, a0, a1, "start", cur_p)
            } else { cur_p };
            let gl = world_ir::prop_vec3(line, a0, a1, "goal", st + float3 { 4.0, 0.0, 0.0 });
            let spd = clamp(world_ir::prop_f32(line, a0, a1, "speed", 3.2), 0.2, 20.0);
            let rad = clamp(world_ir::prop_f32(line, a0, a1, "radius", 0.45), 0.15, 2.5);
            let idx = nav3d::spawn_agent(nav_agents, nav_map, s_buf, st, gl, spd, rad);
            let wp = if idx >= 0 { nav_agents.items[idx].path_len } else { 0 };
            format(out_js, "{\"ok\":", if idx >= 0 { "true" } else { "false" },
                   ",\"op\":\"spawn_agent\",\"agent_idx\":", idx, ",\"target\":\"", s_buf,
                   "\",\"waypoints\":", wp, ",\"agents\":", nav_agents.items.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"spawn_agent\",\"error\":\"no_world_or_missing_target\"}");
        }
    } else if op_name == "step_agents" {
        if rt.compiled {
            let stp = clamp(round(world_ir::prop_f32(line, a0, a1, "steps", 10.0)) as i64, 1, 300);
            let dt = clamp(world_ir::prop_f32(line, a0, a1, "dt", 0.05), 0.005, 0.2);
            var total_m: i64 = 0;
            if !tree.paused {
                for _sa in stp { total_m += world_runtime::apply_nav_agents(rt, world, nav_agents, nav_map, dt); }
            }
            format(out_js, "{\"ok\":true,\"op\":\"step_agents\",\"steps\":", stp, ",\"moves\":", total_m, ",\"agents\":[");
            for i in nav_agents.items.len {
                let ag = nav_agents.items[i];
                if i > 0 { out_js.push(','); }
                format(out_js, "{\"target\":\"", ag.target_id[..ag.target_len], "\",\"pos\":");
                world_ir::fmt_v3(out_js, ag.pos);
                format(out_js, ",\"reached\":", if ag.reached { "true" } else { "false" }, "}");
            }
            out_js.append("]}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"step_agents\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "instantiate_prefab" {
        let pk = world_ir::find_prop(line, a0, a1, "path");
        let xk = world_ir::find_prop(line, a0, a1, "prefix");
        var pfx_buf: u8[>..] = [];
        if world.valid && pk >= 0 && xk >= 0 && world_ir::read_str_val(line, pk, a1, s_buf) && world_ir::read_str_val(line, xk, a1, pfx_buf) {
            var pbytes: u8[>..] = [];
            var src_w = world_ir::World { .. };
            if asset_io::load_bytes(s_buf, pbytes) && world_ir::parse_world(pbytes, src_w) {
                let off_p = world_ir::prop_vec3(line, a0, a1, "pos", float3 { 0.0, 0.0, 0.0 });
                let off_r = world_ir::prop_vec3(line, a0, a1, "rot", float3 { 0.0, 0.0, 0.0 });
                let off_s = max(0.05, world_ir::prop_f32(line, a0, a1, "scale", 1.0));
                let added = world_ir::instantiate_prefab(src_w, world, pfx_buf, off_p, off_r, off_s);
                let _ = world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, rt.phys_links.len > 0);
                sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, false);
                gfx3d.has_history = false;
                format(out_js, "{\"ok\":true,\"op\":\"instantiate_prefab\",\"prefix\":\"", pfx_buf,
                       "\",\"added\":", added, ",\"total_nodes\":", rt.total_nodes, "}");
            } else {
                out_js.append("{\"ok\":false,\"op\":\"instantiate_prefab\",\"error\":\"prefab_load_failed\"}");
            }
        } else {
            out_js.append("{\"ok\":false,\"op\":\"instantiate_prefab\",\"error\":\"no_world_or_missing_args\"}");
        }
    } else if op_name == "undo" {
        let e, ok = undo_redo::undo(undo_hist);
        if ok && e.node_idx >= 0 && e.node_idx < world.nodes.len {
            world.nodes[e.node_idx].pos = e.old_pos;
            world.nodes[e.node_idx].rot_deg = e.old_rot;
            world.nodes[e.node_idx].scale = e.old_scale;
            apply_node_transform_live(rt, world, tree, e.node_idx);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"undo\",\"node_idx\":", e.node_idx,
                   ",\"undo_depth\":", undo_redo::undo_depth(undo_hist),
                   ",\"redo_depth\":", undo_redo::redo_depth(undo_hist), ",\"pos\":");
            world_ir::fmt_v3(out_js, e.old_pos);
            out_js.push('}');
        } else {
            out_js.append("{\"ok\":false,\"op\":\"undo\",\"error\":\"nothing_to_undo\"}");
        }
    } else if op_name == "redo" {
        let e, ok = undo_redo::redo(undo_hist);
        if ok && e.node_idx >= 0 && e.node_idx < world.nodes.len {
            world.nodes[e.node_idx].pos = e.new_pos;
            world.nodes[e.node_idx].rot_deg = e.new_rot;
            world.nodes[e.node_idx].scale = e.new_scale;
            apply_node_transform_live(rt, world, tree, e.node_idx);
            gfx3d.has_history = false;
            format(out_js, "{\"ok\":true,\"op\":\"redo\",\"node_idx\":", e.node_idx,
                   ",\"undo_depth\":", undo_redo::undo_depth(undo_hist),
                   ",\"redo_depth\":", undo_redo::redo_depth(undo_hist), ",\"pos\":");
            world_ir::fmt_v3(out_js, e.new_pos);
            out_js.push('}');
        } else {
            out_js.append("{\"ok\":false,\"op\":\"redo\",\"error\":\"nothing_to_redo\"}");
        }
    } else if op_name == "add_nav_link" {
        if rt.compiled {
            if !nav_map.baked { let _ = world_runtime::bake_navmesh(rt, world, nav_map); }
            var deck_cells: i64 = 0;
            if world_ir::find_prop(line, a0, a1, "deck_min") >= 0 && world_ir::find_prop(line, a0, a1, "deck_max") >= 0 {
                let dmin = world_ir::prop_vec3(line, a0, a1, "deck_min", float3 { -4.0, 0.0, -4.0 });
                let dmax = world_ir::prop_vec3(line, a0, a1, "deck_max", float3 { 4.0, 0.0, 4.0 });
                let dy   = world_ir::prop_f32(line, a0, a1, "deck_y", 3.0);
                deck_cells = nav3d::bake_walkable_deck(nav_map, dmin, dmax, dy, 1);
            }
            let fp = world_ir::prop_vec3(line, a0, a1, "from", float3 { 0.0, 0.0, 0.0 });
            let tp = world_ir::prop_vec3(line, a0, a1, "to", float3 { 0.0, 3.0, 2.0 });
            let fl = round(world_ir::prop_f32(line, a0, a1, "from_layer", -1.0)) as i32;
            let tl = round(world_ir::prop_f32(line, a0, a1, "to_layer", -1.0)) as i32;
            let bi = world_ir::prop_bool(line, a0, a1, "bidirectional", true);
            let cm = world_ir::prop_f32(line, a0, a1, "cost_mul", 1.0);
            let li = nav3d::add_nav_link(nav_map, fp, tp, fl, tl, bi, cm, 1);
            format(out_js, "{\"ok\":", if li >= 0 { "true" } else { "false" },
                   ",\"op\":\"add_nav_link\",\"link_idx\":", li, ",\"num_layers\":", nav_map.num_layers,
                   ",\"deck_cells\":", deck_cells, ",\"links\":", nav_map.links.len, "}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"add_nav_link\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "add_nav_obstacle" {
        if rt.compiled {
            if !nav_map.baked { let _ = world_runtime::bake_navmesh(rt, world, nav_map); }
            let rem_i = round(world_ir::prop_f32(line, a0, a1, "remove_idx", -1.0)) as i64;
            if rem_i >= 0 {
                let rok = nav3d::remove_obstacle(nav_map, rem_i);
                format(out_js, "{\"ok\":", if rok { "true" } else { "false" },
                       ",\"op\":\"add_nav_obstacle\",\"removed\":", rem_i, "}");
            } else {
                let ctr = world_ir::prop_vec3(line, a0, a1, "center", float3 { 0.0, 0.0, 0.0 });
                let rad = clamp(world_ir::prop_f32(line, a0, a1, "radius", 1.0), 0.1, 12.0);
                let lyr = round(world_ir::prop_f32(line, a0, a1, "layer", 0.0)) as i32;
                let oi = nav3d::add_obstacle(nav_map, ctr, rad, lyr);
                format(out_js, "{\"ok\":", if oi >= 0 { "true" } else { "false" },
                       ",\"op\":\"add_nav_obstacle\",\"obstacle_idx\":", oi, ",\"obstacles\":", nav_map.obstacles.len, "}");
            }
        } else {
            out_js.append("{\"ok\":false,\"op\":\"add_nav_obstacle\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "set_state_machine" {
        let tk = world_ir::find_prop(line, a0, a1, "target");
        if rt.compiled && tk >= 0 && world_ir::read_str_val(line, tk, a1, s_buf) && s_buf.len > 0 {
            let cur_p, _ = find_live_node_vec(rt, world, s_buf, tween::PROP_POS);
            let fp = if world_ir::find_prop(line, a0, a1, "from_pos") >= 0 {
                world_ir::prop_vec3(line, a0, a1, "from_pos", cur_p)
            } else { cur_p };
            let tp = world_ir::prop_vec3(line, a0, a1, "to_pos", fp + float3 { 0.0, 1.0, 0.0 });
            let dur = max(0.05, world_ir::prop_f32(line, a0, a1, "duration", 1.0));
            let bsec = max(0.0, world_ir::prop_f32(line, a0, a1, "blend_sec", 0.25));
            let sdt = clamp(world_ir::prop_f32(line, a0, a1, "step_dt", 0.25), 0.0, 5.0);
            var tr = tween::Track { prop: tween::PROP_POS, interp: tween::INTERP_LINEAR, .. };
            let _ = tween::push_key(tr, 0.0, fp);
            let _ = tween::push_key(tr, dur, tp);
            var cl = tween::AnimClip { length: dur, looping: true, .. };
            let _ = tween::push_track(cl, tr);
            let ci = tween::add_clip(anim_sm, cl);
            let _ = tween::travel(anim_sm, ci, bsec);
            tween::step_state_machine(anim_sm, sdt);
            let pose = tween::sample_state_machine(anim_sm, 0);
            let ni = find_world_node_idx(world, s_buf);
            if ni >= 0 {
                world.nodes[ni].pos = pose;
                apply_node_transform_live(rt, world, tree, ni);
            }
            format(out_js, "{\"ok\":true,\"op\":\"set_state_machine\",\"clip\":", ci,
                   ",\"clips\":", anim_sm.clips.len, ",\"pose\":");
            world_ir::fmt_v3(out_js, pose);
            out_js.push('}');
        } else {
            out_js.append("{\"ok\":false,\"op\":\"set_state_machine\",\"error\":\"no_world_or_missing_target\"}");
        }
    } else if op_name == "query_overlap_sphere" {
        if rt.compiled {
            let ctr = world_ir::prop_vec3(line, a0, a1, "center", float3 { 0.0, 0.0, 0.0 });
            let rad = max(0.05, world_ir::prop_f32(line, a0, a1, "radius", 2.0));
            let r2 = rad * rad;
            var pb_ids: i64[>..] = [];
            let pb_cnt = physics3d::overlap_sphere(phys, ctr, rad, pb_ids);
            var n_hits: u8[>..] = [];
            var h_cnt: i64 = 0;
            for ni in world.nodes.len {
                if world.nodes[ni].id_len <= 0 { continue; }
                let mn, mx, ok = world_runtime::node_world_aabb(rt, world, ni);
                if !ok { continue; }
                let cx = clamp(ctr.x, mn.x, mx.x);
                let cy = clamp(ctr.y, mn.y, mx.y);
                let cz = clamp(ctr.z, mn.z, mx.z);
                let d = float3 { ctr.x - cx, ctr.y - cy, ctr.z - cz };
                if dot(d, d) <= r2 {
                    if h_cnt > 0 { n_hits.push(','); }
                    format(n_hits, "\"", world.nodes[ni].id[..world.nodes[ni].id_len], "\"");
                    h_cnt += 1;
                }
            }
            format(out_js, "{\"ok\":true,\"op\":\"query_overlap_sphere\",\"count\":", h_cnt,
                   ",\"physics_bodies\":", pb_cnt, ",\"nodes\":[", n_hits, "]}");
        } else {
            out_js.append("{\"ok\":false,\"op\":\"query_overlap_sphere\",\"error\":\"no_world_loaded\"}");
        }
    } else if op_name == "set_audio_bus" {
        var bidx: i64 = audio_bus::BUS_SFX;
        let bk = world_ir::find_prop(line, a0, a1, "bus");
        if bk >= 0 && world_ir::read_str_val(line, bk, a1, s_buf) {
            let found = audio_bus::get_bus_index(bus_rack, s_buf);
            if found >= 0 { bidx = found; }
        }
        if world_ir::find_prop(line, a0, a1, "volume_db") >= 0 {
            audio_bus::set_bus_volume_db(bus_rack, bidx, world_ir::prop_f32(line, a0, a1, "volume_db", 0.0));
        }
        if world_ir::find_prop(line, a0, a1, "mute") >= 0 {
            audio_bus::set_bus_mute(bus_rack, bidx, world_ir::prop_bool(line, a0, a1, "mute", false));
        }
        if world_ir::find_prop(line, a0, a1, "solo") >= 0 {
            audio_bus::set_bus_solo(bus_rack, bidx, world_ir::prop_bool(line, a0, a1, "solo", false));
        }
        var send_ok = true;
        let sk2 = world_ir::find_prop(line, a0, a1, "send_to");
        var sbuf2: u8[>..] = [];
        if sk2 >= 0 && world_ir::read_str_val(line, sk2, a1, sbuf2) {
            let tidx = audio_bus::get_bus_index(bus_rack, sbuf2);
            send_ok = audio_bus::set_bus_send(bus_rack, bidx, tidx);
        }
        if world_ir::find_prop(line, a0, a1, "reverb_wet") >= 0 || world_ir::find_prop(line, a0, a1, "lp_cutoff_hz") >= 0 {
            let rw = world_ir::prop_f32(line, a0, a1, "reverb_wet", bus_rack.buses[bidx].reverb_wet);
            let lp = world_ir::prop_f32(line, a0, a1, "lp_cutoff_hz", bus_rack.buses[bidx].lp_cutoff_hz);
            audio_bus::set_bus_dsp(bus_rack, bidx, rw, lp, 0.95);
        }
        let eg = audio_bus::effective_gain(bus_rack, bidx);
        format(out_js, "{\"ok\":true,\"op\":\"set_audio_bus\",\"bus_idx\":", bidx,
               ",\"send_ok\":", if send_ok { "true" } else { "false" },
               ",\"effective_gain\":");
        world_ir::fmt_f3(out_js, eg);
        out_js.append(",\"reverb_wet\":");
        world_ir::fmt_f3(out_js, bus_rack.buses[bidx].reverb_wet);
        out_js.append(",\"lp_cutoff_hz\":");
        world_ir::fmt_f3(out_js, bus_rack.buses[bidx].lp_cutoff_hz);
        out_js.push('}');
    } else if op_name == "pipe_spec" {
        var spec_txt: u8[>..] = [];
        model_pipe::pipe_spec_text(spec_txt);
        out_js.append("{\"ok\":true,\"op\":\"pipe_spec\",\"spec\":\"");
        append_json_escaped(out_js, spec_txt);
        out_js.append("\"}");
    } else if op_name == "eval_pipe" || op_name == "export_model" {
        var psrc: u8[>..] = [];
        var var_buf: u8[>..] = [];
        var out_p: u8[>..] = [];
        var ren_p: u8[>..] = [];
        let sk = world_ir::find_prop(line, a0, a1, "script");
        let pk = world_ir::find_prop(line, a0, a1, "path");
        var loaded = false;
        if sk >= 0 && world_ir::read_str_val(line, sk, a1, psrc) && psrc.len > 0 {
            loaded = true;
        } else if pk >= 0 && world_ir::read_str_val(line, pk, a1, s_buf) && s_buf.len > 0 {
            loaded = asset_io::load_bytes(s_buf, psrc);
        }
        if !loaded {
            out_js.append("{\"ok\":false,\"error\":\"missing_pipe_script_or_path\"}");
            return true;
        }
        let vk = world_ir::find_prop(line, a0, a1, "variant");
        if vk >= 0 { let _ = world_ir::read_str_val(line, vk, a1, var_buf); }
        let okp = world_ir::find_prop(line, a0, a1, "out");
        if okp >= 0 { let _ = world_ir::read_str_val(line, okp, a1, out_p); }
        let rkp = world_ir::find_prop(line, a0, a1, "render_out");
        if rkp >= 0 { let _ = world_ir::read_str_val(line, rkp, a1, ren_p); }
        let exp_scene = world_ir::prop_bool(line, a0, a1, "scene", false);
        let strict_stl = world_ir::prop_bool(line, a0, a1, "strict_stl", false);
        let wu = clamp(round(world_ir::prop_f32(line, a0, a1, "warmup", 10.0)) as i64, 2, 60);

        var psc = solid_model::PartScene { .. };
        var pres = model_pipe::EvalResult { .. };
        var eval_ok = false;
        if ren_p.len > 0 {
            eval_ok = world_runtime::load_pipe_scene(rt, world, mat_lib, psrc, var_buf,
                                                     gfx3d, phys, dest, tf, vfx, psc, pres);
            if eval_ok {
                for fi in wu {
                    world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, fi * 0.016, 0.016, render3d::DEBUG_PBR);
                }
                let _ = gfx::screenshot(ren_p);
            }
        } else {
            eval_ok = model_pipe::eval_script(psrc, var_buf, psc, pres);
        }
        var exp_ok = true;
        if eval_ok && out_p.len > 0 {
            exp_ok = export_pipe_by_ext(psc, out_p, exp_scene, strict_stl);
        }
        var rep_js: u8[>..] = [];
        model_pipe::format_eval_json(psc, pres, rep_js);
        if out_p.len > 0 && !exp_ok {
            format(out_js, "{\"ok\":false,\"error\":\"export_failed_or_not_watertight\",\"eval\":", rep_js, "}");
        } else if out_p.len > 0 || ren_p.len > 0 {
            format(out_js, "{\"ok\":", if eval_ok { "true" } else { "false" },
                   ",\"exported\":", if out_p.len > 0 && exp_ok { "true" } else { "false" },
                   ",\"rendered\":", if ren_p.len > 0 && eval_ok { "true" } else { "false" },
                   ",\"eval\":", rep_js, "}");
        } else {
            out_js.append(rep_js);
        }
    } else if op_name == "inspect_model" {
        let pk = world_ir::find_prop(line, a0, a1, "path");
        if pk >= 0 && world_ir::read_str_val(line, pk, a1, s_buf) {
            let _ = inspect_mesh_file_json(s_buf, out_js);
        } else {
            out_js.append("{\"ok\":false,\"error\":\"missing_path\"}");
        }
    } else if op_name == "set_ue5_pipeline" {
        let ucfg = world_runtime::Ue5WorldConfig {
            use_nanite:      world_ir::prop_bool(line, a0, a1, "use_nanite", true),
            use_lumen:       world_ir::prop_bool(line, a0, a1, "use_lumen", true),
            use_vsm:         world_ir::prop_bool(line, a0, a1, "use_vsm", true),
            use_svt:         world_ir::prop_bool(line, a0, a1, "use_svt", true),
            use_niagara:     world_ir::prop_bool(line, a0, a1, "use_niagara", false),
            use_fluid_smoke: world_ir::prop_bool(line, a0, a1, "use_fluid_smoke", false),
            render_scale:    clamp(world_ir::prop_f32(line, a0, a1, "render_scale", 0.67), 0.5, 1.0),
            tsr_sharpness:   clamp(world_ir::prop_f32(line, a0, a1, "tsr_sharpness", 0.55), 0.0, 1.0), ..
        };
        let _ = world_runtime::sync_lumen_sdf(rt, world, mat_lib, gfx3d);
        if ucfg.use_nanite && !gfx3d.ue5_nanite.ready {
            let _ = world_runtime::auto_build_nanite_scene(rt, world, gfx3d, 12);
        }
        world_runtime::render_camera_ue5(rt, world, gfx3d, tf, vfx, 0, sim_t, 0.016, render3d::DEBUG_PBR, ucfg);
        format(out_js, "{\"ok\":true,\"render_scale\":", ucfg.render_scale,
               ",\"int_w\":", gfx3d.rt_int_w, ",\"int_h\":", gfx3d.rt_int_h,
               ",\"out_w\":", gfx3d.rt_w, ",\"out_h\":", gfx3d.rt_h, "}");
    } else if op_name == "compile_material_graph" {
        let vm_slot = clamp(round(world_ir::prop_f32(line, a0, a1, "vm_slot", 0.0)) as i64, 0, 31);
        let col = world_ir::prop_vec3(line, a0, a1, "base_color", float3 { 0.2, 0.75, 0.95 });
        let em  = world_ir::prop_vec3(line, a0, a1, "emissive", float3 { 0.1, 1.5, 2.2 });
        let rgh = clamp(world_ir::prop_f32(line, a0, a1, "roughness", 0.28), 0.04, 1.0);
        var g = material_graph::Graph { .. };
        let nc = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, col.x, col.y, col.z);
        let nf = material_graph::add_node(g, material_graph::OP_FRESNEL, -1, -1, -1, 2.5, 0.0, 0.0);
        let ne = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, em.x, em.y, em.z);
        let nm = material_graph::add_node(g, material_graph::OP_MUL, ne, nf);
        let nr = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, rgh, rgh, rgh);
        let _  = material_graph::add_node(g, material_graph::OP_OUT_ALBEDO, nc);
        let _  = material_graph::add_node(g, material_graph::OP_OUT_EMISSIVE, nm);
        let _  = material_graph::add_node(g, material_graph::OP_OUT_ROUGH, nr);
        var prog = material_graph::CompiledProgram { .. };
        let ok = material_graph::compile(g, prog) && render3d::upload_material_vm(gfx3d, vm_slot, prog);
        format(out_js, "{\"ok\":", if ok { "true" } else { "false" },
               ",\"vm_slot\":", vm_slot, ",\"op_count\":", prog.op_count, "}");
    } else if op_name == "run_pcg_graph" {
        let sp = max(0.5, world_ir::prop_f32(line, a0, a1, "spacing", 2.0));
        let seed = round(world_ir::prop_f32(line, a0, a1, "seed", 1337.0)) as u32;
        let pr = max(0.2, world_ir::prop_f32(line, a0, a1, "prune_radius", 1.1));
        let spec = pcg_graph::GraphSpec {
            area_min: float2 { -12.0, -12.0 }, area_max: float2 { 12.0, 12.0 },
            cell_spacing: sp, seed: seed, prune_radius: pr, ..
        };
        let no_sp: pcg_graph::SplineSeg[>..] = [];
        var mid: i64 = -1;
        for b in rt.batches { if b.mesh_id >= 0 { mid = b.mesh_id; break; } }
        let placed = if mid >= 0 { world_runtime::execute_pcg_graph(rt, spec, no_sp[..], mid, 0.0) } else { 0 };
        format(out_js, "{\"ok\":true,\"spawned\":", placed, ",\"total_insts\":", rt.insts.len, "}");
    } else if op_name == "fracture_node" {
        var ni: i64 = round(world_ir::prop_f32(line, a0, a1, "node_idx", -1.0)) as i64;
        let idk = world_ir::find_prop(line, a0, a1, "id");
        if ni < 0 && idk >= 0 && world_ir::read_str_val(line, idk, a1, s_buf) {
            ni = find_world_node_idx(world, s_buf);
        }
        let imp = world_ir::prop_vec3(line, a0, a1, "impact", float3 { 0.0, 1.5, 0.0 });
        let spd = max(1.0, world_ir::prop_f32(line, a0, a1, "blast_speed", 5.0));
        if phys.world.id == 0 { physics3d::init(phys); }
        let sh = if ni >= 0 { world_runtime::fracture_node_visual(rt, world, gfx3d, phys, dest, ni, imp, spd, 2) } else { 0 };
        format(out_js, "{\"ok\":", if sh > 0 { "true" } else { "false" }, ",\"node_idx\":", ni, ",\"shards\":", sh, "}");
    } else if op_name == "get_gpu_insights" {
        let pt = gfx3d.pass_timings;
        format(out_js, "{\"ok\":true,\"nanite_us\":", pt.nanite_us,
               ",\"vsm_us\":", pt.vsm_us, ",\"svt_us\":", pt.svt_us,
               ",\"lumen_us\":", pt.lumen_us, ",\"deferred_us\":", pt.deferred_us,
               ",\"total_us\":", pt.total_us, ",\"gpu_draws\":", pt.gpu_draws,
               ",\"gpu_computes\":", pt.gpu_computes,
               ",\"frame_cpu_us\":", gfx3d.last_frame_cpu_us,
               ",\"gpu_finish_us\":", gfx3d.last_gpu_finish_us,
               ",\"vram_bytes\":", gfx3d.last_vram_bytes,
               ",\"handles\":", gfx3d.last_handle_count,
               ",\"svt_feedback_count\":", gfx3d.svt_feedback_count,
               ",\"svt_uploaded_tiles\":", gfx3d.svt_uploaded_tiles,
               ",\"svt_upload_budget\":", gfx3d.svt_upload_budget,
               ",\"svt_cache_hits\":", gfx3d.svt_cache_hits,
               ",\"svt_cache_misses\":", gfx3d.svt_cache_misses,
               ",\"svt_cache_evictions\":", gfx3d.svt_cache_evictions,
               ",\"frame_context_live\":", frame_pipeline::live_context_count(gfx3d.frame_pipeline),
               ",\"frame_submitted\":", gfx3d.frame_pipeline.frames_submitted,
               ",\"frame_completed_serial\":", gfx3d.frame_pipeline.completed_serial,
               ",\"frame_retire_count\":", gfx3d.frame_pipeline.retire_count,
               ",\"frame_retire_rejects\":", gfx3d.frame_pipeline.retire_rejects,
               ",\"frame_last_retire_serial\":", gfx3d.frame_pipeline.last_retire_serial,
               ",\"rhi_backend_kind\":", gfx3d.rhi_backend_kind,
               ",\"rhi_native_operation_mask\":", gfx3d.rhi_native_operation_mask,
               ",\"rhi_native_probe_ok\":", if gfx3d.rhi_native_probe_ok { "true" } else { "false" },
               ",\"rhi_native_probe_failures\":", gfx3d.rhi_native_probe_failures,
               ",\"rhi_native_swapchain_available\":", if gfx3d.rhi_native_swapchain_available { "true" } else { "false" },
               ",\"rhi_native_failure_code\":", gfx3d.rhi_native_failure_code,
               ",\"rhi_native_failure_count\":", gfx3d.rhi_native_failure_count,
               ",\"rhi_native_frame_path\":", if gfx3d.rhi_native_frame_path { "true" } else { "false" },
               ",\"native_scene_pass_mask\":", gfx3d.native_scene_pass_mask,
               ",\"native_scene_pass_count\":", gfx3d.native_scene_pass_count,
               ",\"native_scene_vertex_count\":", gfx3d.native_scene_vertex_count,
               ",\"native_scene_index_buffer\":", gfx3d.native_scene_index_buffer,
               ",\"native_scene_material_buffer\":", gfx3d.native_scene_material_buffer,
               ",\"native_scene_texture\":", gfx3d.native_scene_texture,
               ",\"native_scene_target\":", gfx3d.native_scene_target,
               ",\"native_scene_depth_target\":", gfx3d.native_scene_depth_target,
               ",\"native_scene_texture_layers\":", gfx3d.native_scene_texture_layers,
               ",\"native_scene_material_slots\":", gfx3d.native_scene_material_slots,
               ",\"native_scene_cooked_index_count\":", gfx3d.native_scene_cooked_index_count,
               ",\"rhi_fallback_active\":", if gfx3d.rhi_fallback_active { "true" } else { "false" },
               ",\"pso_manifest_loaded\":", if gfx3d.pso_manifest_loaded { "true" } else { "false" },
               ",\"pso_manifest_entries\":", gfx3d.pso_manifest_entries,
               ",\"pso_manifest_hits\":", gfx3d.pso_manifest_hits,
               ",\"pso_manifest_misses\":", gfx3d.pso_manifest_misses, "}");
    } else if op_name == "set_data_layer" {
        let lk = world_ir::find_prop(line, a0, a1, "layer");
        let act = world_ir::prop_bool(line, a0, a1, "active", true);
        if lk >= 0 && world_ir::read_str_val(line, lk, a1, s_buf) && s_buf.len > 0 {
            let cnt = world_runtime::set_data_layer_active(rt, world, s_buf, act);
            format(out_js, "{\"ok\":true,\"op\":\"set_data_layer\",\"toggled\":", cnt,
                   ",\"active\":", if act { "true" } else { "false" }, "}");
        } else {
            out_js.append("{\"ok\":false,\"error\":\"missing_layer\"}");
        }
    } else if op_name == "step_blueprint" {
        var gr = world_runtime::GameplayRuntime { .. };
        var vis_g = ai_grid::VisibilityGrid { .. };
        ai_grid::vis_init(vis_g, 16, 16, 2.0, -16.0, -16.0);
        let n_bp = world_runtime::init_gameplay_runtime(gr, world);
        let ran = world_runtime::step_gameplay_runtime(
            gr, rt, world, gfx3d, phys, dest, vis_g,
            float3 { 0.0, 0.0, 4.0 }, float3 { 0.0, 0.0, -1.0 }, float3 { 0.0, 0.0, -1.0 }, 0.016);
        format(out_js, "{\"ok\":true,\"op\":\"step_blueprint\",\"programs\":", n_bp,
               ",\"executed\":", ran, ",\"signals\":", gr.signals_emitted,
               ",\"last_signal\":", gr.last_signal_code, ",\"attr0\":", gr.gas.attrs[0].curr_val, "}");
    } else if op_name == "export_patch" {
        var pjs: u8[>..] = [];
        let nw = world_ir::serialize_nodes_patch(world, pjs);
        format(out_js, "{\"ok\":true,\"op\":\"export_patch\",\"nodes\":", nw, ",\"bytes\":", pjs.len, "}");
    } else if op_name == "export_chrome_trace" {
        var tjs: u8[>..] = [];
        let nsp = world_runtime::export_gpu_chrome_trace(gfx3d, tjs);
        format(out_js, "{\"ok\":true,\"op\":\"export_chrome_trace\",\"spans\":", nsp, ",\"trace\":", tjs, "}");
    } else if op_name == "run_mrq" {
        let nf = clamp(round(world_ir::prop_f32(line, a0, a1, "frames", 3.0)) as i64, 1, 16);
        let ucfg = world_runtime::Ue5WorldConfig {
            use_nanite: true, use_lumen: true, use_vsm: true, use_svt: true, render_scale: 0.67, ..
        };
        let rail: float3[2] = [float3 { -2.0, 2.2, 7.0 }, float3 { 2.0, 2.2, 7.0 }];
        let done = world_runtime::run_movie_render_queue(rt, world, gfx3d, tf, vfx, rail[..], float3 { 0.0, 1.5, -2.0 }, ucfg, nf, 60.0);
        format(out_js, "{\"ok\":true,\"op\":\"run_mrq\",\"frames\":", done, "}");
    } else {
        out_js.append("{\"ok\":false,\"error\":\"unknown_op\"}");
    }
    return true;
}

fn run_world_cli() -> i64 {
    var world_path: u8[>..] = [];
    world_path.append("games/voyager/scenes/wet_forest_rally.kxworld");
    var pso_manifest_path: u8[>..] = [];
    var patch_path: u8[>..] = [];
    var out_dir: u8[>..] = [];
    out_dir.append("build/voyager_out");
    var report_path: u8[>..] = [];
    var inspect_path: u8[>..] = [];
    var hud_snap_path: u8[>..] = [];
    var aovs_arg: u8[>..] = [];
    aovs_arg.append("beauty");
    var pipe_path: u8[>..] = [];
    var pipe_out_path: u8[>..] = [];
    var pipe_render_path: u8[>..] = [];
    var inspect_mesh_path: u8[>..] = [];
    var pipe_variant: u8[>..] = [];
    var batch_vars: u8[>..] = [];
    var batch_var_starts: i64[>..] = [];
    var batch_var_lens: i64[>..] = [];
    var has_out_dir_arg = false;
    var pipe_spec_mode = false;
    var pipe_json_mode = false;
    var pipe_scene_flag = false;
    var pipe_strict_stl = false;
    var headless = false;
    var session_mode = false;
    var mcp_mode = false;
    var editor_mode = false;
    var width: i64 = 1280;
    var height: i64 = 720;
    var warmup_frames: i64 = 16;
    var sim_frames: i64 = 0;
    var cam_only: i64 = -1;

    let argv = args();
    var a: i64 = 1;
    while a < argv.len {
        if argv[a] == "--help" || argv[a] == "-h" {
            print("Usage: kx_world [--world FILE.kxworld] [--pso-manifest FILE.kxpak|pso_manifest.bin] [--patch FILE] [--render-all | --headless | --session | --mcp]");
            print("Default: interactive studio. --session uses NDJSON. --mcp uses JSON-RPC over stdio.");
            print("Render: --out-dir DIR --report FILE --inspect FILE --hud-snap FILE --aovs beauty,normal,gtao,ssgi,ssr");
            print("Options: --width 320..3840 --height 180..2160 --camera INDEX --warmup 1..120 --sim-frames 0..600");
            return 0;
        }
        if argv[a] == "--headless" || argv[a] == "--render-all" { headless = true; a += 1; continue; }
        if argv[a] == "--session" { session_mode = true; headless = true; a += 1; continue; }
        if argv[a] == "--mcp" { mcp_mode = true; headless = true; a += 1; continue; }
        if argv[a] == "--editor" { editor_mode = true; a += 1; continue; }
        if argv[a] == "--pipe-spec" { pipe_spec_mode = true; a += 1; continue; }
        if argv[a] == "--json" { pipe_json_mode = true; a += 1; continue; }
        if argv[a] == "--scene" { pipe_scene_flag = true; a += 1; continue; }
        if argv[a] == "--strict-stl" { pipe_strict_stl = true; a += 1; continue; }
        if a + 1 < argv.len {
            if argv[a] == "--eval-pipe" { pipe_path.clear(); pipe_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--out" { pipe_out_path.clear(); pipe_out_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--render" { pipe_render_path.clear(); pipe_render_path.append(argv[a + 1]); headless = true; a += 2; continue; }
            if argv[a] == "--variant" || argv[a] == "--set" {
                let vs = argv[a + 1];
                batch_var_starts.push(batch_vars.len);
                batch_var_lens.push(vs.len);
                batch_vars.append(vs);
                if pipe_variant.len > 0 { pipe_variant.push(';'); }
                pipe_variant.append(vs);
                a += 2; continue;
            }
            if argv[a] == "--inspect-mesh" { inspect_mesh_path.clear(); inspect_mesh_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--world" { world_path.clear(); world_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--pso-manifest" { pso_manifest_path.clear(); pso_manifest_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--patch" { patch_path.clear(); patch_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--out-dir" { out_dir.clear(); out_dir.append(argv[a + 1]); has_out_dir_arg = true; a += 2; continue; }
            if argv[a] == "--report" { report_path.clear(); report_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--inspect" { inspect_path.clear(); inspect_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--hud-snap" { hud_snap_path.clear(); hud_snap_path.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--aovs" { aovs_arg.clear(); aovs_arg.append(argv[a + 1]); a += 2; continue; }
            if argv[a] == "--width" {
                let v, ok = parse_int(argv[a + 1]);
                if ok && v >= 320 && v <= 3840 { width = v; } else {
                    write_stderr(str("kx_world: invalid value for ", argv[a], ". Try --help.\n"));
                    return 2;
                }
                a += 2; continue;
            }
            if argv[a] == "--height" {
                let v, ok = parse_int(argv[a + 1]);
                if ok && v >= 180 && v <= 2160 { height = v; } else {
                    write_stderr(str("kx_world: invalid value for ", argv[a], ". Try --help.\n"));
                    return 2;
                }
                a += 2; continue;
            }
            if argv[a] == "--warmup" {
                let v, ok = parse_int(argv[a + 1]);
                if ok && v >= 1 && v <= 120 { warmup_frames = v; } else {
                    write_stderr(str("kx_world: invalid value for ", argv[a], ". Try --help.\n"));
                    return 2;
                }
                a += 2; continue;
            }
            if argv[a] == "--sim-frames" {
                let v, ok = parse_int(argv[a + 1]);
                if ok && v >= 0 && v <= 600 { sim_frames = v; } else {
                    write_stderr(str("kx_world: invalid value for ", argv[a], ". Try --help.\n"));
                    return 2;
                }
                a += 2; continue;
            }
            if argv[a] == "--camera" {
                let v, ok = parse_int(argv[a + 1]);
                if ok && v >= 0 { cam_only = v; } else {
                    write_stderr(str("kx_world: invalid value for ", argv[a], ". Try --help.\n"));
                    return 2;
                }
                a += 2; continue;
            }
        }
        write_stderr(str("kx_world: unknown option or missing value for ", argv[a], ". Try --help.\n"));
        return 2;
    }
    if mcp_mode && session_mode {
        write_stderr("kx_world: choose one stdio protocol.\n");
        return 2;
    }

    // --- Fast Headless Solid-Modeler CLI Paths (zero GPU startup unless --render is requested!) ---
    if pipe_spec_mode {
        var spec_txt: u8[>..] = [];
        model_pipe::pipe_spec_text(spec_txt);
        print(spec_txt);
        return 0;
    }
    if inspect_mesh_path.len > 0 {
        var ijs: u8[>..] = [];
        let ok = inspect_mesh_file_json(inspect_mesh_path, ijs);
        print(ijs);
        if !ok { exit(1); }
        return 0;
    }
    if pipe_path.len > 0 && pipe_render_path.len == 0 {
        var psrc: u8[>..] = [];
        if !asset_io::load_bytes(pipe_path, psrc) {
            write_stderr(str("kx_world error: cannot read pipe script ", pipe_path, "\n"));
            exit(1);
        }
        // Batch variant mode when --out-dir and >= 1 --variant flags are given (1 isolated JSON line + GLB per variant)
        if has_out_dir_arg && batch_var_starts.len > 0 {
            let _ = asset_io::ensure_dir(out_dir);
            var any_fail = false;
            for vi in batch_var_starts.len {
                let s0 = batch_var_starts[vi];
                let vslice = batch_vars[s0..s0 + batch_var_lens[vi]];
                var psc = solid_model::PartScene { .. };
                var pres = model_pipe::EvalResult { .. };
                let ok = model_pipe::eval_script(psrc, vslice, psc, pres);
                var rep: u8[>..] = [];
                if pipe_json_mode { model_pipe::format_eval_json(psc, pres, rep); }
                else { model_pipe::format_eval_text(psc, pres, rep); }
                print(rep);
                if !ok { any_fail = true; continue; }
                var vpath: u8[>..] = [];
                format(vpath, out_dir, "/variant_", vi, ".glb");
                if !export_pipe_by_ext(psc, vpath, pipe_scene_flag, pipe_strict_stl) {
                    any_fail = true;
                }
            }
            if any_fail { exit(1); }
            return 0;
        }
        var psc = solid_model::PartScene { .. };
        var pres = model_pipe::EvalResult { .. };
        let ok = model_pipe::eval_script(psrc, pipe_variant, psc, pres);
        var rep: u8[>..] = [];
        if pipe_json_mode { model_pipe::format_eval_json(psc, pres, rep); }
        else { model_pipe::format_eval_text(psc, pres, rep); }
        print(rep);
        if !ok { exit(1); }
        if pipe_out_path.len > 0 {
            if !export_pipe_by_ext(psc, pipe_out_path, pipe_scene_flag, pipe_strict_stl) {
                write_stderr(str("kx_world error: failed to export ", pipe_out_path, "\n"));
                exit(1);
            }
        }
        return 0;
    }

    if headless {
        guard gfx::open_headless(width, height, 0) else {
            write_stderr(str("kx_world headless error: ", gfx::error(), "\n"));
            return 1;
        }
    } else {
        guard gfx::open("KX Voyager — Universal LLM 3D World Engine", 1440, 900, gfx::WINDOW_RESIZABLE) else {
            write_stderr(str("kx_world window error: ", gfx::error(), "\n"));
            return 1;
        }
    }
    defer gfx::close();

    var gfx3d   = render3d::Renderer3D { .. };
    var phys    = physics3d::World3D { .. };
    var dest    = destruction::State { .. };
    var tf      = terrain::Field { .. };
    var vfx     = particles::Pool { .. };
    var world      = world_ir::World { .. };
    var mat_lib    = materials::Library { .. };
    var rt         = world_runtime::Runtime { .. };
    var tree       = scene_tree::Tree { .. };
    var tw_runner  = tween::Runner { .. };
    var nav_map    = nav3d::NavMap { .. };
    var nav_agents = nav3d::AgentPool { .. };
    var undo_hist  = undo_redo::History { .. };
    var anim_sm    = tween::StateMachine { .. };
    var bus_rack   = audio_bus::Rack { .. };

    scene_tree::reset(tree);
    undo_redo::init(undo_hist);
    audio_bus::init_defaults(bus_rack);
    terrain::init(tf);
    particles::reset(vfx);
    render3d::init(gfx3d);
    defer render3d::shutdown(gfx3d);
    defer physics3d::shutdown(phys);
    if pso_manifest_path.len > 0 && !render3d::load_pso_manifest_file(gfx3d, pso_manifest_path[..]) {
        write_stderr(str("kx_world: rejected PSO manifest ", pso_manifest_path, "\n"));
        return 1;
    }

    // --- Headless `.pipe` Eval + Export + Voyager OpenPBR GPU Render ---
    if pipe_path.len > 0 && pipe_render_path.len > 0 {
        var psrc: u8[>..] = [];
        if !asset_io::load_bytes(pipe_path, psrc) {
            write_stderr(str("kx_world error: cannot read pipe script ", pipe_path, "\n"));
            exit(1);
        }
        var psc = solid_model::PartScene { .. };
        var pres = model_pipe::EvalResult { .. };
        let ok = world_runtime::load_pipe_scene(rt, world, mat_lib, psrc, pipe_variant,
                                                gfx3d, phys, dest, tf, vfx, psc, pres);
        var rep: u8[>..] = [];
        if pipe_json_mode { model_pipe::format_eval_json(psc, pres, rep); }
        else { model_pipe::format_eval_text(psc, pres, rep); }
        print(rep);
        if !ok { exit(1); }
        if pipe_out_path.len > 0 {
            if !export_pipe_by_ext(psc, pipe_out_path, pipe_scene_flag, pipe_strict_stl) {
                write_stderr(str("kx_world error: failed to export ", pipe_out_path, "\n"));
                exit(1);
            }
        }
        for f in warmup_frames {
            world_runtime::render_camera(rt, world, gfx3d, tf, vfx, 0, f * 0.016, 0.016, render3d::DEBUG_PBR);
        }
        let _ = gfx::screenshot(pipe_render_path);
        return 0;
    }

    // --- Native Pure-K MCP JSON-RPC 2.0 Stdio Server Mode (zero external wrappers for any MCP LLM client!) ---
    if mcp_mode {
        var line: u8[>..] = [];
        var method_buf: u8[>..] = [];
        var tool_buf: u8[>..] = [];
        var id_buf: u8[>..] = [];
        var res_buf: u8[>..] = [];
        var resp: u8[>..] = [];
        var sim_t: f32 = 1.0;
        while true {
            line.clear();
            if !read_line(line) { break; }
            let r0, r1 = world_ir::match_bracket(line, 0, line.len, '{', '}');
            if r0 < 0 { continue; }
            let has_id = extract_rpc_id(line, r0, r1, id_buf);
            let mk = world_ir::find_prop(line, r0, r1, "method");
            if mk < 0 || !world_ir::read_str_val(line, mk, r1, method_buf) { continue; }
            // Notifications (no id) require no JSON-RPC response
            if !has_id { continue; }
            resp.clear();
            if method_buf == "initialize" {
                format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf,
                       ",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"kx-voyager\",\"version\":\"7.0.0\"}}}");
            } else if method_buf == "ping" {
                format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{}}");
            } else if method_buf == "tools/list" {
                format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{\"tools\":", MCP_TOOLS_JSON, "}}");
            } else if method_buf == "tools/call" {
                let pk = world_ir::find_prop(line, r0, r1, "params");
                var p0: i64 = r0; var p1: i64 = r1;
                if pk >= 0 { p0, p1 = world_ir::match_bracket(line, pk, r1, '{', '}'); }
                let nk = if p0 >= 0 { world_ir::find_prop(line, p0, p1, "name") } else { -1 };
                if nk >= 0 && world_ir::read_str_val(line, nk, p1, tool_buf) {
                    let ak = world_ir::find_prop(line, p0, p1, "arguments");
                    var a0: i64 = p0; var a1: i64 = p1;
                    if ak >= 0 { a0, a1 = world_ir::match_bracket(line, ak, p1, '{', '}'); }
                    if a0 < 0 { a0 = p0; a1 = p1; }
                    let _ = exec_voyager_op(tool_buf, line, a0, a1, rt, world, mat_lib, gfx3d, phys, dest, tf, vfx,
                                            tree, tw_runner, nav_map, nav_agents, undo_hist, anim_sm, bus_rack, sim_t, res_buf);
                    format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"");
                    append_json_escaped(resp, res_buf);
                    resp.append("\"}]}}");
                } else {
                    format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"error\":{\"code\":-32602,\"message\":\"missing_tool_name\"}}");
                }
            } else {
                format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"error\":{\"code\":-32601,\"message\":\"method_not_found\"}}");
            }
            print(resp);
            flush_stdout();
        }
        return 0;
    }

    // --- Persistent NDJSON LLM RPC Session Mode (boots GPU+IBL ONCE -> <25ms per edit/inspect/render!) ---
    if session_mode {
        print("{\"ok\":true,\"event\":\"ready\",\"width\":", width, ",\"height\":", height,
              ",\"gpu_handles\":", render3d::live_handles(gfx3d), "}");
        flush_stdout();
        var line: u8[>..] = [];
        var op_buf: u8[>..] = [];
        var out_js: u8[>..] = [];
        var sim_t: f32 = 1.0;
        while true {
            line.clear();
            if !read_line(line) { break; }
            let r0, r1 = world_ir::match_bracket(line, 0, line.len, '{', '}');
            if r0 < 0 { continue; }
            let opk = world_ir::find_prop(line, r0, r1, "op");
            if opk < 0 || !world_ir::read_str_val(line, opk, r1, op_buf) {
                print("{\"ok\":false,\"error\":\"missing_op\"}");
                flush_stdout();
                continue;
            }
            let keep = exec_voyager_op(op_buf, line, r0, r1, rt, world, mat_lib, gfx3d, phys, dest, tf, vfx,
                                       tree, tw_runner, nav_map, nav_agents, undo_hist, anim_sm, bus_rack, sim_t, out_js);
            print(out_js);
            flush_stdout();
            if !keep { break; }
        }
        return 0;
    }

    let need_phys = !headless || sim_frames > 0;
    if !world_runtime::load_world_file(rt, world, mat_lib, world_path, gfx3d, phys, dest, tf, vfx, need_phys) {
        write_stderr(str("kx_world: failed to load world ", world_path, "\n"));
        return 1;
    }

    // Optional incremental LLM patch applied on top of base world!
    if patch_path.len > 0 {
        var ptxt: u8[>..] = [];
        if !asset_io::load_bytes(patch_path, ptxt) || !world_ir::apply_patch(ptxt, world) ||
           !world_runtime::rebuild_gpu_scene(rt, world, mat_lib, gfx3d, phys, dest, tf, vfx, need_phys) {
            write_stderr(str("kx_world: failed to apply patch ", patch_path, "\n"));
            return 1;
        }
    }

    if headless {
        if world.cameras.len == 0 || cam_only >= world.cameras.len {
            write_stderr("kx_world: camera index out of range.\n");
            return 2;
        }
        if !asset_io::ensure_dir(out_dir) {
            write_stderr(str("kx_world: cannot create output directory ", out_dir, "\n"));
            return 1;
        }
        for sf in sim_frames {
            world_runtime::step_physics(rt, phys, dest, 1.0 / 60.0);
        }

        // Parse comma-separated AOV list
        var aov_modes: i32[>..] = [];
        var aov_names_buf: u8[>..] = [];
        var aov_starts: i64[>..] = [];
        var aov_lens: i64[>..] = [];
        var pi: i64 = 0;
        while pi <= aovs_arg.len {
            var pe = pi;
            while pe < aovs_arg.len && aovs_arg[pe] != ',' { pe += 1; }
            if pe > pi {
                let tok = aovs_arg[pi..pe];
                let dm = aov_mode_from_name(tok);
                if dm >= 0 {
                    aov_modes.push(dm);
                    aov_starts.push(aov_names_buf.len);
                    aov_lens.push(tok.len);
                    aov_names_buf.append(tok);
                } else {
                    write_stderr(str("kx_world: unknown AOV ", tok, "\n"));
                    return 2;
                }
            } else {
                write_stderr("kx_world: empty AOV name.\n");
                return 2;
            }
            pi = pe + 1;
        }
        var rendered: i64 = 0;
        var sim_t: f32 = 1.2;
        for ci in world.cameras.len {
            if cam_only >= 0 && ci != cam_only { continue; }
            let cam = world.cameras[ci];
            let cname = if cam.name_len > 0 { cam.name[..cam.name_len] } else { "cam" };

            for ai in aov_modes.len {
                let dm = aov_modes[ai];
                let aname = aov_names_buf[aov_starts[ai]..aov_starts[ai] + aov_lens[ai]];
                // Reset TAA/SSGI history cleanly when switching cameras
                if ai == 0 { gfx3d.has_history = false; }
                let frames = if dm == render3d::DEBUG_PBR { warmup_frames } else { 4 };
                for f in frames {
                    if !gfx::frame() { write_stderr("kx_world: lost frame.\n"); return 1; }
                    world_runtime::render_camera(rt, world, gfx3d, tf, vfx, ci, sim_t, 1.0 / 60.0, dm);
                    sim_t += 1.0 / 60.0;
                }
                gfx::flush();
                var path: u8[>..] = [];
                format(path, out_dir, "/", cname, "_", aname, ".png");
                if !gfx::screenshot(path) {
                    write_stderr(str("kx_world: failed to write ", path, "\n"));
                    return 1;
                }
                rendered += 1;
                print("rendered ", path);
            }
        }

        if inspect_path.len > 0 {
            let icam = if cam_only >= 0 { cam_only } else { 0 };
            // Ensure pixel luminance/clipping metrics always sample the Beauty (DEBUG_PBR) frame!
            gfx3d.has_history = false;
            for _fi in 4 {
                if !gfx::frame() { write_stderr("kx_world: lost frame.\n"); return 1; }
                world_runtime::render_camera(rt, world, gfx3d, tf, vfx, icam, sim_t, 1.0 / 60.0, render3d::DEBUG_PBR);
                sim_t += 1.0 / 60.0;
            }
            gfx::flush();
            var ijs: u8[>..] = [];
            world_runtime::inspect_camera_json(rt, world, gfx3d, icam, true, ijs);
            if !asset_io::save_text(inspect_path, ijs) {
                write_stderr(str("kx_world: failed to write ", inspect_path, "\n"));
                return 1;
            }
        }
        if hud_snap_path.len > 0 {
            undo_redo::clear(undo_hist);
            sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
            var shud = studio_hud::State { .. };
            studio_hud::init(shud);
            defer studio_hud::shutdown(shud);
            if world.nodes.len > 1 { shud.selected_node = 1; }
            studio_hud::toast(shud, "KX Voyager Studio 7.0  |  Live SceneTree & PBR Inspector Ready");
            let icam = if cam_only >= 0 { cam_only } else { 0 };
            var fc = false; var wm = false; var pp = false; var ap = true;
            var dm: i32 = render3d::DEBUG_PBR;
            gfx3d.has_history = false;
            for fi in warmup_frames {
                if !gfx::frame() { write_stderr("kx_world: lost frame.\n"); return 1; }
                world_runtime::render_camera(rt, world, gfx3d, tf, vfx, icam, sim_t, 1.0 / 60.0, dm);
                if fi + 2 >= warmup_frames {
                    let _ = studio_hud::draw(shud, world, rt, tree, tw_runner, nav_map, nav_agents, undo_hist,
                                             gfx3d, 60.0, icam, fc, wm, pp, ap, dm, 1.0 / 60.0);
                }
                sim_t += 1.0 / 60.0;
            }
            gfx::flush();
            if !gfx::screenshot(hud_snap_path) {
                write_stderr(str("kx_world: failed to write ", hud_snap_path, "\n"));
                return 1;
            }
            rendered += 1;
            print("rendered ", hud_snap_path);
        }
        if report_path.len > 0 && !world_runtime::write_report(rt, world, gfx3d, report_path, rendered) {
            write_stderr(str("kx_world: failed to write ", report_path, "\n"));
            return 1;
        }
        print("ok kx_world headless: title=\"", world.title[..world.title_len],
              "\" nodes=", rt.total_nodes, " tris=", rt.total_tris,
              " batches=", rt.batches.len, " lights=", rt.lights.len,
              " images=", rendered);
        return 0;
    }

    // --- Interactive Live-Reload Studio Mode (Godot-style SceneTree + Inspector + InputMap + CharacterBody3D) ---
    undo_redo::clear(undo_hist);
    sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
    var shud = studio_hud::State { .. };
    studio_hud::init(shud);
    defer studio_hud::shutdown(shud);
    var ed_reg = type_registry::Registry { .. };
    var ed_state = editor_panel::EditorState { .. };
    var ed_ui = ui_control::Tree { .. };
    if editor_mode {
        let _ = editor_panel::init(ed_state, gfx3d, ed_reg);
        let _ = world_runtime::sync_lumen_sdf(rt, world, mat_lib, gfx3d);
    }
    defer if editor_mode { editor_panel::shutdown(ed_state, gfx3d); };

    var imap = input_map::Map { .. };
    let _ = input_map::add_action(imap, "move_fwd", 0.05);
    let _ = input_map::add_action(imap, "move_back", 0.05);
    let _ = input_map::add_action(imap, "move_left", 0.05);
    let _ = input_map::add_action(imap, "move_right", 0.05);
    let _ = input_map::add_action(imap, "move_up", 0.05);
    let _ = input_map::add_action(imap, "move_down", 0.05);
    let _ = input_map::add_action(imap, "sprint", 0.05);
    let _ = input_map::add_action(imap, "jump", 0.05);

    var active_cam: i64 = 0;
    var free_cam = false;
    var walk_mode = false;
    var cam_pos = world.cameras[0].pos;
    var cbody = char_body::Body { pos: cam_pos, .. };
    let init_dir = normalize(world.cameras[0].target - cam_pos);
    var cam_yaw: f32 = atan2(init_dir.z, init_dir.x);
    var cam_pitch: f32 = asin(clamp(init_dir.y, -0.95, 0.95));
    var debug_mode: i32 = render3d::DEBUG_PBR;
    var phys_play = false;
    var anim_play = true;
    var anim_t: f32 = 0.0;
    var last_digest = asset_io::file_digest(world_path);
    var poll_acc: f32 = 0.0;
    var time_sec: f32 = 0.0;
    var fps_smooth: f32 = 60.0;
    var snap_idx: i64 = 0;

    while gfx::frame() {
        let dt = clamp(gfx::delta_time() as f32, 0.001, 0.05);
        fps_smooth = fps_smooth * 0.92 + (1.0 / max(0.001, dt)) * 0.08;
        time_sec += dt;
        if anim_play && !tree.paused { anim_t += dt; }
        poll_acc += dt;

        if gfx::key_pressed("Escape") { break; }
        if gfx::key_pressed("Tab") { shud.panel_open = !shud.panel_open; }

        // Auto live hot-reload when an LLM or user edits the `.kxworld` file on disk!
        if poll_acc >= 0.30 {
            poll_acc = 0.0;
            let dg = asset_io::file_digest(world_path);
            if dg != last_digest && dg != 0 {
                last_digest = dg;
                if world_runtime::load_world_file(rt, world, mat_lib, world_path, gfx3d, phys, dest, tf, vfx, true) {
                    undo_redo::clear(undo_hist);
                    sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
                    gfx3d.has_history = false;
                    studio_hud::toast(shud, str("Hot-reloaded ", world_path, " (", rt.total_nodes, " nodes)"));
                    print("hot-reloaded ", world_path, " (nodes=", rt.total_nodes, ", tris=", rt.total_tris, ")");
                }
            }
        }
        let ui_busy = studio_hud::wants_input(shud);
        if gfx::key_pressed("R") && !ui_busy {
            if world_runtime::load_world_file(rt, world, mat_lib, world_path, gfx3d, phys, dest, tf, vfx, true) {
                undo_redo::clear(undo_hist);
                sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
                gfx3d.has_history = false;
                studio_hud::toast(shud, "Reloaded world");
            }
        }
        if gfx::key_pressed("Space") && !walk_mode && !ui_busy { phys_play = !phys_play; }
        if gfx::key_pressed("P") && !ui_busy { anim_play = !anim_play; }
        if gfx::key_pressed("G") && !ui_busy { render3d::invalidate_probe(gfx3d); gfx3d.has_history = false; }
        if gfx::key_pressed("C") && !ui_busy {
            walk_mode = !walk_mode;
            if walk_mode {
                free_cam = false;
                let gy = world_ir::query_ground_y(world, cam_pos.x, cam_pos.z);
                cbody = char_body::Body { pos: float3 { cam_pos.x, max(cam_pos.y, gy + cbody.eye_height), cam_pos.z }, .. };
                studio_hud::toast(shud, "CharacterBody3D Walk Mode ON (WASD + Space)");
            } else {
                studio_hud::toast(shud, "CharacterBody3D Walk Mode OFF");
            }
            gfx3d.has_history = false;
        }
        if gfx::key_pressed("F") && !ui_busy {
            if !free_cam {
                let c = world.cameras[clamp(active_cam, 0, world.cameras.len - 1)];
                cam_pos = c.pos;
                let d = normalize(c.target - c.pos);
                cam_yaw = atan2(d.z, d.x);
                cam_pitch = asin(clamp(d.y, -0.95, 0.95));
            }
            free_cam = !free_cam;
            if free_cam { walk_mode = false; }
            gfx3d.has_history = false;
        }
        if gfx::key_pressed("1") && !ui_busy { active_cam = 0; free_cam = false; walk_mode = false; gfx3d.has_history = false; }
        if gfx::key_pressed("2") && !ui_busy && world.cameras.len > 1 { active_cam = 1; free_cam = false; walk_mode = false; gfx3d.has_history = false; }
        if gfx::key_pressed("3") && !ui_busy && world.cameras.len > 2 { active_cam = 2; free_cam = false; walk_mode = false; gfx3d.has_history = false; }
        if gfx::key_pressed("4") && !ui_busy && world.cameras.len > 3 { active_cam = 3; free_cam = false; walk_mode = false; gfx3d.has_history = false; }
        if gfx::key_pressed("F1") { debug_mode = render3d::DEBUG_PBR; }
        if gfx::key_pressed("F2") { debug_mode = render3d::DEBUG_ALBEDO; }
        if gfx::key_pressed("F3") { debug_mode = render3d::DEBUG_NORMAL; }
        if gfx::key_pressed("F4") { debug_mode = render3d::DEBUG_SHADOW; }
        if gfx::key_pressed("F5") { debug_mode = render3d::DEBUG_SSAO; }
        if gfx::key_pressed("F6") { debug_mode = render3d::DEBUG_GI; }
        if gfx::key_pressed("F7") { debug_mode = render3d::DEBUG_SSR; }
        if gfx::key_pressed("F8") { debug_mode = render3d::DEBUG_VOLUMETRIC; }

        // Godot InputMap per-frame sampling with circularly-clamped get_vector() + 120ms jump buffer!
        input_map::begin_frame(imap, dt);
        if !ui_busy {
            input_map::set_action_raw(imap, "move_fwd",   if gfx::key_down("W") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "move_back",  if gfx::key_down("S") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "move_right", if gfx::key_down("D") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "move_left",  if gfx::key_down("A") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "move_up",    if gfx::key_down("E") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "move_down",  if gfx::key_down("Q") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "sprint",     if gfx::key_down("Left Shift") { 1.0 } else { 0.0 });
            input_map::set_action_raw(imap, "jump",       if gfx::key_down("Space") { 1.0 } else { 0.0 }, 0.12);
        }

        if gfx::mouse_down(gfx::MOUSE_RIGHT) && !ui_busy {
            if !free_cam && !walk_mode {
                let c = world.cameras[clamp(active_cam, 0, world.cameras.len - 1)];
                cam_pos = c.pos;
                let d = normalize(c.target - c.pos);
                cam_yaw = atan2(d.z, d.x);
                cam_pitch = asin(clamp(d.y, -0.95, 0.95));
                free_cam = true;
            }
            let md = gfx::mouse_delta();
            cam_yaw += md.x * 0.003;
            cam_pitch = clamp(cam_pitch - md.y * 0.003, -1.45, 1.45);
        }

        let mv = input_map::get_vector(imap, "move_left", "move_right", "move_back", "move_fwd");
        if walk_mode {
            let fwd, right = camera_basis(cam_yaw, cam_pitch);
            let h_fwd = normalize(float3 { fwd.x, 0.0, fwd.z });
            let spd: f32 = if input_map::is_action_pressed(imap, "sprint") { 10.5 } else { 5.8 };
            let wish_v = (h_fwd * float3 { mv.y, mv.y, mv.y } + right * float3 { mv.x, mv.x, mv.x }) * float3 { spd, spd, spd };
            let do_jump = (cbody.on_floor || cbody.coyote_timer > 0.0) && input_map::consume_buffered(imap, "jump");
            physics3d::step_character_body(phys, tf, cbody, wish_v, do_jump, dt);
            let gy = world_ir::query_ground_y(world, cbody.pos.x, cbody.pos.z) + cbody.eye_height;
            if cbody.pos.y < gy { cbody.pos.y = gy; cbody.velocity.y = 0.0; cbody.on_floor = true; cbody.coyote_timer = cbody.coyote_max; }
            cam_pos = cbody.pos;
        } else if free_cam {
            let fwd, right = camera_basis(cam_yaw, cam_pitch);
            let spd: f32 = if input_map::is_action_pressed(imap, "sprint") { 18.0 } else { 7.5 };
            let vy = input_map::get_axis(imap, "move_down", "move_up");
            cam_pos = cam_pos + (fwd * float3 { mv.y, mv.y, mv.y } + right * float3 { mv.x, mv.x, mv.x }) * float3 { spd * dt, spd * dt, spd * dt };
            cam_pos.y += vy * spd * dt;
        }

        if !tree.paused {
            if anim_play { world_runtime::update_animations(rt, world, anim_t); }
            let _ = world_runtime::apply_tweens(rt, world, tree, tw_runner, dt);
            let _ = world_runtime::apply_nav_agents(rt, world, nav_agents, nav_map, dt);
            if phys_play { world_runtime::step_physics(rt, phys, dest, dt); }
            if tree.areas.len > 0 {
                var subs: scene_tree::NodeId[>..] = [];
                for i in 1..tree.nodes.len {
                    if tree.nodes[i].alive && subs.len < 32 {
                        subs.push(scene_tree::NodeId { slot: i as i32, gen: tree.nodes[i].gen });
                    }
                }
                let _ = scene_tree::step_areas(tree, subs);
            }
        }

        let fwd, right_v = camera_basis(cam_yaw, cam_pitch);
        // Interactive 3D Viewport Mouse Raycast-Picking (select named node directly into SceneTree + Inspector!)
        if !ui_busy && gfx::mouse_pressed(gfx::MOUSE_LEFT) {
            let sz = gfx::screen_size();
            let mp = gfx::mouse_pos();
            let use_c = free_cam || walk_mode;
            let ci = clamp(active_cam, 0, world.cameras.len - 1);
            let reye = if use_c { cam_pos } else { world.cameras[ci].pos };
            let rfwd = if use_c { fwd } else { normalize(world.cameras[ci].target - reye) };
            let rright = normalize(cross(rfwd, float3 { 0.0, 1.0, 0.0 }));
            let rup = cross(rright, rfwd);
            let aspect = max(1, sz.x) as f32 / max(1, sz.y);
            let thf = tan(clamp(world.cameras[ci].fov_deg, 18.0, 110.0) * 0.0174532925 * 0.5);
            let ndc_x = (mp.x / max(1.0, sz.x as f32)) * 2.0 - 1.0;
            let ndc_y = 1.0 - (mp.y / max(1.0, sz.y as f32)) * 2.0;
            let rdir = normalize(rfwd + rright * float3 { ndc_x * aspect * thf, ndc_x * aspect * thf, ndc_x * aspect * thf }
                                      + rup * float3 { ndc_y * thf, ndc_y * thf, ndc_y * thf });
            let hit_ni = pick_node_by_ray(rt, world, reye, rdir);
            if hit_ni >= 0 {
                shud.selected_node = hit_ni;
                let nd = world.nodes[hit_ni];
                studio_hud::toast(shud, str("Selected: ", nd.id[..nd.id_len]));
            }
        }
        let _keep_rv = right_v;

        // Snapshot pre-Inspector transform for clean mergeable UndoRedo commits
        var pre_p = float3 { 0.0, 0.0, 0.0 };
        var pre_r = float3 { 0.0, 0.0, 0.0 };
        var pre_s = float3 { 1.0, 1.0, 1.0 };
        let pre_sel = shud.selected_node;
        if pre_sel >= 0 && pre_sel < world.nodes.len {
            pre_p = world.nodes[pre_sel].pos;
            pre_r = world.nodes[pre_sel].rot_deg;
            pre_s = world.nodes[pre_sel].scale;
        }

        if editor_mode {
            if gfx::key_pressed("F5") {
                if ed_state.pie_active { let _ = editor_panel::pie_stop(ed_state); phys_play = false; }
                else { let _ = editor_panel::pie_play(ed_state); phys_play = true; }
            }
            if gfx::key_pressed("B") { ed_state.sculpt_mode = !ed_state.sculpt_mode; }
            if ed_state.sculpt_mode && gfx::mouse_down(gfx::MOUSE_LEFT) {
                let target_pt = cam_pos + fwd * float3 { 12.0, 12.0, 12.0 };
                let _ = editor_panel::apply_terrain_sculpt_brush(tf, target_pt.x, target_pt.z, ed_state.sculpt_radius, ed_state.sculpt_delta * dt);
            }
            if gfx::key_pressed("7") { debug_mode = render3d::DEBUG_VSM_PAGES; }
            if gfx::key_pressed("8") { debug_mode = render3d::DEBUG_NANITE_SPLIT; }
            let ucfg = world_runtime::Ue5WorldConfig {
                use_nanite: ed_state.use_nanite,
                use_lumen: ed_state.use_lumen,
                use_vsm: ed_state.use_vsm,
                use_svt: ed_state.use_svt,
                render_scale: ed_state.render_scale,
                tsr_sharpness: 0.55, ..
            };
            world_runtime::render_camera_ue5(rt, world, gfx3d, tf, vfx, active_cam, time_sec, dt, debug_mode,
                                             ucfg, cam_pos, cam_pos + fwd, free_cam || walk_mode, true);
            let esz = gfx::screen_size();
            editor_panel::sync_insights(ed_state, gfx3d);
            editor_panel::record_frame_us(ed_state, round(dt * 1000000.0) as i64);
            let _ = editor_panel::render_editor_overlay_world(ed_state, ed_ui, gfx3d, world, shud.selected_node, esz.x, esz.y);
        } else {
            world_runtime::render_camera(rt, world, gfx3d, tf, vfx, active_cam, time_sec, dt, debug_mode,
                                         cam_pos, cam_pos + fwd, free_cam || walk_mode, true);
        }

        let hact = if !editor_mode {
            studio_hud::draw(shud, world, rt, tree, tw_runner, nav_map, nav_agents, undo_hist,
                             gfx3d, fps_smooth, active_cam, free_cam, walk_mode,
                             phys_play, anim_play, debug_mode, dt)
        } else {
            studio_hud::Actions { .. }
        };
        if hact.camera_selected >= 0 {
            active_cam = hact.camera_selected;
            free_cam = false; walk_mode = false;
            gfx3d.has_history = false;
        }
        if hact.toggle_walk {
            walk_mode = !walk_mode;
            if walk_mode {
                free_cam = false;
                let gy = world_ir::query_ground_y(world, cam_pos.x, cam_pos.z);
                cbody = char_body::Body { pos: float3 { cam_pos.x, max(cam_pos.y, gy + cbody.eye_height), cam_pos.z }, .. };
                studio_hud::toast(shud, "CharacterBody3D Walk Mode ON");
            }
            gfx3d.has_history = false;
        }
        if hact.reload_world {
            if world_runtime::load_world_file(rt, world, mat_lib, world_path, gfx3d, phys, dest, tf, vfx, true) {
                undo_redo::clear(undo_hist);
                sync_godot_state(rt, world, tree, tw_runner, nav_map, nav_agents, true);
                gfx3d.has_history = false;
                studio_hud::toast(shud, "Reloaded world");
            }
        }
        if hact.capture_probe {
            render3d::invalidate_probe(gfx3d);
            gfx3d.has_history = false;
            studio_hud::toast(shud, "Re-capturing 6-face Reflection Probe...");
        }
        if hact.bake_navmesh {
            let wc = world_runtime::bake_navmesh(rt, world, nav_map);
            studio_hud::toast(shud, str("NavMesh baked: ", wc, " walkable cells"));
        }
        if hact.transform_edited && shud.selected_node >= 0 && shud.selected_node < world.nodes.len {
            let ni = shud.selected_node;
            if ni == pre_sel {
                let _ = undo_redo::commit(undo_hist, undo_redo::Entry {
                    action_id: 2, merge_mode: undo_redo::MERGE_ENDS, node_idx: ni,
                    old_pos: pre_p, old_rot: pre_r, old_scale: pre_s,
                    new_pos: world.nodes[ni].pos, new_rot: world.nodes[ni].rot_deg, new_scale: world.nodes[ni].scale, ..
                }, "inspector");
            }
            apply_node_transform_live(rt, world, tree, ni);
            gfx3d.has_history = false;
        }
        if hact.undo_requested {
            let e, ok = undo_redo::undo(undo_hist);
            if ok && e.node_idx >= 0 && e.node_idx < world.nodes.len {
                world.nodes[e.node_idx].pos = e.old_pos;
                world.nodes[e.node_idx].rot_deg = e.old_rot;
                world.nodes[e.node_idx].scale = e.old_scale;
                apply_node_transform_live(rt, world, tree, e.node_idx);
                gfx3d.has_history = false;
                studio_hud::toast(shud, "Undo transform");
            }
        }
        if hact.redo_requested {
            let e, ok = undo_redo::redo(undo_hist);
            if ok && e.node_idx >= 0 && e.node_idx < world.nodes.len {
                world.nodes[e.node_idx].pos = e.new_pos;
                world.nodes[e.node_idx].rot_deg = e.new_rot;
                world.nodes[e.node_idx].scale = e.new_scale;
                apply_node_transform_live(rt, world, tree, e.node_idx);
                gfx3d.has_history = false;
                studio_hud::toast(shud, "Redo transform");
            }
        }
        if hact.export_world {
            let _ = asset_io::ensure_dir("feedback");
            var wjs: u8[>..] = [];
            world_ir::serialize_world_json(world, wjs);
            if asset_io::save_text("feedback/studio_export.kxworld", wjs) {
                studio_hud::toast(shud, "Exported feedback/studio_export.kxworld");
            }
        }
        if hact.save_snap || gfx::key_pressed("F9") {
            let _ = asset_io::ensure_dir("feedback");
            var spath: u8[>..] = [];
            format(spath, "feedback/voyager_snap_", snap_idx, ".png");
            snap_idx += 1;
            if gfx::screenshot(spath) {
                studio_hud::toast(shud, str("Saved ", spath));
                print("saved ", spath);
            }
        }
    }
    return 0;
}

fn main() {
    let status = run_world_cli();
    if status != 0 { exit(status); }
}
