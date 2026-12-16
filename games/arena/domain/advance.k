namespace advance;

import games.arena.domain.roster;

let BUTTON: i64 = 2097152;
let STEP:   i64 = 21;
let REPEAT: i64 = 22;
let TICKS:  i64 = 3;

fn active(mode: i64) -> bool { return mode == STEP || mode == REPEAT; }

fn command(mask: i64) -> bool {
    return mask == BUTTON || mask == (BUTTON | 1) || mask == (BUTTON | 2);
}

// Facing stores the direction chosen on key-down. A released direction
// cannot reverse a step between guest ticks. Each stride eases to a stop.
fn slide(x: i64, target: i64, facing: i64, remaining: i64, speed: i64, hero: i64) -> i64 {
    let sign = if facing == 1 { 1 } else { -1 };
    let gap = (target - x) * sign;
    let stride = 10 + roster::skill(hero).reach / 32 + 14 * remaining;
    var travel = stride * speed / 12;
    // Cap even a hasted stride so two approaching players cannot swap sides.
    if travel > 68 { travel = 68; }
    if gap >= 0 {
        if gap <= 72 { return x; }
        if travel > gap - 72 { travel = gap - 72; }
    }
    return x + sign * travel;
}
