namespace technique;

import games.arena.domain.roster;

// Edge commands and pose IDs are distinct. Direction parsing belongs to
// the input adapter. The guest validates the resulting action every tick.
let RISE:      i64 = 131072;
let DRIVE:     i64 = 262144;
let REVERSE:   i64 = 524288;
let LAUNCH:    i64 = 14;
let FIRST:     i64 = 15;
let SECOND:    i64 = 16;
let THIRD:     i64 = 17;
let SLAM:      i64 = 18;
let COST:      i64 = 20;
let AIR_LIMIT: i64 = 6;

fn command(keys: i64) -> bool {
    return keys == RISE || keys == DRIVE || keys == REVERSE;
}

fn active(mode: i64) -> bool { return mode >= LAUNCH && mode <= SLAM; }

fn select(keys: i64, old: i64, confirmed: bool, spirit: i64, sealed: bool) -> i64 {
    if sealed { return 0; }
    if keys == RISE { return LAUNCH; }
    if keys == DRIVE { return FIRST; }
    if keys == REVERSE && spirit >= COST { return SLAM; }
    if confirmed && (keys & 16) != 0 && (old == FIRST || old == SECOND) { return old + 1; }
    return 0;
}

struct Move {
    damage:   i64,
    advance:  i64,
    reach:    i64,
    recovery: i64,
    stun:     i64,
    push:     i64,
}

fn profile(hero: i64, mode: i64) -> Move {
    let s = roster::skill(hero);
    let step = 10 + s.reach / 11;
    let span = 104 + s.reach / 6;
    let weight = s.damage / 6;
    if mode == SLAM { return Move { 12 + weight * 2, step, span + 12, 8, 5, 72 + s.power }; }
    if hero == 10 && mode == LAUNCH { return Move { 5 + weight, step, span, 7, 9, 7 }; }
    if hero == 10 && mode == FIRST { return Move { 3 + weight, step + 26, span + 8, 3, 5, 3 }; }
    if hero == 10 && mode == THIRD { return Move { 5 + weight, step, span + 8, 4, 6, 23 }; }
    if mode == LAUNCH { return Move { 5 + weight, step, span, 4, 8, 7 }; }
    if mode == FIRST { return Move { 3 + weight, step + 14, span, 3, 5, 6 }; }
    if mode == SECOND { return Move { 2 + weight, step, span, 3, 5, 4 }; }
    return Move { 4 + weight, step, span, 4, 5, 9 };
}
