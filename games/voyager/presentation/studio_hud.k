// Godot-inspired Voyager Live Studio Editor HUD on `gfx.ui` (Nuklear):
// Live SceneTree hierarchy dock, Node3D Transform Inspector, Playbar (ProcessMode pause,
// Tweens, NavMesh bake, CharacterBody3D Walk mode), AOV switcher, and Performance Monitor.
namespace studio_hud;

import std;
import vec;
import math;
import gfx;
import ui;
import engine.domain.world_ir;
import engine.domain.scene_tree;
import engine.domain.tween;
import engine.domain.nav3d;
import engine.domain.undo_redo;
import engine.application.render3d;
import engine.interfaces.world_runtime;

struct Actions {
    reload_world:     bool = false,
    capture_probe:    bool = false,
    bake_navmesh:     bool = false,
    save_snap:        bool = false,
    export_world:     bool = false,
    transform_edited: bool = false,
    undo_requested:   bool = false,
    redo_requested:   bool = false,
    camera_selected:  i64  = -1,
    toggle_walk:      bool = false,
}

root struct State {
    ctx:              ui::Context = ui::Context { 0 },
    panel_open:       bool        = true,
    selected_node:    i64         = -1,
    tree_page:        i64         = 0,
    status_msg:       u8[>..]     = [],
    status_timer:     f32         = 0.0,
}

fn init(h: State&) {
    if h.ctx.id != 0 { shutdown(h); }
    h.ctx = ui::create(14.5, gfx::display_scale());
}

fn shutdown(h: State&) {
    if h.ctx.id != 0 {
        ui::destroy(h.ctx);
        h.ctx = ui::Context { 0 };
    }
}

fn live_handles(h: const State&) -> i64 {
    return if h.ctx.id != 0 { 1 } else { 0 };
}

fn wants_input(h: const State&) -> bool {
    if h.ctx.id == 0 { return false; }
    return ui::wants_mouse(h.ctx) || ui::wants_keyboard(h.ctx);
}

fn toast(h: State&, msg: const u8[:]) {
    h.status_msg.clear();
    h.status_msg.append(msg);
    h.status_timer = 3.5;
}

fn pm_label(pm: i32) -> const u8[:] {
    if pm == scene_tree::PROCESS_PAUSABLE    { return "pausable"; }
    if pm == scene_tree::PROCESS_WHEN_PAUSED { return "when_paused"; }
    if pm == scene_tree::PROCESS_ALWAYS      { return "always"; }
    if pm == scene_tree::PROCESS_DISABLED    { return "disabled"; }
    return "inherit";
}

fn sanitize_ascii(src: const u8[:], max_len: i64, out: u8[>..]&) {
    out.clear();
    var i: i64 = 0;
    while i < src.len && out.len < max_len {
        let c = src[i];
        if c >= 32 && c < 127 {
            out.push(c);
            i += 1;
        } else if c == 0xE2 && i + 2 < src.len {
            // Convert UTF-8 em-dash / en-dash cleanly to ASCII hyphen
            out.push('-');
            i += 3;
        } else {
            i += 1;
        }
    }
}

