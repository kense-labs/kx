namespace choreography;

import engine.domain.timing;
import games.arena.domain.duel;
import games.arena.domain.footwork;
import games.arena.domain.spin;
import games.arena.domain.technique;
import games.arena.presentation.sequence;

// All times are on the existing local animation clock. The first contact
// and the clock's hit stop belong to motion. No command or world state here.
struct Shift {
    forward: i64 = 0,
    lift:    i64 = 0,
    trail:   i64 = 0,
}

struct Beat {
    // Approach, follow-through and recovery indexed by the five forms.
    lead: i64[5], pass: i64[5], settle: i64[5],
    hold: i64, passTime: i64, settleTime: i64,
    // Horizontal peak in ms, excursion, vertical accent, return and trail.
    peak: i64, reach: i64, height: i64, recoil: i64, trace: i64,
}

let SNAP = 0;
let PLANT = 1;
let GLIDE = 2;
let TURN = 3;
let SPRING = 4;
let CHECK = 5;
let SWING = 6;
let DRIVE = 7;

// The same contact can come out of a step, a low stance or a pivot.
// Keep 7 (hurt) and 8 (guard) out of the phrases. 9 is a brief turn only.
let beats: Beat[8] = [
    Beat { [4, 3, 1, 6, 5], [2, 2, 4, 3, 2], [5, 4, 5, 4, 4], 43, 26, 37, 54, 8, 0, 4, 34 },
    Beat { [1, 4, 3, 1, 3], [4, 3, 3, 3, 3], [1, 5, 1, 1, 1], 95, 42, 58, 82, 5, -5, 1, 48 },
    Beat { [5, 1, 4, 5, 4], [5, 6, 5, 4, 2], [4, 5, 4, 5, 5], 62, 37, 45, 71, 12, 3, 0, 55 },
    Beat { [2, 5, 1, 2, 1], [4, 2, 9, 2, 4], [5, 1, 4, 3, 5], 51, 30, 53, 63, 9, 1, 5, 70 },
    Beat { [5, 3, 6, 3, 3], [6, 6, 6, 3, 11], [4, 3, 3, 5, 3], 66, 40, 44, 74, 8, 8, 1, 68 },
    Beat { [1, 5, 1, 4, 1], [1, 4, 1, 5, 1], [4, 3, 5, 3, 4], 48, 36, 39, 59, 4, -2, 7, 27 },
    Beat { [6, 1, 5, 6, 2], [2, 6, 9, 11, 2], [4, 5, 4, 3, 1], 82, 34, 52, 85, 7, 4, 3, 84 },
    Beat { [4, 4, 4, 1, 4], [2, 2, 3, 3, 2], [4, 5, 4, 4, 3], 73, 33, 45, 61, 13, 1, 2, 64 },
];

// Each officer's four accents follow the confirmed counter, including
// assisted attacks. The opening accent also selects a family of gestures.
let scores: i64[4][40] = [
    // 魏
    [TURN, PLANT, CHECK, SWING], [SNAP, GLIDE, CHECK, DRIVE], [DRIVE, TURN, GLIDE, PLANT],
    [SPRING, SNAP, CHECK, GLIDE], [SWING, PLANT, DRIVE, TURN],
    [CHECK, TURN, GLIDE, SNAP], [PLANT, DRIVE, CHECK, PLANT], [SWING, PLANT, TURN, DRIVE],
    [PLANT, SWING, DRIVE, PLANT], [CHECK, PLANT, SWING, DRIVE],
    // 蜀
    [SNAP, SPRING, TURN, DRIVE], [SPRING, GLIDE, CHECK, SNAP], [SWING, PLANT, SWING, TURN],
    [PLANT, DRIVE, SNAP, TURN], [CHECK, SWING, TURN, PLANT],
    [GLIDE, CHECK, TURN, GLIDE], [DRIVE, PLANT, CHECK, SWING], [DRIVE, SPRING, SNAP, GLIDE],
    [SNAP, DRIVE, PLANT, SPRING], [TURN, CHECK, PLANT, GLIDE],
    // 吴
    [DRIVE, SWING, PLANT, SNAP], [GLIDE, SNAP, DRIVE, TURN], [SNAP, SPRING, DRIVE, TURN],
    [SWING, TURN, CHECK, DRIVE], [PLANT, DRIVE, PLANT, SWING],
    [GLIDE, TURN, SPRING, CHECK], [DRIVE, CHECK, SWING, PLANT], [SPRING, GLIDE, DRIVE, SNAP],
    [CHECK, SNAP, PLANT, GLIDE], [SPRING, DRIVE, SNAP, TURN],
    // 群雄
    [SWING, TURN, PLANT, DRIVE], [TURN, SWING, CHECK, DRIVE], [DRIVE, CHECK, PLANT, TURN],
    [SNAP, DRIVE, CHECK, SPRING], [PLANT, SPRING, TURN, DRIVE],
    [TURN, CHECK, GLIDE, SNAP], [PLANT, CHECK, DRIVE, PLANT], [DRIVE, SPRING, TURN, SNAP],
    [SNAP, GLIDE, SWING, TURN], [SWING, DRIVE, CHECK, PLANT],
];

