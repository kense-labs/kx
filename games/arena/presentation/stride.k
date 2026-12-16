namespace stride;
import games.arena.presentation.regalia;
import games.arena.presentation.choreography;
import games.arena.presentation.sequence;

import gfx;
import ui;
import games.arena.domain.duel;
import games.arena.domain.technique;
import games.arena.domain.projectile;
import games.arena.presentation.motion;

// These alternate drawings keep the long silhouettes at their native aspect
// ratio. Coordinates are anchored to the torso and the supporting foot.
var sheets:  gfx::Texture[6] = [gfx::Texture { 0 }; 6];
var accents: gfx::Texture[3] = [gfx::Texture { 0 }; 3];
fn init() {
    for i in accents.len {
        accents[i] = gfx::load_texture(str("assets/form-", i, ".png"), 0);
        assert(accents[i].id != 0);
    }
    for i in sheets.len {
        sheets[i] = gfx::load_texture(str("assets/stride-", i, ".png"), 0);
        assert(sheets[i].id != 0);
    }
    regalia::mount(sheets, accents, scaleUnits, accentUnits);
}

let scaleUnits:  i64[6] = [205, 205, 213, 205, 198, 222];
let accentUnits: i64[6] = [205, 207, 211, 207, 197, 201];
let accentRows = regalia::layout;
let anchor: i64[4][6] = [
    [30, 12, 36, 39], [31, 30, 41, 56], [33, 33, 43, 36],
    [47, 45, 47, 52], [19, 25, 36, 25], [34, 26, 40, 41],
];

fn sheet_index(n: i64) -> i64 {
    return if n < 10 { n } else { if n == 11 { 10 } else { n - 2 } };
}

// All compact poses use the native 344:264 aspect, including recovery.
fn compact(c: ui::Context, page: gfx::Texture, n: i64, x: i64, foot: i64, h: i64, dir: i64, pose: i64, tint: ui::Color) {
    let col = if dir < 0 { 7 - pose % 4 } else { pose % 4 };
    let row = sheet_index(n) % 2 * 3 + pose / 4;
    let img = ui::subimage_id(page.id, 2752, 1584, ui::rect(col * 344, row * 264, 344, 264));
    let w = h * 344 / 220;
    let height = h * 264 / 220;
    ui::draw_image(c, ui::rect(x - w / 2, foot - height + 3, w, height), img, tint);
}
fn offsets(n: i64) -> i64[12] {
    var shift: i64[12] = [0, -5, 28, 12, 5, 3, 0, -8, 0, 5, 12, 6];
    if n == 36 || n == 37 { shift[0] += 22; }
    if n == 2 || n == 30 || n == 33 { shift[0] += 15; }
    if n == 3 { shift[4] -= 11; shift[5] += 10; }
    if n == 12 { for j in [2, 3, 6] { shift[j] += 10; } }
    if n == 6 || n == 24 || n == 26 { shift[2] -= 14; }
    if n == 33 { for j in 4..7 { shift[j] -= 14; } }
    return shift;
}
fn slot(n: i64) -> i64 {
    if n == 12 { return 0; }
    if n == 16 { return 1; }
    if n == 10 { return 2; }
    if n == 14 { return 3; }
    if n == 17 { return 4; }
    if n == 30 { return 5; }
    return -1;
}