fn draw(h: State&, world: world_ir::World&, rt: const world_runtime::Runtime&,
        tree: scene_tree::Tree&, runner: const tween::Runner&,
        nav: const nav3d::NavMap&, agents: const nav3d::AgentPool&,
        hist: const undo_redo::History&,
        gfx3d: const render3d::Renderer3D&, fps: f32, active_cam: i64,
        free_cam: bool&, walk_mode: bool&, phys_play: bool&, anim_play: bool&,
        debug_mode: i32&, dt: f32) -> Actions {
    var act = Actions { .. };
    if h.ctx.id == 0 { return act; }
    if h.status_timer > 0.0 { h.status_timer = max(0.0, h.status_timer - dt); }

    let scale = gfx::display_scale();
    let _ = ui::set_scale(h.ctx, scale);
    ui::input_from_gfx(h.ctx);

    let sz = gfx::screen_size();
    let win_w = sz.x / max(1.0, scale);
    let win_h = sz.y / max(1.0, scale);

    // 1. Top Godot-Style Playbar + Live Frustum/CSM/GPU Performance Monitor (2 clean rows -> zero label truncation!)
    let top_w = min(win_w - 20.0, 900.0);
    let top_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BORDER;
    if ui::begin(h.ctx, "KX_Voyager_Playbar", ui::rect((win_w - top_w) * 0.5, 6.0, top_w, 86.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        var clean_title: u8[>..] = [];
        if world.title_len > 0 { sanitize_ascii(world.title[..world.title_len], 22, clean_title); }
        else { clean_title.append("Untitled"); }
        ui::label(h.ctx, str("KX VOYAGER 7.0 | ", clean_title, " | ", round(fps) as i64, " FPS | Vis ",
                             gfx3d.last_drawn, " (cull ", gfx3d.last_culled, " sh ", gfx3d.last_shadow_culled,
                             ") | GPU ", render3d::live_handles(gfx3d)), ui::TEXT_CENTERED);
        ui::layout_row_dynamic(h.ctx, 22.0, 6);
        if ui::button_label(h.ctx, if tree.paused { "Resume" } else { "Pause" }) { tree.paused = !tree.paused; }
        if ui::button_label(h.ctx, if anim_play { "Anim ON" } else { "Anim OFF" }) { anim_play = !anim_play; }
        if ui::button_label(h.ctx, if phys_play { "Phys ON" } else { "Phys OFF" }) { phys_play = !phys_play; }
        if ui::button_label(h.ctx, if free_cam { "Fly*" } else { "Fly[F]" }) { free_cam = !free_cam; if free_cam { walk_mode = false; } }
        if ui::button_label(h.ctx, if walk_mode { "Walk*" } else { "Walk[C]" }) { act.toggle_walk = true; }
        if ui::button_label(h.ctx, if nav.baked { "Rebake Nav" } else { "Bake Nav" }) { act.bake_navmesh = true; }
        ui::layout_row_dynamic(h.ctx, 22.0, 5);
        if ui::button_label(h.ctx, str("Undo (", undo_redo::undo_depth(hist), ")")) { act.undo_requested = true; }
        if ui::button_label(h.ctx, str("Redo (", undo_redo::redo_depth(hist), ")")) { act.redo_requested = true; }
        if ui::button_label(h.ctx, "Probe [G]") { act.capture_probe = true; }
        if ui::button_label(h.ctx, "Reload [R]") { act.reload_world = true; }
        if ui::button_label(h.ctx, "Export") { act.export_world = true; }
    }
    ui::end(h.ctx);

    if h.panel_open {
        // 2. Left Dock: Live SceneTree Hierarchy + Cameras + AOV Switcher
        let lw: f32 = 250.0;
        let lh = clamp(win_h - 110.0, 320.0, 720.0);
        let dflags = ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE;
        if ui::begin(h.ctx, "Scene Tree [Tab]", ui::rect(8.0, 98.0, lw, lh), dflags) {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, str("Nodes: ", tree.live_count, "  Areas: ", tree.areas.len,
                                 if tree.paused { "  [PAUSED]" } else { "" }), ui::TEXT_LEFT);

            // Collect live non-root scene tree slots for crisp pagination
            var live_slots: i64[>..] = [];
            for i in 1..tree.nodes.len {
                if tree.nodes[i].alive { live_slots.push(i); }
            }
            let per_page: i64 = 12;
            let pages = max(1, (live_slots.len + per_page - 1) / per_page);
            h.tree_page = clamp(h.tree_page, 0, pages - 1);
            let s0 = h.tree_page * per_page;
            let s1 = min(live_slots.len, s0 + per_page);
            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            for k in s0..s1 {
                let slot = live_slots[k];
                let tn = tree.nodes[slot];
                var row: u8[>..] = [];
                let ind = clamp(tn.depth - 1, 0, 4);
                for _d in ind { row.append("  "); }
                if ind > 0 { row.append("|- "); }
                row.append(tn.name[..tn.name_len]);
                if tn.group_count > 0 { format(row, " [G", tn.group_count, "]"); }
                let sel = h.selected_node >= 0 && h.selected_node == tn.world_node_idx;
                if ui::option_label(h.ctx, row, sel) {
                    h.selected_node = tn.world_node_idx;
                }
            }
            if pages > 1 {
                ui::layout_row_dynamic(h.ctx, 22.0, 3);
                if ui::button_label(h.ctx, "< Prev") && h.tree_page > 0 { h.tree_page -= 1; }
                ui::label(h.ctx, str(h.tree_page + 1, "/", pages), ui::TEXT_CENTERED);
                if ui::button_label(h.ctx, "Next >") && h.tree_page + 1 < pages { h.tree_page += 1; }
            }

            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, "--- Cameras [1-4] ---", ui::TEXT_CENTERED);
            let ccnt = min(world.cameras.len, 4);
            if ccnt > 0 {
                ui::layout_row_dynamic(h.ctx, 22.0, ccnt as i32);
                for ci in ccnt {
                    let c = world.cameras[ci];
                    let cn = if c.name_len > 0 { c.name[..min(c.name_len, 8)] } else { "cam" };
                    if ui::option_label(h.ctx, cn, !free_cam && !walk_mode && active_cam == ci) {
                        act.camera_selected = ci;
                    }
                }
            }

            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, "--- AOV Buffers [F1-F8] ---", ui::TEXT_CENTERED);
            ui::layout_row_dynamic(h.ctx, 20.0, 4);
            if ui::option_label(h.ctx, "PBR", debug_mode == render3d::DEBUG_PBR) { debug_mode = render3d::DEBUG_PBR; }
            if ui::option_label(h.ctx, "Alb", debug_mode == render3d::DEBUG_ALBEDO) { debug_mode = render3d::DEBUG_ALBEDO; }
            if ui::option_label(h.ctx, "Nrm", debug_mode == render3d::DEBUG_NORMAL) { debug_mode = render3d::DEBUG_NORMAL; }
            if ui::option_label(h.ctx, "CSM", debug_mode == render3d::DEBUG_SHADOW) { debug_mode = render3d::DEBUG_SHADOW; }
            ui::layout_row_dynamic(h.ctx, 20.0, 4);
            if ui::option_label(h.ctx, "AO",  debug_mode == render3d::DEBUG_SSAO) { debug_mode = render3d::DEBUG_SSAO; }
            if ui::option_label(h.ctx, "GI",  debug_mode == render3d::DEBUG_GI) { debug_mode = render3d::DEBUG_GI; }
            if ui::option_label(h.ctx, "SSR", debug_mode == render3d::DEBUG_SSR) { debug_mode = render3d::DEBUG_SSR; }
            if ui::option_label(h.ctx, "Vol", debug_mode == render3d::DEBUG_VOLUMETRIC) { debug_mode = render3d::DEBUG_VOLUMETRIC; }
        }
        ui::end(h.ctx);

        // 3. Right Dock: Godot Subsystems Status + Node3D Transform Inspector (all visible above fold!)
        let rw: f32 = 264.0;
        let rh = clamp(win_h - 110.0, 320.0, 720.0);
        if ui::begin(h.ctx, "Inspector", ui::rect(win_w - rw - 8.0, 98.0, rw, rh), dflags) {
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label(h.ctx, "--- Godot Subsystems ---", ui::TEXT_CENTERED);
            let nav_lbl: u8[>..] = if nav.baked { str(nav.walk_cnt, "c L", nav.num_layers, " Lk", nav.links.len) } else { "unbaked" };
            ui::label(h.ctx, str("NavMesh: ", nav_lbl), ui::TEXT_LEFT);
            ui::label(h.ctx, str("Tweens: ", runner.items.len, "  RVO: ", agents.items.len, "  Obs: ", nav.obstacles.len), ui::TEXT_LEFT);
            ui::label(h.ctx, str("Draws: ", gfx3d.last_draw_calls, "  Lights: ", rt.lights.len, "  Sig: ", tree.sig_queue.len), ui::TEXT_LEFT);

            if h.selected_node >= 0 && h.selected_node < world.nodes.len {
                let ni = h.selected_node;
                let nd = world.nodes[ni];
                ui::layout_row_dynamic(h.ctx, 16.0, 1);
                ui::label(h.ctx, str("--- Node: ", nd.id[..nd.id_len], " ---"), ui::TEXT_CENTERED);
                ui::label(h.ctx, str("Mesh: ", nd.mesh[..min(nd.mesh_len, 14)], "  PM: ", pm_label(nd.process_mode)), ui::TEXT_LEFT);

                let px0 = world.nodes[ni].pos.x;
                let py0 = world.nodes[ni].pos.y;
                let pz0 = world.nodes[ni].pos.z;
                let ry0 = world.nodes[ni].rot_deg.y;
                let sc0 = world.nodes[ni].scale.x;

                ui::layout_row_dynamic(h.ctx, 16.0, 2);
                ui::label(h.ctx, str("X:", round(world.nodes[ni].pos.x * 100.0) as i64, "cm"), ui::TEXT_LEFT);
                let _ = ui::slider_float(h.ctx, -35.0, world.nodes[ni].pos.x, 35.0, 0.05);
                ui::label(h.ctx, str("Y:", round(world.nodes[ni].pos.y * 100.0) as i64, "cm"), ui::TEXT_LEFT);
                let _ = ui::slider_float(h.ctx, -5.0, world.nodes[ni].pos.y, 20.0, 0.05);
                ui::label(h.ctx, str("Z:", round(world.nodes[ni].pos.z * 100.0) as i64, "cm"), ui::TEXT_LEFT);
                let _ = ui::slider_float(h.ctx, -35.0, world.nodes[ni].pos.z, 35.0, 0.05);
                ui::label(h.ctx, str("Yaw:", round(world.nodes[ni].rot_deg.y) as i64, "d"), ui::TEXT_LEFT);
                let _ = ui::slider_float(h.ctx, -180.0, world.nodes[ni].rot_deg.y, 180.0, 1.0);
                var uni_sc = world.nodes[ni].scale.x;
                ui::label(h.ctx, str("Scl:", round(uni_sc * 100.0) as i64, "%"), ui::TEXT_LEFT);
                let _ = ui::slider_float(h.ctx, 0.1, uni_sc, 4.0, 0.05);
                if abs(uni_sc - sc0) > 0.0005 {
                    let ratio = uni_sc / max(0.01, sc0);
                    world.nodes[ni].scale = world.nodes[ni].scale * float3 { ratio, ratio, ratio };
                }
                if abs(world.nodes[ni].pos.x - px0) > 0.0005 || abs(world.nodes[ni].pos.y - py0) > 0.0005 ||
                   abs(world.nodes[ni].pos.z - pz0) > 0.0005 || abs(world.nodes[ni].rot_deg.y - ry0) > 0.005 ||
                   abs(uni_sc - sc0) > 0.0005 {
                    act.transform_edited = true;
                }
            } else {
                ui::layout_row_dynamic(h.ctx, 18.0, 1);
                ui::label(h.ctx, "Click a node in viewport/tree", ui::TEXT_CENTERED);
            }
            ui::layout_row_dynamic(h.ctx, 22.0, 1);
            if ui::button_label(h.ctx, "Screenshot [F9]") { act.save_snap = true; }
        }
        ui::end(h.ctx);
    }

    if h.status_timer > 0.0 && h.status_msg.len > 0 {
        let bw: f32 = 520.0;
        let bflags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT | ui::WINDOW_BORDER;
        if ui::begin(h.ctx, "KX_Voyager_Toast", ui::rect((win_w - bw) * 0.5, win_h - 36.0, bw, 28.0), bflags) {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, h.status_msg, ui::TEXT_CENTERED);
        }
        ui::end(h.ctx);
    }

    ui::render(h.ctx);
    return act;
}
