namespace regalia;

import gfx;
import math;
import games.arena.presentation.registration;

// The six illustrations are independent of the character atlas. Length
// is in 1/176 of standing height. Only the camera scale affects it.
let span:     i64[6] = [300, 317, 330, 254, 308, 332];
let baseline: i64[6] = [129, 269, 411, 546, 689, 831];
let end:      i64[6] = [1656, 1656, 1650, 1624, 1654, 1654];
let layout:   i64[6] = [1, 2, 0, 3, 5, 4];

struct Axis {
    x: f64, y: f64, dx: f64, dy: f64, extent: f64,
}
fn placement(id: i64, k: i64, unit: i64) -> Axis {
    let m = registration::marks[id][k];
    let size = span[id] * unit / 176.0;
    let front = if m[6] >= 0 { m[6] } else { m[4] };
    // Huang Zhong's lowest contact sits just above the bottom gutter.
    // In two sliding illustrations the painted arc runs under the boot.
    // Follow the palms here instead of extrapolating from the old tip.
    let slope = if k == 0 || id == 3 && k == 12 { 0.0 } else if k == 12 && (id == 2 || id == 0) { 0.426 } else { (m[3] - m[1]) * 1.0 / (m[2] - m[0]) };
    let dx = 1.0 / sqrt(1.0 + slope * slope);
    let dy = dx * slope;
    let y = if m[6] < 0 { m[5] * 1.0 } else { (m[5] + m[7] - slope * (m[6] - m[4])) * 0.5 };
    // Keep the silhouette in the cel by sliding its center along the
    // same axis. Neither the drawn body nor the prop gets stretched.
    let intercept = y - slope * m[4];
    let far = if k == 14 { m[2] + 24 } else { m[2] };
    let desired = max(far * 1.0, front + size * 0.29);
    let margin = if id == 5 || id == 3 { 17.0 } else { if id == 1 { 8.0 } else { 4.0 } };
    let limit = if slope > 0.01 { min(504.0, (412 - margin - intercept) / slope) } else { 504.0 };
    let x = max(5.0, min(m[4] - 18.0, min(limit, desired) - size * dx));
    return Axis { x, intercept + x * slope, dx, dy, size };
}

fn hand(m: const i64[:], x: i64, y: i64) -> bool {
    for i in [4, 6] {
        let u = x - m[i]; let v = y - m[i + 1];
        if m[i] >= 0 && u * u + v * v < 121 { return true; }
    }
    return false;
}

// Sample both edges before compositing to keep the overpaint out
// of the restored cloth.
fn fill_cloth(dst: u8[:], ty: i64, tx: i64, mid: i64, r: i64) {
    let first = ((ty + mid - r) * 4096 + tx) * 4;
    let last = first + 2 * r * 4096 * 4;
    for y in 1..2 * r {
        let p = first + y * 4096 * 4;
        for ch in 4 {
            let a: i64 = dst[first + ch];
            let b: i64 = dst[last + ch];
            dst[p + ch] = ((a * (2 * r - y) + b * y) / (2 * r)) as! u8;
        }
    }
}
// Coordinates are local to a row in the prop atlas. Attack and
// guard sample the very same painted strip, including its alpha.
fn texel(src: const u8[:], id: i64, u: f64, v: f64) -> i64 {
    let a = (24.0 + u) as! i64;
    let b = (baseline[id] + v) as! i64;
    if a < 24 || a > end[id] { return -1; }
    let top = [0, 194, 342, if a > 1330 { 450 } else { 500 }, 644, 736][id];
    let bottom = [186, 327, if a > 1330 { 450 } else { 500 }, 643, 735, 935][id];
    if b < top || b >= bottom { return -1; }
    let from = (b * 1681 + a) * 4;
    return if src[from + 3] >= 80 { from } else { -1 };
}

