namespace walking;
import std;

// Forward knee and ankle relative to the hip, exposed shin length,
// and width of the boot above the heel on each standing drawing.
let marks: i64[4][40] = [
    [32, 35, 41, 12], [26, 25, 27, 11], [29, 30, 40, 13], [26, 28, 41, 13], [28, 28, 34, 11],
    [14, 14, 29, 9], [24, 27, 40, 14], [25, 28, 40, 12], [38, 40, 40, 14], [36, 41, 40, 14],
    [49, 57, 40, 14], [32, 33, 38, 13], [49, 53, 41, 12], [28, 30, 39, 14], [55, 60, 46, 13],
    [12, 12, 21, 10], [39, 43, 37, 15], [37, 43, 43, 12], [34, 39, 36, 12], [30, 30, 25, 12],
    [32, 33, 38, 12], [27, 27, 25, 12], [30, 28, 42, 12], [30, 31, 39, 13], [47, 47, 39, 13],
    [28, 31, 40, 11], [25, 26, 39, 14], [17, 18, 39, 11], [27, 29, 37, 11], [21, 23, 35, 10],
    [55, 65, 50, 13], [24, 23, 21, 11], [23, 25, 36, 11], [29, 31, 45, 12], [29, 30, 39, 12],
    [16, 16, 25, 10], [46, 49, 40, 15], [31, 36, 42, 13], [26, 31, 40, 13], [26, 28, 29, 12],
];

// Height of the lowest rigid foreground detail. Keep its outline
// independent of the cloth that swings underneath it.
let edge: i64[40] = [
    41, 44, 49, 61, 32, 19, 74, 57, 54, 38,
    98, 66, 90, 61, 90, 43, 87, 96, 50, 39,
    54, 44, 50, 40, 41, 52, 96, 48, 39, 30,
    90, 52, 33, 43, 78, 28, 38, 56, 47, 39,
];
// Outer trailing fabric extends below the cuff on these drawings.
let cape: i64[40] = [
    58, 65, 64, 0, 65, 0, 0, 64, 0, 66,
    0, 0, 67, 69, 80, 0, 0, 75, 0, 0,
    0, 0, 0, 0, 0, 65, 0, 0, 74, 86,
    87, 64, 53, 0, 0, 0, 78, 68, 66, 0,
];

struct Step { ankle: i64, knee: i64, lift: i64, tilt: i64 }
fn step(f: i64, span: i64) -> Step {
    // A fixed support foot travels back at world speed. The free foot
    // leaves on its toe and clears the other ankle before heel strike.
    let ankle = [100, 50, 0, -50, -100, -58, 14, 83][f] * span / 100;
    let knee = [63, 40, 10, -27, -57, -15, 49, 74][f] * span / 100;
    return Step { ankle, knee, [0, 0, 0, 0, 1, 11, 17, 10][f], [0, 0, 0, 0, 0, 19, 5, -14][f] };
}

fn leg(src: const u8[:], w: i64, hip: i64, d: i64, x: i64, m: const i64[:], s: const Step&) -> i64 {
    let length = m[2];
    let dx = x - s.ankle;
    let lift = min(s.lift, length * 31 / 100);
    let heel = d - lift + dx * s.tilt / 100;
    if heel < 0 || d > length + 7 { return -1; }
    let bend = clamp((d - lift - 12) * 100 / max(6, length - lift - 12), 0, 100);
    let u = dx - (s.knee - s.ankle) * bend / 100;
    let v = if d <= lift + 12 { heel } else { d - lift * (100 - bend) / 100 };
    if v < 0 || v > length + 5 || u < -m[3] - 2 || u > m[3] + (if v < 18 { 19 } else { 1 }) { return -1; }
    let from = hip - v * w + m[1] + (m[0] - m[1]) * bend / 100 + u;
    return if src[from * 4 + 3] > 30 { from * 4 } else { -1 };
}
fn paint(src: const u8[:], dst: u8[:], n: i64, w: i64, h: i64, hx: i64, bottom: i64, f: i64) {
    let m = marks[n];
    let span = if w == 512 { 35 } else { 38 };
    let near = step(f, span);
    let far = step((f + 4) % 8, span);
    let origin = bottom * w + hx;
    for y in h {
        // Shift the shoulders over the supporting hip. The sole remains on
        // the floor even at the highest point of the passing step.
        let rise = [0, 2, 5, 3][f % 4] * clamp(bottom - y - 15, 0, 45) / 45;
        let row = y + rise;
        let d = bottom - row;
        if row >= h || d < 0 { continue; }
        let weight = clamp((m[2] + 36 - d) * 100 / 36, 0, 100);
        let width = 100 - weight * [31, 37, 44, 34][f % 4] / 100;
        let center = (near.knee + far.knee) * weight / 250;
        for x in w {
            let dx = x - hx;
            // Ease into the waist. Keep the original contour on the
            // outer trailing edge and the leading edge of held items.
            let fixed = dx > 0 && d >= edge[n];
            let fade = if fixed { clamp((40 - dx) * 4, 0, 100) } else { 100 };
            let spread = if dx < 0 && cape[n] > 0 { clamp((150 + dx) / 2, 0, 68) } else { 100 };
            let u = x - [0, 1, 2, 1, 0, -1, -2, -1][f] * clamp(d - 45, 0, 60) / 60 + ((dx - center) * 100 / width - dx) * fade * spread / 10000;
            let drape = cape[n] > 0 && u < hx - cape[n] && d > 12 && d > m[2] + (dx + 40) / 2;
            var p = if u >= 0 && u < w && (d >= m[2] || drape || fixed && dx > m[0] + m[3] + 3) { (row * w + u) * 4 } else { -1 };
            var light: i64 = 100;
            if d <= m[2] + 8 {
                let a = leg(src, w, origin, d, dx, m, near);
                let b = leg(src, w, origin, d, dx, m, far);
                let cloth = abs(u - hx) < max(8, m[0] - m[3] - 3) && d >= 10 && d < m[2];
                if cloth && src[((row * w + u) * 4) + 3] > 60 { p = (row * w + u) * 4; }
                if p < 0 || src[p + 3] < 30 {
                    if b >= 0 { p = b; light = 69; }
                }
                if a >= 0 && (d < m[2] || b >= 0 && p == b || p < 0 || src[p + 3] < 30) { p = a; light = 100; }
            }
            if p < 0 || src[p + 3] < 20 { continue; }
            let left = ((y + h * (f / 4)) * 8 * w + w * (f % 4) + x) * 4;
            let right = ((y + h * (f / 4) + 1) * 8 * w - 1 - w * (f % 4) - x) * 4;
            for ch in 4 {
                let color = if ch == 3 { src[p + ch] } else { (src[p + ch] * light / 100) as! u8 };
                dst[left + ch] = color; dst[right + ch] = color;
            }
        }
    }
}
