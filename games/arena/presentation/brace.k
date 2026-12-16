namespace brace;
import gfx;
import ui;
import math;
import games.arena.presentation.stride;
import games.arena.presentation.regalia;
import games.arena.presentation.aura;

// Right-facing points on the metal of each compact guard drawing.
// Wide poses derive their point from the two hand marks instead.
let marks: i64[2][40] = [
    [202, 90], [195, 90], [226, 86], [205, 82], [208, 90],
    [198, 94], [226, 79], [229, 76], [229, 74], [236, 129],
    [0, 0], [219, 88], [0, 0], [234, 88], [0, 0],
    [203, 87], [0, 0], [0, 0], [201, 94], [197, 94],
    [219, 90], [212, 93], [215, 94], [212, 92], [210, 65],
    [206, 96], [205, 76], [211, 94], [209, 98], [205, 82],
    [0, 0], [206, 96], [208, 95], [203, 77], [209, 66],
    [196, 95], [232, 89], [230, 82], [203, 95], [201, 96],
];

// The six body drawings are empty-handed. Each record gives the
// centre and bottom, both hand centres and the horizontal crop.
let grips: i64[8][6] = [
    [645, 573, 722, 340, 744, 208, 401, 821],
    [218, 1189, 316, 952, 337, 826, 1, 397],
    [219, 568, 313, 338, 322, 220, 1, 399],
    [640, 1189, 731, 956, 751, 833, 400, 829],
    [1065, 1189, 1152, 956, 1167, 829, 837, 1253],
    [1068, 571, 1144, 339, 1178, 218, 832, 1253],
];
let unit:   i64 = 220;
let centre: i64 = 220;
let floor:  i64 = 500;
var bare = gfx::Texture { 0 };
var atlas = gfx::Texture { 0 };

fn axis(id: i64) -> regalia::Axis {
    let m = grips[id];
    let x = (m[4] - m[2]) * 0.5;
    let y = (m[5] - m[3]) * 0.5;
    let len = sqrt(x * x + y * y);
    let dx = x / len;
    let dy = y / len;
    let size = regalia::span[id] * unit / 176.0;
    let lead = (floor + (m[3] - m[1]) * 0.5);
    let tail = min(lead + size * 0.205, (floor - 6) * 1.0) - lead;
    return regalia::Axis { centre + (m[2] - m[0]) * 0.5 - dx * tail, lead - dy * tail, dx, dy, size };
}

fn point(n: i64, x: i64, foot: i64, h: i64, dir: i64) -> i64[2] {
    let id = stride::slot(n);
    if id < 0 {
        let m = marks[n];
        return [x + dir * (m[0] - 172) * h / 220, foot + 3 - (264 - m[1]) * h / 220];
    }
    let m = grips[id];
    return [x + dir * (m[2] + m[4] - 2 * m[0]) * h / (4 * unit), foot - (2 * m[1] - m[3] - m[5]) * h / (4 * unit)];
}

fn bake(body: const u8[:], props: const u8[:], dst: u8[:], id: i64) {
    let a = axis(id);
    let m = grips[id];
    let rate = (regalia::end[id] - 24) / a.extent;
    let left = id % 3 * 512;
    let top = id / 3 * 512;
    for y in 512 {
        let sy = m[1] + (y - floor) * 2;
        for x in 512 {
            let sx = m[0] + (x - centre) * 2;
            let p = ((top + y) * 3072 + left + x) * 4;
            let q = ((top + y + 1) * 3072 - 1 - left - x) * 4;
            if sx >= m[6] && sx < m[7] && sy >= m[1] - 476 && sy < m[1] + 4 {
                let index = (sy * 1254 + sx) * 4;
                if body[index + 3] > 72 { for ch in 4 { dst[p + ch] = body[index + ch]; } }
            }
            let u = (x - a.x) * a.dx + (y - a.y) * a.dy;
            let v = (y - a.y) * a.dx - (x - a.x) * a.dy;
            if props.len > 0 && u >= 0 && u <= a.extent && v >= -56 && v <= 57 {
                let lower = (sx - m[2]) * (sx - m[2]) + (sy - m[3]) * (sy - m[3]);
                let upper = (sx - m[4]) * (sx - m[4]) + (sy - m[5]) * (sy - m[5]);
                let from = regalia::texel(props, id, u * rate, v * rate * 0.78);
                if from >= 0 && (min(lower, upper) > 340 || dst[p + 3] < 120) {
                    for ch in 4 { dst[p + ch] = props[from + ch]; }
                }
            }
            for ch in 4 { dst[q + ch] = dst[p + ch]; }
        }
    }
}

fn init() {
    let hands = gfx::load_texture("assets/brace.png", 0);
    let strip = gfx::load_texture("assets/regalia.png", 0);
    defer gfx::release(hands);
    defer gfx::release(strip);
    var body:   u8[>..] = [];
    var props:  u8[>..] = [];
    var pixels: u8[>..] = [];
    body.resize(1254 * 1254 * 4, 0);
    props.resize(1681 * 935 * 4, 0);
    pixels.resize(3072 * 1024 * 4, 0);
    assert(gfx::read_texture(hands, gfx::Region {}, body));
    assert(gfx::read_texture(strip, gfx::Region {}, props));
    bake(body, props[0..0], pixels, 2);
    bare = gfx::texture2d(3072, 1024);
    assert(gfx::update_texture(bare, pixels));
    for id in 6 { bake(body, props, pixels, id); }
    atlas = gfx::texture2d(3072, 1024);
    assert(gfx::update_texture(atlas, pixels));
}

fn draw(c: ui::Context, n: i64, x: i64, y: i64, h: i64, dir: i64, tint: ui::Color, empty: bool = false) {
    let id = stride::slot(n);
    let col = if dir > 0 { id % 3 } else { 5 - id % 3 };
    let image = ui::subimage_id(if empty { bare.id } else { atlas.id }, 3072, 1024, ui::rect(col * 512, id / 3 * 512, 512, 512));
    let w = 512 * h / unit;
    let pivot = if dir > 0 { centre } else { 512 - centre };
    ui::draw_image(c, ui::rect(x - pivot * h / unit, y - floor * h / unit, w, w), image, tint);
}

// Short contact flakes, drawn only after the host reports a block.
fn sparks(c: ui::Context, x: i64, y: i64, dir: i64, age: i64, perfect: bool) {
    let lifetime = if perfect { 185 } else { 129 };
    if age < 0 || age >= lifetime { return; }
    let t = age * 100 / lifetime;
    let alpha = (100 - t) * 255 / 100;
    let hue = if perfect { ui::rgb(255, 173, 34) } else { ui::rgb(144, 212, 248) };
    if t < 56 {
        let flash = if perfect { 19 } else { 11 };
        aura::glow(c, x, y, flash - t / 6, hue, alpha);
    }
    for i in (if perfect { 12 } else { 7 }) {
        let angle = (i * 2.401 - 1.22);
        let travel = (23 + (i * 13) % 31 + (if perfect { 12 } else { 0 })) * t / 100;
        let u = dir * ((cos(angle) * travel) as! i64);
        let v = (sin(angle) * travel) as! i64;
        let px = x + u;
        let py = y + v + t * t / 570;
        let len = if perfect { 11 } else { 7 };
        let dx = dir * ((cos(angle) * len) as! i64);
        let dy = (sin(angle) * len) as! i64;
        ui::stroke_line(c, px, py, px + dx, py + dy, 3, aura::fade(hue, alpha));
        ui::stroke_line(c, px, py, px + dx / 2, py + dy / 2, 1, aura::fade(ui::rgb(255, 255, 255), alpha));
    }
}
