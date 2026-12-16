namespace gleam;

import gfx;
import ui;
import games.arena.presentation.stride;

struct Glint {
    px: i64, py: i64, warm: bool,
    sw: i64, sh: i64, width: i64, unit: i64, shift: i64, floor: i64,
}

var points: Glint[1120] = [Glint { .. }; 1120];

// Read only the forward-facing half, once per strip. Leave a frame dark
// when its leading silhouette has no bright, opaque patch.
fn scan(sheet: gfx::Texture, n: i64, first: i64, row: i64, rows: i64, sw: i64, sh: i64, width: i64, unit: i64, shift: const i64[:], floor: i64) {
    let pitch = sw * 4;
    let r = gfx::Region { x: 0, y: (row * sh) as i32, w: pitch as i32, h: (rows * sh) as i32, d: 1 };
    var pixels: u8[>..] = [];
    pixels.resize(pitch * sh * rows * 4, 0);
    if !gfx::read_texture(sheet, r, pixels) { return; }
    for i in rows * 4 {
        var best: i64 = 0;
        var p = Glint { .. };
        let left = i % 4 * sw;
        let top = i / 4 * sh;
        for v in 1..sh - 1 {
            for u in sw * 3 / 5..sw - 1 {
                let at = ((v + top) * pitch + left + u) * 4;
                if pixels[at + 3] < 224 { continue; }
                let red:   i64 = pixels[at];
                let green: i64 = pixels[at + 1];
                let blue:  i64 = pixels[at + 2];
                let light = red + 2 * green + blue;
                if green < 164 || light < 720 { continue; }
                let score = light + u * 12;
                if score <= best { continue; }
                if pixels[at - 1] < 176 || pixels[at + 7] < 176 { continue; }
                if pixels[at - pitch * 4 + 3] < 176 || pixels[at + pitch * 4 + 3] < 176 { continue; }
                best = score;
                p = Glint { u, v, red > blue + 9, sw, sh, width, unit, shift[i], floor };
            }
        }
        points[n * 28 + first + i] = p;
    }
}

fn init(art: const gfx::Texture[:]) {
    for n in 40 {
        let id = stride::slot(n);
        if id < 0 {
            let ix = stride::sheet_index(n);
            scan(art[ix / 2], n, 0, ix % 2 * 3, 3, 344, 264, 344, 220, stride::offsets(n), 3);
            continue;
        }
        let row = stride::accentRows[id];
        scan(stride::sheets[id], n, 12, 0, 3, 512, 416, 512, stride::scaleUnits[id], stride::pivot[id], 4);
        scan(stride::accents[row / 2], n, 24, row % 2, 1, 512, 416, 512, stride::accentUnits[id], stride::anchor[row], 3);
    }
}

fn draw(c: ui::Context, n: i64, frame: i64, x: i64, y: i64, h: i64, dir: i64, t: i64) {
    if n < 0 || n >= 40 || frame < 0 || frame >= 28 || t <= 0 || t >= 150 { return; }
    let p = points[n * 28 + frame];
    if p.unit == 0 { return; }
    let w = h * p.width / p.unit;
    let height = h * p.sh / p.unit;
    let u = if dir < 0 { p.sw - 1 - p.px } else { p.px };
    let cx = x + dir * p.shift * h / 176 - w / 2 + (2 * u + 1) * w / (2 * p.sw);
    let cy = y + p.floor - height + (2 * p.py + 1) * height / (2 * p.sh);
    let a = if t < 42 { t * 255 / 42 } else { (150 - t) * (150 - t) * 255 / (108 * 108) };
    if a < 10 { return; }
    let length = 2 + h * a / 3600;
    let tone = if p.warm { ui::rgba(255, 187, 76, a * 3 / 4) } else { ui::rgba(105, 210, 255, a * 3 / 4) };
    let white = ui::rgba(255, 255, 248, a);
    let skew = dir * length / 3;
    ui::stroke_line(c, cx - skew, cy + length, cx + skew, cy - length, 1, tone);
    ui::stroke_line(c, cx - length, cy - skew, cx + length, cy + skew, 1, tone);
    ui::stroke_line(c, cx - length / 2, cy - skew / 2, cx + length / 2, cy + skew / 2, 1, white);
    ui::fill_circle(c, ui::rect(cx - 2, cy - 2, 4, 4), white);
}
