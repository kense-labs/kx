// Real GPU Renderer Bridge for Declarative Retained-Mode `ui_control::Tree`.
// Draws Panels, Buttons, Labels, Progress Bars, Sliders, Checkboxes, TabBars,
// clipped ScrollContainers, and LIVE `render3d::SubViewport` textures via `k-ui` + `k-gfx`.
namespace ui_renderer;

import std;
import math;
import gfx;
import ui;
import engine.domain.ui_theme;
import engine.domain.ui_control;
import engine.application.render3d;

struct UiRenderer {
    ctx:   ui::Context = ui::Context { 0 },
    font:  ui::Font    = ui::Font { 0 },
    ready: bool        = false,
}

fn init(ur: UiRenderer&, font_px: f32 = 15.0) -> bool {
    if ur.ready { shutdown(ur); }
    let scale = max(1.0, gfx::display_scale());
    ur.ctx = ui::create(clamp(font_px, 10.0, 32.0), scale);
    if ur.ctx.id != 0 {
        ur.font = ui::font(ur.ctx);
        ur.ready = true;
    }
    return ur.ready;
}

fn shutdown(ur: UiRenderer&) {
    if ur.ctx.id != 0 {
        ui::destroy(ur.ctx);
        ur.ctx = ui::Context { 0 };
    }
    ur.font = ui::Font { 0 };
    ur.ready = false;
}

fn live_handles(ur: const UiRenderer&) -> i64 {
    return if ur.ctx.id != 0 { 1 } else { 0 };
}

fn to_col(c: ui_theme::Rgba) -> ui::Color {
    return ui::rgba(c.r, c.g, c.b, c.a);
}

fn to_rect(r: ui_control::Rect) -> ui::Rect {
    return ui::rect(r.x, r.y, r.w, r.h);
}

fn control_state(t: const ui_control::Tree&, id: i64) -> i32 {
    if t.nodes[id].disabled { return ui_theme::ST_DISABLED; }
    if t.pressed_id == id   { return ui_theme::ST_PRESSED; }
    if t.hovered_id == id   { return ui_theme::ST_HOVER; }
    if t.focused_id == id   { return ui_theme::ST_FOCUSED; }
    return ui_theme::ST_NORMAL;
}

