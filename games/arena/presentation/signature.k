namespace signature;

import gfx;
import ui;

// The six officers with extended action sheets already have their own accents.
let slot: i64[40] = [
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9,
    -1, 10, -1, 11, -1, 12, -1, -1, 13, 14,
    15, 16, 17, 18, 19, 20, 21, 22, 23, 24,
    -1, 25, 26, 27, 28, 29, 30, 31, 32, 33,
];

// Source-space torso axis and standing height. A bent or airborne pose keeps
// its proportions, even when the reach changes the size of the silhouette.
let anchor: i64[2][34] = [
    [226, 338], [694, 346], [1164, 327],
    [305, 306], [676, 355], [1118, 346],
    [252, 340], [673, 358], [1135, 335],

    [235, 324], [674, 311], [1147, 320],
    [202, 342], [665, 312], [1111, 345],
    [230, 320], [669, 337], [1134, 308],

    [225, 346], [670, 310], [1140, 345],
    [218, 337], [665, 319], [1170, 333],
    [204, 352], [608, 360], [1125, 342],

    [204, 306], [640, 324], [1139, 350],
    [198, 323], [653, 319], [1178, 349],
    [196, 333],
];

let cellW:  i64 = 472;
let cellH:  i64 = 388;
let width:  i64 = 6 * cellW;
let height: i64 = 3 * cellH;
var pages: gfx::Texture[4] = [gfx::Texture { 0 }; 4];
var pivot: i64[34]         = [0; 34];

fn has(n: i64) -> bool {
    return n >= 0 && n < slot.len && slot[n] >= 0;
}

// Several silhouettes cross the nominal grid boundaries. Flood the opaque
// islands once, then place each one and its reflection in separate padded
// cells. Preserve the antialiasing on each connected outline.
fn extract(page: i64, src: const u8[:], w: i64, h: i64, dst: u8[:]) {
    var live: bool[>..] = [];
    live.resize(w * h, false);
    for p in live.len { live[p] = src[p * 4 + 3] >= 50; }
    var queue: i64[>..] = [];
    queue.resize(cellW * cellH, 0);
    for p in w * h {
        if !live[p] { continue; }
        var left = w; var right: i64 = 0; var bottom: i64 = 0;
        let top = p / w;
        var count: i64 = 1; var cursor: i64 = 0;
        queue[0] = p;
        live[p] = false;
        while cursor < count {
            let at = queue[cursor]; cursor += 1;
            let x = at % w; let y = at / w;
            if x < left { left = x; }
            if x > right { right = x; }
            if y > bottom { bottom = y; }
            for dy in [-1, 0, 1] {
                for dx in [-1, 0, 1] {
                    if x + dx < 0 || x + dx >= w || y + dy < 0 || y + dy >= h { continue; }
                    let next = at + dy * w + dx;
                    if !live[next] { continue; }
                    live[next] = false;
                    queue[count] = next;
                    count += 1;
                }
            }
        }
        if count < 2048 { continue; }
        let col = (left + right) * 3 / (2 * w);
        let row = (top + bottom) * 3 / (2 * h);
        let i = page * 9 + row * 3 + col;
        assert(i < anchor.len && pivot[i] == 0);
        assert(right - left + 5 <= cellW && bottom - top + 5 <= cellH);
        pivot[i] = anchor[i][0] - left + 2;
        for k in count {
            let pixel = queue[k];
            let x = col * cellW + 2 + pixel % w - left;
            let y = (row + 1) * cellH - 3 + pixel / w - bottom;
            let a = (y * width + x) * 4;
            let b = ((y + 1) * width - 1 - x) * 4;
            for channel in 4 {
                dst[a + channel] = src[pixel * 4 + channel];
                dst[b + channel] = src[pixel * 4 + channel];
            }
        }
    }
}

fn init() {
    for page in 4 {
        let sheet = gfx::load_texture(str("assets/contact-", page, ".png"), 0);
        assert(sheet.id != 0);
        let info = gfx::texture_info(sheet);
        let w = info.width as i64; let h = info.height as i64;
        var src: u8[>..] = [];
        src.resize(w * h * 4, 0);
        assert(gfx::read_texture(sheet, gfx::Region {}, src));
        gfx::release(sheet);
        var dst: u8[>..] = [];
        dst.resize(width * height * 4, 0);
        extract(page, src, w, h, dst);
        pages[page] = gfx::texture2d(width, height);
        assert(gfx::update_texture(pages[page], dst));
    }
    for x in pivot { assert(x > 0 && x < cellW); }
}

fn draw(c: ui::Context, n: i64, x: i64, y: i64, h: i64, dir: i64, tint: ui::Color) {
    if !has(n) { return; }
    let i = slot[n];
    let mirror = if n == 3 { dir > 0 } else { dir < 0 };
    let col = if mirror { 5 - i % 3 } else { i % 3 };
    let box = ui::rect(col * cellW, i % 9 / 3 * cellH, cellW, cellH);
    let image = ui::subimage_id(pages[i / 9].id, width as u16, height as u16, box);
    let unit = anchor[i][1];
    let w = cellW * h / unit;
    let heightPx = cellH * h / unit;
    let axis = pivot[i] * h / unit;
    let left = if mirror { x - w + axis } else { x - axis };
    ui::draw_image(c, ui::rect(left, y - heightPx + 2 * h / unit, w, heightPx), image, tint);
}
