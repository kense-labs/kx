namespace stride;
import games.arena.presentation.sequence;
import games.arena.presentation.flex;

import gfx;
import ui;
import games.arena.domain.duel;
import games.arena.domain.technique;
import games.arena.domain.projectile;
import games.arena.presentation.motion;

// These alternate drawings keep the long silhouettes at their native aspect
// ratio. Coordinates are anchored to the torso and the supporting foot.
var sheets: gfx::Texture[5] = [gfx::Texture { 0 }; 5];
fn init() {
    for i in 5 {
        sheets[i] = gfx::load_texture(str("assets/stride-", i, ".png"), 0);
        assert(sheets[i].id != 0);
    }
}

fn slot(n: i64) -> i64 {
    if n == 12 { return 0; }
    if n == 16 { return 1; }
    if n == 10 { return 2; }
    if n == 14 { return 3; }
    if n == 17 { return 4; }
    return -1;
}

fn cel(a: const motion::Track&, n: i64, age: i64, base: i64, gap: i64) -> i64 {
    if slot(n) < 0 || a.last == 5 || a.last == 4 || a.last >= duel::CHARGING && a.last <= duel::BURSTING { return base; }
    let m = a.move;
    if m == projectile::CAST && age < motion::duration(m) { return if base == 2 { 14 } else { base }; }
    if age < motion::duration(m) {
        if m == duel::FORM && base == 11 { return base; }
        if sequence::basic(m) { return sequence::pose(sequence::variant(n, m, a.series), age, motion::contact(m), true); }
        if m == technique::LAUNCH {
            if age < 28 { return 15; }
            if age < 96 { return 23; }
            return if age < 155 { 18 } else { 17 };
        }
        if m == technique::SLAM {
            if age < 36 { return 21; }
            if age < 118 { return 22; }
            if age < 203 { return 15; }
            return 20;
        }
        if m == duel::AIR_STRIKE {
            if age < 28 { return 17; }
            if age < 104 { return [22, 18, 18, 14, 23, 6][a.streak % 6]; }
            return 23;
        }
        if m == 3 {
            if age < 32 { return 13; }
            if age < 125 { return 14; }
            if age >= 205 && age < 300 { return 23; }
            return base;
        }
        if m == duel::RUSH { return if age < 22 { 16 } else { if age < 130 { 15 } else { 13 } }; }
        if m == duel::SWEEP { return if age < 31 { 13 } else { 15 }; }
        if m == 6 && age < 36 { return base; }
        if age < 22 { return 13; }
        if age < 106 { return if m == technique::SECOND { 23 } else { 14 }; }
        return if age < 147 { 20 } else { 13 };
    }
    // Shift to the compact stance in close quarters.
    if base == 0 { return if gap < 310 { 0 } else { 12 }; }
    if base == 4 || base == 5 { return base + 12; }
    if base == 6 { return 17; }
    if base == 9 { return 21; }
    return base;
}

fn draw(c: ui::Context, n: i64, x: i64, foot: i64, h: i64, dir: i64, frame: i64, tint: ui::Color, bend: i64) {
    let i = frame - 12;
    let slotId = slot(n);
    let pivot: i64[12] = [50, 43, 43, 55, 38, 50, 47, 52, 49, 43, 31, 39];
    let dx = pivot[i] + (if slotId == 2 { 7 } else { if slotId == 3 { -7 } else { 0 } });
    let col = if dir < 0 { 7 - i % 4 } else { i % 4 };
    let region = ui::rect(col * 512, i / 4 * 416, 512, 416);
    let image = ui::subimage_id(sheets[slotId].id, 4096, 1248, region);
    let unit = if slotId == 2 { 213 } else { 205 };
    let width = h * 512 / unit;
    let height = h * 416 / unit;
    let cx = x + dir * dx * h / 176;
    if bend != 0 {
        flex::draw(c, sheets[slotId], 4096, 1248, col * 512, i / 4 * 416, 512, 416, cx - width / 2, foot - height + 4, width, height, dir, bend, tint);
    } else { ui::draw_image(c, ui::rect(cx - width / 2, foot - height + 4, width, height), image, tint); }
}
