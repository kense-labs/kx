namespace footwork;

// Four-beat ground phrases, in roster order. The simulation and animation
// both select the step from the confirmed counter. No range comes from art.
let LOW:   i64 = 0;
let RISE:  i64 = 1;
let CROSS: i64 = 2;
let DROP:  i64 = 3;
let BOUND: i64 = 4;

let phrase: i64[4][40] = [
    // 魏
    [2, 0, 1, 3], [1, 4, 2, 0], [4, 2, 1, 3], [3, 1, 0, 4], [2, 3, 0, 1],
    [0, 2, 4, 1], [0, 1, 4, 3], [3, 0, 2, 1], [2, 1, 3, 0], [0, 2, 1, 4],
    // 蜀
    [0, 1, 2, 3], [1, 2, 0, 4], [2, 0, 3, 1], [0, 4, 1, 2], [1, 3, 2, 0],
    [1, 0, 2, 4], [4, 0, 2, 3], [4, 1, 3, 0], [3, 4, 0, 1], [2, 1, 0, 4],
    // 吴
    [4, 2, 3, 0], [1, 0, 4, 2], [0, 3, 4, 1], [3, 2, 1, 4], [2, 4, 0, 3],
    [1, 2, 3, 0], [4, 0, 1, 3], [3, 1, 4, 2], [0, 2, 3, 4], [4, 3, 1, 2],
    // 群雄
    [3, 2, 0, 4], [2, 3, 1, 4], [4, 1, 0, 2], [1, 4, 0, 3], [0, 3, 2, 4],
    [2, 0, 4, 1], [3, 0, 4, 2], [4, 3, 2, 1], [0, 4, 3, 2], [2, 4, 1, 0],
];

fn form(hero: i64, step: i64, heavy: bool) -> i64 {
    let index = step % 4;
    // A heavy opens with the third movement, then returns to the first.
    return phrase[hero][if heavy { [2, 0, 3, 1][index] } else { index }];
}

fn advance(hero: i64, step: i64, heavy: bool) -> i64 {
    return [4, 2, 6, 9, 14][form(hero, step, heavy)] + (if heavy { 3 } else { 0 });
}

fn width(hero: i64, step: i64, heavy: bool) -> i64 {
    return [48, 42, 50, 44, 42][form(hero, step, heavy)];
}

// Additional beats of recovery for a grounded normal, in roster order.
// An airborne link or running strike has its own timeline.
let weight: i64[40] = [
    0, 0, 0, 0, 1, 0, 2, 1, 2, 1,
    0, 0, 0, 1, 1, 0, 2, 0, 1, 1,
    1, 0, 0, 1, 2, 0, 2, 0, 1, 1,
    2, 1, 1, 0, 1, 0, 2, 0, 1, 1,
];

// Ticks until the next strike, counted from the attack tick. A guard
// consumes the full swing. Only a clean hit earns the faster link.
fn interval(hero: i64, step: i64, heavy: bool, landed: bool) -> i64 {
    let movement = form(hero, step, heavy);
    var extra = weight[hero];
    if hero == 10 { extra = 0; } // Zhao Yun keeps an even rhythm.
    else if movement == DROP || (if heavy { movement == CROSS } else { movement == BOUND }) { extra += 1; }
    let recovery = if landed { 0 } else { if heavy { 4 } else { 2 } };
    return (if heavy { 4 + extra } else { 3 + min(extra, 2) }) + recovery;
}
