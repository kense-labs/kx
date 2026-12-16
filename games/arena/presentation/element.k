namespace element;

import math;
import ui;
import games.arena.presentation.aura;

// Local coordinates point along the attack and up from its contact point.
// Both layers use the same clock and particle seeds, even across skipped ticks.
struct Field {
    x:     i64, y: i64, dir: i64, scale: i64, alpha: i64,
    age:   i64, // Real milliseconds for drifting particles and flicker.
    t:     i64, // Progress in thousandths for the three different lifetimes.
    power: i64,
}

fn duration(power: i64) -> i64 {
    if power == 1 { return 620; }
    if power == 2 { return 830; }
    if power == 3 { return 1100; }
    return 0;
}

fn px(f: Field, u: i64) -> i64 { return f.x + f.dir * u * f.scale / 100; }
fn py(f: Field, h: i64) -> i64 { return f.y - h * f.scale / 100; }

fn color(rgb: i64, opacity: i64) -> ui::Color {
    return ui::rgba(rgb >> 16, (rgb >> 8) & 255, rgb & 255, opacity);
}

fn line(c: ui::Context, f: Field, x: i64, y: i64, u: i64, v: i64, w: i64, rgb: i64, a: i64) {
    ui::stroke_line(c, px(f, x), py(f, y), px(f, u), py(f, v), w, color(rgb, a * f.alpha / 255));
}

fn tri(c: ui::Context, f: Field, x: i64, y: i64, u: i64, v: i64, p: i64, q: i64, rgb: i64, a: i64) {
    ui::fill_triangle(c, px(f, x), py(f, y), px(f, u), py(f, v), px(f, p), py(f, q), color(rgb, a * f.alpha / 255));
}

fn glow(c: ui::Context, f: Field, x: i64, y: i64, r: i64, rgb: i64, a: i64) {
    aura::glow(c, px(f, x), py(f, y), r * f.scale / 100, color(rgb, 255), a * f.alpha / 255);
}

fn ring(c: ui::Context, f: Field, x: i64, y: i64, r: i64, rgb: i64, a: i64) {
    var u = x + r;
    var v = y;
    for i in 1..21 {
        let angle = i * PI / 10;
        let p = x + ((cos(angle) * r) as! i64);
        let q = y + ((sin(angle) * (1 + r / 5)) as! i64);
        line(c, f, u, v, p, q, if i < 10 { 1 } else { 2 }, rgb, a);
        u = p; v = q;
    }
}

// Fast expansion and a slow settling tail, in hundredths.
fn rise(t: i64, duration: i64) -> i64 {
    if t <= 0 { return 0; }
    if t >= duration { return 100; }
    return 100 - (duration - t) * (duration - t) * 100 / (duration * duration);
}

// Each segment advances from the previous tip, then stays fixed. A second
// pulse travels through the branches after the initial impact has subsided.
fn fracture(c: ui::Context, f: Field, front: bool) {
    if !front {
        let heat = rise(f.t + 38, 167) * (126 - rise(f.t - 425, 455)) / 100;
        glow(c, f, 0, 7, 107, 0xff5616, heat);
    }
    for i in (if front { 3 } else { 9 }) {
        let a = if front { 3.68 + i * 0.98 } else { -0.19 + i * 0.44 };
        let reach = 87 + i * 47 % 82;
        let age = f.t + 36 - i * 13 % 61;
        var x = 0;
        var y = 0;
        for j in 1..6 {
            let time = age - (j - 1) * 52;
            if time <= 0 { break; }
            let bend = sin(i * 13.7 + j * 4.3) * 0.16;
            let step = rise(time, 52);
            let u = x + (((cos(a + bend) * reach * j / 5 - x) * step / 100) as! i64);
            let v = y + (((sin(a + bend) * reach * j / 18 - y) * step / 100) as! i64);
            let heat = 235 - rise(time, 285) + rise(time - 320, 75) - rise(time - 420, 370);
            let w = if front { 1 } else { 3 };
            line(c, f, x, y, u, v, w * 2 + 3 - j / 2, 0x210f19, 242);
            line(c, f, x, y, u, v, w + 2 - j / 2, 0xff420a, 226);
            line(c, f, x, y, u, v, 1 + w / 2, 0xffed80, heat);
            if j == 3 && time > 60 {
                let len = reach * rise(time - 60, 123) / 100;
                let p = u + ((cos(a + 0.72) * len / 3) as! i64);
                let q = v + ((sin(a + 0.72) * len / 8) as! i64);
                line(c, f, u, v, p, q, 4, 0x30141d, 235);
                line(c, f, u, v, p, q, 2, 0xffb525, heat);
                line(c, f, p, q, p + (p - u) / 2, q - 4, 1, 0xffb525, heat);
            }
            if !front && time < 88 {
                let h = (88 - time) * (24 + i * 29 % 65) / 88;
                tri(c, f, u - 4, v, u + 5, v, u + u / 5, v + h, 0xffb431, 179);
            }
            x = u; y = v;
        }
    }
}