fn pursuing(m: i64) -> bool { return m >= technique::FIRST && m <= technique::THIRD; }

fn accent(n: i64, m: i64, step: i64) -> i64 {
    let raw = scores[n][step % 4];
    if m == 6 { return [DRIVE, SWING, SPRING, PLANT, GLIDE, TURN, DRIVE, SWING][raw]; }
    if pursuing(m) { return [DRIVE, SNAP, scores[n][3]][m - technique::FIRST]; }
    if m == duel::AIR_STRIKE { return if step >= technique::AIR_LIMIT { PLANT } else { scores[n][(step + 2) % 4] }; }
    if m == duel::FORM { return scores[n][3]; }
    return raw;
}
fn beat(n: i64, m: i64, step: i64) -> Beat {
    return beats[accent(n, m, step)];
}

// The compact pages have four fully extended gestures (2, 3, 10, 11),
// a tucked reach (6) and an overhead gather (1). 4/5 are running cels.
// Positions 12..15 below are the additional full-size drawings, relative
// to the first drawing on the wide sheets.
let light: i64[5] = [3, 11, 2, 10, 6];
let chase: i64[3][8] = [
    [2, 6, 11], [3, 2, 10], [6, 11, 2], [2, 10, 3],
    [11, 6, 10], [3, 11, 2], [10, 2, 11], [6, 2, 3],
];
// Launch counts as hit one. The remaining five contacts climb, extend
// and fold in four different silhouettes before the downward finish.
let flight: i64[4][8] = [
    [2, 11, 6, 1], [6, 2, 1, 11], [2, 6, 1, 11], [2, 1, 11, 6],
    [6, 1, 11, 2], [6, 11, 2, 1], [1, 6, 2, 11], [1, 2, 6, 11],
];

fn extended(cel: i64) -> i64 {
    if cel == 3 { return 12; }
    if cel == 11 { return 13; }
    if cel == 2 { return 14; }
    return if cel == 10 { 15 } else { cel };
}

fn aerial(n: i64, step: i64) -> i64 {
    if step >= technique::AIR_LIMIT { return 10; }
    return flight[scores[n][0]][(step + 2) % 4];
}

// J J L has its own finish. Choose an unused silhouette so the third
// strike cannot look like a prolonged first or second contact.
fn signature(n: i64, form: i64) -> i64 {
    let a = light[footwork::phrase[n][0]];
    let b = light[footwork::phrase[n][1]];
    let order: i64[3][5] = [[3, 10, 2], [11, 6, 2], [2, 11, 10], [10, 3, 11], [6, 2, 11]];
    for cel in order[form] { if cel != a && cel != b { return cel; } }
    return 2;
}

// Heavy attacks carry the body through a second drawing after contact.
// A compact phrase reserves one beat for the high arc, replacing the
// tuck. Where the light phrase has no tuck, it replaces the rising pose.
fn heavy(n: i64, form: i64, wide: bool) -> i64 {
    if wide { return light[form]; }
    if form == footwork::BOUND { return 1; }
    if form == footwork::RISE {
        for path in footwork::phrase[n] { if path == footwork::BOUND { return 11; } }
        return 1;
    }
    return light[form];
}

