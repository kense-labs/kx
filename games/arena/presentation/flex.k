namespace flex;
import games.arena.presentation.appearance;
import gfx;
import ui;
import math;
import games.arena.domain.duel;
import games.arena.domain.technique;

// The tip is drawn independently of the body. Sample a damped oscillation
// on the animation clock so both ends of the trail freeze during hit-stop.
fn bend(n: i64, mode: i64, pose: i64, age: i64, form: i64, confirmed: bool) -> i64 {
    if age < 0 || age >= 219 { return 0; }
    if appearance::looks[n].trail != appearance::LONG { return 0; }
    if pose != 2 && pose != 3 && pose != 10 && pose != 11 && pose != 14 && pose != 15 && pose != 18 && pose != 19 && pose != 20 && pose != 22 && pose != 23 { return 0; }
    let direction = if pose == 23 || pose == 11 || mode == technique::LAUNCH { 1 } else { if pose == 22 || form == 3 { -1 } else { if form == 2 { 1 } else { -1 } } };
    let weight = if mode == duel::FORM || mode == technique::SLAM || mode == 6 { 16 } else { 12 };
    let strength = if confirmed { weight } else { weight / 2 };
    let period = if n == 10 || n == 17 { 21.0 } else { 26.0 };
    let decay = (219 - age) / 219.0;
    return (sin(age / period) * strength * decay * decay * direction) as! i64;
}

// The outer part of each cel has a transparent margin around the prop.
// Keep the inner panel rigid. Neighboring strips share exact texel edges
// and output edges, including on a mirrored sprite.
fn draw(c: ui::Context, tex: gfx::Texture, tw: u16, th: u16, sx: i64, sy: i64, sw: i64, sh: i64,
        x: i64, y: i64, w: i64, h: i64, dir: i64, amount: i64, tint: ui::Color) {
    let span = sw * 31 / 100;
    let cut = sw - span;
    let start = if dir < 0 { span } else { 0 };
    let first = if dir < 0 { 0 } else { cut };
    let base = ui::subimage_id(tex.id, tw, th, ui::rect(sx + start, sy, cut, sh));
    let left = start * w / sw;
    ui::draw_image(c, ui::rect(x + left, y, (start + cut) * w / sw - left, h), base, tint);
    for i in 32 {
        let a = first + i * span / 32;
        let b = first + (i + 1) * span / 32;
        let t = if dir < 0 { 31 - i } else { i };
        let shift = amount * t * t * (93 - 2 * t) / (31 * 31 * 31);
        let img = ui::subimage_id(tex.id, tw, th, ui::rect(sx + a, sy, b - a, sh));
        ui::draw_image(c, ui::rect(x + a * w / sw, y + shift, b * w / sw - a * w / sw, h), img, tint);
    }
}