fn rock(c: ui::Context, f: Field, x: i64, y: i64, w: i64, h: i64, lean: i64) {
    let peak = x + lean;
    let shoulder = y + h * 4 / 5;
    let ridge = x + lean / 2 + w / 5;
    tri(c, f, x - w, y, x + w, y, peak, y + h, 0x211b2c, 255);
    tri(c, f, x - w, y, peak - w * 3 / 4, shoulder, peak, y + h, 0x69576a, 255);
    tri(c, f, x - w, y, ridge, y + 3, peak, y + h, 0x9f775a, 255);
    tri(c, f, ridge, y + 3, peak, y + h, peak + w * 2 / 3, shoulder, 0x533e47, 255);
    tri(c, f, peak + w * 2 / 3, shoulder, ridge, y + 3, x + w, y, 0x352936, 255);
    tri(c, f, peak - w * 3 / 4, shoulder, peak, y + h, peak + w * 2 / 3, shoulder - h / 7, 0xe7b577, 245);
    tri(c, f, x - w, y, peak - w * 3 / 4, shoulder, peak - w / 3, shoulder, 0xe9a453, 225);
    line(c, f, peak, y + h, ridge, y + 3, 1, 0xffe4a8, 203);
    if h > 28 {
        tri(c, f, peak + w / 3, shoulder, peak + w * 2 / 3, shoulder - h / 7, x + w, y, 0x201c33, 231);
        tri(c, f, peak, y + h, peak - w * 3 / 4, shoulder, peak - w / 4, shoulder + h / 9, 0xffdf95, 253);
        tri(c, f, x - w, y, ridge, y + 3, x + lean / 3 - w / 2, y + h / 2, 0x59424a, 218);
        line(c, f, peak - w / 3, shoulder, ridge - w / 6, shoulder - h / 7, 2, 0x452d34, 225);
        line(c, f, ridge - w / 6, shoulder - h / 7, ridge - w / 3, y + h / 2, 2, 0x452d34, 225);
    }
}

// The upper pieces separate at the glowing seams and follow individual
// arcs. Small stumps remain rooted until the debris has fallen.
fn pillars(c: ui::Context, f: Field) {
    glow(c, f, 0, 20, 125, 0xffbb48, 142 - rise(f.t - 463, 380));
    for i in 7 {
        let n = [-3, 3, -2, 2, 0, -1, 1][i];
        let x = n * 36;
        let y = 10 - i * 3;
        let start = 45 + n * n * 17;
        let age = f.t - start;
        let h = [81, 66, 138, 108, 206, 79, 94][i] * rise(age, 171) / 100;
        let w = 17 + h / 7;
        let lean = n * h / 7 + h / 6;
        let split = f.t - 548 - i * 37 % 114;
        if age < 100 {
            line(c, f, x - 23, y, x + 23, y, 3, 0xffcd72, 210 - rise(age, 100) * 2);
        }
        if h < 5 { continue; }
        let base = h * (100 - rise(split, 145) * 4 / 5) / 100;
        rock(c, f, x, y, w, base, lean * base / h);
        if split > -125 && split < 65 {
            let light = rise(split + 125, 128) * (100 - rise(split, 65)) / 42;
            let ridge = x + lean / 2;
            line(c, f, ridge - w * 3 / 4, y + h / 2, ridge, y + h * 3 / 5, 2, 0xffe6ab, light);
            line(c, f, ridge, y + h * 3 / 5, ridge + w / 2, y + h * 2 / 5, 2, 0xffba5b, light);
        }
        if split <= 0 { continue; }
        for j in 4 {
            let life = 248 + (i + j * 7) * 13 % 103;
            let t = split - j * 11;
            if t <= 0 || t >= life { continue; }
            let side = if j % 2 == 0 { -1 } else { 1 };
            let p = x + lean * (j + 2) / 6 + side * (w / 4 + t * (61 + i * 5 + j * 7) / life);
            let q = y + (life - t) * (h * (j + 2) / 6 + 4 * (31 + j * 9) * t / life) / life;
            let r = (w / 4 + j + 2) * rise(life - t, 103) / 100;
            if r > 0 { rock(c, f, p, q, r, r * 2, side * r * (life - 2 * t) / life); }
        }
    }
}

