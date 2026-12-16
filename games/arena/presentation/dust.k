namespace dust;
import games.arena.domain.agility;

import ui;
import games.arena.domain.duel;
import games.arena.domain.advance;

// A contact stays on the ground after its owner has moved on. A zero drift
// sends the material in both directions on a landing.
struct Contact {
    at:    i64 = -1000,
    x:     i64 = 0,
    y:     i64 = 0,
    drift: i64 = 0,
    force: i64 = 0,
    seed:  i64 = 0,
}

struct Track {
    at:    i64        = -1000,
    map:   i64        = -1,
    air:   i64        = 0,
    fall:  i64        = 0,
    next:  i64        = 0,
    marks: Contact[6] = [Contact { .. }; 6],
}

var tracks: Track[2] = [Track { .. }; 2];

// Turf, camp sand, wet mud, deck planks, brick and terrace stone.
let earth: i64[6] = [0xb17c4c, 0xcf9057, 0x666580, 0xa96a42, 0x737991, 0xb5957b];
let light: i64[6] = [0xf4d692, 0xffdc92, 0xaedbff, 0xffbb66, 0xc5d9ea, 0xffe2b4];
let grain: i64[6] = [0xc2c65d, 0xe2ae61, 0x554139, 0xd4914c, 0x9ca2b3, 0xd6be9f];

fn tint(rgb: i64, alpha: i64) -> ui::Color {
    return ui::rgba(rgb >> 16, (rgb >> 8) & 255, rgb & 255, alpha);
}

fn emit(a: Track&, at: i64, x: i64, y: i64, drift: i64, force: i64) {
    if at <= a.at { return; }
    let seed = (at % 89 + 997 + x * 5 + y * 3) % 113;
    a.marks[a.next] = Contact { at, x, y, drift, force, seed };
    a.next = (a.next + 1) % a.marks.len;
}

fn plume(c: ui::Context, map: i64, p: Contact, age: i64) {
    let wet = map == 2;
    let life = 138 + 23 * p.force;
    if age < 0 || age >= life || p.force == 0 { return; }
    let f = p.force;
    let spread = if p.drift == 0 { if f == 5 { 46 } else { 19 } } else { 1 };
    let alpha = (life - age) * (84 + f * 19) / life;
    if wet {
        // A shallow expanding ripple replaces the hanging dust in the rain.
        let r = 6 + age * (18 + 7 * f) / life;
        ui::stroke_circle(c, ui::rect(p.x - r, p.y - r / 5, r * 2, 2 + r * 2 / 5), 1.0, tint(light[map], alpha));
    } else {
        let density = if map <= 1 { 100 } else { if map == 3 { 49 } else { 68 } };
        for i in 2 + f {
            let t = age - 8 * (i % 3);
            if t < 0 { continue; }
            let sign = if p.drift == 0 { 2 * (i % 2) - 1 } else { p.drift };
            let k = (p.seed + 37 * i) % 29;
            let travel = (17 + f * 7 + k) * t * (2 * life - t) / (life * life);
            let x = p.x + sign * (spread + k / 4 + travel);
            let y = p.y - 1 + (k % 7) - 3 - t * (5 + f * 3 + k / 4) / life;
            let w = 5 + f + k % 4 + t * (10 + f * 2) / life;
            let h = 2 + f / 2 + k % 3 + t * (4 + f) / life;
            let a = alpha * density / 180;
            ui::fill_circle(c, ui::rect(x - w, y - h, 2 * w, 2 * h), tint(earth[map], a));
            ui::fill_circle(c, ui::rect(x - w / 2, y - h - 1, w, h), tint(light[map], a * 3 / 4));
        }
    }
    // Each chip follows its own short arc with a fixed launch point.
    for i in 2 + f * 2 {
        let k = (p.seed * 13 + i * 47) % 101;
        let t = age - k % 21;
        let span = life - 22 - k % 51;
        if t < 0 || t >= span { continue; }
        let sign = if p.drift == 0 { 2 * (i % 2) - 1 } else { p.drift };
        let height = 4 + (4 + k % 6) * f;
        let x = p.x + sign * (spread + k % 10 + (12 + f * 7 + k % 38) * t / span);
        let y = p.y - 2 + k % 6 - 4 * height * t * (span - t) / (span * span);
        let a = alpha * (span - t / 2) / span;
        let length = 2 + k % 4;
        if wet && i % 3 != 0 {
            let dy = (span - 2 * t) * 7 / span;
            ui::stroke_line(c, x, y, x - sign * 2, y + dy, 2, tint(light[map], a));
        } else if map == 0 || map == 3 {
            // Long grass blades and warm, thin splinters from the deck.
            let dy = if map == 0 { length * (span - 2 * t) / span } else { 1 };
            ui::fill_triangle(c, x, y, x + sign * (length + 3), y + dy, x, y + 2, tint(grain[map], a));
        } else {
            let color = if i % 3 == 0 && !wet { light[map] } else { grain[map] };
            ui::fill_triangle(c, x, y, x + sign * length, y - 2, x + sign, y + 2, tint(color, a));
        }
    }
}

