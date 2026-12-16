namespace gait;
import std;
import games.arena.presentation.walking;
import gfx;
import ui;
import games.arena.presentation.stride;

// Hip centres and soles on the right-facing idle and stride cells.
let roots: i64[6][40] = [
    [201, 135, 259, 198, 169, 259],
    [191, 130, 259, 199, 168, 259],
    [151, 140, 259, 180, 170, 259],
    [179, 135, 259, 199, 164, 259],
    [196, 140, 259, 189, 166, 259],
    [183, 129, 259, 196, 154, 259],
    [175, 145, 259, 173, 174, 259],
    [173, 138, 259, 174, 174, 259],
    [177, 142, 259, 177, 164, 259],
    [196, 144, 259, 191, 170, 259],
    [193, 318, 412, 165, 330, 412],
    [180, 129, 259, 187, 160, 259],
    [202, 319, 412, 188, 333, 412],
    [206, 129, 259, 190, 160, 259],
    [189, 323, 412, 186, 334, 412],
    [179, 135, 259, 197, 156, 259],
    [184, 329, 412, 173, 339, 412],
    [190, 320, 412, 183, 328, 412],
    [176, 132, 259, 191, 166, 259],
    [181, 133, 259, 183, 166, 259],
    [185, 128, 259, 172, 159, 259],
    [179, 127, 259, 168, 161, 259],
    [179, 130, 259, 181, 171, 259],
    [195, 137, 259, 185, 170, 259],
    [155, 140, 259, 178, 166, 259],
    [183, 136, 259, 184, 164, 259],
    [177, 133, 259, 178, 162, 259],
    [201, 135, 259, 181, 163, 259],
    [184, 128, 259, 188, 164, 259],
    [176, 138, 259, 187, 167, 259],
    [181, 316, 412, 174, 326, 412],
    [165, 138, 259, 170, 169, 259],
    [198, 122, 259, 194, 151, 259],
    [147, 127, 259, 186, 159, 259],
    [161, 140, 259, 181, 165, 259],
    [184, 134, 259, 199, 157, 259],
    [141, 146, 259, 139, 172, 259],
    [145, 143, 259, 157, 169, 259],
    [182, 137, 259, 181, 171, 259],
    [186, 132, 259, 189, 174, 259],
];
let count: i64 = 8;
var pages: gfx::Texture[80] = [gfx::Texture { 0 }; 80];
var cast:  gfx::Texture[19] = [gfx::Texture { 0 }; 19];

fn init(art: const gfx::Texture[:]) {
    for i in 19 { cast[i] = art[i]; }
}

// The hip stays attached to the belt. The planted foot moves back
// while the opposite knee lifts, passes it and plants in front.
struct Leg { low: i64, high: i64, center: i64, shift: i64, lift: i64, near: bool }

