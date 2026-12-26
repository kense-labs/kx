// Pure-K 512x512 Vector, Anti-Aliased Typography & Decal PBR Texture Canvas Engine (KRun-safe).
// Gives KX built-in scenes AND any LLM via `.kxworld` / MCP crisp real lettering, European license
// plates, motorsport liveries, Italian cafe/shop signs, street plaques, road chevrons, and custom
// graphic decals without external image dependencies.
namespace tex_canvas;

import std;
import vec;
import math;

let CANVAS_SIZE: i32 = 512;

struct Canvas {
    w:      i32     = CANVAS_SIZE,
    h:      i32     = CANVAS_SIZE,
    pixels: u8[>..] = [],
}

struct StyleSpec {
    preset:      u8[32]  = [0; 32],
    preset_len:  i64     = 0,
    title:       u8[64]  = [0; 64],
    title_len:   i64     = 0,
    subtitle:    u8[64]  = [0; 64],
    sub_len:     i64     = 0,
    bg_color:    u8[4]   = [242, 240, 232, 255],
    accent:      u8[4]   = [190, 38, 28, 255],
    text_color:  u8[4]   = [24, 24, 28, 255],
    weathering:  f32     = 0.12,
    seed:        u32     = 1337,
}

fn clamp_u8(v: f32) -> u8 {
    return clamp(round(v), 0.0, 255.0) as u8;
}

fn hash_u32(x: u32) -> u32 {
    var v = x;
    v = (v ^ (v >> 16)) * 0x45d9f3b;
    v = (v ^ (v >> 16)) * 0x45d9f3b;
    v = v ^ (v >> 16);
    return v;
}

fn hash2(x: i32, y: i32, seed: u32) -> f32 {
    let h = hash_u32((x as u32) * 374761393 + (y as u32) * 668265263 + seed * 1442695041);
    return (h & 65535) as f32 / 65535.0;
}

// Formal canvas dimension, allocation & pixel byte-offset contracts (native K compiler + SMT verified).
fn clamp_canvas_dim(d: i32) -> i32
    ensures result >= 16 && result <= 4096
{
    if d < 16 { return 16; }
    if d > 4096 { return 4096; }
    return d;
}

fn canvas_byte_size(w: i64, h: i64) -> i64
    requires w >= 16 && w <= 4096 && h >= 16 && h <= 4096
    ensures result >= 1024 && result <= 67108864
{
    return w * h * 4;
}

fn pixel_byte_offset(x: i64, y: i64, w: i64, h: i64) -> i64
    requires w >= 16 && w <= 4096 && h >= 16 && h <= 4096 && x >= 0 && x < w && y >= 0 && y < h
    ensures result >= 0 && result <= 67108860
{
    return (y * w + x) * 4;
}

fn init(c: Canvas&, w: i32 = CANVAS_SIZE, h: i32 = CANVAS_SIZE, bg: u8[4] = [255, 255, 255, 255]) {
    c.w = clamp_canvas_dim(w);
    c.h = clamp_canvas_dim(h);
    let total: i64 = canvas_byte_size(c.w, c.h);
    c.pixels.resize(total, 255);
    var i: i64 = 0;
    while i < total {
        c.pixels[i + 0] = bg[0];
        c.pixels[i + 1] = bg[1];
        c.pixels[i + 2] = bg[2];
        c.pixels[i + 3] = bg[3];
        i += 4;
    }
}

fn blend_px(c: Canvas&, x: i32, y: i32, col: u8[4], cov: f32) {
    if c.w < 16 || c.w > 4096 || c.h < 16 || c.h > 4096 { return; }
    if x < 0 || y < 0 || x >= c.w || y >= c.h { return; }
    let a = clamp(cov * (col[3] / 255.0), 0.0, 1.0);
    if a <= 0.001 { return; }
    let idx: i64 = pixel_byte_offset(x, y, c.w, c.h);
    let inv = 1.0 - a;
    c.pixels[idx + 0] = clamp_u8(c.pixels[idx + 0] * inv + col[0] * a);
    c.pixels[idx + 1] = clamp_u8(c.pixels[idx + 1] * inv + col[1] * a);
    c.pixels[idx + 2] = clamp_u8(c.pixels[idx + 2] * inv + col[2] * a);
    c.pixels[idx + 3] = 255;
}