// Continuous spirals wind around a narrow core and unwind at the top.
// Dim the far side so the viewer can follow the direction of rotation.
fn gale(c: ui::Context, f: Field, front: bool) {
    let growth = rise(f.t + 25, 335);
    let release = rise(f.t - 610, 412);
    let height = 2 * growth;
    if !front {
        for arm in 2 {
            var x = 0;
            var y = 0;
            for i in 76 {
                let u = i / 75.0;
                let h = height * i / 75 + release * (75 - i) / 90;
                let r = 26 + h * 2 / 5 + release / 4;
                let a = f.age / 66.0 + arm * PI - u * 15.7;
                let p = h * h / 580 + ((cos(a) * r) as! i64);
                let q = h + ((sin(a) * (r / 5 + 5)) as! i64);
                let alpha = (145.0 + sin(a) * 85.0) as! i64;
                if i > 0 {
                    let w = 2 + ((sin(PI * u) * 6) as! i64);
                    line(c, f, x, y, p, q, w * 2, 0x2ba9ab, alpha / 3);
                    line(c, f, x, y, p, q, w, 0x54eacb, alpha);
                    line(c, f, x, y, p, q, 2, 0xe2fff2, alpha);
                }
                x = p; y = q;
            }
        }
    }
    for i in (if front { 5 } else { 14 }) {
        let t = (f.age * 3 / 5 + i * 43) % 220;
        let a = f.age / 57.0 + i * 1.76;
        let h = t * growth / 100;
        if front && h > 64 { continue; }
        let x = h * h / 580 + ((cos(a) * (42 + h / 3)) as! i64);
        let dx = (sin(a) * 12) as! i64;
        let alpha = rise(t, 40) * rise((if front { 64 } else { 220 }) - t, 44) / 46;
        tri(c, f, x - dx, h - 5, x + dx, h + 4, x + 4, h + 6, 0x95e97d, alpha);
    }
}

fn fire(c: ui::Context, f: Field, front: bool) {
    let height = rise(f.t + 9, 202) * (100 - rise(f.t - 569, 343)) / 100;
    if !front {
        glow(c, f, 0, 13 + height / 2, 117 + height / 3, 0xff4a0a, 53 + height);
        if height > 0 {
            for layer in 4 {
                let tone = [0xaf2522, 0xff5714, 0xffb20d, 0xfff6a3][layer];
                for i in 9 {
                    let x = (i - 4) * 24;
                    let pulse = sin(f.age / 69.0 + i * 2.7);
                    let h = ((177 - 7 * (i - 4) * (i - 4) + 29 * pulse) * height * (100 - 18 * layer) / 10000.0) as! i64;
                    var u = x;
                    var y = 0;
                    var w = 30 - layer * 4;
                    for j in 1..9 {
                        let v = h * j / 8;
                        let bend = sin(j * 0.91 + i * 2.1 - f.age / 65.0);
                        let p = x + v / 8 + ((bend * j * 1.96) as! i64);
                        let r = (30 - layer * 4) * (8 - j) / 8;
                        tri(c, f, u - w, y, u + w, y, p - r, v, tone, 244);
                        if r > 0 { tri(c, f, p + r, v, p - r, v, u + w, y, tone, 244); }
                        u = p; y = v; w = r;
                    }
                }
            }
        }
    }
    // Separate the curling sparks from the base so they survive the flame.
    for i in (if front { 6 } else { 23 }) {
        let life = if front { 198 } else { 347 };
        let t = (f.age + i * 113) % life;
        if t > f.age || f.t - t * 1000 / duration(f.power) > 780 { continue; }
        let x = i * 73 % 223 - 103 + ((sin(i * 1.8 + t / 54.0) * 17) as! i64) + t / 13;
        let h = t * (if front { 76 } else { 182 + i * 17 % 64 }) / life;
        let a = rise(t, 40) * rise(life - t, 98) / 40;
        line(c, f, x, h, x - 3, h - 9, 3, 0xff6719, a);
        line(c, f, x, h, x - 2, h - 4, 2, 0xffeb82, a);
    }
}