// Each phase is a transfer from heel to toe. After a passing pose,
// the opposite leg leads. Keeping the boots separate from the upper
// silhouette prevents an ankle from carrying a cape or weapon along.
fn leg(src: const u8[:], w: i64, hx: i64, hy: i64, bottom: i64, side: i64, f: i64) -> Leg {
    var weight: i64 = 0;
    var sum:    i64 = 0;
    for y in bottom - 18..bottom {
        for x in w {
            if (x - hx) * side < 16 || (x - hx) * side > 157 || src[4 * (y * w + x) + 3] < 150 { continue; }
            sum += x; weight += 1;
        }
    }
    let reach = if weight > 0 { sum / weight - hx } else { side * 62 };
    let t = f % 4;
    let near = if side == 1 { f < 2 || f >= 6 } else { f >= 2 && f < 6 };
    let stride = [0, 12, 4, -10][t];
    let raised = if side == 1 { [0, 0, 0, 13][t] } else { [0, 9, 15, 0][t] };
    let shift = -reach * stride / 100;
    let lift = raised / 2 + (if near { 0 } else { 3 });
    return Leg { hy, bottom, hx + reach, shift, lift, near };
}
// Follow each connected boot outline up to its cuff, stopping at a
// break in the silhouette. The upper drawing remains untouched.
fn isolate(src: const u8[:], mask: u8[:], l: const Leg&, hx: i64, w: i64, side: i64) {
    var center = l.center;
    let height = 65;
    for d in height + 1 {
        let row = (l.high - d) * w;
        let limit = if side > 0 { min(w - 1, hx + 164) } else { max(0, hx - 162) };
        var start: i64 = -1;
        var left:  i64 = -1;
        var right: i64 = -1;
        var best:  i64 = 110;
        for x in min(hx, limit)..max(hx, limit) + 1 {
            if src[4 * (row + x) + 3] >= 40 {
                if start < 0 { start = x; }
                if x != max(hx, limit) { continue; }
            }
            if start < 0 { continue; }
            let dist = abs(center - clamp(center, start, x)) * 4 + abs((start + x) / 2 - center);
            if dist < best { left = start; right = x; best = dist; }
            start = -1;
        }
        if left < 0 { continue; }
        if right - left > 82 { left = max(left, center - 38); right = min(right, center + 38); }
        for u in left..right + 1 { mask[row + u] = if side > 0 { 1 } else { 2 }; }
        center = (center * 2 + left + right) / 4;
    }
}
fn sample(l: const Leg&, mask: const u8[:], x: i64, y: i64, w: i64, h: i64, side: u8) -> i64 {
    let length = min(l.high - l.low, 65);
    let y0 = l.high - length;
    let t = clamp((y - y0) * 100 / (length - l.lift - 15), 0, 100);
    let u = x - l.shift * t / 100;
    let v = y + l.lift * t / 100;
    if u < 0 || u >= w || v < 0 || v >= h || mask[v * w + u] != side { return -1; }
    return (v * w + u) * 4;
}

// Both of Gongsun Zan's run drawings leave the leading knee tucked.
// Join his own planted boot at the knee on the extension, retaining the
// original bent leg on the passing drawings.
fn plant_boot(page: gfx::Texture, src: u8[:]) {
    let w = 344;
    let row = 3 * 264;
    var boot: u8[>..] = [];
    boot.resize(w * 264 * 4, 0);
    assert(gfx::read_texture(page, gfx::Region { x: 0, y: row as i32, w: 344, h: 264, d: 1 }, boot));
    for y in 198..260 {
        for x in 137..234 {
            let to = (w * y + x) * 4;
            let from = to - 16 * 4;
            if y >= 207 && x < 218 { src[to + 3] = 0; }
            if x >= clamp(140 + (y - 207) * 2, 137, 164) && boot[from + 3] > 0 {
                for ch in 4 { src[to + ch] = boot[from + ch]; }
            }
        }
    }
}
fn bake(n: i64, run: bool) -> gfx::Texture {
    let id = stride::slot(n);
    let wide = id >= 0;
    let w = if wide { 512 } else { 344 };
    let h = if wide { 416 } else { 264 };
    let row = (if wide { 0 } else { stride::sheet_index(n) % 2 * 3 }) + (if run { 1 } else { 0 });
    let source = if wide { stride::sheets[id] } else { cast[stride::sheet_index(n) / 2] };
    var region = gfx::Region { x: 0, y: (row * h) as i32, w: w as i32, h: h as i32, d: 1 };
    var src: u8[>..] = [];
    src.resize(w * h * 4, 0);

    let index = if run { 3 } else { 0 };
    let hx = roots[n][index]; let hy = roots[n][index + 1]; let bottom = roots[n][index + 2];
    var dst: u8[>..] = [];
    let pitch = 8 * w;
    let frames = if run { count } else { count * walking::samples };
    dst.resize(pitch * h * frames, 0);
    var mask: u8[>..] = []; mask.resize(w * h, 0);
    // Group phases by source cel, so even a run needs only two readbacks.
    if !run { assert(gfx::read_texture(source, region, src)); }
    for i in frames {
        if !run { walking::paint(src, dst, n, w, h, hx, bottom, i); continue; }
        let f = [0, 1, 4, 5, 2, 3, 6, 7][i];
        // Reuse the authored extension and bent-knee drawings. Adjust only
        // ankle flexion and depth between contacts, keeping each torso intact.
        if i == 0 || i == 4 {
            region.x = if f % 4 >= 2 { w as i32 } else { 0 };
            assert(gfx::read_texture(source, region, src));
            if n == 37 && i == 0 { plant_boot(source, src); }
            for k in mask.len { mask[k] = 0; }
            for side in [-1, 1] { isolate(src, mask, leg(src, w, hx, hy, bottom, side, 0), hx, w, side); }
            // Raised toes and the sole can be separate islands in a single scanline.
            // Include their tips so no pixels remain at the original footprint.
            let sole = 36;
            for d in sole {
                let row = (bottom - d) * w;
                for x in max(0, hx - 165)..min(w, hx + 170) {
                    if src[4 * (row + x) + 3] > 0 { mask[row + x] = if x < hx { 2 } else { 1 }; }
                }
            }
        }
        let near = leg(src, w, hx, hy, bottom, 1, f);
        let far = leg(src, w, hx, hy, bottom, -1, f);
        for y in h {
            for x in w {
                let base = (w * y + x) * 4;
                let left = ((y + h * (f / 4)) * pitch + w * (f % 4) + x) * 4;
                let right = ((y + h * (f / 4) + 1) * pitch - 1 - w * (f % 4) - x) * 4;
                var p = base;
                var light: i64 = 100;
                if y >= bottom - 65 {
                    let moving = mask[w * y + x] != 0;
                    if moving || src[base + 3] < 40 {
                        let a = sample(near, mask, x, y, w, h, 1);
                        let b = sample(far, mask, x, y, w, h, 2);
                        let front = a >= 0 && src[a + 3] > 40;
                        let rear = b >= 0 && src[b + 3] > 40;
                        if front && (!rear || near.near) { p = a; light = if near.near { 103 } else { 76 }; }
                        else if rear { p = b; light = if far.near { 103 } else { 76 }; }
                        else { p = -1; }
                    }
                }
                if p < 0 || src[p + 3] < 20 { continue; }
                for ch in 4 {
                    let color = if ch == 3 { src[p + ch] } else { min(255, src[p + ch] * light / 100) as! u8 };
                    dst[left + ch] = color; dst[right + ch] = color;
                }
            }
        }
    }
    let page = gfx::texture2d(pitch, h * frames / 4);
    assert(gfx::update_texture(page, dst));
    return page;
}

