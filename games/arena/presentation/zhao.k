namespace zhao;
import std;

import games.arena.domain.technique;
import engine.domain.timing;

let release: i64 = 1260;
fn spin(t: i64) -> i64 {
    return -24 + t * 192 / release + t * t * 96 / (release * release);
}
fn sweep(age: i64) -> i64 {
    let up = timing::ease(age - 65, 835);
    let down = timing::ease(age - 1120, 580);
    let pull = timing::ease(age - 1750, 625);
    return 6 - up * 29 / 100 + down * 34 / 100 - pull * 12 / 100;
}

// The torso, reaction and trail share one clock. Columns are elapsed ms,
// drawing, forward offset, lift, trail opacity, recoil angle and recoil offset.
let peng: i64[7][10] = [
    [0, 22, 0, -4, 0, 0, 0], [165, 22, 4, -7, 0, 1, 4], [410, 18, 14, 1, 0, 2, 11],
    [660, 23, 20, 7, 0, 3, 18], [920, 25, 14, 10, 0, 4, 23], [1130, 25, 5, 6, 0, 3, 16],
    [1410, 23, 17, 2, 0, 2, 8], [1690, 27, 24, -8, 0, 1, 17], [1990, 22, 12, -4, 0, 2, 11], [2400, 18, 0, 0, 0, 0, 0],
];
let crane: i64[7][10] = [
    [0, 12, 0, 0, 0, 0, 0], [410, 12, 2, 2, 0, 0, 0], [880, 12, -2, 0, 0, 0, 0],
    [1160, 12, 2, 3, 0, 0, 0], [1260, 13, 7, 0, 0, 0, 0], [1400, 14, 20, -3, 0, 0, 0],
    [1510, 26, 24, -6, 0, 1, 1], [1710, 14, 19, -2, 0, 3, 20], [1950, 13, 7, 0, 0, 1, 12], [2200, 12, 0, 0, 0, 0, 0],
];
struct Phase { cel: i64, forward: i64, lift: i64, trail: i64, lean: i64, recoil: i64 }
fn phase(mode: i64, ms: i64) -> Phase {
    let rise = mode == technique::LAUNCH;
    var i: i64 = 0;
    while i < 8 && ms >= (if rise { peng[i + 1][0] } else { crane[i + 1][0] }) { i += 1; }
    let a = if rise { peng[i] } else { crane[i] };
    let b = if rise { peng[i + 1] } else { crane[i + 1] };
    let t = timing::ease(ms - a[0], b[0] - a[0]);
    var p = a;
    for j in 2..7 { p[j] += (b[j] - a[j]) * t / 100; }
    return Phase { if t == 100 { b[1] } else { a[1] }, p[2], p[3], p[4], p[5], p[6] };
}

// Continuous height between contacts. Each parabolic segment starts
// exactly where the last ended, with a distinct apex and descent.
fn arc(t: i64, duration: i64, start: i64, end: i64, rise: i64) -> i64 {
    return start + (end - start) * t / duration + 4 * rise * t * (duration - t) / (duration * duration);
}
fn height(ms: i64, victim: bool) -> i64 {
    let t = min(2400, max(0, ms));
    let extra = if victim { 1 } else { 0 };
    if t < 1150 { return arc(t, 1150, 0, 181 + extra * 35, 67 + extra * 16); }
    if t < 1820 { return arc(t - 1150, 670, 181 + extra * 35, 56 + extra * 18, 23); }
    return arc(t - 1820, 580, 56 + extra * 18, 112 + extra * 23, 33);
}
