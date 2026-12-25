// Pure-K, KRun-safe Cascading UI Theme System (Godot Theme-aligned).
namespace ui_theme;

import std;

let ST_NORMAL:   i32 = 0;
let ST_HOVER:    i32 = 1;
let ST_PRESSED:  i32 = 2;
let ST_FOCUSED:  i32 = 3;
let ST_DISABLED: i32 = 4;

struct Rgba {
    r: u8 = 255,
    g: u8 = 255,
    b: u8 = 255,
    a: u8 = 255,
}

struct Theme {
    bg_panel:       Rgba = Rgba { r: 20,  g: 24,  b: 32,  a: 224 },
    bg_normal:      Rgba = Rgba { r: 36,  g: 42,  b: 54,  a: 240 },
    bg_hover:       Rgba = Rgba { r: 52,  g: 62,  b: 82,  a: 255 },
    bg_pressed:     Rgba = Rgba { r: 28,  g: 98,  b: 168, a: 255 },
    bg_focused:     Rgba = Rgba { r: 44,  g: 74,  b: 112, a: 255 },
    bg_disabled:    Rgba = Rgba { r: 28,  g: 30,  b: 36,  a: 160 },
    fg_text:        Rgba = Rgba { r: 238, g: 242, b: 248, a: 255 },
    fg_muted:       Rgba = Rgba { r: 148, g: 160, b: 178, a: 255 },
    accent:         Rgba = Rgba { r: 64,  g: 186, b: 255, a: 255 },
    border:         Rgba = Rgba { r: 84,  g: 98,  b: 122, a: 210 },
    padding_px:     f32  = 8.0,
    gap_px:         f32  = 6.0,
    corner_px:      f32  = 6.0,
    font_px:        f32  = 15.0,
}

fn state_bg(t: Theme, state: i32) -> Rgba {
    if state == ST_HOVER    { return t.bg_hover; }
    if state == ST_PRESSED  { return t.bg_pressed; }
    if state == ST_FOCUSED  { return t.bg_focused; }
    if state == ST_DISABLED { return t.bg_disabled; }
    return t.bg_normal;
}