var free: gfx::Texture[4] = [gfx::Texture { 0 }; 4];
fn compose(dst: u8[:], src: const u8[:], id: i64, k: i64, row: i64, unit: i64) {
    let m = registration::marks[id][k];
    let axis = placement(id, k, unit);
    let column = k % 4 * 512;
    let stride = 4096;
    let edge = max(m[4], m[6]);
    let detached = src.len == 0;
    let slope = (m[3] - m[1]) * 1.0 / (m[2] - m[0]);
    let sample = (end[id] - 24) / axis.extent;
    let scale = sample * 0.78;
    for x in 512 {
        let center = m[1] + ((x - m[0]) * slope) as! i64;
        let tx = column + x;
        let ty = row * 416;
        // Exclude the detached painted ends beyond the palms. Keep the
        // body wherever the silhouette continues above or below the line.
        let rear = x < m[4] - 11;
        let lead = x > edge + 12;
        let radius = if x < m[4] { 19 } else if x > m[2] - [118, 145, 110, 110, 104, 180][id] { if id == 5 || id == 1 { 63 } else { 46 } } else { 13 };
        let bottom = min(415, center + radius);
        let top = max(0, center - radius);
        // The outstretched arms and the sliding leg cross the old
        // line in these drawings. They stay in front of the silhouette.
        let sliding = k == 12 && (id == 4 || id == 5);
        var trim = rear && k != 14 && x >= m[0] - 5 || lead;
        if x < edge + 48 || x < m[2] - 100 {
            for j in [-1, 1] {
                let v = center + j * (radius + 1);
                if v >= 0 && v < 416 && dst[((ty + v) * stride + tx) * 4 + 3] > 48 { trim = false; }
            }
        }
        let extended = k == 12 && (id == 0 || id == 2);
        // The leg in the two split stances continues above the painted
        // edge. Keep its outline and restore the narrow occluded strip.
        let shoe = if id == 2 { 374 } else { 356 };
        let cover = extended && x > edge + 11 && x < shoe;
        if cover && x < 310 {
            let seam = if id == 2 { 356 + (x - 226) * 37 / 100 } else { 356 + (x - 242) * 42 / 100 };
            fill_cloth(dst, ty, tx, seam, 10);
        }
        if extended && rear && id == 0 && x >= 136 { fill_cloth(dst, ty, tx, 320 + (x - 138) / 4, 11); }
        if detached && center > 12 && center < 403 && x >= m[0] - 3 && x <= m[2] + 3 && !hand(m, x, center) {
            fill_cloth(dst, ty, tx, center, 10);
        }
        for y in max(0, center - 112)..min(416, center + 112) {
            let p = ((ty + y) * stride + tx) * 4;
            let leg = sliding && y > center + 12 && x < 400;
            let fingers = id == 4 && k == 13 && y >= 205 && x < 340;
            let fringe = id == 1 && k >= 12 && x > edge - 6 && y > center + 21 && y < center + 84;
            let boot = if id == 2 { 384 } else { 381 };
            let cuff = extended && id == 2 && rear && x > 126 && y < 309;
            let below = cover && x >= 310 && y > boot;
            let remnant = !cover && trim && !leg && !fingers && y >= top && y <= bottom;
            if fringe || cuff || below || remnant {
                for channel in 4 { dst[p + channel] = 0; }
            }
            let u = (x - axis.x) * axis.dx + (y - axis.y) * axis.dy;
            let v = (y - axis.y) * axis.dx - (x - axis.x) * axis.dy;
            let behind = k == 14 && rear && dst[p + 3] > 128;
            if !detached && !behind && u >= 0.0 && u <= axis.extent && v >= -56 && v <= 57 && !hand(m, x, y) {
                let from = texel(src, id, u * sample, v * scale);
                if from >= 0 { for channel in 4 { dst[p + channel] = src[from + channel]; } }
            }
            let q = ((ty + y + 1) * stride - 1 - tx) * 4;
            for channel in 4 { dst[q + channel] = dst[p + channel]; }
        }
    }
}

fn bake(sheet: gfx::Texture, src: const u8[:], ids: const i64[:], units: const i64[:]) -> gfx::Texture {
    let rows = if ids.len == 1 { 3 } else { 2 };
    var buffer: u8[>..] = [];
    buffer.resize(4096 * 416 * rows * 4, 0);
    assert(gfx::read_texture(sheet, gfx::Region {}, buffer));
    if ids[0] == 2 {
        var detached: u8[>..] = [];
        detached.append(buffer);
        for row in (if rows == 3 { 3 } else { 1 }) {
            for col in 4 { compose(detached, src[0..0], 2, if rows == 3 { row * 4 + col } else { 12 + col }, row, units[2]); }
            let index = if rows == 3 { row } else { 3 };
            free[index] = gfx::texture2d(4096, 416);
            let pitch = 4096 * 416 * 4;
            assert(gfx::update_texture(free[index], detached[row * pitch..(row + 1) * pitch]));
        }
    }
    for row in rows {
        let id = if rows == 3 { ids[0] } else { ids[row] };
        for col in 4 {
            compose(buffer, src, id, if rows == 3 { row * 4 + col } else { 12 + col }, row, units[id]);
        }
    }
    let out = gfx::texture2d(4096, 416 * rows);
    assert(gfx::update_texture(out, buffer));
    gfx::release(sheet);
    return out;
}

fn mount(sheets: gfx::Texture[:], accents: gfx::Texture[:], units: const i64[:], other: const i64[:]) {
    let image = gfx::load_texture("assets/regalia.png", 0);
    defer gfx::release(image);
    var src: u8[>..] = [];
    src.resize(1681 * 935 * 4, 0);
    assert(image.id != 0 && gfx::read_texture(image, gfx::Region {}, src));
    for i in 6 { sheets[i] = bake(sheets[i], src, [i], units); }
    var ids: i64[6] = [0; 6];
    for id in layout.len { ids[layout[id]] = id; }
    for pair in 3 {
        accents[pair] = bake(accents[pair], src, ids[pair * 2..pair * 2 + 2], other);
    }
}