fn fill_rect(c: Canvas&, x0: i32, y0: i32, x1: i32, y1: i32, col: u8[4]) {
    let lx = max(0, x0);
    let ly = max(0, y0);
    let rx = min(c.w, x1);
    let ry = min(c.h, y1);
    for y in ly..ry {
        for x in lx..rx {
            blend_px(c, x, y, col, 1.0);
        }
    }
}

fn fill_gradient_v(c: Canvas&, x0: i32, y0: i32, x1: i32, y1: i32, top: u8[4], bot: u8[4]) {
    let lx = max(0, x0);
    let ly = max(0, y0);
    let rx = min(c.w, x1);
    let ry = min(c.h, y1);
    let span: f32 = max(1, y1 - y0);
    for y in ly..ry {
        let t = clamp((y - y0) / span, 0.0, 1.0);
        let col: u8[4] = [
            clamp_u8(top[0] * (1.0 - t) + bot[0] * t),
            clamp_u8(top[1] * (1.0 - t) + bot[1] * t),
            clamp_u8(top[2] * (1.0 - t) + bot[2] * t),
            clamp_u8(top[3] * (1.0 - t) + bot[3] * t),
        ];
        for x in lx..rx {
            blend_px(c, x, y, col, 1.0);
        }
    }
}

fn fill_round_rect(c: Canvas&, x0: f32, y0: f32, x1: f32, y1: f32, rad: f32, col: u8[4]) {
    let cx = (x0 + x1) * 0.5;
    let cy = (y0 + y1) * 0.5;
    let hx = max(1.0, (x1 - x0) * 0.5 - rad);
    let hy = max(1.0, (y1 - y0) * 0.5 - rad);
    let lx = max(0, (floor(x0) as i32) - 2);
    let ly = max(0, (floor(y0) as i32) - 2);
    let rx = min(c.w, (ceil(x1) as i32) + 2);
    let ry = min(c.h, (ceil(y1) as i32) + 2);
    for y in ly..ry {
        let fy: f32 = y + 0.5;
        let qy = abs(fy - cy) - hy;
        for x in lx..rx {
            let fx: f32 = x + 0.5;
            let qx = abs(fx - cx) - hx;
            let ox = max(qx, 0.0);
            let oy = max(qy, 0.0);
            let sd = sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0.0) - rad;
            if sd < 1.2 {
                let cov = clamp(0.5 - sd * 0.75, 0.0, 1.0);
                blend_px(c, x, y, col, cov);
            }
        }
    }
}

fn stroke_round_rect(c: Canvas&, x0: f32, y0: f32, x1: f32, y1: f32, rad: f32, thick: f32, col: u8[4]) {
    let cx = (x0 + x1) * 0.5;
    let cy = (y0 + y1) * 0.5;
    let hx = max(1.0, (x1 - x0) * 0.5 - rad);
    let hy = max(1.0, (y1 - y0) * 0.5 - rad);
    let half_t = max(0.75, thick * 0.5);
    let margin = (ceil(half_t) as i32) + 2;
    let lx = max(0, (floor(x0) as i32) - margin);
    let ly = max(0, (floor(y0) as i32) - margin);
    let rx = min(c.w, (ceil(x1) as i32) + margin);
    let ry = min(c.h, (ceil(y1) as i32) + margin);
    for y in ly..ry {
        let fy: f32 = y + 0.5;
        let qy = abs(fy - cy) - hy;
        for x in lx..rx {
            let fx: f32 = x + 0.5;
            let qx = abs(fx - cx) - hx;
            let ox = max(qx, 0.0);
            let oy = max(qy, 0.0);
            let sd = abs(sqrt(ox * ox + oy * oy) + min(max(qx, qy), 0.0) - rad) - half_t;
            if sd < 1.2 {
                let cov = clamp(0.5 - sd * 0.80, 0.0, 1.0);
                blend_px(c, x, y, col, cov);
            }
        }
    }
}

fn fill_circle(c: Canvas&, cx: f32, cy: f32, r: f32, col: u8[4]) {
    let lx = max(0, (floor(cx - r) as i32) - 2);
    let ly = max(0, (floor(cy - r) as i32) - 2);
    let rx = min(c.w, (ceil(cx + r) as i32) + 2);
    let ry = min(c.h, (ceil(cy + r) as i32) + 2);
    for y in ly..ry {
        let dy = (y + 0.5) - cy;
        for x in lx..rx {
            let dx = (x + 0.5) - cx;
            let sd = sqrt(dx * dx + dy * dy) - r;
            if sd < 1.2 {
                blend_px(c, x, y, col, clamp(0.5 - sd * 0.85, 0.0, 1.0));
            }
        }
    }
}