// Project every streak onto its own landing point. After the last shower
// only the splash crowns and spreading pools remain.
fn rain(c: ui::Context, f: Field, front: bool) {
    if !front { glow(c, f, 0, 26, 127, 0x286aff, 111); }
    for i in 38 {
        let age = f.t + 93 - (i * 137 + i * i * 43) % 418;
        if age < 0 { continue; }
        let life = age % 418;
        if f.t - life > 666 { continue; }
        let x = i * 59 % 271 - 130;
        let y = i * 37 % 47 - 23;
        let fall = 201 + i * 11 % 52;
        if life < fall {
            if front { continue; }
            let h = 213 * (fall - life) / fall;
            let len = 21 + i % 5 * 7;
            let u = x - h * 2 / 5;
            let a = rise(life, 49);
            line(c, f, u, h + y, u - len * 2 / 5, h + y + len, 3, 0x39a9ff, a * 3 / 2);
            line(c, f, u, h + y, u - len / 4, h + y + len * 2 / 3, 1, 0xe4ffff, a * 2);
            continue;
        }
        if front != (y < -9) { continue; }
        let t = life - fall;
        let fade = rise(418 - life, 153);
        let r = 3 + rise(t, 210) * (21 + i % 3 * 5) / 100;
        ring(c, f, x, y, r, 0x67d6ff, fade * 2);
        if i % 4 == 0 && t > 57 { ring(c, f, x, y, r - 10, 0xc0faff, fade); }
        if t >= 114 { continue; }
        for side in [-1, 1] {
            let dx = side * t / 6;
            let h = t * (114 - t) * (5 + i % 4) / 874;
            line(c, f, x + dx, y + h, x + dx - side * 3, y + h - (57 - t) / 8, 2, 0xe1ffff, 2 * (114 - t));
        }
    }
}

fn crystal(c: ui::Context, f: Field, x: i64, h: i64, w: i64, r: i64, tilt: i64, a: i64) {
    let top = x + tilt;
    let bottom = x - tilt;
    tri(c, f, top, h + r, x - w, h, bottom, h - r, 0x4084c1, a);
    tri(c, f, top, h + r, x + w, h, bottom, h - r, 0x91eaff, a);
    tri(c, f, top, h + r, x - w, h, x + w, h, 0xb4f6ff, a * 3 / 4);
    tri(c, f, top, h + r, x - w, h, x, h + r / 3, 0xf6ffff, a);
    line(c, f, top, h + r, x + w, h, 1, 0xffffff, a);
    line(c, f, x - w, h, bottom, h - r, 2, 0x50dcff, a);
}

fn flake(c: ui::Context, f: Field, x: i64, h: i64, r: i64, a: f64, alpha: i64) {
    glow(c, f, x, h, r + 7, 0x80e5ff, alpha / 2);
    for j in 6 {
        let angle = a + j * PI / 3;
        let dx = (cos(angle) * r) as! i64;
        let dy = (sin(angle) * r) as! i64;
        line(c, f, x, h, x + dx, h + dy, 3, 0x63ccff, alpha);
        line(c, f, x, h, x + dx, h + dy, 1, 0xffffff, alpha);
        for k in [-1, 1] {
            line(c, f, x + dx / 2, h + dy / 2, x + dx * 3 / 4 - dy * k / 4, h + dy * 3 / 4 + dx * k / 4, 1, 0xffffff, alpha);
        }
    }
}

fn snow(c: ui::Context, f: Field, front: bool) {
    if !front {
        let growth = rise(f.t, 298);
        let dissolve = rise(f.t - 618, 367);
        glow(c, f, 0, 67, 123, 0x87e5ff, 93);
        // The large snowflake blooms first. A halo of ice forms around it
        // and drops away in sequence while the lighter flakes drift on.
        flake(c, f, 0, 90, 9 + growth / 2, f.age / 703.0, 198 - dissolve * 7 / 4);
        for i in 9 {
            let size = rise(f.t - 108 - i * 21, 232);
            let fall = rise(f.t - 596 - i * 18, 295);
            if size == 0 || fall == 100 { continue; }
            let angle = i * TAU / 9 + f.age / 1830.0;
            let x = (cos(angle) * (56 + size * 3 / 5)) as! i64;
            let h = 95 + ((sin(angle) * 66) as! i64);
            let r = (20 + i * 7 % 16) * size / 100;
            if r < 2 { continue; }
            crystal(c, f, x, h - h * fall * fall / 10000, r / 3 + 2, r, x * r / 241, 237 - 2 * fall);
        }
    }
    // Slow, sparse foreground flakes stay close to the feet.
    let depth = if front { 73 } else { 242 };
    for i in (if front { 7 } else { 32 }) {
        let t = (f.age * (2 + i % 4) / 13 + i * 151) % depth;
        let h = depth - t;
        let a = f.age / 392.0 + i * 1.47;
        let x = i * 97 % 269 - 134 + ((sin(a * 1.6) * 29) as! i64);
        let alpha = rise(h, 33) * rise(t, 32) / 44;
        if !front && i % 5 == 0 {
            flake(c, f, x, h, 8 + i * 7 % 9, a, alpha);
        } else {
            line(c, f, x - 2, h, x + 2, h, 2, 0xa5eaff, alpha);
            line(c, f, x, h - 3, x, h + 3, 2, 0xffffff, alpha);
        }
    }
}