fn pose(n: i64, m: i64, step: i64, age: i64, onset: i64, wide: bool) -> i64 {
    let form = sequence::variant(n, m, step);
    let b = beat(n, m, step);
    let base = if wide { 12 } else { 0 };
    let t = age - onset;
    if m == duel::AIR_STRIKE {
        let hit = aerial(n, step);
        if t < 0 { return base + (if hit == 6 { 5 } else { 6 }); }
        if t < (if hit == 1 { 58 } else { 68 + b.hold / 3 }) {
            if wide && hit == 1 { return 23; }
            return base + (if wide { extended(hit) } else { hit });
        }
        if t < 134 { return base + (if hit == 1 { 10 } else if hit == 6 { 11 } else { 6 }); }
        return base + (if hit == 6 { 2 } else { 6 });
    }
    if pursuing(m) {
        let i = m - technique::FIRST;
        if n == 10 && wide {
            if t < 0 { return [15, 13, 21][i]; }
            if t < 78 { return [14, 26, 23][i]; }
            return [13, 14, 25][i];
        }
        let hit = chase[scores[n][0]][i];
        if t < 0 { return base + (if hit == 3 { 4 } else if i == 2 { 1 } else { 5 }); }
        if t < [74, 65, 83][i] { return base + (if wide && i != 1 { extended(hit) } else { hit }); }
        if t < [119, 110, 131][i] { return base + (if hit == 2 { 3 } else { 2 }); }
        return base + (if i == 2 { 0 } else { 1 });
    }
    if m == duel::FORM {
        let hit = signature(n, form);
        if t < 0 { return base + (if hit == 11 { 3 } else { 1 }); }
        if t < 90 + b.hold / 3 { return base + (if wide { extended(hit) } else { hit }); }
        if t < 144 { return base + (if form == footwork::CROSS { 9 } else if hit == 6 { 11 } else { 6 }); }
        if t < 214 { return base + (if hit == 3 { 2 } else { 3 }); }
        return base;
    }
    if m == 6 {
        let hit = heavy(n, form, wide);
        if t < 0 { return base + (if hit == 1 { 3 } else if hit == 11 { 6 } else { 1 }); }
        let hold = if hit == 1 { 59 } else { 76 + b.hold / 2 };
        if t < hold { return base + hit; }
        let follow = if hit == 1 { if form == footwork::RISE { 11 } else { 2 } } else { [10, 2, 3, 3, 11][form] };
        if t < hold + 74 { return base + (if wide { extended(follow) } else { follow }); }
        if t < hold + 125 { return base + (if hit == 6 { 3 } else { 6 }); }
        return base;
    }
    if t < 0 { return base + b.lead[form]; }
    let after = t - b.hold - 32;
    if after < 0 { return base + (if wide { extended(light[form]) } else { light[form] }); }
    let pass = b.pass[form];
    let duration = if pass == 4 || pass == 5 { 24 } else if pass == 9 { b.passTime } else { b.passTime + 12 };
    if after < duration { return base + pass; }
    let settle = b.settle[form];
    if (settle == 4 || settle == 5) && (pass == 4 || pass == 5 || pass == 9) { return base; }
    if after < duration + (if settle == 4 || settle == 5 { 24 } else { b.settleTime + 6 }) { return base + settle; }
    return base;
}

// The impact drawing and the next grip are separate. On a confirmed
// hit, turn through the officer's own arc before the next input arrives.
fn link(n: i64, m: i64, hits: i64, t: i64, wide: bool, original: i64) -> i64 {
    if hits < 2 || hits > 4 || (m != 2 && m != 6 && m != duel::THRUST) { return original; }
    let accentId = accent(n, m, hits - 1);
    let base = if wide { 12 } else { 0 };
    if hits == 4 {
        if t < 64 || t >= 279 { return original; }
        let path = spin::style(n).path;
        if t >= 197 { return base + [3, 6, 1, 3, 5][path]; }
        let release = [3, 11, 2, 10, 6][path];
        let hit = pose(n, m, 3, 0, 0, wide) - base;
        let next = if wide { extended(release) } else { release };
        if next != hit { return base + next; }
        return base + (if wide { [15, 14, 12, 13, 14][path] } else { [10, 2, 3, 11, 2][path] });
    }
    if t < 81 || t >= 181 { return original; }
    let hit = pose(n, m, hits - 1, 0, 0, wide) - base;
    let next = pose(n, m, hits, 0, 0, wide) - base;
    let choices: i64[4][8] = [
        [11, 3, 10, 2], [3, 10, 2, 6], [6, 11, 2, 3], [9, 2, 10, 11],
        [11, 6, 10, 3], [1, 3, 11, 2], [10, 2, 3, 1], [2, 6, 11, 10],
    ];
    for candidate in choices[accentId] {
        if candidate == 9 && t >= 119 { continue; }
        let out = if wide { extended(candidate) } else { candidate };
        if out != hit && out != next { return base + out; }
    }
    return original;
}

