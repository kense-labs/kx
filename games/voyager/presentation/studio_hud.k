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

fn apply_studio_theme(ctx: ui::Context) {
    var s = ui::style(ctx);
    let bg_panel   = ui::rgba(13, 17, 25, 214);
    let bg_header  = ui::rgba(20, 26, 38, 236);
    let bg_hdr_act = ui::rgba(24, 34, 52, 242);
    let bg_widget  = ui::rgba(24, 32, 46, 228);
    let bg_hover   = ui::rgba(38, 52, 74, 240);
    let accent     = ui::rgba(56, 189, 248, 255);
    let accent_dim = ui::rgba(14, 116, 144, 220);
    let border_col = ui::rgba(72, 92, 122, 175);
    let text_pri   = ui::rgba(226, 232, 240, 255);
    let text_mut   = ui::rgba(164, 180, 202, 255);

    s.text.color = text_pri;

    s.window.fixed_background = ui::style_item_color(bg_panel);
    s.window.background = bg_panel;
    s.window.border_color = border_col;
    s.window.border = 1.0;
    s.window.rounding = 7.0;
    s.window.padding = float2 { 9.0, 7.0 };
    s.window.spacing = float2 { 5.0, 4.0 };
    s.window.scrollbar_size = float2 { 8.0, 8.0 };
    s.window.header.normal = ui::style_item_color(bg_header);
    s.window.header.hover  = ui::style_item_color(bg_hdr_act);
    s.window.header.active = ui::style_item_color(bg_hdr_act);
    s.window.header.label_normal = text_pri;
    s.window.header.label_hover  = accent;
    s.window.header.label_active = accent;
    s.window.header.padding = float2 { 6.0, 5.0 };
    s.window.header.label_padding = float2 { 4.0, 2.0 };

    s.button.normal = ui::style_item_color(bg_widget);
    s.button.hover  = ui::style_item_color(bg_hover);
    s.button.active = ui::style_item_color(accent_dim);
    s.button.border_color = border_col;
    s.button.border = 1.0;
    s.button.rounding = 5.0;
    s.button.text_normal = text_pri;
    s.button.text_hover  = ui::rgba(255, 255, 255, 255);
    s.button.text_active = ui::rgba(255, 255, 255, 255);
    s.button.padding = float2 { 4.0, 2.0 };

    s.selectable.normal          = ui::style_item_color(ui::rgba(24, 32, 46, 210));
    s.selectable.hover           = ui::style_item_color(bg_hover);
    s.selectable.pressed         = ui::style_item_color(accent_dim);
    s.selectable.normal_active   = ui::style_item_color(accent_dim);
    s.selectable.hover_active    = ui::style_item_color(ui::rgba(18, 138, 172, 235));
    s.selectable.pressed_active  = ui::style_item_color(accent);
    s.selectable.text_normal         = text_mut;
    s.selectable.text_hover          = ui::rgba(255, 255, 255, 255);
    s.selectable.text_pressed        = ui::rgba(255, 255, 255, 255);
    s.selectable.text_normal_active  = ui::rgba(255, 255, 255, 255);
    s.selectable.text_hover_active   = ui::rgba(255, 255, 255, 255);
    s.selectable.text_pressed_active = ui::rgba(255, 255, 255, 255);
    s.selectable.rounding = 4.0;
    s.selectable.padding = float2 { 5.0, 2.0 };

    s.property.normal = ui::style_item_color(bg_widget);
    s.property.hover  = ui::style_item_color(bg_hover);
    s.property.active = ui::style_item_color(ui::rgba(26, 42, 66, 242));
    s.property.border_color = border_col;
    s.property.border = 1.0;
    s.property.rounding = 4.0;
    s.property.label_normal = text_pri;
    s.property.label_hover  = ui::rgba(255, 255, 255, 255);
    s.property.label_active = accent;
    s.property.padding = float2 { 4.0, 2.0 };
    s.property.inc_button.normal = ui::style_item_color(bg_widget);
    s.property.inc_button.hover  = ui::style_item_color(bg_hover);
    s.property.inc_button.active = ui::style_item_color(accent_dim);
    s.property.inc_button.border = 0.0;
    s.property.inc_button.text_normal = accent;
    s.property.dec_button = s.property.inc_button;

    s.tab.background = ui::style_item_color(ui::rgba(22, 30, 44, 215));
    s.tab.border_color = ui::rgba(56, 74, 102, 150);
    s.tab.text = ui::rgba(148, 212, 255, 255);
    s.tab.border = 1.0;
    s.tab.rounding = 4.0;
    s.tab.padding = float2 { 5.0, 3.0 };
    s.tab.spacing = float2 { 4.0, 4.0 };
    s.tab.tab_minimize_button.normal = ui::style_item_hide();
    s.tab.tab_minimize_button.hover  = ui::style_item_hide();
    s.tab.tab_minimize_button.active = ui::style_item_hide();
    s.tab.tab_minimize_button.text_normal = accent;
    s.tab.tab_maximize_button = s.tab.tab_minimize_button;

    s.scrollv.normal = ui::style_item_color(ui::rgba(14, 19, 28, 160));
    s.scrollv.cursor_normal = ui::style_item_color(ui::rgba(71, 85, 105, 195));
    s.scrollv.cursor_hover  = ui::style_item_color(accent);
    s.scrollv.cursor_active = ui::style_item_color(accent);
    s.scrollv.rounding = 4.0;
    s.scrollv.rounding_cursor = 4.0;
    s.scrollv.border = 0.0;

    ui::set_style(ctx, s);
}

