namespace flame;
import math;
import ui;

// Draw the contours from outside in. Adjacent lobes overlap so the tongues
// join into a ribbon while the inside stays open over the target.
struct Lobe {
    x: i64, y: i64, width: i64, heat: i64, dx: i64, dy: i64,
}

fn spot(c: ui::Context, x: i64, y: i64, r: i64, color: ui::Color) {
    if r > 0 { ui::fill_circle(c, ui::rect(x - r, y - r, r * 2, r * 2), color); }
}

fn tongue(c: ui::Context, l: Lobe, r: i64, side: i64, dir: i64, color: ui::Color) {
    let dx = l.dx * r / 100;
    let dy = l.dy * r / 100;
    // Flick out of the ribbon, then curl back along its direction of travel.
    let tx = l.x + dir * (side * dx - dy);
    let ty = l.y + side * dy + dx;
    let tipX = tx + dir * (side * dx / 4 - dy / 2);
    let tipY = ty + side * dy / 4 + dx / 2;
    ui::fill_triangle(c, l.x + dir * side * dx, l.y + side * dy, l.x, l.y, tx, ty, color);
    ui::fill_triangle(c, l.x, l.y, tx, ty, tipX, tipY, color);
}

fn ring(c: ui::Context, x: i64, y: i64, dir: i64, age: i64, finish: bool) {
    let end = if finish { 740 } else { 545 };
    if age <= 0 || age >= end { return; }
    let peak = if finish { 139 } else { 104 };
    let wait = if age < 100 { 100 - age } else { 0 };
    let radius = peak * (10000 - wait * wait) / 10000;
    let fade = if age > 260 { (age - 260) * 100 / (end - 260) } else { 0 };
    let alpha = (100 - fade) * 255 / 100;
    let phase = age * 0.009;
    let palette: ui::Color[5] = [
        ui::rgba(190, 54, 11, alpha), ui::rgba(248, 111, 20, alpha),
        ui::rgba(250, 205, 54, alpha), ui::rgba(255, 240, 124, alpha),
        ui::rgba(255, 255, 237, alpha),
    ];
    var lobes: Lobe[72] = [Lobe { 0, 0, 0, 0, 0, 0 }; 72];
    for i in lobes.len {
        let angle = i * 6.283185307 / lobes.len;
        let dx = cos(angle);
        let dy = sin(angle);
        // Separate rates for the rolling fire, scalloped rim and hot spots.
        let wave = sin(4.0 * angle - phase * 2);
        let crest = cos(11.0 * angle - phase * 3);
        let ripple = sin(21.0 * angle - phase * 5);
        let heat = (dy * dy * 56 + wave * 33 + crest * 21 + ripple * 17) as! i64;
        let center = radius * (0.725 + 0.035 * wave + 0.021 * ripple);
        let px = x + dir * ((dx * center) as! i64);
        let py = y + ((dy * center * 0.89) as! i64);
        let size = radius * (0.192 + 0.087 * dy * dy + 0.031 * crest + 0.027 * ripple);
        let width = (size * (1.0 - fade * (0.013 + 0.004 * wave + 0.002 * crest))) as! i64;
        lobes[i] = Lobe { px, py, width, heat, (dx * 100) as! i64, (dy * 100) as! i64 };
    }
    for pass in 5 {
        for l in lobes {
            var r = l.width;
            if pass == 1 { r -= 2; }
            if pass == 2 { r = r * 76 / 100; }
            if pass == 3 { r = r * (42 + l.heat / 4) / 100; }
            if pass == 4 { r = r * (l.heat - 27) / 210; }
            if r <= 1 { continue; }
            let side = if l.dx * l.dy > 0 { 1 } else { -1 };
            if pass == 4 {
                tongue(c, l, r, side, dir, palette[pass]);
            } else if pass < 3 && l.heat > 25 {
                tongue(c, l, r * (65 + l.heat / 5) / 100, side, dir, palette[pass]);
            }
            spot(c, l.x, l.y, r, palette[pass]);
        }
    }
    // The sparks leave the outside of the wheel along a tangent and rise.
    for i in (if finish { 22 } else { 14 }) {
        let t = (age + i * 97) % 209;
        let angle = i * 2.399963 + phase * 0.39;
        let dx = cos(angle);
        let dy = sin(angle);
        let reach = radius * (99 + t / 5) / 100;
        let px = x + dir * ((dx * reach - dy * t * 0.15) as! i64);
        let py = y + ((dy * reach * 0.9 + dx * t * 0.15) as! i64) - t * t / 1300;
        let size = radius * (209 - t) * (3 + i % 4) / 34000;
        if size < 1 { continue; }
        spot(c, px, py, size, palette[1]);
        spot(c, px, py, size * 2 / 3, palette[3 + i % 2]);
    }
}