// A dim leader precedes each flash. Each localized pulse has its own
// silhouette; branch positions stay stable during its afterglow.
fn storm(c: ui::Context, f: Field, front: bool) {
    let beats = if f.power == 3 { 3 } else { 2 };
    for bolt in beats {
        let start = if beats == 3 { [104, 393, 676][bolt] } else { [130, 548][bolt] };
        let age = f.t - start;
        if age < -105 || age >= 410 { continue; }
        let side = if bolt == 0 { 0 } else { if bolt == 1 { 1 } else { -1 } };
        let root = side * 55;
        let alpha = rise(age + 8, 35) * rise(292 - age, 267) / 40;
        if front {
            if age < 0 { continue; }
            for i in 5 {
                let u = root + (i - 2) * rise(age, 290) / 2;
                let h = age * (410 - age) * (2 + i % 3) / 3500;
                line(c, f, u, h, u + 3, h + 4, 2, 0xe3d5ff, rise(410 - age, 292) * 2);
            }
            continue;
        }
        let charge = rise(age + 105, 95);
        let glowAlpha = charge * rise(410 - age, 388) / 100;
        glow(c, f, root, 9, 69 + alpha / 4, 0x8164ff, glowAlpha + alpha / 2);
        if age >= 0 { ring(c, f, root, 0, 11 + rise(age, 365), 0xddd4ff, 2 * glowAlpha); }
        let h = if bolt == 0 { 248 } else { 211 };
        var x = root;
        var y = 0;
        for i in 1..13 {
            let u = root + side * i * 3 + ((sin(i * 2.63 + bolt) * 16 + sin(i * 5.7 + bolt * 3.6) * 13) as! i64);
            let v = h * i / 12;
            let w = if side == 0 { 6 } else { 4 };
            if i * 100 >= 12 * (100 - charge) {
                line(c, f, x, y, u, v, 2, 0xc8a7ff, glowAlpha);
                if alpha > 0 {
                    line(c, f, x, y, u, v, w + 9, 0x6235ff, alpha / 2);
                    line(c, f, x, y, u, v, w + 3, 0x659bff, alpha);
                    line(c, f, x, y, u, v, w, 0xf2ffff, alpha);
                    if i % 4 == 2 {
                        let d = if i == 6 { -1 } else { 1 };
                        let p = u + d * 33;
                        line(c, f, u, v, p, v - 19, 3, 0xb1baff, alpha);
                        line(c, f, p, v - 19, p - d * 6, v - 25, 2, 0xe8fcff, alpha);
                        line(c, f, p - d * 6, v - 25, p + d * 14, v - 47, 1, 0xfbffff, alpha);
                    }
                }
            }
            x = u; y = v;
        }
    }
}

fn draw(c: ui::Context, effect: i64, x: i64, ground: i64, dir: i64, t: i64, power: i64, front: bool) {
    let duration_ms = duration(power);
    if t < 0 || t >= duration_ms || effect < 0 || effect > 6 { return; }
    let phase = t * 1000 / duration_ms;
    let alpha = (35 + rise(phase, 104) * 2) * rise(1000 - phase, 291) / 100;
    let f = Field { x, ground, dir, 48 + power * 19, alpha, t, phase, power };
    if effect == 0 { fracture(c, f, front); }
    if effect == 1 && !front { pillars(c, f); }
    if effect == 2 { gale(c, f, front); }
    if effect == 3 { fire(c, f, front); }
    if effect == 4 { rain(c, f, front); }
    if effect == 5 { snow(c, f, front); }
    if effect == 6 { storm(c, f, front); }
}
