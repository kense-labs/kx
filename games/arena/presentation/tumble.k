namespace tumble;
import gfx;
import ui;
import math;

// Five recoil angles, rise, landing and rest, then their
// mirrors. The grounded silhouettes are separately illustrated per fighter.
let cell:  i64 = 176;
let unit:  i64 = 102;
let width: i64 = 16 * cell;
let rows:  i64 = 10;
var pages:   gfx::Texture[4] = [gfx::Texture { 0 }; 4];
var contact: i64[320]        = [0; 320];

var actors: gfx::Texture[40] = [gfx::Texture { 0 }; 40];

fn bake(sheet: gfx::Texture, n: i64, row: i64, w: i64, h: i64, base: i64, out: u8[:], ground: bool) {
    let column = if ground { n % 2 } else { 3 };
    let rect = gfx::Region { x: (w * column) as i32, y: (row * h) as i32, w: w as i32, h: h as i32, d: 1 };
    var src: u8[>..] = [];
    src.resize(w * h * 4, 0);
    assert(gfx::read_texture(sheet, rect, src));
    // Spin about the opaque silhouette's centre. The support point changes
    // with rotation, including the edge of a cape or an outstretched arm.
    var sumX:  i64 = 0;
    var sumY:  i64 = 0;
    var count: i64 = 0;
    for y in h {
        for x in w {
            if src[(y * w + x) * 4 + 3] >= 128 { sumX += x; sumY += y; count += 1; }
        }
    }
    assert(count > 0);
    // Leave room for the two widest outstretched silhouettes.
    let px = if ground { w / 2 } else { sumX / count + (if n == 36 || n == 37 { 10 } else { 0 }) };
    let py = sumY / count;
    let first = if ground { 5 } else { 0 };
    let last = if ground { 8 } else { 5 };
    for f in first..last {
        let angle = if f == 5 { -0.36 } else { if ground { (7 - f) * 0.1309 } else { f * 0.18 } };
        let co = cos(angle) * base / unit;
        let si = sin(angle) * base / unit;
        var floor: i64 = 0;
        for y in cell {
            let dy = y - cell / 2;
            let start = ((n % rows * cell + y) * width + f * cell) * 4;
            for x in cell {
                let dx = x - cell / 2;
                let a = px + ((co * dx - si * dy) as! i64);
                let b = py + ((si * dx + co * dy) as! i64);
                if a < 0 || a >= w || b < 0 || b >= h { continue; }
                let k = (b * w + a) * 4;
                if src[k + 3] == 0 { continue; }
                let right = start + x * 4;
                let left = start + (9 * cell - 1 - x) * 4;
                for j in 4 {
                    out[right + j] = src[k + j];
                    out[left + j] = src[k + j];
                }
                if src[k + 3] >= 128 { floor = dy + 1; }
            }
        }
        contact[n * 8 + f] = floor;
    }
}

fn dedicated(n: i64) -> i64 {
    if n == 10 { return 4; }
    if n == 12 { return 5; }
    if n == 16 { return 6; }
    if n == 14 { return 7; }
    if n == 17 { return 33; }
    return -1;
}

fn sheet_index(n: i64) -> i64 {
    return if n < 10 { n } else { if n == 11 { 10 } else { n - 2 } };
}

fn init(art: const gfx::Texture[:]) {
    for page in 4 {
        let resting = gfx::load_texture(str("assets/prone-", page, ".png"), 0);
        assert(resting.id != 0);
        defer gfx::release(resting);
        var pixels: u8[>..] = [];
        pixels.resize(width * cell * rows * 4, 0);
        for i in rows {
            let n = page * rows + i;
            let slot = dedicated(n);
            let index = sheet_index(n);
            actors[n] = art[if slot >= 0 { slot } else { 8 + index / 2 }];
            if slot >= 0 {
                bake(actors[n], n, 1, 512, 416, 298, pixels, false);
            } else {
                bake(actors[n], n, (index % 2) * 3 + 1, 344, 264, 220, pixels, false);
            }
            bake(resting, n, i / 2, 320, 144, 252, pixels, true);
        }
        pages[page] = gfx::texture2d(width, rows * cell);
        assert(gfx::update_texture(pages[page], pixels));
    }
}

// Plant the feet in a crouch before returning to the ready stance.
fn rise(c: ui::Context, n: i64, x: i64, y: i64, h: i64, dir: i64, ms: i64) {
    let large = dedicated(n) >= 0;
    let crouching = ms < 824;
    let pose: i64 = if crouching { 3 } else { 8 };
    let col = if dir < 0 { 7 - pose % 4 } else { pose % 4 };
    let row = pose / 4 + (if large { 0 } else { sheet_index(n) % 2 * 3 });
    let sw: i64 = if large { 512 } else { 344 };
    let sh: i64 = if large { 416 } else { 264 };
    let base = if large { 298 } else { 220 };
    let widthPx = h * (if large { 512 } else { 365 }) / base;
    let heightPx = h * sh / base;
    let rect = ui::rect(col * sw, row * sh, sw, sh);
    let img = ui::subimage_id(actors[n].id, if large { 4096 } else { 2752 }, if large { 1248 } else { 1584 }, rect);
    let dx = if crouching { dir * (824 - ms) * h / 880 } else { 0 };
    ui::draw_image(c, ui::rect(x + dx - widthPx / 2, y - heightPx + 3, widthPx, heightPx), img, ui::rgb(255, 255, 255));
}

fn draw(c: ui::Context, n: i64, x: i64, y: i64, h: i64, dir: i64, timer: i64, blend: i64) {
    let ms = (18 - timer) * 50 + blend;
    var f:    i64 = 7;
    var lift: i64 = 0;
    if ms < 400 {
        f = if ms >= 276 { 6 } else { (ms * 4 + 138) / 276 };
        // Ballistic flight between the standing and prone centre heights.
        let start = contact[n * 8];
        let end = contact[n * 8 + 7];
        let center = start + (end - start) * ms / 400 + ms * (400 - ms) * 43 / 40000;
        let gap = center - contact[n * 8 + f];
        if gap > 0 { lift = gap; }
    } else if ms < 550 {
        let t = ms - 400;
        lift = t * (150 - t) * 7 / 5625;
    } else if ms >= 752 {
        rise(c, n, x, y, h, dir, ms);
        return;
    } else if ms >= 700 { f = 5; }
    let col = if dir < 0 { 8 + f } else { f };
    let region = ui::rect(col * cell, n % rows * cell, cell, cell);
    let img = ui::subimage_id(pages[n / rows].id, width as u16, (rows * cell) as u16, region);
    let size = h * cell / unit;
    let top = y - (lift + contact[n * 8 + f] + cell / 2) * h / unit;
    ui::draw_image(c, ui::rect(x - size / 2, top, size, size), img, ui::rgb(255, 255, 255));
}
