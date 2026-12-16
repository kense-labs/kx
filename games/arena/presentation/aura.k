namespace aura;
import gfx;
import ui;
import math;
import games.arena.domain.duel;

// An independent render clock keeps the release and dissipating trail
// visible even when the next pose replaces the attack.
struct Cast {
    at:     i64  = -2000,
    x:      i64  = 0,
    y:      i64  = 0,
    dir:    i64  = 1,
    hero:   i64  = 0,
    finish: bool = false,
}

fn begin(f: Cast&, d: const i64[:], dir: i64, now: i64) {
    f = Cast { at: now, x: d[0], y: d[1] * 4 / 3 - d[7] * (14 - d[7]) * 2, dir: dir, hero: d[8], finish: d[17] > 0 };
}

fn hue(n: i64) -> ui::Color {
    let shades: i64[40] = [
        0x61bdff, 0x73dcff, 0x537eff, 0xc6eeff, 0x548fff, 0x94cbff, 0xffac38, 0x8bdafd, 0xab85ff, 0x54acff,
        0x30d5ff, 0x80ffcb, 0x22efac, 0x9aff40, 0xffda4e, 0x61ffdf, 0xffbb34, 0x5ac3ff, 0x53ffad, 0xdeea60,
        0xff7635, 0xff5114, 0x40cfff, 0xffdc43, 0xff9d22, 0xff582f, 0xff7c41, 0xffcf51, 0x80eeff, 0xff773b,
        0xd158ff, 0xffdb65, 0xc788ff, 0xeda1ee, 0xe7c765, 0xcba1ff, 0xff345e, 0xa3deff, 0xd081fa, 0xf7ad4e];
    let v = shades[n];
    return ui::rgb(v >> 16, (v >> 8) & 255, v & 255);
}

fn fade(color: ui::Color, opacity: i64) -> ui::Color {
    return ui::rgba(color.r, color.g, color.b, duel::clamp(opacity, 0, 255));
}

fn glow(c: ui::Context, x: i64, y: i64, r: i64, tone: ui::Color, alpha: i64) {
    for i in 6 {
        let size = r * (6 - i) / 6;
        ui::fill_circle(c, ui::rect(x - size, y - size, 2 * size, 2 * size), fade(tone, alpha * (i + 1) / 30));
    }
}

// Three bands of decreasing width form a feathered edge and a white core.
// The tail and tip follow the same moving ellipse, including at a cross-up.
fn ribbon(c: ui::Context, x: i64, y: i64, dir: i64, w: i64, h: i64, start: f64,
          sweep: f64, weight: i64, tone: ui::Color, alpha: i64) {
    let count = 22;
    for band in 3 {
        var px = x + dir * ((cos(start) * w) as! i64);
        var py = y + ((sin(start) * h) as! i64);
        let base = if band == 0 { alpha / 4 } else { alpha };
        let tint = if band == 2 { ui::rgb(249, 255, 255) } else { tone };
        let thick = if band == 0 { weight * 2 } else { if band == 1 { weight } else { weight / 3 } };
        for i in 1..count + 1 {
            let u = i * 1.0 / count;
            let a = start + u * sweep;
            let ax = x + dir * ((cos(a) * w) as! i64);
            let ay = y + ((sin(a) * h) as! i64);
            let size = 1 + ((sin(PI * (u - 0.02)) * thick * u * 1.4) as! i64);
            ui::stroke_line(c, px, py, ax, ay, size, fade(tint, base * (count + i) / (2 * count)));
            px = ax; py = ay;
        }
    }
}

fn gather(c: ui::Context, x: i64, y: i64, n: i64, now: i64, energy: i64, burst: bool) {
    let color = if burst { ui::rgb(255, 194, 46) } else { hue(n) };
    let angle = now / 144.0;
    let r = 48 + energy / 3;
    glow(c, x, y - 68, 103, color, if burst { 154 } else { 78 });
    ribbon(c, x, y - 4, 1, r, 14, angle, 4.8, 7, color, 238);
    ribbon(c, x, y - 14, -1, r + 13, 18, angle + 1.0, 3.5, 4, color, 190);
    for i in 18 {
        let t = (now + i * 73) % 560;
        let a = angle * 0.31 + i * 2.4;
        let dx = (cos(a) * (r + 28) * (1.0 - t / 820.0)) as! i64;
        let dy = t * (110 + energy) / 560;
        let px = x + dx; let py = y - dy;
        ui::stroke_line(c, px, py, px - dx / 8, py - 8 - i % 4 * 7, 2 + i % 3, fade(color, 255 - t * 200 / 560));
        ui::fill_circle(c, ui::rect(px - 2, py - 2, 5, 5), ui::rgb(251, 255, 227));
    }
}

fn duration(f: const Cast&) -> i64 { return if f.finish { 1180 } else { 940 }; }

