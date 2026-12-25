// Frostbite-style live telemetry, tuning inspector, FrostEd-lite scene editor,
// tactical crosshair, and one-click F9 feedback exporter on `gfx.ui` (Nuklear).
namespace hud;

import std;
import vec;
import math;
import os;
import gfx;
import ui;
import engine.domain.destruction;
import engine.domain.gltf;
import engine.application.render3d;
import games.breach.domain.scenarios;
import games.breach.interfaces.scene_assets;
import games.breach.interfaces.scene_visual;

let MODE_FLY:     i64 = 0;
let MODE_WALK:    i64 = 1;
let MODE_VEHICLE: i64 = 2;

struct Telemetry {
    fps:           f32  = 60.0,
    frame_ms:      f32  = 16.6,
    phys_ms:       f32  = 0.0,
    workers:       i64  = 4,
    total_bodies:  i64  = 0,
    awake_bodies:  i64  = 0,
    intact_welds:  i64  = 0,
    total_welds:   i64  = 0,
    craters:       i64  = 0,
    particles:     i64  = 0,
    c4_armed:      i64  = 0,
    hdr_db:        f32  = 52.0,
    integrity_pct: i64  = 100,
    aim_hit:       bool = false,
    aim_uid:       i64  = 0,
    visual_count:  i64  = 0,
    aim_bound:     bool = false,
    aim_dist:      f32  = 0.0,
    aim_hp_pct:    i64  = 100,
    cam_yaw:       f32  = 0.0,
    recoil:        f32  = 0.0,
    net_connected: bool = false,
    net_udp:       bool = false,
    net_ready:     bool = false,
    net_seat:      i64  = 0,
    net_epoch:     i64  = 0,
    net_seq:       i64  = 0,
    net_digest:    u64  = 0,
    draw_calls:    i64  = 0,
    active_lights: i64  = 0,
    decals:        i64  = 0,
    stream_cells:  i64  = 0,
    resident_props: i64 = 0,
    submitted_props: i64 = 0,
    render_ms:     f32  = 0.0,
    frame_p95_ms:  f32  = 16.6,
    drawn_inst:    i64  = 0,
    culled_inst:   i64  = 0,
    undo_depth:    i64  = 0,
    redo_depth:    i64  = 0,
    master_vu_pct: i64  = 0,
    sfx_vu_pct:    i64  = 0,
    amb_vu_pct:    i64  = 0,
    reverb_pct:    i64  = 0,
}

struct Actions {
    switch_scenario:  i64  = -1,
    reset_requested:  bool = false,
    detonate_c4:      bool = false,
    export_feedback:  bool = false,
    save_scene:       bool = false,
    load_scene:       bool = false,
    bind_visual:      bool = false,
    inspect_visual:   bool = false,
    remove_visual:    bool = false,
    undo_requested:   bool = false,
    redo_requested:   bool = false,
    reload_materials: bool = false,
}

root struct State {
    ctx:            ui::Context = ui::Context { 0 },
    panel_open:     bool        = true,
    feedback_open:  bool        = false,
    editor_mode:    bool        = false,
    editor_mat:     i64         = 0,
    editor_weld:    bool        = true,
    editing_file:   bool        = false,
    visual_buf:     u8[241]     = [0; 241],
    visual_len:     i64         = 0,
    visual_scale:   f32         = 1.0,
    visual_offset:  float3      = float3 { 0.0, 0.0, 0.0 },
    control_mode:   i64         = 0, // 0=Fly, 1=FPS Walk, 2=Vehicle
    scenario:       i64         = 0,
    weapon:         i64         = 1,
    blast_power:    f32         = 120.0,
    weld_strength:  f32         = 1.0,
    time_scale:     f32         = 1.0,
    sun_elev:       f32         = 0.42,
    weather:        i32         = 0,
    debug_mode:     i32         = 0,
    taa_enabled:    bool        = true,
    quality_tier:   i32         = 3,
    muted:          bool        = false,
    master_db:      f32         = 0.0,
    sfx_db:         f32         = 0.0,
    amb_db:         f32         = -3.0,
    sfx_mute:       bool        = false,
    amb_solo:       bool        = false,
    mouse_locked:   bool        = false,
    hit_timer:      f32         = 0.0,
    score_total:    i64         = 0,
    score_msg:      u8[>..]     = [],
    score_timer:    f32         = 0.0,
    rate_visuals:   i64         = 5,
    rate_destruct:  i64         = 5,
    rate_audio:     i64         = 5,
    note_buf:       u8[256]     = [0; 256],
    note_len:       i64         = 0,
    feedback_msg:   u8[>..]     = [],
    feedback_timer: f32         = 0.0,
}

