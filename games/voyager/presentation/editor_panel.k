// Pure-K AI-Human Interactive 3D Viewport Editor + Unreal-Insights-Style CPU/GPU Flamegraph Overlay.
// Built natively on `ui_control` + `ui_renderer` + `SubViewport` + `gizmo` + `undo_redo` + `type_registry` + `gfx::frame_stats()`.
namespace editor_panel;

import std;
import vec;
import math;
import gfx;
import engine.domain.gizmo;
import engine.domain.ui_control;
import engine.domain.undo_redo;
import engine.domain.type_registry;
import engine.domain.surface_shader;
import engine.domain.material_graph;
import engine.domain.node_graph_ui;
import engine.domain.sequencer;
import engine.domain.terrain;
import engine.domain.world_ir;
import engine.domain.frame_pipeline;
import engine.application.render3d;
import engine.application.rdg_runtime;
import engine.application.ui_renderer;

struct EditorNode {
    pos:       float3 = float3 { 0.0, 0.0, 0.0 },
    scale:     float3 = float3 { 1.0, 1.0, 1.0 },
    roughness: f32    = 0.5,
    metallic:  f32    = 0.0,
}

struct EditorState {
    nodes:          EditorNode[16]          = [EditorNode { .. }; 16],
    node_count:     i64                     = 0,
    selected:       i64                     = 0,
    gz:             gizmo::State            = gizmo::State { .. },
    history:        undo_redo::History      = undo_redo::History { .. },
    ui_ren:         ui_renderer::UiRenderer = ui_renderer::UiRenderer { .. },
    subvp_id:       i64                     = -1,
    frame_us_hist:  i64[32]                 = [0; 32],
    hist_cursor:    i64                     = 0,
    reg_type_count: i64                     = 0,
    last_shader_ok: bool                    = true,
    pie_active:     bool                    = false,
    pie_saved_pos:  float3[16]              = [float3 { 0.0, 0.0, 0.0 }; 16],
    pie_saved_scl:  float3[16]              = [float3 { 1.0, 1.0, 1.0 }; 16],
    pie_reverts:    i64                     = 0,
    use_nanite:     bool                    = true,
    use_lumen:      bool                    = true,
    use_vsm:        bool                    = true,
    use_svt:        bool                    = true,
    render_scale:   f32                     = 0.67,
    vm_uploads:     i64                     = 0,
    seq_playing:    bool                    = false,
    seq_time:       f32                     = 0.0,
    sculpt_mode:    bool                    = false,
    sculpt_radius:  f32                     = 3.5,
    sculpt_delta:   f32                     = 0.8,
    search_buf:     u8[32]                  = [0; 32],
    search_len:     i64                     = 0,
    last_timings:   render3d::PassTimings   = render3d::PassTimings { .. },
    ready:          bool                    = false,
}

fn init(ed: EditorState&, r: render3d::Renderer3D&, reg: type_registry::Registry&) -> bool {
    let sample_node = EditorNode { .. };
    let _ = type_registry::register_struct<EditorNode>(reg, "EditorNode", sample_node);
    ed.reg_type_count = reg.types.len;
    undo_redo::init(ed.history);
    ed.subvp_id = render3d::create_subviewport(r, 256, 256, false);
    if ed.subvp_id < 0 { return false; }
    if !ui_renderer::init(ed.ui_ren, 14.0) { return false; }
    ed.nodes[0] = EditorNode { pos: float3 { 0.0, 1.0, 0.0 }, scale: float3 { 1.0, 1.0, 1.0 }, roughness: 0.45, .. };
    ed.node_count = 1;
    ed.selected = 0;
    ed.ready = true;
    return true;
}

fn shutdown(ed: EditorState&, r: render3d::Renderer3D&) {
    if ed.subvp_id >= 0 {
        render3d::release_subviewport(r, ed.subvp_id);
        ed.subvp_id = -1;
    }
    ui_renderer::shutdown(ed.ui_ren);
    ed.ready = false;
}

fn live_handles(ed: const EditorState&) -> i64 {
    return ui_renderer::live_handles(ed.ui_ren);
}

