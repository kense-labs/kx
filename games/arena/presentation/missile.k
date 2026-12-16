namespace missile;

import math;
import ui;
import games.arena.presentation.aura;

let white = ui::rgb(255, 255, 241);

fn disc(c: ui::Context, x: i64, y: i64, r: i64, color: ui::Color) {
    ui::fill_circle(c, ui::rect(x - r, y - r, 2 * r, 2 * r), color);
}

fn shade(tone: ui::Color) -> ui::Color {
    return ui::rgba(tone.r / 4, tone.g / 4, tone.b / 3, 228);
}

// The tail grows out of the casting hand. Its particles drift away from the
// centreline and fade before being recycled, independently of frame rate.
fn wake(c: ui::Context, x: i64, y: i64, dir: i64, age: i64, span: i64, tone: ui::Color) {
    for band in 3 {
        let r = 12 - band * 4;
        let end = x - dir * (span - band * 5);
        ui::fill_triangle(c, x, y - r, x, y + r, end, y, aura::fade(tone, 55 + band * 47));
    }
    for i in 10 {
        let life = 169 + (i * 41) % 93;
        let t = (age + i * 67) % life;
        let side = if i % 2 == 0 { 1 } else { -1 };
        let px = x - dir * (5 + t * span / life);
        let py = y + side * (3 + i % 3 * 4 + t * (i % 5 + 2) / 95);
        let opacity = (life - t) * 240 / life;
        let length = 3 + i % 4 * 2;
        ui::stroke_line(c, px, py, px - dir * length, py + side, 2, aura::fade(tone, opacity));
        if i % 3 == 0 { disc(c, px, py, 1, aura::fade(white, opacity)); }
    }
}

fn comet(c: ui::Context, x: i64, y: i64, dir: i64, phase: f64, tone: ui::Color) {
    disc(c, x, y, 17, shade(tone));
    disc(c, x, y, 15, tone);
    disc(c, x + dir * 3, y, 10, white);
    for i in 2 {
        aura::ribbon(c, x, y, dir, 21, 20, phase + i * PI, 2.4, 5, tone, 239);
    }
}

// The four tips rotate around the same bright centre, alternately opening
// into long rays and folding down toward the smaller inner star.
fn star(c: ui::Context, x: i64, y: i64, dir: i64, phase: f64, tone: ui::Color) {
    let pulse = (cos(phase * 2.0) * 3.0) as! i64;
    for band in 3 {
        let width = 10 - band * 3;
        let color = if band == 0 { shade(tone) } else { if band == 1 { tone } else { white } };
        disc(c, x, y, width, color);
        for i in 4 {
            let a = phase * 0.53 + i * PI / 2;
            let reach = 24 - band * 4 + (if i % 2 == 0 { pulse } else { -pulse });
            let dx = cos(a);
            let dy = sin(a);
            let u = dir * ((dy * width) as! i64);
            let v = (dx * width) as! i64;
            ui::fill_triangle(c, x - u, y + v, x + u, y - v, x + dir * ((dx * reach) as! i64), y + ((dy * reach) as! i64), color);
        }
    }
}

fn crescent(c: ui::Context, x: i64, y: i64, dir: i64, phase: f64, tone: ui::Color) {
    let sway = sin(phase) * 0.23;
    // Draw the leading arc from the outline inward. All three layers
    // share their tips, even while the curve rocks up and down.
    for band in 3 {
        let color = if band == 0 { shade(tone) } else { if band == 1 { tone } else { white } };
        var px = x - dir * 13;
        var py = y - 24;
        for i in 39 {
            let u = (i - 19.0) / 19.0;
            let curve = 1.0 - u * u;
            let tx = x + dir * ((-13.0 + curve * (25 + band)) as! i64);
            let ty = y + ((u * 24.0 + curve * sway * 14.0) as! i64);
            let r = 1 + ((curve * (8 - band * 3)) as! i64);
            if i > 0 && r <= 2 { ui::stroke_line(c, px, py, tx, ty, 2, color); }
            disc(c, tx, ty, r, color);
            px = tx;
            py = ty;
        }
    }
    aura::ribbon(c, x - dir * 16, y, dir, 15, 17, -1.9 - sway, 3.72, 3, tone, 202);
}

fn twins(c: ui::Context, x: i64, y: i64, dir: i64, phase: f64, span: i64, tone: ui::Color) {
    // The heads orbit on opposite sides. Sample their earlier positions
    // along the trail so both strands remain attached through each turn.
    for i in 2 {
        let a = phase + i * PI;
        var px = x - dir * span;
        var py = y;
        for j in 1..15 {
            let u = j / 14.0;
            let angle = a - (1.0 - u) * 4.1;
            let tx = x + dir * ((cos(angle) * 13 * u - span * (1.0 - u)) as! i64);
            let ty = y + ((sin(angle) * 15 * u) as! i64);
            ui::stroke_line(c, px, py, tx, ty, 1 + j / 2, aura::fade(tone, j * 17));
            ui::stroke_line(c, px, py, tx, ty, 1 + j / 7, aura::fade(white, j * 14));
            px = tx;
            py = ty;
        }
        disc(c, px, py, 10, shade(tone));
        disc(c, px, py, 8, tone);
        disc(c, px, py, 5, white);
    }
}

fn thunder(c: ui::Context, x: i64, y: i64, dir: i64, phase: f64, tone: ui::Color) {
    // Continuous phase modulation keeps the lightning lively without
    // random changes to the silhouette on consecutive frames.
    for i in 5 {
        let a = phase * 0.6 + i * 2.0 * PI / 5;
        var px = x;
        var py = y;
        for j in 1..5 {
            let bend = (if (j + i) % 2 == 0 { -1.0 } else { 1.0 }) * (0.24 + 0.14 * sin(phase * 2.0 + i));
            let r = j * 6 + ((cos(phase * 2.4 + i) * 3.0) as! i64);
            let tx = x + dir * ((cos(a + bend) * r) as! i64);
            let ty = y + ((sin(a + bend) * r) as! i64);
            ui::stroke_line(c, px, py, tx, ty, 8 - j, shade(tone));
            ui::stroke_line(c, px, py, tx, ty, 7 - j, tone);
            ui::stroke_line(c, px, py, tx, ty, 3 - j / 2, white);
            disc(c, tx, ty, 3 - j / 2, tone);
            disc(c, tx, ty, 1, white);
            px = tx;
            py = ty;
        }
    }
    disc(c, x, y, 8, white);
}

fn draw(c: ui::Context, n: i64, x: i64, y: i64, dir: i64, age: i64) {
    if age < 0 { return; }
    let tone = aura::hue(n);
    let span = 16 + (if age < 128 { age / 2 } else { 64 });
    let phase = age / 61.0 + n * 0.37;
    let kind = n % 5;
    aura::glow(c, x, y, 34, tone, 145);
    wake(c, x, y, dir, age, span, tone);
    if kind == 0 { comet(c, x, y, dir, phase, tone); }
    else if kind == 1 { star(c, x, y, dir, phase, tone); }
    else if kind == 2 { crescent(c, x, y, dir, phase, tone); }
    else if kind == 3 { twins(c, x, y, dir, phase, span, tone); }
    else { thunder(c, x, y, dir, phase, tone); }
}