fn pulse(age: i64, peak: i64, end: i64) -> i64 {
    if age <= 0 || age >= end { return 0; }
    if age < peak { return timing::ease(age, peak); }
    return timing::ease(end - age, end - peak);
}

fn flow(n: i64, m: i64, step: i64, age: i64, onset: i64, end: i64, linked: bool) -> Shift {
    if age <= 0 || age >= end { return Shift { .. }; }
    let b = beat(n, m, step);
    if m == duel::AIR_STRIKE {
        let hit = aerial(n, step);
        let drive = pulse(age, if hit == 10 { 106 } else { 76 }, end);
        let rise = pulse(age, if hit == 1 { 74 } else { 92 }, end - 18);
        let height = if hit == 10 { -8 } else if hit == 11 { 32 } else if hit == 1 { 22 } else { 13 };
        return Shift { drive * (if hit == 2 { 21 } else { 14 }) / 100, rise * height / 100, drive * 4 / 5 };
    }
    if pursuing(m) {
        let i = m - technique::FIRST;
        let hit = chase[scores[n][0]][i];
        let drive = pulse(age, [81, 68, 86][i], end);
        let rise = pulse(age, 84, end);
        let height = if hit == 3 { -8 } else if hit == 11 { 29 } else if hit == 10 { 24 } else if hit == 6 { 17 } else { 3 };
        return Shift { drive * [22, 15, 21][i] / 100, rise * height / 100, drive * [65, 52, 94][i] / 100 };
    }
    let form = sequence::variant(n, m, step);
    let strong = m == 6 || m == duel::FORM;
    let reach = min(26, b.reach * 3 / 2 + [4, 2, 4, 5, 8][form] + (if strong { 4 } else { 0 }));
    // Allow a longer travel time for the widest gestures. The existing
    // contact clock stays fixed while the posture carries through it.
    let peak = max(b.peak + onset + (if m == 6 { 16 } else { 0 }), reach * 4 + (if strong { 12 } else { 2 }));
    let extend = pulse(age, peak, end);
    // Linked attacks already inherit the previous step. Pull back only on
    // an opener, then let each beat either brake, recoil or coast through.
    let gather = if linked { 0 } else { pulse(age, onset, peak) };
    let brake = pulse(age - peak, (end - peak) * 2 / 3, end - peak);
    let forward = (extend * reach - gather * (if strong { 7 } else { 4 }) - brake * b.recoil * 2) / 100;
    var apex = duel::clamp([-7, 25, 6, 34, 15][form] + b.height + (if strong { 5 } else { 0 }), -10, 46);
    if form == footwork::LOW { apex = if b.height < 0 || strong { -10 } else { -7 }; }
    if m == duel::FORM { apex = min(46, spin::style(n).lift * 4 / 3); }
    // Separate the apex from the horizontal peak. Leave enough time on
    // each side for the tallest arc to land without skipping pixels.
    let top = min(end / 2, max(peak + [0, 19, 8, 16, 4][form], apex * 3));
    let arc = pulse(age, top, end);
    let settle = if apex > 4 { brake * (if end < 250 { 2 } else { 6 }) } else { 0 };
    let lift = (arc * apex - settle) / 100;
    let trail = extend * min(100, b.trace + (if strong { 14 } else { 0 })) / 100;
    return Shift { duel::clamp(forward, -10, 26), lift, trail };
}
