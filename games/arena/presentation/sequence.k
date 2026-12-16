namespace sequence;
import games.arena.presentation.appearance;

import games.arena.domain.duel;
import games.arena.domain.spin;
import games.arena.presentation.aura;
import ui;

fn visual_mode(m: i64) -> i64 {
    // Pending and confirmed contact share a single animation and sound.
    return if m == duel::SLIDE { duel::RUSH } else { m };
}

fn basic(m: i64) -> bool {
    return m == 2 || m == 6 || m == duel::THRUST || m == duel::FORM;
}

fn variant(n: i64, m: i64, step: i64) -> i64 {
    if m == duel::FORM { return spin::style(n).path; }
    if m == duel::THRUST { return [4, 1, 2, 3][step]; }
    if m == 6 { return [2, 1, 0, 3][step]; }
    return step;
}

fn pose(form: i64, age: i64, onset: i64, wide: bool) -> i64 {
    let base: i64[4][5] = [
        [4, 3, 2, 8], [3, 11, 6, 5], [1, 2, 9, 3], [6, 10, 3, 8], [5, 2, 4, 0],
    ];
    let long: i64[4][5] = [
        [13, 15, 20, 8], [15, 23, 18, 5], [21, 20, 9, 13], [1, 22, 15, 8], [16, 14, 17, 13],
    ];
    let phase = if age < onset { 0 } else { if age < 87 { 1 } else { if age < 124 { 2 } else { 3 } } };
    return if wide { long[form][phase] } else { base[form][phase] };
}

fn trail(c: ui::Context, n: i64, x: i64, foot: i64, dir: i64, age: i64, form: i64, strong: bool) {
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
    if style.trail == appearance::WIND {
        for i in 3 {
            aura::ribbon(c, x + dir * (26 + t / 5), foot - 87, dir, r - i * 19, 44 + i * 11,
                -1.32 + form * 0.14, 2.27 * speed, 3 + i, shade, alpha - i * 29);
        }
        return;
    }
    aura::ribbon(c, x + dir * 23, y, dir, r, h, start[form], arc[form] * speed, w, shade, alpha);
    if strong || form == 2 {
        aura::ribbon(c, x + dir * 25, y + 6, dir, r - 16, h - 9, start[form] + 0.1, arc[form] * speed * 0.94, 5, ui::rgb(255, 219, 104), alpha);
    }
}