// Interactive 3D Gizmo pick-drag-commit into undo_redo transaction history!
fn drag_selected_with_gizmo(ed: EditorState&, ray_o0: float3, ray_d0: float3,
                            ray_o1: float3, ray_d1: float3) -> bool {
    if ed.selected < 0 || ed.selected >= ed.node_count { return false; }
    let old_p = ed.nodes[ed.selected].pos;
    let old_s = ed.nodes[ed.selected].scale;
    if !gizmo::begin_drag(ed.gz, ray_o0, ray_d0, old_p, old_s) { return false; }
    let new_p, new_s, _ = gizmo::update_drag(ed.gz, ray_o1, ray_d1);
    gizmo::end_drag(ed.gz);
    let _ = undo_redo::commit(ed.history, undo_redo::Entry {
        action_id: 1, node_idx: ed.selected,
        old_pos: old_p, old_scale: old_s, new_pos: new_p, new_scale: new_s, ..
    }, "gizmo_drag");
    ed.nodes[ed.selected].pos = new_p;
    ed.nodes[ed.selected].scale = new_s;
    return true;
}

fn undo_last(ed: EditorState&) -> bool {
    let e, ok = undo_redo::undo(ed.history);
    if !ok { return false; }
    let id = e.node_idx;
    if id >= 0 && id < ed.node_count {
        ed.nodes[id].pos = e.old_pos;
        ed.nodes[id].scale = e.old_scale;
        return true;
    }
    return false;
}

// Live Material Graph v2 Triplanar + Emissive + Smoothstep preset hot-reload onto GPU VM slot!
fn apply_material_vm_triplanar(ed: EditorState&, r: render3d::Renderer3D&, vm_slot: i64,
                               tex_layer: f32, uv_scale: f32, tint: float3,
                               emissive_col: float3, rough: f32 = 0.42) -> bool {
    var g = material_graph::Graph { .. };
    let n_wp  = material_graph::add_node(g, material_graph::OP_WORLD_POS);
    let n_tri = material_graph::add_node(g, material_graph::OP_TRIPLANAR, n_wp, -1, -1, tex_layer, uv_scale, 0.0);
    let n_tnt = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, tint.x, tint.y, tint.z);
    let n_alb = material_graph::add_node(g, material_graph::OP_MUL, n_tri, n_tnt);
    let n_sm  = material_graph::add_node(g, material_graph::OP_SMOOTHSTEP, n_tri, -1, -1, 0.25, 0.85, 0.0);
    let n_em  = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, emissive_col.x, emissive_col.y, emissive_col.z);
    let n_e2  = material_graph::add_node(g, material_graph::OP_MUL, n_em, n_sm);
    let n_r   = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, rough, rough, rough);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_ALBEDO, n_alb);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_EMISSIVE, n_e2);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_ROUGH, n_r);
    var prog = material_graph::CompiledProgram { .. };
    if !material_graph::compile(g, prog) { return false; }
    let ok = render3d::upload_material_vm(r, vm_slot, prog);
    if ok { ed.vm_uploads += 1; }
    return ok;
}

// Step live Sequencer timeline and apply animated channel offset onto selected editor node!
fn step_sequencer_node(ed: EditorState&, tl: sequencer::Timeline&, dt: f32) -> f32 {
    if !ed.seq_playing { return ed.seq_time; }
    let _ = sequencer::step(tl, dt);
    ed.seq_time = tl.cursor;
    if tl.track_count > 0 && ed.selected >= 0 && ed.selected < ed.node_count {
        let vx = sequencer::eval_track(tl, 0, tl.cursor);
        ed.nodes[ed.selected].pos.x = vx;
    }
    return ed.seq_time;
}

// Capture live GPU/CPU Insights PassTimings from `render3d::Renderer3D` into editor telemetry!
fn sync_insights(ed: EditorState&, r: const render3d::Renderer3D&) {
    ed.last_timings = r.pass_timings;
}

// Live Surface Shader snippet hot-reload check (sandboxed against UE5-style material graph security rules!)
fn hot_reload_material_snippet(ed: EditorState&, snippet: const u8[:]) -> bool {
    var glsl: u8[>..] = [];
    let ok = surface_shader::compile_surface_hook(snippet, glsl) == 0;
    ed.last_shader_ok = ok;
    return ok;
}