fn backdrop(c: ui::Context, f: const Cast&, image: gfx::Texture, ox: i64, oy: i64, now: i64) {
    let age = now - f.at;
    if age < 0 || age >= duration(f) { return; }
    let fadeout = duel::clamp((duration(f) - age) * 255 / 290, 0, 255);
    let color = hue(f.hero);
    let x = ox + f.x;
    let y = oy + f.y;
    let scale = if f.finish { 135 } else { 100 };
    let grow = duel::clamp(age, 0, 235);
    glow(c, x + f.dir * 72, y - 83, scale + grow / 3, color, fadeout * 2 / 3);
    ribbon(c, x + f.dir * 37, y - 5, f.dir, 58 + grow * scale / 194, 12 + grow / 12,
        age / 132.0, 5.1, 8, color, fadeout);
    if !f.finish { return; }
    let side = duel::skill(f.hero).faction;
    let img = ui::subimage_id(image.id, 1254, 1254, ui::rect(side % 2 * 627 + 3, side / 2 * 627 + 3, 621, 621));
    let size = 222 + grow / 5;
    let cx = ox + duel::clamp(f.x - f.dir * 78, 128, 832);
    let cy = y - 214 - grow / 6 - age / 19;
    let opacity = duel::clamp(age * 3, 0, 215) * fadeout / 255;
    ui::draw_image(c, ui::rect(cx - size / 2, cy - size / 2, size, size), img, ui::rgba(255, 255, 255, opacity));
}

fn release(c: ui::Context, f: const Cast&, ox: i64, oy: i64, now: i64) {
    let age = now - f.at;
    if age < 0 || age >= duration(f) { return; }
    let n = f.hero;
    let profile = duel::skill(n);
    let color = hue(n);
    let dir = f.dir;
    let x = ox + f.x; let y = oy + f.y - 92;
    let cx = x + dir * profile.reach;
    let alpha = if f.finish { duel::clamp((duration(f) - age) * 214 / 310, 0, 214) } else { duel::clamp((303 - age) * 190 / 130, 0, 190) };
    let t = duel::clamp(age * 2 / 3, 0, 415);
    let scale = if f.finish { 135 } else { 100 };
    let style = profile.style;
    let w = profile.reach + scale / 3;
    if style == 2 || style == 7 || style == 9 {
        let sign = if style == 7 { -1 } else { 1 };
        let a = -3.04 + t / 237.0;
        ribbon(c, x, y, dir, w, scale + 26, sign * a, sign * 3.48, 22, color, alpha);
        ribbon(c, x, y, dir, w + 17, scale + 40, sign * (a + 0.36), sign * 2.55, 6, color, alpha * 3 / 4);
        if f.finish && age >= 142 {
            ribbon(c, x, y, dir, w - 18, scale, 2.72 - (age - 142) / 242.0, -3.03, 13, color, alpha);
        }
    } else if style == 1 {
        let end = cx + dir * (44 + t / 6);
        for i in 5 {
            let beat = age - 22 * i;
            if beat < 0 || beat >= 390 { continue; }
            let k = i - 2;
            let sy = y + k * 21;
            let tip = end + dir * (beat / 3 - 17 * i);
            let tail = x + dir * (40 + beat / 4);
            let dy = sy - k * 9;
            ui::stroke_line(c, tail, sy, tip, dy, 10, fade(color, alpha / 2));
            ui::fill_triangle(c, tail, sy - 6, tail, sy + 6, tip, dy, fade(color, alpha));
            ui::stroke_line(c, tail, sy, tip, dy, 2, ui::rgba(250, 255, 255, alpha));
        }
        ribbon(c, cx, y, dir, 30 + t / 9, scale * 3 / 4, age / 67.0, 4.5, 10, color, alpha);
    } else if style == 0 || style == 6 || style == 8 {
        ribbon(c, cx, y, dir, 35 + t / 3, 39 + t / 3, age / 120.0, 5.3, 11, color, alpha);
        ribbon(c, cx, y, -dir, 28 + t / 4, 34 + t / 4, age / 140.0, 4.66, 7, color, alpha);
    } else if style == 5 && n != 25 {
        ribbon(c, cx, y, dir, 100, 100, age / 112.0, 5.73, 8, color, alpha);
    }
    // Sparks travel outward with separate velocities, then fall away.
    for i in 23 {
        let dt = age - (i % 6) * 24;
        if dt < 0 { continue; }
        let a = i * 2.4 + n * 0.18;
        let r = 16 + dt * (6 + i % 8) * scale / 3300;
        let dx = (cos(a) * r) as! i64;
        let dy = (sin(a) * r) as! i64;
        let u = cx + dx; let v = y + dy + dt * dt / 4400;
        if v > y + 93 { continue; }
        ui::stroke_line(c, u - dx / 7, v - dy / 7, u, v, 2 + i % 3, fade(color, alpha));
        if i % 3 == 0 { ui::fill_circle(c, ui::rect(u - 2, v - 2, 4, 4), ui::rgba(255, 254, 218, alpha)); }
    }
}