// Never alternate compact and extended drawings during a fight. These
// use different projections even when the poses have the same index.
fn combat(n: i64, base: i64) -> i64 {
    return if slot(n) >= 0 && base < 12 { base + 12 } else { base };
}
fn cel(a: const motion::Track&, n: i64, age: i64, base: i64) -> i64 {
    if a.linked && age < motion::contact(a.move) { return combat(n, a.bridge); }
    return combat(n, action(a, n, age, base));
}
fn action(a: const motion::Track&, n: i64, age: i64, base: i64) -> i64 {
    if slot(n) < 0 || a.last == 5 || a.last == 4 || a.last >= duel::CHARGING && a.last <= duel::BURSTING { return base; }
    let m = a.move;
    if m == projectile::CAST && age < motion::span(a) { return if base == 2 { 14 } else { base }; }
    if age < motion::span(a) {
        if n == 10 && m == technique::LAUNCH {
            if age < 28 { return 15; }
            let cells = [23, 25, 25, 18, 18, 23, 25, 25, 21, 26, 26, 18, 18, 25, 25, 21, 21, 27, 27, 22, 23, 27, 27, 22];
            return cells[min(age / 100, 23)];
        }
        if n == 10 && m == technique::FIRST && age >= 100 {
            let cells = [14, 14, 13, 15, 13, 26, 26, 18, 13, 14, 14, 15, 21, 23, 25, 18, 13, 26, 14, 13];
            return cells[min(age / 110, 19)];
        }
        if sequence::basic(m) || m >= technique::FIRST && m <= technique::THIRD { let hit = motion::contact(m);
            let cel = choreography::pose(n, m, a.series, age, hit, true);
            return choreography::link(n, m, a.streak, age - hit, true, cel); }
        if m == technique::LAUNCH {
            if age < 28 { return 15; }
            if age < 118 { return 25; }
            return if age < 155 { 18 } else { 17 };
        }
        if m == technique::SLAM {
            if age < 36 { return 21; }
            if age < 132 { return 27; }
            if age < 203 { return 15; }
            return 20;
        }
        if m == duel::AIR_STRIKE { return choreography::pose(n, m, a.streak, age, motion::contact(m), true); }
        if m == 3 {
            // The second accent releases through each officer's signature
            // path. The closing movement returns the hands to a ready pose.
            if age >= 242 && age < 385 { return [24, 25, 26, 27, 14][sequence::variant(n, duel::FORM, 0)]; }
            if age >= 385 && age < 480 { return if n == 30 || n == 12 { 27 } else { 15 }; }
            return combat(n, base);
        }
        if duel::running_attack(m) { return motion::running_cel(m, base); }
        if m == duel::SWEEP { return if age < 31 { 13 } else { 24 }; }
        if m == 6 && age < 36 { return base; }
        if age < 22 { return 13; }
        if age < 106 { return if m == technique::SECOND { 23 } else { 14 }; }
        return if age < 147 { 20 } else { 13 };
    }
    return base;
}

// Horizontal center of the torso, measured from the opaque mass in
// each cel. A constant unit per officer keeps the scale independent of
// camera distance, swing, facing and proximity to the opponent.
let pivot: i64[12][6] = [
    [50, 53, 63, 60, 56, 46, 39, 53, 55, 43, 65, 54],
    [67, 62, 74, 64, 44, 70, 53, 65, 71, 57, 66, 48],
    [57, 68, 72, 73, 52, 51, 38, 56, 77, 53, 62, 55],
    [67, 63, 63, 59, 51, 56, 55, 57, 69, 58, 58, 55],
    [50, 40, 63, 31, 40, 57, 42, 47, 61, 48, 34, 37],
    [66, 73, 66, 79, 80, 69, 63, 79, 68, 72, 57, 73],
];
fn draw(c: ui::Context, n: i64, x: i64, foot: i64, h: i64, dir: i64, frame: i64, tint: ui::Color) {
    let i = frame - 12;
    let slotId = slot(n);
    if frame >= 24 { accent(c, slotId, x, foot, h, dir, frame - 24, tint); return; }
    let dx = pivot[slotId][i];
    let col = if dir < 0 { 7 - i % 4 } else { i % 4 };
    let region = ui::rect(col * 512, i / 4 * 416, 512, 416);
    let image = ui::subimage_id(sheets[slotId].id, 4096, 1248, region);
    let unit = scaleUnits[slotId];
    let width = h * 512 / unit;
    let height = h * 416 / unit;
    let cx = x + dir * dx * h / 176;
    ui::draw_image(c, ui::rect(cx - width / 2, foot - height + 4, width, height), image, tint);
}

// Center the entire silhouette within a selection column. The battle
// pivot would put the leading edge on the neighbouring portrait.
fn preview(c: ui::Context, n: i64, x: i64, y: i64, h: i64, dir: i64, ready: bool) {
    let frame = if ready { 8 } else { 0 };
    let col = if dir == 1 { 0 } else { 7 };
    let region = ui::rect(col * 512, frame / 4 * 416, 512, 416);
    let image = ui::subimage_id(sheets[slot(n)].id, 4096, 1248, region);
    let width = if n != 30 { if h >= 110 { 231 } else { 209 } } else { if h >= 110 { 204 } else { 186 } };
    let height = width * 416 / 512;
    ui::draw_image(c, ui::rect(x - width / 2, y - height + 2, width, height), image, ui::rgb(255, 255, 255));
}

// Full-body drawings for low, rising, turning and descending contacts.
// The source cells have transparent gutters and their own torso pivots.
fn accent(c: ui::Context, id: i64, x: i64, foot: i64, h: i64, dir: i64, index: i64, tint: ui::Color) {
    let row = accentRows[id];
    let col = if dir < 0 { 7 - index } else { index };
    let region = ui::rect(col * 512, (row % 2) * 416, 512, 416);
    let image = ui::subimage_id(accents[row / 2].id, 4096, 832, region);
    let unit = accentUnits[id];
    let width = h * 512 / unit;
    let height = h * 416 / unit;
    let cx = x + dir * anchor[row][index] * h / 176;
    ui::draw_image(c, ui::rect(cx - width / 2, foot - height + 3, width, height), image, tint);
}