fn draw_capsule(c: Canvas&, ax: f32, ay: f32, bx: f32, by: f32, r: f32, col: u8[4]) {
    let lx = max(0, (floor(min(ax, bx) - r) as i32) - 2);
    let ly = max(0, (floor(min(ay, by) - r) as i32) - 2);
    let rx = min(c.w, (ceil(max(ax, bx) + r) as i32) + 2);
    let ry = min(c.h, (ceil(max(ay, by) + r) as i32) + 2);
    let abx = bx - ax;
    let aby = by - ay;
    let ab2 = max(abx * abx + aby * aby, 0.0001);
    for y in ly..ry {
        let py = (y + 0.5) - ay;
        for x in lx..rx {
            let px = (x + 0.5) - ax;
            let h = clamp((px * abx + py * aby) / ab2, 0.0, 1.0);
            let dx = px - abx * h;
            let dy = py - aby * h;
            let sd = sqrt(dx * dx + dy * dy) - r;
            if sd < 1.2 {
                blend_px(c, x, y, col, clamp(0.5 - sd * 0.85, 0.0, 1.0));
            }
        }
    }
}

fn draw_checker(c: Canvas&, x0: i32, y0: i32, x1: i32, y1: i32, cell: i32, a: u8[4], b: u8[4]) {
    let sz = max(2, cell);
    let lx = max(0, x0);
    let ly = max(0, y0);
    let rx = min(c.w, x1);
    let ry = min(c.h, y1);
    for y in ly..ry {
        let cy = (y - y0) / sz;
        for x in lx..rx {
            let cx = (x - x0) / sz;
            let col = if ((cx + cy) & 1) == 0 { a } else { b };
            blend_px(c, x, y, col, 1.0);
        }
    }
}

fn add_weathering(c: Canvas&, amount: f32, seed: u32, bottom_grime: f32 = 0.0) {
    let amt = clamp(amount, 0.0, 0.75);
    if amt < 0.005 && bottom_grime < 0.005 { return; }
    let wf: f32 = c.w;
    let hf: f32 = c.h;
    for y in c.h {
        let yn = y / hf;
        let grime_y = if bottom_grime > 0.01 { clamp((yn - 0.62) / 0.38, 0.0, 1.0) * bottom_grime } else { 0.0 };
        for x in c.w {
            let n1 = hash2(x, y, seed) - 0.5;
            let n2 = hash2(x / 4, y / 4, seed + 17) - 0.5;
            let n3 = hash2(x / 12, y / 12, seed + 53);
            let idx: i64 = ((y as i64) * c.w + x) * 4;
            let delta = (n1 * 0.55 + n2 * 0.45) * amt * 52.0;
            let vx = (x / wf - 0.5) * 2.0;
            let vy = (yn - 0.5) * 2.0;
            let vig = 1.0 - clamp((vx * vx + vy * vy) * 0.08 * amt, 0.0, 0.16);
            var r = c.pixels[idx + 0] * vig + delta;
            var g = c.pixels[idx + 1] * vig + delta;
            var b = c.pixels[idx + 2] * vig + delta;
            if grime_y > 0.005 {
                let splat = clamp(grime_y * (0.45 + n3 * 0.95), 0.0, 0.72);
                r = r * (1.0 - splat) + 52.0 * splat;
                g = g * (1.0 - splat) + 46.0 * splat;
                b = b * (1.0 - splat) + 38.0 * splat;
            }
            c.pixels[idx + 0] = clamp_u8(r);
            c.pixels[idx + 1] = clamp_u8(g);
            c.pixels[idx + 2] = clamp_u8(b);
        }
    }
}

// --- Clean 5x7 Bold Uppercase + Digits + Punctuation Glyph Bitmap Table ---
fn pack_glyph(r0: u64, r1: u64, r2: u64, r3: u64, r4: u64, r5: u64, r6: u64) -> u64 {
    return r0 | (r1 << 5) | (r2 << 10) | (r3 << 15) | (r4 << 20) | (r5 << 25) | (r6 << 30);
}

