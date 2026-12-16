namespace cyclone;

import ui;
import math;
import engine.domain.timing;
import games.arena.domain.spin;
import games.arena.presentation.aura;

// The two contact drawings share one clock. Turning the back to the
// camera halfway between them makes the direction of rotation readable.
let frames: i64[9][5] = [
    [4, 3, 10, 9, 4, 2, 3, 9, 4],
    [3, 2, 6, 9, 1, 11, 6, 9, 5],
    [8, 2, 3, 9, 1, 2, 11, 9, 8],
    [5, 11, 6, 9, 6, 10, 3, 9, 5],
    [4, 2, 5, 9, 4, 11, 2, 9, 4],
];

fn pose(n: i64, age: i64) -> i64 {
    if age < 0 || age >= 400 { return 0; }
    let edge: i64[9] = [32, 74, 94, 135, 182, 235, 269, 309, 368];
    let s = spin::style(n);
    for i in edge.len {
        if age < edge[i] { return frames[s.path][i]; }
    }
    return 0;
}

// Offset from the interpolated foot, including when cast during a jump.
fn lift(n: i64, age: i64) -> i64 {
    let s = spin::style(n);
    let start: i64[5] = [16, 26, 4, 0, 12];
    let end:   i64[5] = [273, 354, 304, 340, 317];
    let t = age - start[s.path];
    let span = end[s.path] - start[s.path];
    if t <= 0 || t >= span { return 0; }
    return (4 * s.lift * t * (span - t) + span * span / 2) / (span * span);
}

// The leading edge passes the farthest point at 32 and 182 ms.
// Preserve angular velocity across the second contact and coast to rest.
fn angle(age: i64) -> f64 {
    if age <= 182 { return (age - 32) * 2.0 * PI / 150.0; }
    let t = age - 182;
    return 2.0 * PI * (1.0 + t * (436 - t) / 65400.0);
}

struct Orbit {
    height: i64,
    depth:  i64,
    tilt:   i64,
}

fn orbit(s: spin::Style, age: i64) -> Orbit {
    let turn = timing::ease(age - 32, 150);
    if s.path == 0 { return Orbit { 32, 14, 5 + s.advance / 6 }; }
    if s.path == 1 { return Orbit { 37 + turn * 56 / 100, 34, 22 + s.lift / 3 }; }
    if s.path == 2 { return Orbit { 73, 21 + s.advance / 3, 6 - turn / 9 }; }
    if s.path == 3 { return Orbit { 78, 38, 39 - turn * 83 / 100 }; }
    return Orbit { 68, 17, -s.advance / 2 };
}

// Draw once behind the sprite and once in front, passing the same lifted
// foot to both. The near arc crosses the waist or knees, below the face.
fn draw(c: ui::Context, n: i64, x: i64, foot: i64, dir: i64, age: i64, front: bool) {
    if age <= 0 || age >= 400 { return; }
    let s = spin::style(n);
    let path = orbit(s, age);
    let color = aura::hue(n);
    let opacity = timing::ease(age, 32) * timing::ease(400 - age, 155) * 245 / 10000;
    if opacity == 0 { return; }
    let radius = s.radius * (70 + timing::ease(age, 32) * 30 / 100) / 100;
    let width = 6 + s.damage / 2 + s.push / 12;
    let sweep = 1.3 + (2.85 + s.advance / 40.0) * timing::ease(age, 71) / 100.0;
    let head = angle(age);
    let ax = x + dir * s.advance / 5;
    let ay = foot - path.height;
    let count = 30;
    var px = ax;
    var py = ay;
    var depth = 0.0;
    for i in count + 1 {
        let t = i * 1.0 / count;
        let a = head - (1.0 - t) * sweep;
        let u = cos(a);
        let v = sin(a);
        let dx = (u * (radius - 16 + 16 * t)) as! i64;
        let dy = (v * path.depth - u * path.tilt) as! i64;
        let bx = ax + dir * dx;
        let by = ay + dy;
        if i > 0 && (v + depth >= 0.0) == front {
            let f = (i - 0.5) / count;
            let w = 1 + ((width * f * 1.5 * sin(PI * f)) as! i64);
            let alpha = opacity * (count + i * 2) / (count * 3);
            ui::stroke_line(c, px, py, bx, by, w * 2, aura::fade(color, alpha / 4));
            ui::stroke_line(c, px, py, bx, by, w, aura::fade(color, alpha));
            ui::stroke_line(c, px, py, bx, by, 1 + w / 4, ui::rgba(252, 254, 231, alpha));
            if i > 6 && i < 25 {
                let gap = if front { 10 } else { -10 };
                ui::stroke_line(c, px, py + gap, bx, by + gap, 2, aura::fade(color, alpha * 2 / 3));
            }
        }
        px = bx;
        py = by;
        depth = v;
    }
}