fn apply_dark_glass_theme(ctx: ui::Context) {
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

    s.option.normal = ui::style_item_color(bg_widget);
    s.option.hover  = ui::style_item_color(bg_hover);
    s.option.active = ui::style_item_color(bg_hover);
    s.option.border_color = border_col;
    s.option.border = 1.0;
    s.option.cursor_normal = ui::style_item_color(accent);
    s.option.cursor_hover  = ui::style_item_color(accent);
    s.option.text_normal = text_pri;
    s.option.text_hover  = ui::rgba(255, 255, 255, 255);
    s.option.text_active = accent;

    s.checkbox.normal = ui::style_item_color(bg_widget);
    s.checkbox.hover  = ui::style_item_color(bg_hover);
    s.checkbox.active = ui::style_item_color(bg_hover);
    s.checkbox.border_color = border_col;
    s.checkbox.border = 1.0;
    s.checkbox.cursor_normal = ui::style_item_color(accent);
    s.checkbox.cursor_hover  = ui::style_item_color(accent);
    s.checkbox.text_normal = text_pri;
    s.checkbox.text_hover  = ui::rgba(255, 255, 255, 255);
    s.checkbox.text_active = accent;

    s.selectable.normal         = ui::style_item_color(ui::rgba(20, 27, 40, 145));
    s.selectable.hover          = ui::style_item_color(bg_hover);
    s.selectable.pressed        = ui::style_item_color(accent_dim);
    s.selectable.normal_active  = ui::style_item_color(accent_dim);
    s.selectable.hover_active   = ui::style_item_color(ui::rgba(18, 138, 172, 235));
    s.selectable.pressed_active = ui::style_item_color(accent);
    s.selectable.text_normal        = text_mut;
    s.selectable.text_hover         = ui::rgba(255, 255, 255, 255);
    s.selectable.text_pressed       = ui::rgba(255, 255, 255, 255);
    s.selectable.text_normal_active = ui::rgba(255, 255, 255, 255);
    s.selectable.text_hover_active  = ui::rgba(255, 255, 255, 255);
    s.selectable.text_pressed_active = ui::rgba(255, 255, 255, 255);
    s.selectable.rounding = 4.0;
    s.selectable.padding = float2 { 5.0, 2.0 };

    s.slider.normal = ui::style_item_hide();
    s.slider.hover  = ui::style_item_hide();
    s.slider.active = ui::style_item_hide();
    s.slider.bar_normal = ui::rgba(36, 46, 66, 235);
    s.slider.bar_hover  = ui::rgba(48, 62, 88, 245);
    s.slider.bar_active = ui::rgba(56, 74, 104, 245);
    s.slider.bar_filled = accent;
    s.slider.cursor_normal = ui::style_item_color(text_pri);
    s.slider.cursor_hover  = ui::style_item_color(accent);
    s.slider.cursor_active = ui::style_item_color(accent);
    s.slider.bar_height = 4.0;
    s.slider.rounding = 3.0;
    s.slider.cursor_size = float2 { 11.0, 11.0 };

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

    s.progress.normal = ui::style_item_color(ui::rgba(20, 27, 40, 235));
    s.progress.hover  = ui::style_item_color(ui::rgba(20, 27, 40, 235));
    s.progress.active = ui::style_item_color(ui::rgba(20, 27, 40, 235));
    s.progress.border_color = ui::rgba(56, 72, 98, 175);
    s.progress.border = 1.0;
    s.progress.rounding = 4.0;
    s.progress.cursor_normal = ui::style_item_color(accent);
    s.progress.cursor_hover  = ui::style_item_color(accent);
    s.progress.cursor_active = ui::style_item_color(accent);
    s.progress.cursor_rounding = 3.0;
    s.progress.padding = float2 { 2.0, 2.0 };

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
    if c.id != 0 { apply_dark_glass_theme(c); }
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
    return ui::wants_mouse(h.ctx) || ui::wants_keyboard(h.ctx) || h.feedback_open;
}

fn toast(h: State&, msg: const u8[:]) {
    h.feedback_msg.clear();
    h.feedback_msg.append(msg);
    h.feedback_timer = 4.0;
}

fn push_score(h: State&, pts: i64, label: const u8[:]) {
    h.score_total += pts;
    h.score_msg.clear();
    format(h.score_msg, "+", pts, "  ", label);
    h.score_timer = 2.6;
    h.hit_timer = 0.24;
}

fn compass_label(yaw: f32) -> u8[>..] {
    var deg = round(yaw * 57.29578) as i64 + 90;
    deg = ((deg % 360) + 360) % 360;
    let dirs: const u8[:][8] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
    let idx = ((deg + 22) / 45) % 8;
    return str(dirs[idx], " ", deg, " deg");
}

// Camera and lighting live in the editor during play. Snapshots retain the
// initial vehicle transform and effect seed, not transient physics state.
fn capture_scene(h: const State&, bp: scenarios::Blueprint&, cam_pos: float3, cam_yaw: f32, cam_pitch: f32) {
    bp.cam_pos = cam_pos;
    bp.cam_yaw = cam_yaw;
    bp.cam_pitch = cam_pitch;
    bp.weather = h.weather;
    bp.sun_elev = h.sun_elev;
    bp.weld_strength = h.weld_strength;
}