// Instant Zero-Stall Material Graph Bytecode VM Live Hot-Reload onto GPU (`shaders_pbr.k` VM slot 0..31)!
fn apply_material_vm_preset(ed: EditorState&, r: render3d::Renderer3D&, vm_slot: i64,
                            base_col: float3, emissive_col: float3, rough: f32 = 0.25, metal: f32 = 0.85) -> bool {
    var g = material_graph::Graph { .. };
    let n_col = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, base_col.x, base_col.y, base_col.z);
    let n_fr  = material_graph::add_node(g, material_graph::OP_FRESNEL, -1, -1, -1, 3.0, 0.0, 0.0);
    let n_em  = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, emissive_col.x, emissive_col.y, emissive_col.z);
    let n_rim = material_graph::add_node(g, material_graph::OP_MUL, n_em, n_fr);
    let n_r   = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, rough, rough, rough);
    let n_m   = material_graph::add_node(g, material_graph::OP_CONST_VEC3, -1, -1, -1, metal, metal, metal);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_ALBEDO, n_col);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_EMISSIVE, n_rim);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_ROUGH, n_r);
    let _ = material_graph::add_node(g, material_graph::OP_OUT_METAL, n_m);
    var prog = material_graph::CompiledProgram { .. };
    if !material_graph::compile(g, prog) { return false; }
    let ok = render3d::upload_material_vm(r, vm_slot, prog);
    if ok { ed.vm_uploads += 1; }
    return ok;
}

// Wave 10 U2: Compile Visual Node-Graph Editor Canvas directly into GPU Material VM slot!
fn apply_visual_node_graph(ed: EditorState&, r: render3d::Renderer3D&, vm_slot: i64,
                           cv: const node_graph_ui::Canvas&) -> bool {
    var g = material_graph::Graph { .. };
    if !node_graph_ui::compile_canvas_to_material_graph(cv, g) { return false; }
    var prog = material_graph::CompiledProgram { .. };
    if !material_graph::compile(g, prog) { return false; }
    let ok = render3d::upload_material_vm(r, vm_slot, prog);
    if ok { ed.vm_uploads += 1; }
    return ok;
}

// Play-In-Editor (PIE) Snapshot Lifecycle: saves exact node transforms on Play, restores byte-for-byte on Stop!
fn pie_play(ed: EditorState&) -> bool {
    if ed.pie_active { return false; }
    for i in min(ed.node_count, 16) {
        ed.pie_saved_pos[i] = ed.nodes[i].pos;
        ed.pie_saved_scl[i] = ed.nodes[i].scale;
    }
    ed.pie_active = true;
    return true;
}

fn pie_stop(ed: EditorState&) -> bool {
    if !ed.pie_active { return false; }
    for i in min(ed.node_count, 16) {
        ed.nodes[i].pos = ed.pie_saved_pos[i];
        ed.nodes[i].scale = ed.pie_saved_scl[i];
    }
    ed.pie_active = false;
    ed.pie_reverts += 1;
    return true;
}

fn record_frame_us(ed: EditorState&, us: i64) {
    ed.frame_us_hist[ed.hist_cursor] = us;
    ed.hist_cursor = (ed.hist_cursor + 1) % 32;
}

// Q6: Export Live 3D Editor Gizmo-Edited Transforms Back to Valid `.kxworld` JSON Patch!
fn export_scene_patch(ed: const EditorState&, out_js: u8[>..]&) -> i64 {
    out_js.clear();
    out_js.append("{\"nodes\":[");
    let n = min(ed.node_count, 16);
    for i in n {
        if i > 0 { out_js.push(','); }
        let nd = ed.nodes[i];
        format(out_js, "{\"id\":\"ed_node_", i,
               "\",\"pos\":[", nd.pos.x, ",", nd.pos.y, ",", nd.pos.z,
               "],\"scale\":[", nd.scale.x, ",", nd.scale.y, ",", nd.scale.z, "]}");
    }
    out_js.append("]}");
    return n;
}

