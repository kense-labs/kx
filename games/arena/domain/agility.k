namespace agility;

// A single tap carries either no direction, a horizontal direction,
// or up. Never read a later movement packet to reconstruct the intent.
let BUTTON:  i64 = 8388608;
let DODGE:   i64 = 27;
let ROLL:    i64 = 28;
let POUNCE:  i64 = 29;
let STARTUP: i64 = 4;

fn command(mask: i64) -> bool {
    return mask == BUTTON || mask == (BUTTON | 1) || mask == (BUTTON | 2) || mask == (BUTTON | 4);
}

fn action(mask: i64) -> i64 {
    if !command(mask) { return 0; }
    if (mask & 4) != 0 { return POUNCE; }
    return if (mask & 3) == 0 { DODGE } else { ROLL };
}

fn active(mode: i64) -> bool { return mode >= DODGE && mode <= POUNCE; }

fn ticks(mode: i64) -> i64 {
    if mode == DODGE { return 6; }
    if mode == ROLL { return 8; }
    if mode == POUNCE { return 12; }
    return 0;
}

// The exposed recovery is longer than the evade window. Pounce uses the
// normal airborne collision rules, including a vulnerable takeoff.
fn evades(mode: i64, remaining: i64) -> bool {
    let age = ticks(mode) - remaining;
    if age < 0 { return false; }
    return (mode == DODGE && age < 2) || (mode == ROLL && age < 3);
}

fn travel(mode: i64, x: i64, target: i64, facing: i64, remaining: i64, speed: i64) -> i64 {
    let count = if mode == POUNCE { STARTUP } else { ticks(mode) };
    if remaining <= 0 || remaining > count { return x; }
    let index = count - remaining;
    let stride = if mode == DODGE { [16, 12, 6, 2, 0, 0][index] }
        else if mode == ROLL { [20, 28, 32, 26, 18, 12, 6, 0][index] }
        else { [32, 36, 34, 28][index] };
    let dir = (if facing == 1 { 1 } else { -1 }) * (if mode == DODGE { -1 } else { 1 });
    let gap = (target - x) * dir;
    let delta = stride * speed / 12;
    if gap < 0 { return x + dir * delta; }
    return x + dir * min(delta, max(0, gap - 72));
}