// Each glyph returns 7 rows of 5 bits packed into a u64 (row 0 in bits 0..4, ..., row 6 in bits 30..34).
fn glyph_rows(ch: u8) -> u64 {
    var c = ch;
    if c >= 'a' && c <= 'z' { c = c - 32; }
    if c == 'A' { return pack_glyph(0x04, 0x0A, 0x11, 0x11, 0x1F, 0x11, 0x11); }
    if c == 'B' { return pack_glyph(0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E); }
    if c == 'C' { return pack_glyph(0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E); }
    if c == 'D' { return pack_glyph(0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C); }
    if c == 'E' { return pack_glyph(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F); }
    if c == 'F' { return pack_glyph(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10); }
    if c == 'G' { return pack_glyph(0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F); }
    if c == 'H' { return pack_glyph(0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11); }
    if c == 'I' { return pack_glyph(0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E); }
    if c == 'J' { return pack_glyph(0x07, 0x02, 0x02, 0x02, 0x12, 0x12, 0x0C); }
    if c == 'K' { return pack_glyph(0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11); }
    if c == 'L' { return pack_glyph(0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F); }
    if c == 'M' { return pack_glyph(0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11); }
    if c == 'N' { return pack_glyph(0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11); }
    if c == 'O' { return pack_glyph(0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E); }
    if c == 'P' { return pack_glyph(0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10); }
    if c == 'Q' { return pack_glyph(0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D); }
    if c == 'R' { return pack_glyph(0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11); }
    if c == 'S' { return pack_glyph(0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E); }
    if c == 'T' { return pack_glyph(0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04); }
    if c == 'U' { return pack_glyph(0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E); }
    if c == 'V' { return pack_glyph(0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04); }
    if c == 'W' { return pack_glyph(0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11); }
    if c == 'X' { return pack_glyph(0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11); }
    if c == 'Y' { return pack_glyph(0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04); }
    if c == 'Z' { return pack_glyph(0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F); }
    if c == '0' { return pack_glyph(0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E); }
    if c == '1' { return pack_glyph(0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E); }
    if c == '2' { return pack_glyph(0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F); }
    if c == '3' { return pack_glyph(0x1E, 0x01, 0x01, 0x0E, 0x01, 0x01, 0x1E); }
    if c == '4' { return pack_glyph(0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02); }
    if c == '5' { return pack_glyph(0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E); }
    if c == '6' { return pack_glyph(0x0E, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x0E); }
    if c == '7' { return pack_glyph(0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08); }
    if c == '8' { return pack_glyph(0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E); }
    if c == '9' { return pack_glyph(0x0E, 0x11, 0x11, 0x0F, 0x01, 0x01, 0x0E); }
    if c == '-' { return pack_glyph(0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00); }
    if c == '.' { return pack_glyph(0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C); }
    if c == ':' { return pack_glyph(0x00, 0x00, 0x04, 0x00, 0x00, 0x04, 0x00); }
    if c == '/' { return pack_glyph(0x01, 0x02, 0x04, 0x04, 0x08, 0x10, 0x00); }
    if c == '#' { return pack_glyph(0x00, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x00); }
    if c == '&' { return pack_glyph(0x0C, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0D); }
    if c == '!' { return pack_glyph(0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04); }
    if c == '\'' { return pack_glyph(0x04, 0x04, 0x08, 0x00, 0x00, 0x00, 0x00); }
    if c == '*' || c == 0xB7 { return pack_glyph(0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00); }
    if c == '>' { return pack_glyph(0x10, 0x08, 0x04, 0x02, 0x04, 0x08, 0x10); }
    return 0;
}

// Decode next ASCII or common Latin-1 UTF-8 char; returns (base_ascii, accent_kind: 0=none,1=grave,2=acute).
fn next_char(s: const u8[:], pos: i64&) -> u8, i32 {
    if pos >= s.len { return 0, 0; }
    let b0 = s[pos];
    pos += 1;
    if b0 == 0xC3 && pos < s.len {
        let b1 = s[pos];
        pos += 1;
        if b1 == 0x80 || b1 == 0xA0 { return 'A', 1; } // À à
        if b1 == 0x81 || b1 == 0xA1 { return 'A', 2; } // Á á
        if b1 == 0x88 || b1 == 0xA8 { return 'E', 1; } // È è
        if b1 == 0x89 || b1 == 0xA9 { return 'E', 2; } // É é
        if b1 == 0x8C || b1 == 0xAC { return 'I', 1; } // Ì ì
        if b1 == 0x92 || b1 == 0xB2 { return 'O', 1; } // Ò ò
        if b1 == 0x99 || b1 == 0xB9 { return 'U', 1; } // Ù ù
        return ' ', 0;
    }
    if b0 == 0xC2 && pos < s.len {
        let b1 = s[pos];
        pos += 1;
        if b1 == 0xB7 { return '*', 0; } // · middle dot
        return ' ', 0;
    }
    return b0, 0;
}