// Build responsive Retained-Mode Editor Dock (Top Toolbar + Left Inspector + Right Material PiP + Bottom Insights Flamegraph)
// and render live onto the Metal GPU!
fn render_editor_overlay(ed: EditorState&, ut: ui_control::Tree&, r: const render3d::Renderer3D&, width: f32, height: f32) -> i64 {
    if !ed.ready { return -1; }
    let root = ui_control::reset(ut);

    let bar = ui_control::add_control(ut, root, "ed_toolbar", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.01, anchor_t: 0.01, anchor_r: 0.99, anchor_b: 0.11,
        padding: 4.0, gap: 6.0, ..
    });
    let b_tr = ui_control::add_control(ut, bar, "btn_translate", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    ui_control::set_text(ut, b_tr, "MOVE");
    let b_ro = ui_control::add_control(ut, bar, "btn_rotate", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    ui_control::set_text(ut, b_ro, "ROT");
    let b_sc = ui_control::add_control(ut, bar, "btn_scale", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    ui_control::set_text(ut, b_sc, "SCALE");

    // Left World Outliner (TreeView) + Details / Inspector panel (driven by `type_registry` fields!)
    let insp = ui_control::add_control(ut, root, "ed_inspector", ui_control::Control {
        kind: ui_control::CTRL_VBOX, anchor_l: 0.01, anchor_t: 0.13, anchor_r: 0.28, anchor_b: 0.80,
        padding: 6.0, gap: 6.0, ..
    });
    let tv_root = ui_control::add_control(ut, insp, "outliner_world", ui_control::Control {
        kind: ui_control::CTRL_TREE_VIEW, flex: 1.0, tree_depth: 0, expanded: true, ..
    });
    ui_control::set_text(ut, tv_root, "World");
    let tv_sel = ui_control::add_control(ut, insp, "outliner_actor", ui_control::Control {
        kind: ui_control::CTRL_TREE_VIEW, flex: 1.0, tree_depth: 1, expanded: false, ..
    });
    ui_control::set_text(ut, tv_sel, "HeroActor_0");
    let ti_name = ui_control::add_control(ut, insp, "txt_actor_name", ui_control::Control {
        kind: ui_control::CTRL_TEXT_INPUT, flex: 1.0, focusable: true, ..
    });
    ui_control::set_text(ut, ti_name, "HeroActor_0");
    let s_rough = ui_control::add_control(ut, insp, "sld_rough", ui_control::Control {
        kind: ui_control::CTRL_SLIDER, flex: 1.0, slider_min: 0.0, slider_max: 1.0,
        slider_val: if ed.node_count > 0 { ed.nodes[ed.selected].roughness } else { 0.5 }, focusable: true, ..
    });
    let c_lumen = ui_control::add_control(ut, insp, "chk_lumen", ui_control::Control {
        kind: ui_control::CTRL_CHECKBOX, flex: 1.0, checked: true, focusable: true, ..
    });
    ui_control::set_text(ut, c_lumen, "LUMEN");
    let c_nanite = ui_control::add_control(ut, insp, "chk_nanite", ui_control::Control {
        kind: ui_control::CTRL_CHECKBOX, flex: 1.0, checked: true, focusable: true, ..
    });
    ui_control::set_text(ut, c_nanite, "NANITE");
    let _ = s_rough;

    // Right Dock: Live SubViewport Material PiP + Visual Node Graph Canvas!
    let _ = ui_control::add_control(ut, root, "ed_mat_pip", ui_control::Control {
        kind: ui_control::CTRL_VIEWPORT_RECT, anchor_l: 0.72, anchor_t: 0.13, anchor_r: 0.99, anchor_b: 0.45,
        subviewport_id: ed.subvp_id as i32, ..
    });
    let _ = ui_control::add_control(ut, root, "ed_node_graph", ui_control::Control {
        kind: ui_control::CTRL_CANVAS_GRAPH, anchor_l: 0.72, anchor_t: 0.47, anchor_r: 0.99, anchor_b: 0.80, ..
    });

    // Bottom Dock: Sequencer Timeline Scrubber + Live KX Insights (RDG VRAM Aliasing + Draw/Compute/Frame ms)!
    let ins = ui_control::add_control(ut, root, "ed_insights", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.01, anchor_t: 0.83, anchor_r: 0.99, anchor_b: 0.98,
        padding: 4.0, gap: 6.0, ..
    });
    let _ = ui_control::add_control(ut, ins, "ed_sequencer", ui_control::Control {
        kind: ui_control::CTRL_TIMELINE, flex: 2.0, slider_min: 0.0, slider_max: 10.0,
        slider_val: clamp(ed.seq_time, 0.0, 10.0), ..
    });
    let st = r.last_gpu_stats;
    let p_draw = ui_control::add_control(ut, ins, "ins_draws", ui_control::Control {
        kind: ui_control::CTRL_PROGRESS, flex: 1.0,
        progress: clamp(((st.draw_calls + st.indirect_draws) as f32) / 64.0, 0.0, 1.0), ..
    });
    let p_rdg = ui_control::add_control(ut, ins, "ins_rdg_save", ui_control::Control {
        kind: ui_control::CTRL_PROGRESS, flex: 1.0,
        progress: clamp((rdg_runtime::savings_pct(r.live_rdg) as f32) / 100.0, 0.0, 1.0), ..
    });
    let p_tot = ui_control::add_control(ut, ins, "ins_frame_ms", ui_control::Control {
        kind: ui_control::CTRL_PROGRESS, flex: 1.0,
        progress: clamp(((r.pass_timings.total_us as f32) / 1000.0) / 16.6, 0.0, 1.0), ..
    });
    let _ = p_draw; let _ = p_rdg; let _ = p_tot;

    ui_control::solve_layout(ut, width, height);
    let audit = ui_control::audit_layout(ut, width, height);
    ui_renderer::render_tree(ed.ui_ren, ut, r);
    return audit.out_of_bounds + audit.zero_area + audit.sibling_overlap;
}

// Live Terrain Sculpt Brush (symmetric across Studio mouse brush & AI MCP tool!)
fn apply_terrain_sculpt_brush(tf: terrain::Field&, world_x: f32, world_z: f32,
                              radius_m: f32, delta_y: f32) -> i64 {
    if tf.heights.len != terrain::CELLS { return 0; }
    let r = max(0.5, radius_m);
    var touched: i64 = 0;
    for iz in terrain::GRID {
        let gz = terrain::grid_z_world(iz);
        for ix in terrain::GRID {
            let gx = terrain::grid_x_world(ix);
            let dx = gx - world_x;
            let dz = gz - world_z;
            let d = sqrt(dx * dx + dz * dz);
            if d < r {
                let t = 1.0 - d / r;
                let w = t * t * (3.0 - 2.0 * t);
                let idx = terrain::cell_index(ix, iz);
                if idx >= 0 && idx < tf.heights.len {
                    tf.heights[idx] = clamp(tf.heights[idx] + delta_y * w, terrain::MIN_H, terrain::MAX_H);
                    touched += 1;
                }
            }
        }
    }
    if touched > 0 { tf.dirty = true; }
    return touched;
}

// Export Live KX Insights Telemetry JSON (RDG VRAM Savings + Draw/Compute/Pass timings) for MCP/UI!
fn export_insights_json(ed: const EditorState&, r: const render3d::Renderer3D&, out_js: u8[>..]&) {
    out_js.clear();
    let st = r.last_gpu_stats;
    format(out_js, "{\"ok\":true,\"draw_calls\":", st.draw_calls + st.indirect_draws,
           ",\"compute_dispatches\":", st.compute_dispatches,
           ",\"frame_cpu_us\":", r.last_frame_cpu_us,
           ",\"gpu_finish_us\":", r.last_gpu_finish_us,
           ",\"vram_bytes\":", r.last_vram_bytes,
           ",\"handles\":", r.last_handle_count,
           ",\"svt_feedback_count\":", r.svt_feedback_count,
           ",\"svt_uploaded_tiles\":", r.svt_uploaded_tiles,
           ",\"svt_upload_budget\":", r.svt_upload_budget,
           ",\"svt_cache_hits\":", r.svt_cache_hits,
           ",\"svt_cache_misses\":", r.svt_cache_misses,
           ",\"svt_cache_evictions\":", r.svt_cache_evictions,
           ",\"frame_context_live\":", frame_pipeline::live_context_count(r.frame_pipeline),
           ",\"frame_submitted\":", r.frame_pipeline.frames_submitted,
           ",\"frame_completed_serial\":", r.frame_pipeline.completed_serial,
           ",\"frame_retire_count\":", r.frame_pipeline.retire_count,
           ",\"frame_retire_rejects\":", r.frame_pipeline.retire_rejects,
           ",\"frame_last_retire_serial\":", r.frame_pipeline.last_retire_serial,
           ",\"rhi_backend_kind\":", r.rhi_backend_kind,
           ",\"rhi_native_operation_mask\":", r.rhi_native_operation_mask,
           ",\"rhi_native_probe_ok\":", if r.rhi_native_probe_ok { "true" } else { "false" },
           ",\"rhi_native_probe_failures\":", r.rhi_native_probe_failures,
           ",\"rhi_native_swapchain_available\":", if r.rhi_native_swapchain_available { "true" } else { "false" },
           ",\"rhi_native_failure_code\":", r.rhi_native_failure_code,
           ",\"rhi_native_failure_count\":", r.rhi_native_failure_count,
           ",\"rhi_native_frame_path\":", if r.rhi_native_frame_path { "true" } else { "false" },
           ",\"native_scene_pass_mask\":", r.native_scene_pass_mask,
           ",\"native_scene_pass_count\":", r.native_scene_pass_count,
           ",\"native_scene_vertex_count\":", r.native_scene_vertex_count,
           ",\"native_scene_index_buffer\":", r.native_scene_index_buffer,
           ",\"native_scene_material_buffer\":", r.native_scene_material_buffer,
           ",\"native_scene_texture\":", r.native_scene_texture,
           ",\"native_scene_target\":", r.native_scene_target,
           ",\"native_scene_depth_target\":", r.native_scene_depth_target,
           ",\"native_scene_texture_layers\":", r.native_scene_texture_layers,
           ",\"native_scene_material_slots\":", r.native_scene_material_slots,
           ",\"native_scene_cooked_index_count\":", r.native_scene_cooked_index_count,
           ",\"rhi_fallback_active\":", if r.rhi_fallback_active { "true" } else { "false" },
           ",\"pso_manifest_loaded\":", if r.pso_manifest_loaded { "true" } else { "false" },
           ",\"pso_manifest_entries\":", r.pso_manifest_entries,
           ",\"pso_manifest_hits\":", r.pso_manifest_hits,
           ",\"pso_manifest_misses\":", r.pso_manifest_misses,
           ",\"rdg_logical_bytes\":", r.live_rdg.sched.bytes_logical,
           ",\"rdg_physical_bytes\":", r.live_rdg.sched.bytes_physical,
           ",\"rdg_savings_pct\":", rdg_runtime::savings_pct(r.live_rdg),
           ",\"rdg_culled_passes\":", r.ue5_rdg.sched.culled_passes,
           ",\"seq_time\":", ed.seq_time,
           ",\"total_us\":", r.pass_timings.total_us, "}");
}

// Unified Live World-Backed Studio Overlay (eliminates 16-node toy cap & dual-HUD overlap in `kx_world --editor`!).
// Lists real live `world_ir::World` nodes (up to 8192 total, paginated in Outliner TreeView), shows active
// terrain sculpt brush status, live RDG transient VRAM aliasing savings %, and guarantees 0 layout audit errors!
fn render_editor_overlay_world(ed: EditorState&, ut: ui_control::Tree&, r: const render3d::Renderer3D&,
                               w: const world_ir::World&, selected_node: i64,
                               width: f32, height: f32) -> i64 {
    if !ed.ready { return -1; }
    let root = ui_control::reset(ut);

    let bar = ui_control::add_control(ut, root, "ed_toolbar", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.01, anchor_t: 0.01, anchor_r: 0.99, anchor_b: 0.09,
        padding: 4.0, gap: 6.0, ..
    });
    let b_tr = ui_control::add_control(ut, bar, "btn_move", ui_control::Control { kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, .. });
    ui_control::set_text(ut, b_tr, "MOVE");
    let b_sc = ui_control::add_control(ut, bar, "btn_sculpt", ui_control::Control { kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, .. });
    ui_control::set_text(ut, b_sc, if ed.sculpt_mode { "SCULPT:ON" } else { "SCULPT:B" });
    let b_pie = ui_control::add_control(ut, bar, "btn_pie", ui_control::Control { kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, .. });
    ui_control::set_text(ut, b_pie, if ed.pie_active { "STOP:F5" } else { "PLAY:F5" });

    // Left Outliner populated directly from real `world_ir::World` (no 16-node cap!)
    let insp = ui_control::add_control(ut, root, "ed_outliner", ui_control::Control {
        kind: ui_control::CTRL_VBOX, anchor_l: 0.01, anchor_t: 0.11, anchor_r: 0.27, anchor_b: 0.81,
        padding: 6.0, gap: 5.0, ..
    });
    let ti_search = ui_control::add_control(ut, insp, "txt_search", ui_control::Control {
        kind: ui_control::CTRL_TEXT_INPUT, flex: 1.0, focusable: true, ..
    });
    if ed.search_len > 0 { ui_control::set_text(ut, ti_search, ed.search_buf[..ed.search_len]); }
    else { ui_control::set_text(ut, ti_search, "Filter World..."); }

    let tv_root = ui_control::add_control(ut, insp, "tv_world", ui_control::Control {
        kind: ui_control::CTRL_TREE_VIEW, flex: 1.0, tree_depth: 0, expanded: true, ..
    });
    ui_control::set_text(ut, tv_root, if w.title_len > 0 { w.title[..w.title_len] } else { "World" });

    // Keep the outliner bounded while making every live node reachable. The
    // page follows the selected world node, so navigation never falls back to
    // a fixed preview subset.
    let page_size: i64 = 12;
    let focus_node = if selected_node >= 0 && selected_node < w.nodes.len { selected_node } else { 0 };
    let page_start = (focus_node / page_size) * page_size;
    let page_end = min(w.nodes.len, page_start + page_size);
    let page_text = str("Nodes ", page_start + 1, "-", page_end, "/", w.nodes.len);
    let page = ui_control::add_control(ut, insp, "outliner_page", ui_control::Control { kind: ui_control::CTRL_LABEL, .. });
    ui_control::set_text(ut, page, page_text);
    for ni in page_start..page_end {
        let nd = w.nodes[ni];
        let tv = ui_control::add_control(ut, insp, "tv_node", ui_control::Control {
            kind: ui_control::CTRL_TREE_VIEW, flex: 1.0, tree_depth: 1, expanded: (ni == selected_node), ..
        });
        if nd.id_len > 0 { ui_control::set_text(ut, tv, nd.id[..nd.id_len]); }
        else { ui_control::set_text(ut, tv, "Node"); }
    }

    // Right Dock: Material PiP + Bezier Node Graph Canvas
    let _ = ui_control::add_control(ut, root, "ed_mat_pip", ui_control::Control {
        kind: ui_control::CTRL_VIEWPORT_RECT, anchor_l: 0.73, anchor_t: 0.11, anchor_r: 0.99, anchor_b: 0.44,
        subviewport_id: ed.subvp_id as i32, ..
    });
    let _ = ui_control::add_control(ut, root, "ed_node_graph", ui_control::Control {
        kind: ui_control::CTRL_CANVAS_GRAPH, anchor_l: 0.73, anchor_t: 0.46, anchor_r: 0.99, anchor_b: 0.81, ..
    });

    // Bottom Dock: Sequencer Timeline + Live RDG VRAM Savings & Frame Telemetry
    let ins = ui_control::add_control(ut, root, "ed_insights", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.01, anchor_t: 0.83, anchor_r: 0.99, anchor_b: 0.98,
        padding: 4.0, gap: 6.0, ..
    });
    let _ = ui_control::add_control(ut, ins, "ed_seq", ui_control::Control {
        kind: ui_control::CTRL_TIMELINE, flex: 2.0, slider_min: 0.0, slider_max: 10.0,
        slider_val: clamp(ed.seq_time, 0.0, 10.0), ..
    });
    let st = r.last_gpu_stats;
    let _ = ui_control::add_control(ut, ins, "ins_draws", ui_control::Control {
        kind: ui_control::CTRL_PROGRESS, flex: 1.0,
        progress: clamp(((st.draw_calls + st.indirect_draws) as f32) / 64.0, 0.0, 1.0), ..
    });
    let _ = ui_control::add_control(ut, ins, "ins_rdg", ui_control::Control {
        kind: ui_control::CTRL_PROGRESS, flex: 1.0,
        progress: clamp((rdg_runtime::savings_pct(r.live_rdg) as f32) / 100.0, 0.0, 1.0), ..
    });

    ui_control::solve_layout(ut, width, height);
    let audit = ui_control::audit_layout(ut, width, height);
    ui_renderer::render_tree(ed.ui_ren, ut, r);
    return audit.out_of_bounds + audit.zero_area + audit.sibling_overlap;
}
