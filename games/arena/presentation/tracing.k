namespace tracing;
import games.arena.presentation.appearance;
import games.arena.presentation.aura;
import games.arena.presentation.choreography;
import ui;

// A grounded phrase shares its timing with the body. The light trace
// ends at recovery and never contributes an additional damage event.
fn trail(c: ui::Context, n: i64, x: i64, foot: i64, dir: i64, age: i64, form: i64, strong: bool, beat: i64) {
    let t = age - 20;
    if t < 0 || t >= 151 { return; }
    let style = appearance::looks[n];
    let w = (if strong { 13 } else { 7 }) + (if style.trail == appearance::HEAVY { 6 } else { 0 });
    let shade = aura::hue(n);
    let alpha = 246 - t * 3 / 2;
    let speed = (t + 73) / 153.0;
    let start: f64[5] = [-1.88, 1.4, -2.74, -1.6, -0.58];
    let arc:   f64[5] = [3.38, -2.87, 4.95, 2.86, 1.42];
    let y = foot - [42, 98, 77, 92, 86][form];
    let h = [25, 97, 43, 104, 39][form];
    let r = style.radius + (if strong { 15 } else { 0 });
    if style.trail == appearance::IMPACT {
        // Compact bursts stay on the leading hand, without the long arc.
        let palm = x + dir * (r + t / 6);
        let dy = foot - [61, 92, 84, 113, 95][form];
        aura::glow(c, palm, dy, 32 + w + t / 6, shade, alpha);
        for j in 3 {
            let py = dy + (j - 1) * (w + t / 10);
            ui::stroke_line(c, palm - dir * (36 + j * 7), py, palm + dir * 9, dy + (j - 1) * 5, w / 3, aura::fade(shade, alpha));
        }
        return;
    }
    if beat == choreography::DRIVE {
        let end = x + dir * (r + t / 3);
        for k in 3 {
            let line = y + (k - 1) * (9 + t / 21);
            let width = if k == 1 { w * 2 / 3 } else { 2 };
            ui::stroke_line(c, end - dir * (r * 3 / 4 - k * 13), line, end + dir * (if k == 1 { 18 } else { 0 }), y, width, aura::fade(shade, alpha));
        }
        ui::stroke_line(c, end - dir * r / 2, y, end + dir * 19, y, 2, aura::fade(ui::rgb(255, 247, 193), alpha));
        return;
    }
    if beat == choreography::PLANT {
        aura::ribbon(c, x + dir * 16, y + 8, dir, r, h + 15, start[form], arc[form] * speed, w + 6, shade, alpha);
        if t > 24 {
            let px = x + dir * (r - 13);
            for k in 4 {
                let tail = foot - (k % 2) * 9;
                ui::stroke_line(c, px, tail, px + dir * (k * 17 - 24), tail - 6 - t / (k + 3), 3, aura::fade(shade, alpha));
            }
        }
        return;
    }
    if beat == choreography::SPRING {
        aura::ribbon(c, x + dir * 17, foot - 73 - t / 4, dir, r * 4 / 5, 107, 1.94, -3.66 * speed, w + 2, shade, alpha);
        aura::ribbon(c, x + dir * 39, foot - 65 - t / 3, dir, r * 3 / 5, 90, 1.82, -3.07 * speed, 3, shade, alpha * 3 / 4);
        return;
    }
    if beat == choreography::TURN {
        aura::ribbon(c, x, y, dir, r + 5, 38, -2.68, 5.29 * speed, w, shade, alpha);
        if t > 30 { aura::ribbon(c, x + dir * 21, y + 10, dir, r - 23, 32, 1.87, -3.39 * speed, w / 2, shade, alpha * 3 / 4); }
        return;
    }
    if beat == choreography::CHECK {
        for k in [-1, 1] {
            let mid = x + dir * (r - 31);
            let d = 22 + t / 5;
            ui::stroke_line(c, mid - dir * d, y - k * d, mid + dir * d, y + k * d, 4, aura::fade(shade, alpha));
            ui::stroke_line(c, mid - dir * d, y - k * d, mid, y, 2, aura::fade(ui::rgb(255, 246, 221), alpha));
        }
        return;
    }
    if style.trail == appearance::WIND || beat == choreography::GLIDE {
        for i in 3 {
            aura::ribbon(c, x + dir * (26 + t / 5), foot - 87, dir, r - i * 19, 44 + i * 11,
                -1.32 + form * 0.14, 2.27 * speed, 3 + i, shade, alpha - i * 29);
        }
        return;
    }
    let broad = beat == choreography::SWING;
    aura::ribbon(c, x + dir * 23, y, dir, r, h, start[form], arc[form] * speed, if broad { w + 5 } else { w / 2 + 1 }, shade, alpha);
    if broad || strong || form == 2 {
        aura::ribbon(c, x + dir * 25, y + 6, dir, r - 16, h - 9, start[form] + 0.1, arc[form] * speed * 0.94, 5, ui::rgb(255, 219, 104), alpha);
    }
}

// A tapered wake stays behind the body and fades as momentum runs out.
fn rush(c: ui::Context, n: i64, x: i64, foot: i64, dir: i64, age: i64, high: bool) {
    if age < 16 || age >= 182 { return; }
    let t = age - 16;
    let fade = if t < 36 { t * 6 } else { (166 - t) * 216 / 130 };
    let hue = aura::hue(n);
    for i in 3 {
        let y = foot - (if high { 70 + i * 19 } else { 10 + i * 8 });
        let tip = x + dir * (if high { 8 } else { 46 });
        let tail = x - dir * (91 + [19, 51, 2][i] + t / 2);
        let dy = if high { 3 - i * 6 } else { -2 - i * 3 };
        let w = if i == 1 { 5 } else { 3 };
        ui::fill_triangle(c, tail, y + dy, tip, y - w, tip, y + w, aura::fade(hue, fade));
        ui::fill_triangle(c, tail + dir * 21, y + dy, tip, y - 1, tip, y + 1, ui::rgba(245, 255, 241, fade));
    }
    if !high {
        aura::ribbon(c, x + dir * 8, foot - 22, dir, 136, 23, -1.72, 2.95 * (t + 60) / 158.0, 7, hue, fade);
    }
}