fn count_glyphs(s: const u8[:]) -> i64 {
    var p: i64 = 0;
    var n: i64 = 0;
    while p < s.len {
        let _ch, _ac = next_char(s, p);
        n += 1;
    }
    return n;
}

// Render crisp smooth-cornered stroke-interpolated typography (looks clean at any scale, ZERO blocky pixel stair-stepping!).
fn draw_glyph(c: Canvas&, ch: u8, accent: i32, ox: f32, oy: f32, scale_x: f32, scale_y: f32, col: u8[4]) {
    let bits = glyph_rows(ch);
    let rad = max(0.85, min(scale_x, scale_y) * 0.43);
    if bits != 0 {
        for r in 7 {
            let row = (bits >> ((r * 5) as u64)) & 0x1F;
            for col_i in 5 {
                let on = ((row >> ((4 - col_i) as u64)) & 1) != 0;
                if !on { continue; }
                let px = ox + (col_i + 0.5) * scale_x;
                let py = oy + (r + 0.5) * scale_y;
                fill_circle(c, px, py, rad, col);
                // Smoothly bridge adjacent horizontal, vertical, and diagonal stroke pixels with capsules!
                if col_i + 1 < 5 && ((row >> ((3 - col_i) as u64)) & 1) != 0 {
                    draw_capsule(c, px, py, px + scale_x, py, rad * 0.96, col);
                }
                if r + 1 < 7 {
                    let nrow = (bits >> (((r + 1) * 5) as u64)) & 0x1F;
                    if ((nrow >> ((4 - col_i) as u64)) & 1) != 0 {
                        draw_capsule(c, px, py, px, py + scale_y, rad * 0.96, col);
                    }
                    if col_i + 1 < 5 && ((nrow >> ((3 - col_i) as u64)) & 1) != 0 {
                        draw_capsule(c, px, py, px + scale_x, py + scale_y, rad * 0.88, col);
                    }
                    if col_i > 0 && ((nrow >> ((5 - col_i) as u64)) & 1) != 0 {
                        draw_capsule(c, px, py, px - scale_x, py + scale_y, rad * 0.88, col);
                    }
                }
            }
        }
    }
    if accent == 1 {
        draw_capsule(c, ox + scale_x * 0.9, oy - scale_y * 1.45, ox + scale_x * 3.7, oy - scale_y * 0.35, max(2.8, rad * 1.25), col);
    } else if accent == 2 {
        draw_capsule(c, ox + scale_x * 3.9, oy - scale_y * 1.45, ox + scale_x * 1.1, oy - scale_y * 0.35, max(2.8, rad * 1.25), col);
    }
}

fn draw_text_centered(c: Canvas&, text: const u8[:], cx: f32, cy: f32, max_w: f32, glyph_h: f32,
                      col: u8[4], tracking: f32 = 1.28, shadow: bool = false) {
    let n = count_glyphs(text);
    if n <= 0 { return; }
    var sy = glyph_h / 7.0;
    var sx = sy * 0.86;
    let step_unit = 5.0 + tracking;
    let raw_w = n * step_unit * sx - tracking * sx;
    if raw_w > max_w && raw_w > 1.0 {
        let shrink = max_w / raw_w;
        sx *= shrink;
        sy *= max(0.68, shrink);
    }
    let total_w = n * step_unit * sx - tracking * sx;
    let start_x = cx - total_w * 0.5;
    let start_y = cy - (sy * 7.0) * 0.5;
    if shadow {
        let sh_col: u8[4] = [10, 10, 14, 145];
        var p0: i64 = 0;
        var k0: i64 = 0;
        while p0 < text.len {
            let ch, ac = next_char(text, p0);
            let gx = start_x + k0 * step_unit * sx + max(1.5, sx * 0.25);
            draw_glyph(c, ch, ac, gx, start_y + max(1.8, sy * 0.28), sx, sy, sh_col);
            k0 += 1;
        }
    }
    var p: i64 = 0;
    var k: i64 = 0;
    while p < text.len {
        let ch, ac = next_char(text, p);
        let gx = start_x + k * step_unit * sx;
        draw_glyph(c, ch, ac, gx, start_y, sx, sy, col);
        k += 1;
    }
}

// --- Built-In High-Craft Graphic Presets + Universal LLM Custom Texture Generator ---

