namespace stance;

import gfx;
import ui;
import math;
import games.arena.presentation.appearance;
import games.arena.presentation.motion;

// Standing portraits occupy ten slots per faction, exactly like the HUD.
// Left-facing cels use a mirrored copy, including the trailing cloth.
var sheets: gfx::Texture[4] = [gfx::Texture { 0 }; 4];

fn init() {
    for i in 4 {
        sheets[i] = gfx::load_texture(str("assets/ready-", i, ".png"), 0);
        assert(sheets[i].id != 0);
        let dims = gfx::texture_info(sheets[i]);
        assert(dims.width == 3840 && dims.height == 832);
    }
}

fn relaxed(a: const motion::Track&, now: i64, gap: i64) -> bool {
    if a.last != 0 || a.air > 0 || gap < 298 || now - a.turn < 170 || now - a.landed < 340 { return false; }
    return now - a.step >= 440 && now - a.at >= motion::duration(a.move) + 230;
}

// Selection preserves each illustration's original gaze. In a duel
// the same cell is mirrored only if the actor turns the other way.
let facing: i64[40] = [
    1, -1, 1, -1, -1, 1, 1, -1, 1, -1,
    1, -1, 1, -1, 1, 1, -1, 1, -1, 1,
    1, 1, -1, 1, 1, 1, 1, -1, 1, 1,
    1, -1, 1, -1, 1, 1, 1, 1, 1, 1,
];
fn column(n: i64, dir: i64) -> i64 {
    return if dir == 0 || dir == facing[n] { n % 5 } else { 9 - n % 5 };
}
fn draw(c: ui::Context, n: i64, x: i64, foot: i64, h: i64, dir: i64, now: i64) {
    let look = appearance::looks[n];
    let period = if look.trail == appearance::WIND { 507 } else { if look.trail == appearance::HEAVY { 392 } else { 433 } };
    let breath = ((1.0 + sin(now / (period + n % 7 * 11.0) + n)) * h / 154.0) as! i64;
    let col = column(n, dir);
    let rect = ui::rect(col * 384, n % 10 / 5 * 416, 384, 416);
    let image = ui::subimage_id(sheets[n / 10].id, 3840, 832, rect);
    let w = h * 384 / 340;
    let height = h * 416 / 340 + breath;
    ui::draw_image(c, ui::rect(x - w / 2, foot - height + 4 * h / 340, w, height), image, ui::rgb(255, 255, 255));
}
