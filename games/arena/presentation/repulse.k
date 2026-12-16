namespace repulse;

import math;
import ui;
import engine.domain.timing;
import games.arena.domain.duel;
import games.arena.presentation.aura;

let gold = ui::rgb(255, 196, 56);
let white = ui::rgb(255, 251, 207);

// Project the wave onto the ground plane. The leading edge stays bright
// while the wider amber fringe dissipates into the floor behind it.
fn rim(c: ui::Context, x: i64, y: i64, r: i64, a: i64, width: i64) {
    var points: float2[64] = [float2 { 0.0, 0.0 }; 64];
    for i in points.len {
        let angle = i * TAU / points.len;
        points[i] = float2 { (x + cos(angle) * r) as! f32, (y + sin(angle) * r * 0.19) as! f32 };
    }
    ui::stroke_polygon(c, points, width * 3, aura::fade(ui::rgb(255, 113, 17), a / 5));
    ui::stroke_polygon(c, points, width, aura::fade(gold, a));
    ui::stroke_polygon(c, points, 1.5, aura::fade(white, a));
}

fn wave(c: ui::Context, x: i64, ground: i64, t: i64) {
    if t < 0 || t >= 350 { return; }
    let left = 350 - t;
    let radius = 238 - 210 * left * left / (350 * 350);
    let fade = 255 * (100 - timing::ease(t - 68, 282)) / 100;
    rim(c, x, ground, radius, fade, 2 + left / 85);
    if t > 34 {
        let a = fade * timing::ease(t - 34, 50) / 155;
        rim(c, x, ground, 17 + 6 * (radius - 28) / 7, a, 2);
    }
    // Tangential crescents rise along the two flanks, leaving the torso clear.
    for side in [-1, 1] {
        let tip = x + side * radius;
        let top = ground - 13 - radius / 4;
        let inner = tip - side * (13 + radius / 5);
        ui::stroke_curve(c, inner, ground + 6, tip, ground - 2, tip + side * 12, top + 18, inner, top,
            4, aura::fade(gold, fade * 3 / 4));
        ui::stroke_curve(c, inner, ground + 6, tip, ground - 2, tip + side * 12, top + 18, inner, top,
            1, aura::fade(white, fade));
        glow_edge(c, tip, ground, fade);
    }
    // Short rays drift out of the ring, rather than crossing the fighter.
    for i in 18 {
        let angle = i * 2.399963;
        let r = radius * (92 + i * 17 % 23) / 100;
        let dx = cos(angle);
        let dy = sin(angle) * 0.19;
        let px = x + ((dx * r) as! i64);
        let py = ground + ((dy * r) as! i64) - t * left * (i % 5 + 1) / 4100;
        let len = (6 + i * 13 % 17) * left / 350;
        let end = px + ((dx * len) as! i64);
        ui::stroke_line(c, px, py, end, py - 2, 2, aura::fade(gold, fade));
        if i % 3 == 0 { ui::stroke_line(c, end, py - 5, end, py + 1, 1, aura::fade(white, fade)); }
    }
}

fn glow_edge(c: ui::Context, x: i64, y: i64, a: i64) {
    aura::glow(c, x, y, 23, gold, a / 2);
    ui::fill_triangle(c, x - 14, y, x + 14, y, x, y - 3, aura::fade(white, a));
}

fn wake(c: ui::Context, x: i64, ground: i64, dir: i64, t: i64, force: i64) {
    if t < 0 || t >= 350 || force <= 0 || dir == 0 { return; }
    let distance = duel::clamp(force, 0, 225);
    // Match motion::offset so the far end of each scuff stays where
    // the foot first touched, even as the fighter slows to a stop.
    let move = timing::ease(t, if force > 24 { 142 } else { 72 });
    let span = distance * move / 100;
    let alpha = (100 - timing::ease(t - 115, 235)) * (86 + distance * 2 / 3) / 100;
    for foot in [-1, 1] {
        let toe = x + foot * dir * 15;
        let y = ground + foot * 4;
        let end = toe - dir * span;
        if span > 3 {
            ui::fill_triangle(c, toe, y - 3, toe, y + 3, end, y + foot, ui::rgba(30, 14, 23, alpha * 3 / 4));
            ui::stroke_line(c, toe, y + 2, end, y + foot + 1, 1, ui::rgba(255, 208, 135, alpha * 3 / 4));
        }
    }
    // Slipstream streaks follow the trailing shoulder and hem. Stronger
    // impacts leave longer streaks but never add a full-screen flash.
    let wind = alpha * (100 - timing::ease(t - 76, 184)) / 100;
    if wind > 0 {
        for i in 4 {
            let at = x - dir * (25 + i * 11 % 19 + t / 6);
            let y = ground - 19 - i * 21;
            let len = (18 + span) * (48 + i * 29 % 49) / 100;
            let u = at - dir * len;
            let v = y + ((sin(t / 66.0 + i * 2.4) * 8) as! i64);
            let bend = (cos(t / 73.0 + i * 2.4) * len / 11) as! i64;
            let first = at - dir * len / 4;
            let last = u + dir * len / 3;
            ui::stroke_curve(c, at, y, first, y + bend, last, v - bend, u, v, 3, ui::rgba(121, 224, 255, wind / 3));
            ui::stroke_curve(c, at, y, first, y + bend, last, v - bend, u, v, 1, ui::rgba(228, 254, 255, wind));
        }
    }
    for i in 4 + distance / 28 {
        let age = t - i * 37 % 68;
        let life = 130 + i * 31 % 128;
        if age < 0 || age >= life { continue; }
        let h = 8 + i * 13 % 17 + distance / 14;
        let u = x - dir * (10 + span * (i * 17 % 97) / 100 + age / 9);
        let v = ground + i % 7 - 4 - 4 * h * age * (life - age) / (life * life);
        let a = alpha * (life - age) / life;
        ui::stroke_line(c, u, v, u - dir * (3 + i % 5), v + (life - 2 * age) * 4 / life, 2, ui::rgba(255, 210, 131, a));
    }
}