fn render_eu_plate(c: Canvas&, title: const u8[:], country: const u8[:], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, [246, 248, 252, 255]);
    // High-contrast reflective retro-white aluminum plate background (crisp readability even in bumper shadow!)
    fill_gradient_v(c, 0, 0, 512, 512, [252, 253, 255, 255], [232, 236, 242, 255]);
    // Outer stamped black rim border
    stroke_round_rect(c, 12.0, 26.0, 500.0, 486.0, 22.0, 16.0, [14, 16, 20, 255]);
    // Royal-blue EU left vertical band
    fill_round_rect(c, 22.0, 36.0, 96.0, 476.0, 10.0, [18, 60, 164, 255]);
    fill_rect(c, 74, 36, 98, 476, [18, 60, 164, 255]);
    // 12 EU gold stars circle
    for s in 12 {
        let fs: f32 = s;
        let a: f32 = fs * 0.52359877;
        let sx = 59.0 + cos(a) * 23.0;
        let sy = 152.0 + sin(a) * 23.0;
        fill_circle(c, sx, sy, 4.2, [248, 208, 44, 255]);
    }
    let cc = if country.len > 0 { country } else { "D" };
    draw_text_centered(c, cc, 59.0, 382.0, 54.0, 92.0, [250, 252, 255, 255], 1.0, true);
    // Bold DIN-proportioned embossed registration characters with crisp high-contrast ink for sharp distance legibility!
    let plate = if title.len > 0 { title } else { "KX-07 WRC" };
    draw_text_centered(c, plate, 300.0, 258.0, 388.0, 310.0, [6, 8, 12, 255], 1.36, true);
    // Subtle corner mounting bolt caps
    fill_circle(c, 128.0, 82.0, 7.0, [164, 168, 174, 255]);
    fill_circle(c, 468.0, 82.0, 7.0, [164, 168, 174, 255]);
    fill_circle(c, 128.0, 430.0, 7.0, [164, 168, 174, 255]);
    fill_circle(c, 468.0, 430.0, 7.0, [164, 168, 174, 255]);
    add_weathering(c, max(0.04, weathering * 0.38), seed, 0.12);
}

fn render_rally_door(c: Canvas&, num_txt: const u8[:], team_txt: const u8[:], accent: u8[4], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, [248, 248, 246, 255]);
    fill_gradient_v(c, 0, 0, 512, 512, [252, 252, 250, 255], [234, 236, 240, 255]);
    // Bold FIA motorsport top crimson header bar + dark footer bar
    fill_rect(c, 14, 14, 498, 136, accent);
    fill_rect(c, 14, 414, 498, 498, [16, 18, 24, 255]);
    stroke_round_rect(c, 12.0, 12.0, 500.0, 500.0, 14.0, 14.0, [16, 18, 24, 255]);
    let hdr = if team_txt.len > 0 { team_txt } else { "KX RACING" };
    draw_text_centered(c, hdr, 256.0, 76.0, 444.0, 82.0, [254, 254, 252, 255], 1.24, true);
    let num = if num_txt.len > 0 { num_txt } else { "07" };
    draw_text_centered(c, num, 256.0, 276.0, 410.0, 252.0, [8, 10, 14, 255], 1.30, true);
    draw_text_centered(c, "WRC", 256.0, 456.0, 320.0, 58.0, [250, 206, 52, 255], 1.40, true);
    add_weathering(c, max(0.05, weathering * 0.45), seed, 0.14);
}

fn render_rally_banner(c: Canvas&, title: const u8[:], accent: u8[4], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, [10, 12, 16, 255]);
    fill_gradient_v(c, 0, 0, 512, 512, [14, 16, 22, 255], [8, 10, 14, 255]);
    fill_rect(c, 0, 434, 512, 504, accent);
    draw_checker(c, 0, 0, 38, 434, 22, accent, [244, 246, 250, 255]);
    draw_checker(c, 474, 0, 512, 434, 22, accent, [244, 246, 250, 255]);
    // Bold high-contrast pure-white motorsport sunstrip lettering with generous A-pillar margin!
    let txt = if title.len > 0 { title } else { "KX MOTORSPORT" };
    draw_text_centered(c, txt, 256.0, 212.0, 366.0, 278.0, [255, 255, 255, 255], 1.22, true);
    add_weathering(c, weathering * 0.4, seed, 0.0);
}