// Bound the texture cache to the current pair, including mirror matches.
fn retain(a: i64, b: i64) {
    for i in pages.len {
        if pages[i].id != 0 && i / 2 != a && i / 2 != b {
            gfx::release(pages[i]); pages[i] = gfx::Texture { 0 };
        }
    }
}
fn draw(c: ui::Context, n: i64, x: i64, foot: i64, h: i64, dir: i64, run: bool, age: i64, tint: ui::Color, travel: i64 = -1, stature: i64 = 176) {
    let key = n * 2 + (if run { 1 } else { 0 });
    if pages[key].id == 0 { pages[key] = bake(n, run); }
    let frames = if run { count } else { count * walking::samples };
    let id = stride::slot(n);
    let wide = id >= 0;
    let sw = if wide { 512 } else { 344 }; let sh = if wide { 416 } else { 264 };
    let scale = if wide { stride::scaleUnits[id] } else { 220 };
    let cycle = 4 * walking::reach(n, wide) * stature;
    let f = if !run && travel >= 0 { (travel * scale * frames + cycle / 2) / cycle % frames } else { max(0, age) * frames / (if run { 332 } else { 496 }) % frames };
    let frame = if run { 4 + f % 4 / 2 } else { 0 };
    let col = if dir == 1 { f % 4 } else { 7 - f % 4 };
    let img = ui::subimage_id(pages[key].id, (sw * 8) as u16, (sh * frames / 4) as u16, ui::rect(col * sw, f / 4 * sh, sw, sh));
    let unit = if wide { stride::scaleUnits[id] } else { 220 };
    let width = h * sw / unit; let height = h * sh / unit;
    let shift = if wide { stride::pivot[id][frame] } else { stride::offsets(n)[frame] };
    let cx = x + dir * shift * h / 176;
    ui::draw_image(c, ui::rect(cx - width / 2, foot - height + (if run { if wide { 4 } else { 3 } } else { height * (sh - roots[n][2]) / sh }), width, height), img, tint);
}