fn sync_visual(h: State&, v: scenarios::Visual) {
    h.visual_len = v.file.len;
    copy_from(h.visual_buf[..h.visual_len], v.file[..]);
    h.visual_scale = v.scale;
    h.visual_offset = v.offset;
}

fn edit_visual(h: State&, slot: scene_visual::State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: scenarios::Blueprint&,
               file: const u8[:], history: scenarios::History&, target: i64, remove: bool) -> bool {
    var v = scenarios::Visual { .. };
    if remove {
        v.uid = if target == 0 && bp.visuals.len == 1 { bp.visuals[0].uid } else { target };
        if scenarios::visual_index(bp,v.uid) < 0 { return false; }
    } else {
        if target <= 0 || h.visual_len < 1 || h.visual_len > 240 { return false; }
        v.uid = target;
        v.scale = h.visual_scale;
        v.offset = h.visual_offset;
        v.file.append(h.visual_buf[..h.visual_len]);
    }
    if !scene_visual::change(slot, model, renderer, bp, file, history, v) { return false; }
    sync_visual(h,if remove { scenarios::first_visual(bp) } else { v });
    return true;
}

fn save_blueprint(bp: const scenarios::Blueprint&, file: const u8[:]) -> bool {
    if !make_dir(scene_assets::directory(file)) || !scene_assets::all_available(file,bp) { return false; }
    var data: u8[>..] = [];
    scenarios::serialize(bp, data);
    return write_file_atomic(file, data);
}

fn load_blueprint(slot: scene_visual::State&, model: gltf::Asset&, renderer: render3d::Renderer3D&, bp: scenarios::Blueprint&,
                  file: const u8[:], initial_scene: u8[>..]&) -> bool {
    var data: u8[>..] = [];
    if stat_kind(file, false) != 1 || stat_size(file, false) > scenarios::MAX_SCENE_BYTES || !read_file(file, data)
       || !scene_visual::reload(slot, model, renderer, bp, file, data) { return false; }
    initial_scene.clear();
    initial_scene.append(data);
    return true;
}

fn restore_scene(h: State&, bp: const scenarios::Blueprint&, cam_pos: float3&, cam_yaw: f32&, cam_pitch: f32&) {
    sync_visual(h,scenarios::first_visual(bp));
    h.scenario = bp.id;
    h.weather = bp.weather;
    h.sun_elev = bp.sun_elev;
    h.weld_strength = bp.weld_strength;
    cam_pos = bp.cam_pos;
    cam_yaw = bp.cam_yaw;
    cam_pitch = bp.cam_pitch;
}

fn weather_label(w: i32) -> const u8[:] {
    match w {
        1 => "Storm",
        2 => "Dusk",
        _ => "Golden",
    }
}

fn json_escape(out: u8[>..]&, text: const u8[:]) {
    for c in text {
        if c == '"' || c == '\\' { out.push('\\'); out.push(c); }
        else if c == '\n' { out.append("\\n"); }
        else if c >= 32 { out.push(c); }
    }
}

fn save_feedback(h: State&, t: const Telemetry&) {
    let _ = make_dir("feedback");
    let ts = clock_ns() / 1000000;
    let shot_path = str("feedback/snap_", ts, ".png");
    let saved_png = gfx::screenshot(shot_path);

    var line: u8[>..] = [];
    format(line, "{\"ts_ms\":", ts,
           ",\"scenario\":\"", scenarios::name(h.scenario), "\"",
           ",\"fps\":", round(t.fps) as i64,
           ",\"phys_ms\":", round(t.phys_ms * 100.0) / 100.0,
           ",\"frame_p95_ms\":", round(t.frame_p95_ms * 100.0) / 100.0,
           ",\"resident_props\":", t.resident_props,
           ",\"submitted_props\":", t.submitted_props,
           ",\"bodies\":", t.total_bodies,
           ",\"broken_welds\":", t.total_welds - t.intact_welds,
           ",\"craters\":", t.craters,
           ",\"integrity_pct\":", t.integrity_pct,
           ",\"ratings\":{\"visuals\":", h.rate_visuals,
           ",\"destruction\":", h.rate_destruct,
           ",\"audio\":", h.rate_audio, "}",
           ",\"screenshot\":\"", if saved_png { shot_path } else { "" }, "\"",
           ",\"note\":\"");
    json_escape(line, h.note_buf[..h.note_len]);
    line.append("\"}\n");

    var existing: u8[>..] = [];
    let _ = read_file("feedback/report.jsonl", existing);
    existing.append(line);
    let ok = write_file("feedback/report.jsonl", existing);
    if ok { toast(h, str("Saved feedback/report.jsonl + ", shot_path)); }
    else { toast(h, "Failed to write feedback/report.jsonl"); }
    h.feedback_open = false;
}

fn mode_label(m: i64) -> const u8[:] {
    match m {
        1 => "FPS Walk",
        2 => "Armored Vehicle",
        _ => "Free-Cam",
    }
}