fn init(h: State&) {
    if h.ctx.id != 0 { shutdown(h); }
    let scale = gfx::display_scale();
    var c = ui::create_from_file("/System/Library/Fonts/Supplemental/Arial.ttf", 14.0);
    if c.id == 0 {
        c = ui::create(14.5, scale);
    } else {
        let _ = ui::set_scale(c, scale);
    }
    if c.id != 0 { apply_studio_theme(c); }
    h.ctx = c;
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

    let c_cyan  = ui::rgba(56, 189, 248, 255);
    let c_muted = ui::rgba(148, 163, 184, 255);
    let c_good  = ui::rgba(52, 211, 153, 255);
    let c_warn  = ui::rgba(245, 158, 11, 255);

    // 1. Sleek Top Cinema Studio Transport & Performance Bar (zero title truncation!)
    let top_w = min(win_w - 20.0, 980.0);
    let top_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BORDER;
    if ui::begin(h.ctx, "KX_Voyager_Playbar", ui::rect((win_w - top_w) * 0.5, 8.0, top_w, 66.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        var clean_title: u8[>..] = [];
        if world.title_len > 0 {
            sanitize_ascii(world.title[..world.title_len], 44, clean_title);
            // Keep concise primary world name before any subtitle dash so title never truncates mid-word!
            for ti in clean_title.len {
                if ti >= 4 && clean_title[ti] == '-' && clean_title[ti - 1] == ' ' {
                    clean_title.resize(ti - 1);
                    break;
                }
            }
        } else {
            clean_title.append("Untitled World");
        }
        ui::label_colored(h.ctx, str("KX VOYAGER 7.0   |   ", clean_title, "   |   ", round(fps) as i64,
                                     " FPS   |   Vis ", gfx3d.last_drawn, " (cull ", gfx3d.last_culled,
                                     " / sh ", gfx3d.last_shadow_culled, ")   |   GPU ", render3d::live_handles(gfx3d)),
                          ui::TEXT_CENTERED, c_cyan);
        ui::layout_row_dynamic(h.ctx, 22.0, 10);
        if ui::select_label(h.ctx, if tree.paused { "Play" } else { "Pause" }, ui::TEXT_CENTERED, tree.paused) != tree.paused { tree.paused = !tree.paused; }
        if ui::select_label(h.ctx, "Anim", ui::TEXT_CENTERED, anim_play) != anim_play { anim_play = !anim_play; }
        if ui::select_label(h.ctx, "Phys", ui::TEXT_CENTERED, phys_play) != phys_play { phys_play = !phys_play; }
        if ui::select_label(h.ctx, "Fly [F]", ui::TEXT_CENTERED, free_cam) != free_cam { free_cam = !free_cam; if free_cam { walk_mode = false; } }
        if ui::select_label(h.ctx, "Walk [C]", ui::TEXT_CENTERED, walk_mode) != walk_mode { act.toggle_walk = true; }
        if ui::button_label(h.ctx, if nav.baked { "Rebake" } else { "Bake Nav" }) { act.bake_navmesh = true; }
        if ui::button_label(h.ctx, str("Undo(", undo_redo::undo_depth(hist), ")")) { act.undo_requested = true; }
        if ui::button_label(h.ctx, str("Redo(", undo_redo::redo_depth(hist), ")")) { act.redo_requested = true; }
        if ui::button_label(h.ctx, "Probe [G]") { act.capture_probe = true; }
        if ui::button_label(h.ctx, "Reload") { act.reload_world = true; }
    }
    ui::end(h.ctx);

    if h.panel_open {
        // 2. Slim Left Dock (228px): Scene Tree Hierarchy + Cameras + AOV Switcher
        let lw: f32 = 228.0;
        let lh = clamp(win_h - 130.0, 320.0, 620.0);
        let dflags = ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE;
        if ui::begin(h.ctx, "Scene Tree [Tab]", ui::rect(10.0, 82.0, lw, lh), dflags) {
            ui::layout_row_dynamic(h.ctx, 16.0, 2);
            ui::label_colored(h.ctx, str("Nodes: ", tree.live_count), ui::TEXT_LEFT, c_muted);
            let st_lbl: u8[>..] = if tree.paused { str("PAUSED") } else { str("Areas: ", tree.areas.len) };
            ui::label_colored(h.ctx, st_lbl, ui::TEXT_RIGHT, if tree.paused { c_warn } else { c_muted });

            var live_slots: i64[>..] = [];
            for i in 1..tree.nodes.len {
                if tree.nodes[i].alive { live_slots.push(i); }
            }
            let per_page: i64 = 10;
            let pages = max(1, (live_slots.len + per_page - 1) / per_page);
            h.tree_page = clamp(h.tree_page, 0, pages - 1);
            let s0 = h.tree_page * per_page;
            let s1 = min(live_slots.len, s0 + per_page);
            ui::layout_row_dynamic(h.ctx, 19.0, 1);
            for k in s0..s1 {
                let slot = live_slots[k];
                let tn = tree.nodes[slot];
                var row: u8[>..] = [];
                let ind = clamp(tn.depth - 1, 0, 4);
                for _d in ind { row.append("   "); }
                if ind > 0 { row.append("> "); }
                row.append(tn.name[..min(tn.name_len, 18)]);
                if tn.group_count > 0 { format(row, " [G", tn.group_count, "]"); }
                let sel = h.selected_node >= 0 && h.selected_node == tn.world_node_idx;
                if ui::select_label(h.ctx, row, ui::TEXT_LEFT, sel) && !sel {
                    h.selected_node = tn.world_node_idx;
                }
            }
            if pages > 1 {
                ui::layout_row_dynamic(h.ctx, 20.0, 3);
                if ui::button_label(h.ctx, "< Prev") && h.tree_page > 0 { h.tree_page -= 1; }
                ui::label_colored(h.ctx, str(h.tree_page + 1, " / ", pages), ui::TEXT_CENTERED, c_muted);
                if ui::button_label(h.ctx, "Next >") && h.tree_page + 1 < pages { h.tree_page += 1; }
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "Cameras [1-4]", ui::MAXIMIZED) {
                let ccnt = min(world.cameras.len, 4);
                if ccnt > 0 {
                    ui::layout_row_dynamic(h.ctx, 20.0, ccnt as i32);
                    for ci in ccnt {
                        let c = world.cameras[ci];
                        let cn = if c.name_len > 0 { c.name[..min(c.name_len, 14)] } else { "cam" };
                        let is_act = !free_cam && !walk_mode && active_cam == ci;
                        if ui::select_label(h.ctx, cn, ui::TEXT_CENTERED, is_act) && !is_act {
                            act.camera_selected = ci;
                        }
                    }
                }
                ui::tree_pop(h.ctx);
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "AOV Buffers [F1-F8]", ui::MAXIMIZED) {
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "PBR", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_PBR) { debug_mode = render3d::DEBUG_PBR; }
                if ui::select_label(h.ctx, "Alb", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_ALBEDO) { debug_mode = render3d::DEBUG_ALBEDO; }
                if ui::select_label(h.ctx, "Nrm", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_NORMAL) { debug_mode = render3d::DEBUG_NORMAL; }
                if ui::select_label(h.ctx, "CSM", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_SHADOW) { debug_mode = render3d::DEBUG_SHADOW; }
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "AO",  ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_SSAO) { debug_mode = render3d::DEBUG_SSAO; }
                if ui::select_label(h.ctx, "GI",  ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_GI) { debug_mode = render3d::DEBUG_GI; }
                if ui::select_label(h.ctx, "SSR", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_SSR) { debug_mode = render3d::DEBUG_SSR; }
                if ui::select_label(h.ctx, "Vol", ui::TEXT_CENTERED, debug_mode == render3d::DEBUG_VOLUMETRIC) { debug_mode = render3d::DEBUG_VOLUMETRIC; }
                ui::tree_pop(h.ctx);
            }
        }
        ui::end(h.ctx);

        // 3. Slim Right Dock (244px): Engine Subsystems + Node3D Transform Scrubbers
        let rw: f32 = 244.0;
        let rh = clamp(win_h - 130.0, 320.0, 620.0);
        if ui::begin(h.ctx, "Inspector", ui::rect(win_w - rw - 10.0, 82.0, rw, rh), dflags) {
            if ui::tree_push(h.ctx, ui::TREE_TAB, "KX Subsystems", ui::MAXIMIZED) {
                ui::layout_row_dynamic(h.ctx, 16.0, 2);
                let nav_lbl: u8[>..] = if nav.baked { str(nav.walk_cnt, " cells") } else { "unbaked" };
                ui::label_colored(h.ctx, "NavMesh", ui::TEXT_LEFT, c_muted);
                ui::label_colored(h.ctx, nav_lbl, ui::TEXT_RIGHT, if nav.baked { c_good } else { c_warn });
                ui::label_colored(h.ctx, "Tweens / RVO", ui::TEXT_LEFT, c_muted);
                ui::label(h.ctx, str(runner.items.len, " / ", agents.items.len), ui::TEXT_RIGHT);
                ui::label_colored(h.ctx, "Draws / Lights", ui::TEXT_LEFT, c_muted);
                ui::label(h.ctx, str(gfx3d.last_draw_calls, " / ", rt.lights.len), ui::TEXT_RIGHT);
                ui::label_colored(h.ctx, "Signals / Obs", ui::TEXT_LEFT, c_muted);
                ui::label(h.ctx, str(tree.sig_queue.len, " / ", nav.obstacles.len), ui::TEXT_RIGHT);
                ui::tree_pop(h.ctx);
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "Transform (Node3D)", ui::MAXIMIZED) {
                if h.selected_node >= 0 && h.selected_node < world.nodes.len {
                    let ni = h.selected_node;
                    let nd = world.nodes[ni];
                    ui::layout_row_dynamic(h.ctx, 17.0, 1);
                    ui::label_colored(h.ctx, str("Node: ", nd.id[..nd.id_len]), ui::TEXT_LEFT, c_cyan);
                    ui::layout_row_dynamic(h.ctx, 16.0, 2);
                    ui::label_colored(h.ctx, nd.mesh[..min(nd.mesh_len, 14)], ui::TEXT_LEFT, c_muted);
                    ui::label_colored(h.ctx, pm_label(nd.process_mode), ui::TEXT_RIGHT, c_muted);

                    let px0 = world.nodes[ni].pos.x;
                    let py0 = world.nodes[ni].pos.y;
                    let pz0 = world.nodes[ni].pos.z;
                    let ry0 = world.nodes[ni].rot_deg.y;
                    let sc0 = world.nodes[ni].scale.x;

                    ui::layout_row_dynamic(h.ctx, 21.0, 1);
                    let _ = ui::property_float(h.ctx, "Pos X:", -35.0, world.nodes[ni].pos.x, 35.0, 0.05, 0.02);
                    let _ = ui::property_float(h.ctx, "Pos Y:", -5.0,  world.nodes[ni].pos.y, 20.0, 0.05, 0.02);
                    let _ = ui::property_float(h.ctx, "Pos Z:", -35.0, world.nodes[ni].pos.z, 35.0, 0.05, 0.02);
                    let _ = ui::property_float(h.ctx, "Yaw deg:", -180.0, world.nodes[ni].rot_deg.y, 180.0, 1.0, 0.5);
                    var uni_sc = world.nodes[ni].scale.x;
                    let _ = ui::property_float(h.ctx, "Scale:", 0.1, uni_sc, 4.0, 0.05, 0.01);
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
                    ui::layout_row_dynamic(h.ctx, 20.0, 1);
                    ui::label_colored(h.ctx, "Select a node in tree or viewport", ui::TEXT_CENTERED, c_muted);
                }
                ui::tree_pop(h.ctx);
            }

            ui::layout_row_dynamic(h.ctx, 24.0, 2);
            if ui::button_label(h.ctx, "Export IR") { act.export_world = true; }
            if ui::button_label(h.ctx, "Snap [F9]") { act.save_snap = true; }
        }
        ui::end(h.ctx);
    }

    if h.status_timer > 0.0 && h.status_msg.len > 0 {
        let bw = min(win_w - 510.0, 500.0);
        let bflags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT | ui::WINDOW_BORDER;
        if ui::begin(h.ctx, "KX_Voyager_Toast", ui::rect((win_w - bw) * 0.5, win_h - 36.0, bw, 28.0), bflags) {
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label_colored(h.ctx, h.status_msg, ui::TEXT_CENTERED, c_cyan);
        }
        ui::end(h.ctx);
    }

    ui::render(h.ctx);
    return act;
}
