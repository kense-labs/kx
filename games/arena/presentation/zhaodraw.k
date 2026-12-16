namespace zhaodraw;
import games.arena.presentation.zhao;
import gfx;
import ui;
import math;
import games.arena.presentation.stride;
import games.arena.presentation.regalia;
import games.arena.presentation.registration;
import games.arena.presentation.brace;
import games.arena.presentation.aura;
import games.arena.domain.technique;
import engine.domain.timing;

// Cache rotations of the painted layer only. All poses use the same
// artwork and pivot in local space, including the translucent echo.
let size:  i64 = 320;
let count: i64 = 96;
var sheet = gfx::Texture { 0 };
fn init() {
    let tex = gfx::load_texture("assets/regalia.png", 0);
    defer gfx::release(tex);
    var src: u8[>..] = [];
    src.resize(1681 * 935 * 4, 0);
    assert(gfx::read_texture(tex, gfx::Region {}, src));
    var pixels: u8[>..] = [];
    pixels.resize(size * size * count * 4, 0);
    let rate = (regalia::end[2] - 24) / 312.0;
    for i in count {
        let a = i * 6.283185307 / count;
        let co = cos(a); let si = sin(a);
        for y in size {
            for x in size {
                let dx = x - size / 2; let dy = y - size / 2;
                let v = dy * co - dx * si;
                if v < -21 || v > 21 { continue; }
                let p = regalia::texel(src, 2, (dx * co + dy * si + 156) * rate, v * rate * 0.78);
                if p < 0 { continue; }
                let q = ((i / 12 * size + y) * 12 * size + i % 12 * size + x) * 4;
                for ch in 4 { pixels[q + ch] = src[p + ch]; }
            }
        }
    }
    sheet = gfx::texture2d(12 * size, 8 * size);
    assert(gfx::update_texture(sheet, pixels));
}
fn layer(c: ui::Context, x: i64, y: i64, h: i64, dir: i64, angle: i64, depth: i64, tint: ui::Color) {
    let f = ((if dir == 1 { angle } else { count / 2 - angle }) + count * 12) % count;
    let image = ui::subimage_id(sheet.id, 3840, 2560, ui::rect(f % 12 * size, f / 12 * size, size, size));
    let w = regalia::span[2] * h * size / (176 * 312);
    let v = w * depth / 100;
    ui::draw_image(c, ui::rect(x - w / 2, y - v / 2, w, v), image, tint);
}
fn draw(c: ui::Context, x: i64, foot: i64, h: i64, dir: i64, age: i64, mode: i64, pose: i64, tint: ui::Color) {
    let ice = ui::rgb(97, 217, 255);
    if mode == technique::FIRST {
        if age < zhao::release {
            brace::draw(c, 10, x, foot, h, dir, tint, true);
            let cx = x + dir * 103 * h / 440;
            let cy = foot - 348 * h / 440;
            let t = max(0, age);
            let angle = zhao::spin(t);
            for i in [3, 2, 1] { layer(c, cx, cy, h, dir, angle - i * 5, 78, aura::fade(ice, 94 - i * 24)); }
            aura::ribbon(c, cx, cy, dir, h * 92 / 100, h * 72 / 100, angle * 6.283185307 / count, -1.8, 4, ice, 146);
            layer(c, cx, cy, h, dir, angle, 78, tint);
        } else {
            stride::draw(c, 10, x, foot, h, dir, pose, tint);
            let t = age - zhao::release;
            let cx = x + dir * (54 + min(312, t * 3 / 5));
            let cy = foot - h * 55 / 100;
            let fade = min(220, max(0, (830 - t) * 2));
            let angle = -24 + t * count / 285;
            for i in [4, 3, 2, 1, 0] {
                layer(c, cx - dir * i * 7, cy, h, dir, angle - i * 5, 54, aura::fade(ice, fade / (i + 1)));
            }
            if fade > 0 {
                let radians = angle * 6.283185307 / count;
                let radius = h * 93 / 100;
                let dx = dir * ((cos(radians) * radius) as! i64);
                let dy = (sin(radians) * radius * 0.54) as! i64;
                ui::stroke_line(c, cx - dx, cy - dy, cx + dx, cy + dy, 5, aura::fade(ice, fade / 2));
                ui::stroke_line(c, cx - dx, cy - dy, cx + dx, cy + dy, 2, ui::rgba(220, 252, 255, fade));
                aura::glow(c, cx + dx, cy + dy, 17, ice, fade);
                for side in [0, 1] {
                    aura::ribbon(c, cx, cy, dir, radius, radius * 54 / 100, radians + side * PI, -2.6, 9 - side * 4, ice, fade);
                }
            }
        }
        return;
    }
    let k = zhao::phase(mode, age).cel - 12;
    let unit = if k >= 12 { stride::accentUnits[2] } else { stride::scaleUnits[2] };
    let dx = if k >= 12 { stride::anchor[0][k - 12] } else { stride::pivot[2][k] };
    let col = if dir > 0 { k % 4 } else { 7 - k % 4 };
    let image = ui::subimage_id(regalia::free[k / 4].id, 4096, 416, ui::rect(col * 512, 0, 512, 416));
    let left = x + dir * dx * h / 176;
    let top = foot - h * 416 / unit + 4;
    ui::draw_image(c, ui::rect(left - h * 256 / unit, top, h * 512 / unit, h * 416 / unit), image, tint);
    let m = registration::marks[2][k];
    let cx = left + dir * (m[6] - 256) * h / unit;
    let cy = top + m[7] * h / unit;
    let up = timing::ease(age - 65, 835);
    let down = timing::ease(age - 1120, 580);
    let angle = zhao::sweep(age);
    let speed = if age < 1050 { -1 } else if age < 1750 { 1 } else { -1 };
    let depth = 80 + 16 * timing::ease(age, 400) / 100;
    if up > 1 && up < 99 || down > 1 && down < 99 {
        aura::ribbon(c, cx, cy, dir, h * 93 / 100, h * 93 * depth / 10000, angle * 6.283185307 / count, -speed * 1.2, 8, ice, 193);
        for i in [3, 2, 1] { layer(c, cx, cy, h, dir, angle - speed * i * 2, depth, aura::fade(ice, 100 - i * 25)); }
    }
    layer(c, cx, cy, h, dir, angle, depth, tint);
}