fn draw(h: State&, t: const Telemetry&, dt: f32) -> Actions {
    var act = Actions { .. };
    h.editing_file = false;
    if h.ctx.id == 0 { return act; }
    if h.feedback_timer > 0.0 { h.feedback_timer = max(0.0, h.feedback_timer - dt); }
    if h.hit_timer > 0.0 { h.hit_timer = max(0.0, h.hit_timer - dt); }
    if h.score_timer > 0.0 { h.score_timer = max(0.0, h.score_timer - dt); }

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
    let c_crit  = ui::rgba(248, 113, 113, 255);
    let int_col = if t.integrity_pct >= 70 { c_good } else if t.integrity_pct >= 35 { c_warn } else { c_crit };

    // 1. Sleek Top Center Dark-Glass Tactical Compass & Structural Integrity Bar
    let top_w = min(win_w - 40.0, 560.0);
    let top_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT | ui::WINDOW_BORDER;
    if ui::begin(h.ctx, "KX_TopHUD", ui::rect((win_w - top_w) * 0.5, 8.0, top_w, 64.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        ui::label_colored(h.ctx, str("KX BREACH   |   ", compass_label(t.cam_yaw), "   |   ",
                                     scenarios::name(h.scenario), "   [", weather_label(h.weather), "]"),
                          ui::TEXT_CENTERED, c_cyan);
        ui::layout_row_dynamic(h.ctx, 8.0, 1);
        let _, pb_r = ui::widget(h.ctx);
        ui::fill_rect(h.ctx, pb_r, 3.0, ui::rgba(22, 30, 44, 235));
        let fill_w = pb_r.w * (clamp(t.integrity_pct, 0, 100) / 100.0);
        if fill_w > 1.0 {
            ui::fill_rect(h.ctx, ui::rect(pb_r.x, pb_r.y, fill_w, pb_r.h), 3.0, int_col);
        }
        ui::stroke_rect(h.ctx, pb_r, 3.0, 1.0, ui::rgba(72, 92, 122, 165));
        ui::layout_row_dynamic(h.ctx, 16.0, 1);
        let lan_tag: u8[>..] = if t.net_udp && !t.net_ready { " [UDP waiting]" }
            else if t.net_udp { str(" [UDP S", t.net_seat, "]") }
            else if t.net_connected { str(" [LAN S", t.net_seat, "]") } else { "" };
        ui::label_colored(h.ctx, str("Integrity ", t.integrity_pct, "%  |  Welds ", t.intact_welds, "/",
                                     t.total_welds, "  |  Craters ", t.craters, "  |  Score ", h.score_total,
                                     "  |  ", mode_label(h.control_mode),
                                     if h.time_scale < 0.5 { "  [SLOW-MO]" } else { "" }, lan_tag),
                          ui::TEXT_CENTERED, c_muted);
    }
    ui::end(h.ctx);

    // 2. 100% Transparent Floating Tactical Reticle + Battlefield X Hitmarker (ZERO opaque grey box!)
    let cx = win_w * 0.5;
    let cy = win_h * 0.5;
    var s_xh = ui::style(h.ctx);
    s_xh.window.fixed_background = ui::style_item_hide();
    s_xh.window.background = ui::rgba(0, 0, 0, 0);
    s_xh.window.border = 0.0;
    s_xh.window.padding = float2 { 0.0, 0.0 };
    let _ = ui::push_style(h.ctx, s_xh);
    let xh_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT;
    if ui::begin(h.ctx, "KX_Crosshair", ui::rect(cx - 110.0, cy - 46.0, 220.0, 112.0), xh_flags) {
        let gap: f32 = 5.0 + t.recoil * 12.0;
        let arm: f32 = gap + 9.0;
        let sh_c = ui::rgba(8, 12, 18, 180);
        let col = if h.editor_mode { c_cyan }
                  else if t.aim_hit { ui::rgba(255, 92, 68, 245) }
                  else { ui::rgba(236, 248, 255, 225) };
        // Subtle dark contrast backing so reticle stays crisp over both bright sun & dark explosions
        ui::stroke_line(h.ctx, cx - arm - 1.0, cy, cx - gap + 1.0, cy, 3.6, sh_c);
        ui::stroke_line(h.ctx, cx + gap - 1.0, cy, cx + arm + 1.0, cy, 3.6, sh_c);
        ui::stroke_line(h.ctx, cx, cy - arm - 1.0, cx, cy - gap + 1.0, 3.6, sh_c);
        ui::stroke_line(h.ctx, cx, cy + gap - 1.0, cx, cy + arm + 1.0, 3.6, sh_c);
        ui::stroke_line(h.ctx, cx - arm, cy, cx - gap, cy, 1.8, col);
        ui::stroke_line(h.ctx, cx + gap, cy, cx + arm, cy, 1.8, col);
        ui::stroke_line(h.ctx, cx, cy - arm, cx, cy - gap, 1.8, col);
        ui::stroke_line(h.ctx, cx, cy + gap, cx, cy + arm, 1.8, col);
        ui::fill_circle(h.ctx, ui::rect(cx - 1.6, cy - 1.6, 3.2, 3.2), col);
        if h.hit_timer > 0.0 {
            let hc = ui::rgba(255, 212, 64, 245);
            ui::stroke_line(h.ctx, cx - 10.0, cy - 10.0, cx - 4.0, cy - 4.0, 2.2, hc);
            ui::stroke_line(h.ctx, cx + 4.0, cy - 4.0, cx + 10.0, cy - 10.0, 2.2, hc);
            ui::stroke_line(h.ctx, cx - 10.0, cy + 10.0, cx - 4.0, cy + 4.0, 2.2, hc);
            ui::stroke_line(h.ctx, cx + 4.0, cy + 4.0, cx + 10.0, cy + 10.0, 2.2, hc);
        }
        ui::layout_row_dynamic(h.ctx, 56.0, 1);
        ui::spacing(h.ctx, 1);
        if t.aim_hit {
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label_colored(h.ctx, str(round(t.aim_dist) as i64, "m   HP ", t.aim_hp_pct, "%"),
                              ui::TEXT_CENTERED, ui::rgba(255, 196, 120, 255));
        }
        if h.score_timer > 0.0 && h.score_msg.len > 0 {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label_colored(h.ctx, h.score_msg, ui::TEXT_CENTERED, c_warn);
        }
    }
    ui::end(h.ctx);
    let _ = ui::pop_style(h.ctx);

    // 3. Wide Non-Truncated Bottom Controls Pill
    let bot_w = min(win_w - 24.0, 940.0);
    if ui::begin(h.ctx, "KX_Hint", ui::rect((win_w - bot_w) * 0.5, win_h - 34.0, bot_w, 26.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 14.0, 1);
        if h.feedback_timer > 0.0 && h.feedback_msg.len > 0 {
            ui::label_colored(h.ctx, h.feedback_msg, ui::TEXT_CENTERED, c_cyan);
        } else {
            ui::label_colored(h.ctx, "WASD Move | LMB Fire | 1-4 Guns | G C4 | V Tank | C Cockpit | F Walk | L Weather | F2 Edit | T Slow | R Reset | Tab HUD | F9 Feedback",
                              ui::TEXT_CENTERED, c_muted);
        }
    }
    ui::end(h.ctx);

    // 4. Right Collapsible Dark-Glass Tactical Inspector (zero clipping at 720p & 900p!)
    if h.panel_open {
        let pw: f32 = 276.0;
        let ph = clamp(win_h - 122.0, 360.0, 620.0);
        let pflags = ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE;
        if ui::begin(h.ctx, "KX Tactical Inspector [Tab]", ui::rect(win_w - pw - 10.0, 78.0, pw, ph), pflags) {
            ui::layout_row_dynamic(h.ctx, 16.0, 2);
            let p95 = round(t.frame_p95_ms * 10.0) as i64;
            ui::label_colored(h.ctx, str("FPS ", round(t.fps) as i64, "  p95 ", p95 / 10, ".", p95 % 10, "ms"), ui::TEXT_LEFT, c_good);
            ui::label_colored(h.ctx, str("Draws ", t.draw_calls, "  L:", t.active_lights), ui::TEXT_RIGHT, c_muted);
            let pms10 = round(t.phys_ms * 10.0) as i64;
            ui::label_colored(h.ctx, str("Box3D ", pms10 / 10, ".", pms10 % 10, "ms (", t.workers, "T)"), ui::TEXT_LEFT, c_muted);
            ui::label_colored(h.ctx, str("Bodies ", t.awake_bodies, "/", t.total_bodies), ui::TEXT_RIGHT, c_muted);
            ui::label_colored(h.ctx, str("Vis ", t.drawn_inst, " (-", t.culled_inst, ")  Dec:", t.decals), ui::TEXT_LEFT, c_muted);
            ui::label_colored(h.ctx, str("HDR ", round(t.hdr_db) as i64, "dB"), ui::TEXT_RIGHT, c_cyan);
            let render = round(t.render_ms * 10.0) as i64;
            ui::label_colored(h.ctx, str("Render ", render / 10, ".", render % 10, "ms"), ui::TEXT_LEFT, c_muted);
            ui::label_colored(h.ctx, str("Cells ", t.stream_cells), ui::TEXT_RIGHT, c_muted);
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label_colored(h.ctx, str("Scenery after LOD  ", t.submitted_props, "/", t.resident_props), ui::TEXT_LEFT, c_muted);
            if t.net_connected {
                ui::layout_row_dynamic(h.ctx, 16.0, 1);
                ui::label_colored(h.ctx, str(if t.net_udp { "UDP Seat " } else { "LAN Seat " }, t.net_seat, " Ep ", t.net_epoch,
                                             " Seq ", t.net_seq, " #", (t.net_digest % 1000000) as i64), ui::TEXT_LEFT, c_warn);
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "Scenario & Controls", ui::MAXIMIZED) {
                ui::layout_row_dynamic(h.ctx, 20.0, 1);
                if ui::select_label(h.ctx, "1. Watchtower Bunker", ui::TEXT_LEFT, h.scenario == 0) && h.scenario != 0 { act.switch_scenario = 0; }
                if ui::select_label(h.ctx, "2. Viaduct & Barricades", ui::TEXT_LEFT, h.scenario == 1) && h.scenario != 1 { act.switch_scenario = 1; }
                if ui::select_label(h.ctx, "3. Mega-Wall Stress", ui::TEXT_LEFT, h.scenario == 2) && h.scenario != 2 { act.switch_scenario = 2; }
                ui::layout_row_dynamic(h.ctx, 22.0, 2);
                if ui::button_label(h.ctx, "Reset [R]") { act.reset_requested = true; }
                if ui::button_label(h.ctx, str("Blast C4 (", t.c4_armed, ")")) { act.detonate_c4 = true; }
                ui::layout_row_dynamic(h.ctx, 20.0, 3);
                if ui::select_label(h.ctx, "Fly", ui::TEXT_CENTERED, h.control_mode == MODE_FLY) { h.control_mode = MODE_FLY; }
                if ui::select_label(h.ctx, "Walk [F]", ui::TEXT_CENTERED, h.control_mode == MODE_WALK) { h.control_mode = MODE_WALK; }
                if ui::select_label(h.ctx, "Tank [V]", ui::TEXT_CENTERED, h.control_mode == MODE_VEHICLE) { h.control_mode = MODE_VEHICLE; }
                ui::layout_row_dynamic(h.ctx, 18.0, 1);
                let _ = ui::checkbox_label(h.ctx, "FrostEd-lite Editor [F2]", h.editor_mode);
                if h.editor_mode {
                    ui::layout_row_dynamic(h.ctx, 20.0, 4);
                    if ui::select_label(h.ctx, "Conc", ui::TEXT_CENTERED, h.editor_mat == destruction::MAT_CONCRETE) { h.editor_mat = destruction::MAT_CONCRETE; }
                    if ui::select_label(h.ctx, "Brk",  ui::TEXT_CENTERED, h.editor_mat == destruction::MAT_BRICK) { h.editor_mat = destruction::MAT_BRICK; }
                    if ui::select_label(h.ctx, "Stl",  ui::TEXT_CENTERED, h.editor_mat == destruction::MAT_STEEL) { h.editor_mat = destruction::MAT_STEEL; }
                    if ui::select_label(h.ctx, "Brl",  ui::TEXT_CENTERED, h.editor_mat == destruction::MAT_EXPLOSIVE) { h.editor_mat = destruction::MAT_EXPLOSIVE; }
                    ui::layout_row_dynamic(h.ctx, 18.0, 1);
                    let _ = ui::checkbox_label(h.ctx, "Auto-Weld Adjacent", h.editor_weld);
                    ui::layout_row_dynamic(h.ctx, 22.0, 2);
                    if ui::button_label(h.ctx, str("Undo (", t.undo_depth, ")")) { act.undo_requested = true; }
                    if ui::button_label(h.ctx, str("Redo (", t.redo_depth, ")")) { act.redo_requested = true; }
                    ui::layout_row_dynamic(h.ctx, 22.0, 2);
                    if ui::button_label(h.ctx, "Save Scene") { act.save_scene = true; }
                    if ui::button_label(h.ctx, "Load Scene") { act.load_scene = true; }
                    ui::layout_row_dynamic(h.ctx, 22.0, 1);
                    ui::label(h.ctx, str("Aim UID ",t.aim_uid,if t.aim_bound { " bound" } else { "" },
                                         "   Models ",t.visual_count,"/16"),ui::TEXT_LEFT);
                    ui::layout_row_dynamic(h.ctx, 22.0, 2);
                    ui::label(h.ctx, "Local .glb / .gltf", ui::TEXT_LEFT);
                    if ui::button_label(h.ctx,"Read Aim") { act.inspect_visual = true; }
                    ui::layout_row_dynamic(h.ctx, 20.0, 1);
                    let flags = ui::edit_string(h.ctx, ui::EDIT_SIMPLE, h.visual_buf[..], h.visual_len, ui::FILTER_ASCII);
                    h.editing_file = (flags & ui::EDIT_ACTIVE) != 0;
                    let _ = ui::property_float(h.ctx, "Scale", 0.001, h.visual_scale, 1000.0, 0.05, 0.01);
                    ui::layout_row_dynamic(h.ctx, 22.0, 3);
                    let _ = ui::property_float(h.ctx, "X", -1000.0, h.visual_offset.x, 1000.0, 0.05, 0.01);
                    let _ = ui::property_float(h.ctx, "Y", -1000.0, h.visual_offset.y, 1000.0, 0.05, 0.01);
                    let _ = ui::property_float(h.ctx, "Z", -1000.0, h.visual_offset.z, 1000.0, 0.05, 0.01);
                    ui::layout_row_dynamic(h.ctx, 22.0, 2);
                    if ui::button_label(h.ctx, "Bind to Aim") { act.bind_visual = true; }
                    if ui::button_label(h.ctx, "Remove at Aim") { act.remove_visual = true; }
                    ui::layout_row_dynamic(h.ctx, 22.0, 1);
                    if ui::button_label(h.ctx, "Hot-Reload .kmat") { act.reload_materials = true; }
                } else {
                    ui::layout_row_dynamic(h.ctx, 20.0, 4);
                    if ui::select_label(h.ctx, "1 Rfl", ui::TEXT_CENTERED, h.weapon == 0) { h.weapon = 0; }
                    if ui::select_label(h.ctx, "2 RPG", ui::TEXT_CENTERED, h.weapon == 1) { h.weapon = 1; }
                    if ui::select_label(h.ctx, "3 C4",  ui::TEXT_CENTERED, h.weapon == 2) { h.weapon = 2; }
                    if ui::select_label(h.ctx, "4 Pls", ui::TEXT_CENTERED, h.weapon == 3) { h.weapon = 3; }
                }
                ui::tree_pop(h.ctx);
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "Live Tuning & Weather", ui::MAXIMIZED) {
                ui::layout_row_dynamic(h.ctx, 20.0, 1);
                let _ = ui::property_float(h.ctx, "Blast Power:", 50.0, h.blast_power, 260.0, 5.0, 1.0);
                let _ = ui::property_float(h.ctx, "Weld Str:", 0.3, h.weld_strength, 2.5, 0.05, 0.01);
                let _ = ui::property_float(h.ctx, "Time Scale:", 0.1, h.time_scale, 1.5, 0.05, 0.01);
                let _ = ui::property_float(h.ctx, "Sun Elev:", 0.0, h.sun_elev, 1.5707964, 0.02, 0.005);
                ui::layout_row_dynamic(h.ctx, 20.0, 3);
                // A selected tab stays true each frame. Keep the edited sun angle until the preset changes.
                if ui::select_label(h.ctx, "Golden", ui::TEXT_CENTERED, h.weather == render3d::WEATHER_GOLDEN) && h.weather != render3d::WEATHER_GOLDEN { h.weather = render3d::WEATHER_GOLDEN; h.sun_elev = 0.42; }
                if ui::select_label(h.ctx, "Storm",  ui::TEXT_CENTERED, h.weather == render3d::WEATHER_STORM) && h.weather != render3d::WEATHER_STORM { h.weather = render3d::WEATHER_STORM;  h.sun_elev = 0.55; }
                if ui::select_label(h.ctx, "Dusk",   ui::TEXT_CENTERED, h.weather == render3d::WEATHER_DUSK) && h.weather != render3d::WEATHER_DUSK { h.weather = render3d::WEATHER_DUSK;   h.sun_elev = 0.16; }
                ui::tree_pop(h.ctx);
            }

            if ui::tree_push(h.ctx, ui::TREE_TAB, "Render & AOV Buffers", ui::MINIMIZED) {
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "Low",   ui::TEXT_CENTERED, h.quality_tier == 0) { h.quality_tier = 0; }
                if ui::select_label(h.ctx, "Med",   ui::TEXT_CENTERED, h.quality_tier == 1) { h.quality_tier = 1; }
                if ui::select_label(h.ctx, "High",  ui::TEXT_CENTERED, h.quality_tier == 2) { h.quality_tier = 2; }
                if ui::select_label(h.ctx, "Ultra", ui::TEXT_CENTERED, h.quality_tier == 3) { h.quality_tier = 3; }
                ui::layout_row_dynamic(h.ctx, 18.0, 1);
                let _ = ui::checkbox_label(h.ctx, "TAA Temporal Anti-Aliasing", h.taa_enabled);
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "PBR", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_PBR) { h.debug_mode = render3d::DEBUG_PBR; }
                if ui::select_label(h.ctx, "Alb", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_ALBEDO) { h.debug_mode = render3d::DEBUG_ALBEDO; }
                if ui::select_label(h.ctx, "Nrm", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_NORMAL) { h.debug_mode = render3d::DEBUG_NORMAL; }
                if ui::select_label(h.ctx, "CSM", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_SHADOW) { h.debug_mode = render3d::DEBUG_SHADOW; }
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "Wire",  ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_WIREFRAME) { h.debug_mode = render3d::DEBUG_WIREFRAME; }
                if ui::select_label(h.ctx, "SSAO",  ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_SSAO) { h.debug_mode = render3d::DEBUG_SSAO; }
                if ui::select_label(h.ctx, "GI",    ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_GI) { h.debug_mode = render3d::DEBUG_GI; }
                if ui::select_label(h.ctx, "Decal", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_DECALS) { h.debug_mode = render3d::DEBUG_DECALS; }
                ui::layout_row_dynamic(h.ctx, 20.0, 4);
                if ui::select_label(h.ctx, "R/M", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_ROUGH_METAL) { h.debug_mode = render3d::DEBUG_ROUGH_METAL; }
                if ui::select_label(h.ctx, "SSR", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_SSR) { h.debug_mode = render3d::DEBUG_SSR; }
                if ui::select_label(h.ctx, "Vol", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_VOLUMETRIC) { h.debug_mode = render3d::DEBUG_VOLUMETRIC; }
                if ui::select_label(h.ctx, "Depth", ui::TEXT_CENTERED, h.debug_mode == render3d::DEBUG_DEPTH) { h.debug_mode = render3d::DEBUG_DEPTH; }
                ui::tree_pop(h.ctx);
            }

            ui::layout_row_dynamic(h.ctx, 24.0, 1);
            if ui::button_label(h.ctx, "Export Feedback Snapshot [F9]") { h.feedback_open = true; }
        }
        ui::end(h.ctx);

        // 4b. Left Dark-Glass Godot AudioBus Rack & Color-Coded Live VU Meter Dock
        let aw: f32 = 228.0;
        let ah: f32 = 228.0;
        if ui::begin(h.ctx, "KX AudioBus Rack", ui::rect(10.0, 78.0, aw, ah), pflags) {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            let _ = ui::checkbox_label(h.ctx, "Mute Master Bus", h.muted);
            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            let _ = ui::property_float(h.ctx, "Master dB:", -40.0, h.master_db, 6.0, 0.5, 0.2);
            let _ = ui::property_float(h.ctx, "SFX dB:", -40.0, h.sfx_db, 6.0, 0.5, 0.2);
            let _ = ui::property_float(h.ctx, "Amb dB:", -40.0, h.amb_db, 6.0, 0.5, 0.2);
            ui::layout_row_dynamic(h.ctx, 20.0, 2);
            if ui::select_label(h.ctx, "Mute SFX", ui::TEXT_CENTERED, h.sfx_mute) != h.sfx_mute { h.sfx_mute = !h.sfx_mute; }
            if ui::select_label(h.ctx, "Solo Amb", ui::TEXT_CENTERED, h.amb_solo) != h.amb_solo { h.amb_solo = !h.amb_solo; }
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label_colored(h.ctx, str("VU  M:", t.master_vu_pct, "%  S:", t.sfx_vu_pct, "%  A:", t.amb_vu_pct, "%"), ui::TEXT_LEFT, c_muted);
            ui::layout_row_dynamic(h.ctx, 10.0, 1);
            let _, vu_r = ui::widget(h.ctx);
            ui::fill_rect(h.ctx, vu_r, 3.0, ui::rgba(18, 24, 36, 235));
            let vu_pct = clamp(t.master_vu_pct, 0, 100) / 100.0;
            let vu_w = vu_r.w * vu_pct;
            if vu_w > 1.0 {
                let vu_c = if t.master_vu_pct >= 85 { c_crit } else if t.master_vu_pct >= 60 { c_warn } else { c_good };
                ui::fill_rect(h.ctx, ui::rect(vu_r.x, vu_r.y, vu_w, vu_r.h), 3.0, vu_c);
            }
            ui::stroke_rect(h.ctx, vu_r, 3.0, 1.0, ui::rgba(72, 92, 122, 165));
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label_colored(h.ctx, str("Reverb ", t.reverb_pct, "%  |  HDR ", round(t.hdr_db) as i64, "dB"), ui::TEXT_LEFT, c_cyan);
        }
        ui::end(h.ctx);
    }

    // 5. User Feedback Modal
    if h.feedback_open {
        let fw: f32 = 380.0;
        let fh: f32 = 270.0;
        let fflags = ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE;
        if ui::begin(h.ctx, "KX User Feedback & Snapshot",
                     ui::rect((win_w - fw) * 0.5, (win_h - fh) * 0.5, fw, fh), fflags) {
            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "Rate current build (1-5) & export PNG + telemetry:", ui::TEXT_LEFT);
            ui::layout_row_dynamic(h.ctx, 22.0, 1);
            ui::property_int(h.ctx, "Visuals / PBR:", 1, h.rate_visuals, 5, 1, 1.0);
            ui::property_int(h.ctx, "Destruction Feel:", 1, h.rate_destruct, 5, 1, 1.0);
            ui::property_int(h.ctx, "HDR Audio:", 1, h.rate_audio, 5, 1, 1.0);
            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "Notes (ASCII):", ui::TEXT_LEFT);
            ui::layout_row_dynamic(h.ctx, 28.0, 1);
            let _ = ui::edit_string(h.ctx, ui::EDIT_SIMPLE, h.note_buf[..], h.note_len, ui::FILTER_ASCII);
            ui::layout_row_dynamic(h.ctx, 30.0, 2);
            if ui::button_label(h.ctx, "Export Snapshot") { act.export_feedback = true; }
            if ui::button_label(h.ctx, "Cancel") { h.feedback_open = false; }
        }
        ui::end(h.ctx);
    }

    ui::render(h.ctx);
    return act;
}
