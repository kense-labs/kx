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
import engine.application.render3d;
import games.breach.domain.scenarios;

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
    aim_dist:      f32  = 0.0,
    aim_hp_pct:    i64  = 100,
    cam_yaw:       f32  = 0.0,
    recoil:        f32  = 0.0,
    net_connected: bool = false,
    net_seat:      i64  = 0,
    net_epoch:     i64  = 0,
    net_seq:       i64  = 0,
    net_digest:    u64  = 0,
    draw_calls:    i64  = 0,
    active_lights: i64  = 0,
    decals:        i64  = 0,
    stream_cells:  i64  = 0,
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

fn init(h: State&) {
    if h.ctx.id != 0 { shutdown(h); }
    h.ctx = ui::create(15.0, gfx::display_scale());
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
           ",\"phys_ms\":", round(t.phys_ms * 100.0) as i64,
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

    // 1. Top center status HUD + Tactical Compass Ribbon
    let top_w: f32 = 580.0;
    let top_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT | ui::WINDOW_BORDER;
    if ui::begin(h.ctx, "KX_TopHUD", ui::rect((win_w - top_w) * 0.5, 10.0, top_w, 76.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 20.0, 1);
        ui::label(h.ctx, str("KX BREACH  |  ", compass_label(t.cam_yaw), "  |  ",
                             scenarios::name(h.scenario), "  [", weather_label(h.weather), "]"),
                  ui::TEXT_CENTERED);
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        var cur_int = t.integrity_pct;
        let _ = ui::progress(h.ctx, cur_int, 100, false);
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        let lan_tag: u8[>..] = if t.net_connected { str(" [LAN S", t.net_seat, "]") } else { "" };
        ui::label(h.ctx, str("Integrity ", t.integrity_pct, "%  Welds ", t.intact_welds, "/",
                             t.total_welds, "  Craters ", t.craters, "  Score ", h.score_total,
                             "  ", mode_label(h.control_mode),
                             if h.time_scale < 0.5 { " [SLOW-MO]" } else { "" }, lan_tag), ui::TEXT_CENTERED);
    }
    ui::end(h.ctx);

    // 2. Center dynamic tactical crosshair + Battlefield X hitmarker + destruction score feed
    let cx = win_w * 0.5;
    let cy = win_h * 0.5;
    let xh_flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT;
    if ui::begin(h.ctx, "KX_Crosshair", ui::rect(cx - 110.0, cy - 42.0, 220.0, 108.0), xh_flags) {
        let gap: f32 = 4.0 + t.recoil * 12.0;
        let arm: f32 = gap + 8.0;
        let col = if h.editor_mode { ui::rgba(80, 220, 255, 235) }
                  else if t.aim_hit { ui::rgba(255, 86, 58, 240) }
                  else { ui::rgba(232, 245, 255, 205) };
        ui::stroke_line(h.ctx, cx - arm, cy, cx - gap, cy, 2.0, col);
        ui::stroke_line(h.ctx, cx + gap, cy, cx + arm, cy, 2.0, col);
        ui::stroke_line(h.ctx, cx, cy - arm, cx, cy - gap, 2.0, col);
        ui::stroke_line(h.ctx, cx, cy + gap, cx, cy + arm, 2.0, col);
        if h.hit_timer > 0.0 {
            let hc = ui::rgba(255, 220, 72, 245);
            ui::stroke_line(h.ctx, cx - 9.0, cy - 9.0, cx - 3.5, cy - 3.5, 2.2, hc);
            ui::stroke_line(h.ctx, cx + 3.5, cy - 3.5, cx + 9.0, cy - 9.0, 2.2, hc);
            ui::stroke_line(h.ctx, cx - 9.0, cy + 9.0, cx - 3.5, cy + 3.5, 2.2, hc);
            ui::stroke_line(h.ctx, cx + 3.5, cy + 3.5, cx + 9.0, cy + 9.0, 2.2, hc);
        }
        ui::layout_row_dynamic(h.ctx, 42.0, 1);
        ui::spacing(h.ctx, 1);
        if t.aim_hit {
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label(h.ctx, str(round(t.aim_dist) as i64, "m  HP ", t.aim_hp_pct, "%"), ui::TEXT_CENTERED);
        }
        if h.score_timer > 0.0 && h.score_msg.len > 0 {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, h.score_msg, ui::TEXT_CENTERED);
        }
    }
    ui::end(h.ctx);

    // 3. Bottom controls hint / toast
    let bot_w: f32 = 820.0;
    if ui::begin(h.ctx, "KX_Hint", ui::rect((win_w - bot_w) * 0.5, win_h - 38.0, bot_w, 30.0), top_flags) {
        ui::layout_row_dynamic(h.ctx, 18.0, 1);
        if h.feedback_timer > 0.0 && h.feedback_msg.len > 0 {
            ui::label(h.ctx, h.feedback_msg, ui::TEXT_CENTERED);
        } else {
            ui::label(h.ctx, "WASD Move | V Tank | F Walk | L Weather | F2 Editor | LMB Fire | 1-4 Weapon | G C4 | T Slow-Mo | R Reset | F9 Feedback",
                      ui::TEXT_CENTERED);
        }
    }
    ui::end(h.ctx);

    // 4. Right Frostbite Inspector + FrostEd-lite Editor Panel
    if h.panel_open {
        let pw: f32 = 304.0;
        let ph = clamp(win_h - 56.0, 360.0, 680.0);
        let pflags = ui::WINDOW_BORDER | ui::WINDOW_TITLE | ui::WINDOW_MOVABLE;
        if ui::begin(h.ctx, "KX Frostbite Inspector [Tab]", ui::rect(win_w - pw - 12.0, 12.0, pw, ph), pflags) {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, str("FPS: ", round(t.fps) as i64, "  p95: ", round(t.frame_p95_ms * 10.0) as i64 / 10, "ms  Rdr: ", round(t.render_ms * 10.0) as i64 / 10, "ms"), ui::TEXT_LEFT);
            ui::label(h.ctx, str("Box3D: ", round(t.phys_ms * 100.0) as i64, "x0.01ms (", t.workers, "T)  Draws: ", t.draw_calls), ui::TEXT_LEFT);
            ui::label(h.ctx, str("Vis:", t.drawn_inst, " (-", t.culled_inst, ")  L:", t.active_lights, "  Dec:", t.decals), ui::TEXT_LEFT);
            ui::label(h.ctx, str("Bodies: ", t.awake_bodies, "/", t.total_bodies, "  Cells: ", t.stream_cells, "  HDR: ", round(t.hdr_db) as i64, "dB"), ui::TEXT_LEFT);
            if t.net_connected {
                ui::label(h.ctx, str("LAN: Seat ", t.net_seat, " Ep ", t.net_epoch,
                                     " Seq ", t.net_seq, " #", (t.net_digest % 1000000) as i64), ui::TEXT_LEFT);
            }

            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "--- Scenario ---", ui::TEXT_CENTERED);
            ui::layout_row_dynamic(h.ctx, 22.0, 1);
            if ui::option_label(h.ctx, "1. Watchtower Bunker", h.scenario == 0) && h.scenario != 0 { act.switch_scenario = 0; }
            if ui::option_label(h.ctx, "2. Viaduct & Barricades", h.scenario == 1) && h.scenario != 1 { act.switch_scenario = 1; }
            if ui::option_label(h.ctx, "3. Mega-Wall Stress (~800+)", h.scenario == 2) && h.scenario != 2 { act.switch_scenario = 2; }
            ui::layout_row_dynamic(h.ctx, 24.0, 2);
            if ui::button_label(h.ctx, "Reset [R]") { act.reset_requested = true; }
            if ui::button_label(h.ctx, str("Blast C4 (", t.c4_armed, ")")) { act.detonate_c4 = true; }

            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "--- Control Mode ---", ui::TEXT_CENTERED);
            ui::layout_row_dynamic(h.ctx, 22.0, 3);
            if ui::option_label(h.ctx, "Fly", h.control_mode == MODE_FLY) { h.control_mode = MODE_FLY; }
            if ui::option_label(h.ctx, "Walk[F]", h.control_mode == MODE_WALK) { h.control_mode = MODE_WALK; }
            if ui::option_label(h.ctx, "Tank[V]", h.control_mode == MODE_VEHICLE) { h.control_mode = MODE_VEHICLE; }

            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            let _ = ui::checkbox_label(h.ctx, "FrostEd-lite Editor [F2]", h.editor_mode);
            if h.editor_mode {
                ui::layout_row_dynamic(h.ctx, 22.0, 2);
                if ui::option_label(h.ctx, "Concrete", h.editor_mat == destruction::MAT_CONCRETE) { h.editor_mat = destruction::MAT_CONCRETE; }
                if ui::option_label(h.ctx, "Brick", h.editor_mat == destruction::MAT_BRICK) { h.editor_mat = destruction::MAT_BRICK; }
                if ui::option_label(h.ctx, "Steel", h.editor_mat == destruction::MAT_STEEL) { h.editor_mat = destruction::MAT_STEEL; }
                if ui::option_label(h.ctx, "Barrel", h.editor_mat == destruction::MAT_EXPLOSIVE) { h.editor_mat = destruction::MAT_EXPLOSIVE; }
                ui::layout_row_dynamic(h.ctx, 20.0, 1);
                let _ = ui::checkbox_label(h.ctx, "Auto-Weld to Adjacent", h.editor_weld);
                ui::layout_row_dynamic(h.ctx, 24.0, 2);
                if ui::button_label(h.ctx, str("Undo (", t.undo_depth, ")")) { act.undo_requested = true; }
                if ui::button_label(h.ctx, str("Redo (", t.redo_depth, ")")) { act.redo_requested = true; }
                ui::layout_row_dynamic(h.ctx, 24.0, 2);
                if ui::button_label(h.ctx, "Save Scene") { act.save_scene = true; }
                if ui::button_label(h.ctx, "Load Scene") { act.load_scene = true; }
                ui::layout_row_dynamic(h.ctx, 24.0, 1);
                if ui::button_label(h.ctx, "Hot-Reload .kmat Materials") { act.reload_materials = true; }
            } else {
                ui::layout_row_dynamic(h.ctx, 20.0, 1);
                ui::label(h.ctx, "--- Weapon [1-4] ---", ui::TEXT_CENTERED);
                ui::layout_row_dynamic(h.ctx, 22.0, 2);
                if ui::option_label(h.ctx, "1 Rifle", h.weapon == 0) { h.weapon = 0; }
                if ui::option_label(h.ctx, "2 RPG", h.weapon == 1) { h.weapon = 1; }
                if ui::option_label(h.ctx, "3 C4", h.weapon == 2) { h.weapon = 2; }
                if ui::option_label(h.ctx, "4 Pulse", h.weapon == 3) { h.weapon = 3; }
            }

            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "--- Live Tuning ---", ui::TEXT_CENTERED);
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            ui::label(h.ctx, str("Blast Power: ", round(h.blast_power) as i64), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, 50.0, h.blast_power, 260.0, 5.0);
            ui::label(h.ctx, str("Weld Strength: ", round(h.weld_strength * 100.0) as i64, "%"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, 0.3, h.weld_strength, 2.5, 0.05);
            ui::label(h.ctx, str("Time Scale [T]: ", round(h.time_scale * 100.0) as i64, "%"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, 0.1, h.time_scale, 1.5, 0.05);
            ui::label(h.ctx, str("Sun Elevation: ", round(h.sun_elev * 57.3) as i64, " deg"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, 0.18, h.sun_elev, 1.4, 0.02);
            ui::layout_row_dynamic(h.ctx, 20.0, 3);
            if ui::button_label(h.ctx, "Golden") { h.weather = render3d::WEATHER_GOLDEN; h.sun_elev = 0.42; }
            if ui::button_label(h.ctx, "Storm")  { h.weather = render3d::WEATHER_STORM;  h.sun_elev = 0.55; }
            if ui::button_label(h.ctx, "Dusk")   { h.weather = render3d::WEATHER_DUSK;   h.sun_elev = 0.16; }

            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            ui::label(h.ctx, "--- Quality & Render ---", ui::TEXT_CENTERED);
            ui::layout_row_dynamic(h.ctx, 20.0, 4);
            if ui::option_label(h.ctx, "Low",   h.quality_tier == 0) { h.quality_tier = 0; }
            if ui::option_label(h.ctx, "Med",   h.quality_tier == 1) { h.quality_tier = 1; }
            if ui::option_label(h.ctx, "High",  h.quality_tier == 2) { h.quality_tier = 2; }
            if ui::option_label(h.ctx, "Ultra", h.quality_tier == 3) { h.quality_tier = 3; }
            ui::layout_row_dynamic(h.ctx, 20.0, 1);
            let _ = ui::checkbox_label(h.ctx, "TAA Temporal Anti-Aliasing", h.taa_enabled);
            ui::layout_row_dynamic(h.ctx, 20.0, 4);
            if ui::option_label(h.ctx, "PBR", h.debug_mode == render3d::DEBUG_PBR) { h.debug_mode = render3d::DEBUG_PBR; }
            if ui::option_label(h.ctx, "Alb", h.debug_mode == render3d::DEBUG_ALBEDO) { h.debug_mode = render3d::DEBUG_ALBEDO; }
            if ui::option_label(h.ctx, "Nrm", h.debug_mode == render3d::DEBUG_NORMAL) { h.debug_mode = render3d::DEBUG_NORMAL; }
            if ui::option_label(h.ctx, "CSM", h.debug_mode == render3d::DEBUG_SHADOW) { h.debug_mode = render3d::DEBUG_SHADOW; }
            ui::layout_row_dynamic(h.ctx, 20.0, 4);
            if ui::option_label(h.ctx, "Wire",  h.debug_mode == render3d::DEBUG_WIREFRAME) { h.debug_mode = render3d::DEBUG_WIREFRAME; }
            if ui::option_label(h.ctx, "SSAO",  h.debug_mode == render3d::DEBUG_SSAO) { h.debug_mode = render3d::DEBUG_SSAO; }
            if ui::option_label(h.ctx, "GI",    h.debug_mode == render3d::DEBUG_GI) { h.debug_mode = render3d::DEBUG_GI; }
            if ui::option_label(h.ctx, "Decal", h.debug_mode == render3d::DEBUG_DECALS) { h.debug_mode = render3d::DEBUG_DECALS; }

            ui::layout_row_dynamic(h.ctx, 26.0, 1);
            if ui::button_label(h.ctx, "Send User Feedback [F9]") { h.feedback_open = true; }
        }
        ui::end(h.ctx);

        // 4b. Dedicated Left Godot AudioBus Rack & Live VU Meter Dock (always visible above fold!)
        let aw: f32 = 248.0;
        let ah: f32 = 256.0;
        if ui::begin(h.ctx, "KX AudioBus Rack", ui::rect(12.0, 96.0, aw, ah), pflags) {
            ui::layout_row_dynamic(h.ctx, 18.0, 1);
            let _ = ui::checkbox_label(h.ctx, "Mute Master Audio", h.muted);
            ui::layout_row_dynamic(h.ctx, 16.0, 2);
            ui::label(h.ctx, str("Master: ", round(h.master_db) as i64, "dB"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, -40.0, h.master_db, 6.0, 0.5);
            ui::label(h.ctx, str("SFX: ", round(h.sfx_db) as i64, "dB"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, -40.0, h.sfx_db, 6.0, 0.5);
            ui::label(h.ctx, str("Amb: ", round(h.amb_db) as i64, "dB"), ui::TEXT_LEFT);
            let _ = ui::slider_float(h.ctx, -40.0, h.amb_db, 6.0, 0.5);
            ui::layout_row_dynamic(h.ctx, 20.0, 2);
            let _ = ui::checkbox_label(h.ctx, "Mute SFX", h.sfx_mute);
            let _ = ui::checkbox_label(h.ctx, "Solo Amb", h.amb_solo);
            ui::layout_row_dynamic(h.ctx, 16.0, 1);
            ui::label(h.ctx, str("VU M:", t.master_vu_pct, "% S:", t.sfx_vu_pct, "% A:", t.amb_vu_pct, "%"), ui::TEXT_LEFT);
            var mvu = t.master_vu_pct;
            let _ = ui::progress(h.ctx, mvu, 100, false);
            ui::label(h.ctx, str("Reverb Zone: ", t.reverb_pct, "%  HDR: ", round(t.hdr_db) as i64, "dB"), ui::TEXT_LEFT);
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