fn render_rally_chevron(c: Canvas&, title: const u8[:], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, [236, 188, 24, 255]);
    fill_gradient_v(c, 0, 0, 512, 512, [244, 196, 30, 255], [216, 166, 18, 255]);
    stroke_round_rect(c, 16.0, 16.0, 496.0, 496.0, 20.0, 20.0, [18, 20, 22, 255]);
    // Bold reflective black chevron arrow pointing left/right
    let ch_col: u8[4] = [18, 20, 24, 255];
    draw_capsule(c, 148.0, 256.0, 286.0, 96.0, 34.0, ch_col);
    draw_capsule(c, 148.0, 256.0, 286.0, 416.0, 34.0, ch_col);
    draw_capsule(c, 272.0, 256.0, 398.0, 110.0, 28.0, ch_col);
    draw_capsule(c, 272.0, 256.0, 398.0, 402.0, 28.0, ch_col);
    if title.len > 0 {
        draw_text_centered(c, title, 256.0, 456.0, 360.0, 38.0, ch_col, 1.3, false);
    }
    fill_circle(c, 58.0, 58.0, 8.0, [120, 124, 128, 255]);
    fill_circle(c, 454.0, 58.0, 8.0, [120, 124, 128, 255]);
    fill_circle(c, 58.0, 454.0, 8.0, [120, 124, 128, 255]);
    fill_circle(c, 454.0, 454.0, 8.0, [120, 124, 128, 255]);
    add_weathering(c, max(0.18, weathering), seed, 0.22);
}

fn render_cafe_sign(c: Canvas&, title: const u8[:], subtitle: const u8[:], bg: u8[4], accent: u8[4],
                    text_col: u8[4], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, bg);
    let dark_bot: u8[4] = [
        clamp_u8(bg[0] * 0.72), clamp_u8(bg[1] * 0.72), clamp_u8(bg[2] * 0.72), 255,
    ];
    fill_gradient_v(c, 0, 0, 512, 512, bg, dark_bot);
    // Bold antique-gold Mediterranean carved wooden frame (zero thin-line wide-shot aliasing!)
    stroke_round_rect(c, 16.0, 16.0, 496.0, 496.0, 22.0, 18.0, accent);
    stroke_round_rect(c, 40.0, 40.0, 472.0, 472.0, 14.0, 8.0, accent);
    // Corner gold rosettes
    fill_circle(c, 58.0, 58.0, 9.0, accent);
    fill_circle(c, 454.0, 58.0, 9.0, accent);
    fill_circle(c, 58.0, 454.0, 9.0, accent);
    fill_circle(c, 454.0, 454.0, 9.0, accent);
    // Bold high-contrast Cafe Name + luminous antique-gold divider rule + crisp Subtitle!
    let main_t = if title.len > 0 { title } else { "CAFF\xC3\x88 LA PIAZZA" };
    draw_text_centered(c, main_t, 256.0, 206.0, 424.0, 136.0, text_col, 1.24, true);
    draw_capsule(c, 84.0, 294.0, 428.0, 294.0, 6.0, accent);
    fill_circle(c, 256.0, 294.0, 10.0, accent);
    let sub_t = if subtitle.len > 0 { subtitle } else { "ESPRESSO * GELATO" };
    draw_text_centered(c, sub_t, 256.0, 382.0, 408.0, 82.0, accent, 1.32, true);
    add_weathering(c, max(0.04, weathering * 0.45), seed, 0.0);
}

fn render_shop_sign(c: Canvas&, title: const u8[:], subtitle: const u8[:], bg: u8[4], accent: u8[4],
                    text_col: u8[4], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, bg);
    let bot: u8[4] = [
        clamp_u8(bg[0] * 0.88), clamp_u8(bg[1] * 0.88), clamp_u8(bg[2] * 0.86), 255,
    ];
    fill_gradient_v(c, 0, 0, 512, 512, bg, bot);
    stroke_round_rect(c, 16.0, 22.0, 496.0, 490.0, 18.0, 16.0, accent);
    stroke_round_rect(c, 36.0, 42.0, 476.0, 470.0, 10.0, 5.0, text_col);
    let main_t = if title.len > 0 { title } else { "PANETTERIA" };
    draw_text_centered(c, main_t, 256.0, 204.0, 432.0, 148.0, text_col, 1.24, true);
    draw_capsule(c, 78.0, 300.0, 434.0, 300.0, 5.0, accent);
    let sub_t = if subtitle.len > 0 { subtitle } else { "FORNO ANTICO 1924" };
    draw_text_centered(c, sub_t, 256.0, 384.0, 408.0, 70.0, accent, 1.32, true);
    add_weathering(c, max(0.05, weathering * 0.45), seed, 0.0);
}