recursive fn draw_node(ur: const UiRenderer&, t: const ui_control::Tree&,
                       r3d: const render3d::Renderer3D&, id: i64,
                       full_clip: ui::Rect, depth: i64) {
    if !ui_control::valid_control_id(id, t.nodes.len) || depth >= 16 { return; }
    let c = t.nodes[id];
    if !c.visible { return; }
    let th = t.theme;
    let rr = to_rect(c.rect);
    let st = control_state(t, id);
    let clear_bg = ui::rgba(0, 0, 0, 0);

    if c.kind == ui_control::CTRL_PANEL || c.kind == ui_control::CTRL_SCROLL {
        ui::fill_rect(ur.ctx, rr, th.corner_px, to_col(th.bg_panel));
        ui::stroke_rect(ur.ctx, rr, th.corner_px, 1.25, to_col(th.border));
    } else if c.kind == ui_control::CTRL_BUTTON {
        let bg = ui_theme::state_bg(th, st);
        ui::fill_rect(ur.ctx, rr, th.corner_px, to_col(bg));
        let bcol = if st == ui_theme::ST_FOCUSED || st == ui_theme::ST_HOVER { th.accent } else { th.border };
        ui::stroke_rect(ur.ctx, rr, th.corner_px, if st == ui_theme::ST_FOCUSED { 2.0 } else { 1.2 }, to_col(bcol));
        if c.text_len > 0 {
            let tr = ui::rect(c.rect.x + 8.0, c.rect.y + max(0.0, (c.rect.h - th.font_px) * 0.5), max(1.0, c.rect.w - 16.0), th.font_px + 4.0);
            ui::draw_text(ur.ctx, tr, c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
    } else if c.kind == ui_control::CTRL_LABEL {
        if c.text_len > 0 {
            ui::draw_text(ur.ctx, rr, c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
    } else if c.kind == ui_control::CTRL_PROGRESS {
        ui::fill_rect(ur.ctx, rr, th.corner_px * 0.5, to_col(th.bg_normal));
        let frac = clamp(c.progress, 0.0, 1.0);
        if frac > 0.001 {
            ui::fill_rect(ur.ctx, ui::rect(c.rect.x, c.rect.y, c.rect.w * frac, c.rect.h), th.corner_px * 0.5, to_col(th.accent));
        }
        ui::stroke_rect(ur.ctx, rr, th.corner_px * 0.5, 1.0, to_col(th.border));
    } else if c.kind == ui_control::CTRL_SLIDER {
        let track_h = max(4.0, c.rect.h * 0.30);
        let track_y = c.rect.y + (c.rect.h - track_h) * 0.5;
        ui::fill_rect(ur.ctx, ui::rect(c.rect.x, track_y, c.rect.w, track_h), 3.0, to_col(th.bg_normal));
        let span = max(0.0001, c.slider_max - c.slider_min);
        let frac = clamp((c.slider_val - c.slider_min) / span, 0.0, 1.0);
        ui::fill_rect(ur.ctx, ui::rect(c.rect.x, track_y, c.rect.w * frac, track_h), 3.0, to_col(th.accent));
        let knob_s = max(10.0, min(c.rect.h, 18.0));
        let kx = c.rect.x + clamp(c.rect.w * frac - knob_s * 0.5, 0.0, max(0.0, c.rect.w - knob_s));
        let ky = c.rect.y + (c.rect.h - knob_s) * 0.5;
        ui::fill_rect(ur.ctx, ui::rect(kx, ky, knob_s, knob_s), knob_s * 0.5, to_col(th.fg_text));
    } else if c.kind == ui_control::CTRL_CHECKBOX {
        let box_s = max(12.0, min(c.rect.h - 4.0, 20.0));
        let bx = c.rect.x + 2.0;
        let by = c.rect.y + (c.rect.h - box_s) * 0.5;
        ui::fill_rect(ur.ctx, ui::rect(bx, by, box_s, box_s), 3.0, to_col(th.bg_normal));
        if c.checked {
            ui::fill_rect(ur.ctx, ui::rect(bx + 3.0, by + 3.0, max(2.0, box_s - 6.0), max(2.0, box_s - 6.0)), 2.0, to_col(th.accent));
        }
        ui::stroke_rect(ur.ctx, ui::rect(bx, by, box_s, box_s), 3.0, 1.2, to_col(th.border));
        if c.text_len > 0 {
            ui::draw_text(ur.ctx, ui::rect(bx + box_s + 8.0, by, max(1.0, c.rect.w - box_s - 10.0), box_s + 2.0),
                          c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
    } else if c.kind == ui_control::CTRL_TAB_BAR {
        let tc = clamp(c.tab_count, 1, 16) as i64;
        let tw = c.rect.w / tc;
        for ti in tc {
            let tr = ui::rect(c.rect.x + ti * tw + 1.0, c.rect.y, max(1.0, tw - 2.0), c.rect.h);
            let bg = if ti == c.active_tab { th.accent } else { th.bg_normal };
            ui::fill_rect(ur.ctx, tr, 4.0, to_col(bg));
            ui::stroke_rect(ur.ctx, tr, 4.0, 1.0, to_col(th.border));
        }
    } else if c.kind == ui_control::CTRL_VIEWPORT_RECT {
        let tex = render3d::subviewport_texture(r3d, c.subviewport_id);
        if tex.id != 0 {
            ui::draw_image(ur.ctx, rr, ui::image_id(tex.id), ui::rgba(255, 255, 255, 255));
        } else {
            ui::fill_rect(ur.ctx, rr, 4.0, to_col(th.bg_panel));
        }
        ui::stroke_rect(ur.ctx, rr, 4.0, 1.5, to_col(th.accent));
    } else if c.kind == ui_control::CTRL_TEXT_INPUT {
        ui::fill_rect(ur.ctx, rr, 4.0, to_col(th.bg_normal));
        let bcol = if st == ui_theme::ST_FOCUSED { th.accent } else { th.border };
        ui::stroke_rect(ur.ctx, rr, 4.0, if st == ui_theme::ST_FOCUSED { 2.0 } else { 1.2 }, to_col(bcol));
        if c.text_len > 0 {
            let tr = ui::rect(c.rect.x + 6.0, c.rect.y + max(0.0, (c.rect.h - th.font_px) * 0.5), max(1.0, c.rect.w - 12.0), th.font_px + 4.0);
            ui::draw_text(ur.ctx, tr, c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
        let cx = min(c.rect.x + c.rect.w - 4.0, c.rect.x + 7.0 + c.caret_pos * (th.font_px * 0.52));
        ui::stroke_line(ur.ctx, cx, c.rect.y + 4.0, cx, c.rect.y + max(6.0, c.rect.h - 4.0), 1.5, to_col(th.accent));
    } else if c.kind == ui_control::CTRL_DROPDOWN {
        ui::fill_rect(ur.ctx, rr, 4.0, to_col(th.bg_normal));
        ui::stroke_rect(ur.ctx, rr, 4.0, 1.2, to_col(th.border));
        if c.text_len > 0 {
            let tr = ui::rect(c.rect.x + 6.0, c.rect.y + max(0.0, (c.rect.h - th.font_px) * 0.5), max(1.0, c.rect.w - 22.0), th.font_px + 4.0);
            ui::draw_text(ur.ctx, tr, c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
        let ax = c.rect.x + max(6.0, c.rect.w - 14.0);
        let ay = c.rect.y + c.rect.h * 0.42;
        ui::fill_triangle(ur.ctx, ax, ay, ax + 8.0, ay, ax + 4.0, ay + 6.0, to_col(th.fg_text));
    } else if c.kind == ui_control::CTRL_TREE_VIEW {
        ui::fill_rect(ur.ctx, rr, 3.0, to_col(th.bg_panel));
        ui::stroke_rect(ur.ctx, rr, 3.0, 1.0, to_col(th.border));
        let indent = (clamp(c.tree_depth, 0, 8) as f32) * 12.0;
        let ax = c.rect.x + 6.0 + indent;
        let ay = c.rect.y + c.rect.h * 0.5;
        if c.expanded {
            ui::fill_triangle(ur.ctx, ax, ay - 3.0, ax + 8.0, ay - 3.0, ax + 4.0, ay + 4.0, to_col(th.accent));
        } else {
            ui::fill_triangle(ur.ctx, ax, ay - 4.0, ax + 6.0, ay, ax, ay + 4.0, to_col(th.fg_text));
        }
        if c.text_len > 0 {
            let tr = ui::rect(ax + 12.0, c.rect.y + max(0.0, (c.rect.h - th.font_px) * 0.5), max(1.0, c.rect.w - indent - 20.0), th.font_px + 4.0);
            ui::draw_text(ur.ctx, tr, c.text[..c.text_len], ur.font, clear_bg, to_col(th.fg_text));
        }
    } else if c.kind == ui_control::CTRL_CANVAS_GRAPH {
        // Visual Node Graph Canvas: background grid + 2 connected Material/Blueprint nodes + Bezier wire!
        ui::fill_rect(ur.ctx, rr, 4.0, ui::rgba(22, 24, 30, 245));
        ui::stroke_rect(ur.ctx, rr, 4.0, 1.5, to_col(th.border));
        let gx_cnt = clamp((c.rect.w / 24.0) as i64, 1, 16);
        for gi in 1..gx_cnt {
            let gx = c.rect.x + gi * 24.0;
            ui::stroke_line(ur.ctx, gx, c.rect.y + 2.0, gx, c.rect.y + c.rect.h - 2.0, 1.0, ui::rgba(40, 44, 54, 160));
        }
        let n1 = ui::rect(c.rect.x + c.rect.w * 0.08, c.rect.y + c.rect.h * 0.22, max(24.0, c.rect.w * 0.32), max(22.0, c.rect.h * 0.44));
        let n2 = ui::rect(c.rect.x + c.rect.w * 0.58, c.rect.y + c.rect.h * 0.30, max(24.0, c.rect.w * 0.34), max(22.0, c.rect.h * 0.44));
        ui::fill_rect(ur.ctx, n1, 4.0, ui::rgba(46, 52, 66, 255));
        ui::fill_rect(ur.ctx, n2, 4.0, ui::rgba(46, 52, 66, 255));
        ui::stroke_rect(ur.ctx, n1, 4.0, 1.2, to_col(th.accent));
        ui::stroke_rect(ur.ctx, n2, 4.0, 1.2, to_col(th.accent));
        let p0x = n1.x + n1.w; let p0y = n1.y + n1.h * 0.5;
        let p1x = n2.x;        let p1y = n2.y + n2.h * 0.5;
        let span = max(12.0, (p1x - p0x) * 0.55);
        ui::stroke_curve(ur.ctx, p0x, p0y, p0x + span, p0y, p1x - span, p1y, p1x, p1y, 2.2, to_col(th.accent));
        ui::fill_circle(ur.ctx, ui::rect(p0x - 3.5, p0y - 3.5, 7.0, 7.0), ui::rgba(255, 200, 70, 255));
        ui::fill_circle(ur.ctx, ui::rect(p1x - 3.5, p1y - 3.5, 7.0, 7.0), ui::rgba(90, 230, 160, 255));
    } else if c.kind == ui_control::CTRL_TIMELINE {
        // Sequencer Timeline Scrubber: ruler ticks, keyframe diamonds, and live playhead bar!
        ui::fill_rect(ur.ctx, rr, 4.0, ui::rgba(26, 28, 34, 245));
        ui::stroke_rect(ur.ctx, rr, 4.0, 1.2, to_col(th.border));
        for ti in 1..8 {
            let tx = c.rect.x + c.rect.w * (ti / 8.0);
            ui::stroke_line(ur.ctx, tx, c.rect.y + 2.0, tx, c.rect.y + min(10.0, c.rect.h * 0.35), 1.0, ui::rgba(110, 120, 140, 200));
        }
        let span = max(0.0001, c.slider_max - c.slider_min);
        let frac = clamp((c.slider_val - c.slider_min) / span, 0.0, 1.0);
        let kx1 = c.rect.x + c.rect.w * 0.25;
        let kx2 = c.rect.x + c.rect.w * 0.70;
        let ky = c.rect.y + c.rect.h * 0.60;
        ui::fill_triangle(ur.ctx, kx1, ky - 4.0, kx1 + 4.0, ky + 3.0, kx1 - 4.0, ky + 3.0, ui::rgba(255, 205, 65, 255));
        ui::fill_triangle(ur.ctx, kx2, ky - 4.0, kx2 + 4.0, ky + 3.0, kx2 - 4.0, ky + 3.0, ui::rgba(255, 205, 65, 255));
        let px = c.rect.x + 2.0 + max(0.0, c.rect.w - 4.0) * frac;
        ui::stroke_line(ur.ctx, px, c.rect.y + 2.0, px, c.rect.y + max(4.0, c.rect.h - 2.0), 2.0, ui::rgba(245, 75, 75, 255));
    } else if c.kind == ui_control::CTRL_IMAGE_9SLICE {
        ui::fill_rect(ur.ctx, rr, th.corner_px, to_col(th.bg_panel));
        ui::stroke_rect(ur.ctx, rr, th.corner_px, 2.0, to_col(th.accent));
        let inner_r = ui::rect(c.rect.x + 4.0, c.rect.y + 4.0, max(1.0, c.rect.w - 8.0), max(1.0, c.rect.h - 8.0));
        ui::stroke_rect(ur.ctx, inner_r, max(0.0, th.corner_px - 2.0), 1.0, to_col(th.border));
    }

    if c.kind == ui_control::CTRL_SCROLL {
        ui::push_scissor(ur.ctx, rr);
    }
    for i in c.child_count {
        draw_node(ur, t, r3d, c.children[i], full_clip, depth + 1);
    }
    if c.kind == ui_control::CTRL_SCROLL {
        ui::push_scissor(ur.ctx, full_clip);
    }
}

// Render the full declarative `ui_control::Tree` directly onto the current GPU screen!
fn render_tree(ur: UiRenderer&, t: ui_control::Tree&, r3d: const render3d::Renderer3D&) {
    if !ur.ready || t.nodes.len == 0 { return; }
    let sz = gfx::screen_size();
    let scale = max(1.0, gfx::display_scale());
    let _ = ui::set_scale(ur.ctx, scale);
    let vw = sz.x / scale;
    let vh = sz.y / scale;
    ui_control::solve_layout(t, vw, vh);

    ui::input_begin(ur.ctx);
    ui::input_end(ur.ctx);

    var s = ui::style(ur.ctx);
    s.window.fixed_background = ui::style_item_color(ui::rgba(0, 0, 0, 0));
    s.window.padding = float2 { 0.0, 0.0 };
    s.window.border = 0.0;
    ui::set_style(ur.ctx, s);

    let full = ui::rect(0.0, 0.0, vw, vh);
    let flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BACKGROUND | ui::WINDOW_NO_INPUT;
    if ui::begin(ur.ctx, "KX_ControlUI_Canvas", full, flags) {
        ui::push_scissor(ur.ctx, full);
        draw_node(ur, t, r3d, 0, full, 0);
    }
    ui::end(ur.ctx);
    ui::render(ur.ctx);
}