fn draw(c: ui::Context, map: i64, x: i64, y: i64, dir: i64, mode: i64, air: i64, elapsed: i64, landing: i64,
        down: i64, blend: i64, now: i64, side: i64) {
    update(c, tracks[side], map, x, y, dir, mode, air, elapsed, landing, down, blend, now);
}

fn update(c: ui::Context, a: Track&, map: i64, x: i64, y: i64, dir: i64, mode: i64, air: i64, elapsed: i64,
          landing: i64, down: i64, blend: i64, now: i64) {
    if a.map != map || now < a.at || now - a.at > 400 { a = Track { map: map, .. }; }
    let fall = if down > 0 { (duel::DOWN_TICKS - down) * 50 + blend } else { 0 };
    if down > 0 {
        // The prone drawing touches down at 400 ms and settles at 550 ms.
        if a.fall < 400 && fall >= 400 { emit(a, now, x, y, 0, 5); }
        if a.fall < 550 && fall >= 550 { emit(a, now, x, y, 0, 2); }
    } else if air > 0 {
        if a.air == 0 && (air >= 13 || mode == agility::POUNCE) { emit(a, now, x - dir * 19, y, -dir, 3); }
    } else if landing >= 0 && landing < 80 {
        if landing >= 35 { emit(a, now - landing + 35, x, y, 0, 4); }
    } else if elapsed >= 0 {
        if mode == agility::ROLL && elapsed < 350 {
            emit(a, now - elapsed % 100, x - dir * 24, y, -dir, 3);
        } else if mode == agility::DODGE && elapsed < 60 {
            emit(a, now - elapsed, x + dir * 22, y, dir, 3);
        } else if mode == 1 || mode == duel::RUN {
            let running = mode == duel::RUN;
            let interval = if running { 166 } else { 248 };
            let phase = elapsed % interval;
            let far = (elapsed / interval) % 2 == 0;
            let heel = if !running { -26 } else if far { 31 } else { 9 };
            if phase < 65 {
                emit(a, now - phase, x - dir * heel, y + (if far { -3 } else { 3 }), -dir, if running { 2 } else { 1 });
            }
        } else if duel::running_attack(mode) {
            // A high drive kicks up one clump at takeoff. The low slide
            // drags a thinner line of grit along the floor.
            if duel::running_pose(mode) == duel::DASH_STRIKE {
                if elapsed < 70 { emit(a, now - elapsed, x - dir * 37, y, -dir, 5); }
            } else if elapsed < 150 {
                emit(a, now - elapsed % 50, x + dir * (28 - elapsed / 4), y, -dir, if elapsed < 50 { 4 } else { 2 });
            }
        } else if elapsed < 80 && (advance::active(mode) || mode == duel::THRUST) {
            let force = if mode == advance::REPEAT { 5 } else { if mode == duel::THRUST { 2 } else { 4 } };
            emit(a, now - elapsed, x - dir * 22, y, -dir, force);
        }
    }
    a.air = air;
    a.fall = fall;
    a.at = now;
    for p in a.marks { plume(c, map, p, now - p.at); }
}