fn render_street_plaque(c: Canvas&, title: const u8[:], subtitle: const u8[:], weathering: f32, seed: u32) {
    // Classic Italian deep obsidian-navy enameled street plaque with bright white lettering & antique gold frame (ZERO sunlight washout!)
    init(c, CANVAS_SIZE, CANVAS_SIZE, [12, 16, 26, 255]);
    fill_gradient_v(c, 0, 0, 512, 512, [16, 22, 34, 255], [8, 12, 20, 255]);
    let gold: u8[4] = [244, 208, 98, 255];
    let ivory: u8[4] = [255, 254, 248, 255];
    stroke_round_rect(c, 14.0, 20.0, 498.0, 492.0, 14.0, 18.0, gold);
    stroke_round_rect(c, 38.0, 44.0, 474.0, 468.0, 8.0, 5.0, ivory);
    let main_t = if title.len > 0 { title } else { "VIA DEL SOLE" };
    draw_text_centered(c, main_t, 256.0, 206.0, 436.0, 166.0, ivory, 1.24, true);
    if subtitle.len > 0 {
        draw_text_centered(c, subtitle, 256.0, 376.0, 404.0, 74.0, gold, 1.32, true);
    }
    add_weathering(c, max(0.03, weathering * 0.20), seed, 0.0);
}

fn render_container_stencil(c: Canvas&, title: const u8[:], subtitle: const u8[:], bg: u8[4],
                            accent: u8[4], text_col: u8[4], weathering: f32, seed: u32) {
    init(c, CANVAS_SIZE, CANVAS_SIZE, bg);
    // Subtle vertical corrugated metal shading ribs
    for x in 512 {
        let wave = sin((x as f32) * 0.2454) * 14.0;
        let col: u8[4] = [
            clamp_u8(bg[0] + wave), clamp_u8(bg[1] + wave), clamp_u8(bg[2] + wave), 255,
        ];
        for y in 512 {
            let idx: i64 = (y * 512 + x) * 4;
            c.pixels[idx + 0] = col[0];
            c.pixels[idx + 1] = col[1];
            c.pixels[idx + 2] = col[2];
            c.pixels[idx + 3] = 255;
        }
    }
    fill_rect(c, 0, 420, 512, 480, accent);
    draw_checker(c, 0, 420, 512, 444, 24, [24, 24, 26, 255], accent);
    let main_t = if title.len > 0 { title } else { "KX-04" };
    draw_text_centered(c, main_t, 256.0, 178.0, 410.0, 132.0, text_col, 1.35, true);
    let sub_t = if subtitle.len > 0 { subtitle } else { "CARGO LOGISTICS" };
    draw_text_centered(c, sub_t, 256.0, 318.0, 410.0, 56.0, text_col, 1.32, true);
    add_weathering(c, max(0.24, weathering), seed, 0.26);
}

fn generate_style(c: Canvas&, spec: const StyleSpec&) {
    let preset = spec.preset[..spec.preset_len];
    let title = spec.title[..spec.title_len];
    let sub = spec.subtitle[..spec.sub_len];
    if preset == "eu_plate" {
        render_eu_plate(c, title, sub, spec.weathering, spec.seed);
    } else if preset == "rally_door" {
        render_rally_door(c, title, sub, spec.accent, spec.weathering, spec.seed);
    } else if preset == "rally_banner" {
        render_rally_banner(c, title, spec.accent, spec.weathering, spec.seed);
    } else if preset == "rally_chevron" {
        render_rally_chevron(c, title, spec.weathering, spec.seed);
    } else if preset == "cafe_sign" {
        render_cafe_sign(c, title, sub, spec.bg_color, spec.accent, spec.text_color, spec.weathering, spec.seed);
    } else if preset == "shop_sign" {
        render_shop_sign(c, title, sub, spec.bg_color, spec.accent, spec.text_color, spec.weathering, spec.seed);
    } else if preset == "street_plaque" {
        render_street_plaque(c, title, sub, spec.weathering, spec.seed);
    } else if preset == "container_stencil" {
        render_container_stencil(c, title, sub, spec.bg_color, spec.accent, spec.text_color, spec.weathering, spec.seed);
    } else {
        // Universal LLM custom graphic/sign/poster canvas
        render_shop_sign(c, title, sub, spec.bg_color, spec.accent, spec.text_color, spec.weathering, spec.seed);
    }
}
