namespace duel;
import std;

import src.domain.ecs;
import examples.arena.domain.roster;

// 20 Hz. Only input masks cross from players into simulation.
let POS: i64 = 0;       // arena x, depth
let VITAL: i64 = 1;     // hp, spirit
let TIMER: i64 = 2;     // recovery, skill cooldown
let POSE: i64 = 3;      // stance, jump frames left
let HERO: i64 = 4;      // roster index, stun
let BUFF: i64 = 5;      // shield, haste ticks
let DEBUFF: i64 = 6;    // slow, seal
let CHAIN: i64 = 7;     // combo count, window
let ROUTE: i64 = 8;     // confirmed steps, finisher display ticks
let FIELDS: i64 = 9;
let STATE_SIZE: i64 = 2 + 4 * FIELDS + 4;
let SUPPLY: i64 = 12;   // kind, claimant (zero while available)
let DROP_POS: i64 = 13;
let INPUT: i64 = 10;
let END: i64 = 11;
let LIMIT: i64 = 1200;
let STAGES: i64 = 6;

// These poses reuse the normal route tokens. A running thrust, for example,
// counts as forward-J even if the dash key is released before the next tick.
let DASH: i64 = 2048;
let RUN: i64 = 7;
let RUSH: i64 = 8;
let AIR_STRIKE: i64 = 9;
let THRUST: i64 = 10;
let SWEEP: i64 = 11;

fn skill(hero: i64) -> roster::Skill { return roster::skill(hero); }

fn expected(s: roster::Skill, step: i64) -> i64 {
    if step == 0 { return s.route / 100; }
    if step == 1 { return s.route / 10 % 10; }
    if step == 2 { return s.route % 10; }
    return 5;
}

fn clamp(n: i64, low: i64, high: i64) -> i64 {
    if n < low { return low; }
    if n > high { return high; }
    return n;
}

fn distance(n: i64) -> i64 { if n < 0 { return -n; } return n; }
fn decay(n: i64) -> i64 { if n > 0 { return n - 1; } return 0; }

fn init(w: ecs::World&, p1: i64, p2: i64) {
    ecs::put(w, 0, END, 0);
    ecs::put(w, 0, SUPPLY, 0);
    ecs::put(w, 0, DROP_POS, 0);
    for i in 2 {
        let id = ecs::spawn(w);
        for kind in FIELDS { ecs::put(w, id, kind, 0); }
        ecs::put(w, id, HERO, if i == 0 { p1 } else { p2 });
        ecs::put(w, id, POS, 275 + 410 * i, 420);
        ecs::put(w, id, VITAL, 100, 60);
    }
}

fn move_player(w: ecs::World&, id: i64, keys: i64, other: ecs::Value, stunned: bool) {
    let h = ecs::get(w, id, HERO);
    let s = skill(h.x);
    let v = ecs::get(w, id, VITAL);
    let t = ecs::get(w, id, TIMER);
    let p = ecs::get(w, id, POS);
    let old = ecs::get(w, id, POSE);
    let b = ecs::get(w, id, BUFF);
    let d = ecs::get(w, id, DEBUFF);
    let combo = ecs::get(w, id, CHAIN);
    let path = ecs::get(w, id, ROUTE);
    ecs::put(w, id, ROUTE, if combo.y > 1 { path.x } else { 0 }, decay(path.y));
    var cd = decay(t.y);
    var lock = decay(t.x);
    var jump = decay(old.y);
    var mana = clamp(v.y + (w.tick % 2), 0, 100);
    var mode: i64 = 0;
    var speed: i64 = 12;
    if b.y > 0 { speed += 6; }
    if d.x > 0 { speed /= 2; }
    let dir = if p.x <= other.x { 1 } else { -1 };
    let horizontal = if (keys & 3) == 1 { -1 } else { if (keys & 3) == 2 { 1 } else { 0 } };
    var x = p.x;
    var y = p.y;
    if h.y > 0 {
        mode = 5;
    } else if lock > 0 {
        if lock >= 2 { mode = old.x; }
        if old.x == AIR_STRIKE && jump > 0 { x += horizontal * speed / 2; }
    } else if (keys & 128) != 0 && jump == 0 {
        mode = 4;
    } else {
        if (keys & 32) != 0 && jump == 0 { jump = 14; }
        let running = jump == 0 && (keys & DASH) != 0 && horizontal != 0;
        x += horizontal * speed * (if running { 2 } else { 1 });
        if (keys & 4) != 0 { y -= speed / 2; }
        if (keys & 8) != 0 && (keys & 16) == 0 { y += speed / 2; }
        if x != p.x || y != p.y { mode = if running { RUN } else { 1 }; }
        // Follow a confirmed opener through its small knockback. The
        // follow-up still misses a sidestep, retreat or jump.
        if path.x > 0 && combo.y > 1 && (keys & 592) != 0 &&
           distance(other.x - x) <= 148 && distance(other.y - y) <= 54 {
            let direction = if other.x > x { 1 } else { -1 };
            x += direction * clamp(distance(other.x - x) - 90, 0, 48);
            // A low sweep can catch the edge of a lane. Only track while
            // the opponent is still reeling, so a sidestep remains viable.
            if stunned { y += clamp(other.y - y, -12, 12); }
        }
        if (keys & 64) != 0 && cd == 0 && mana >= s.cost && d.y == 0 {
            mode = 3;
            lock = 10;
            mana -= s.cost;
            cd = s.cooldown;
            if s.style == 1 { x += dir * clamp(distance(other.x - x) - 56, 0, 105); }
            if s.style == 7 { x = other.x - dir * 70; y = other.y; }
            // Zhao Yun can cross through a nearby target; Ma Chao stops in front.
            if h.x == 10 && distance(other.x - p.x) <= 155 &&
               other.x + dir * 64 >= 55 && other.x + dir * 64 <= 905 {
                x = other.x + dir * 64;
            }
            ecs::emit(w, 3, id, ecs::Value { x: 5, .. });
        } else if (keys & 528) != 0 {
            var token: i64 = 1;
            if (keys & 512) != 0 { token = 2; }
            else if (keys & 8) != 0 { token = 4; }
            else if horizontal == dir { token = 3; }
            mode = if token == 2 { 6 } else { 2 };
            if jump > 0 { mode = AIR_STRIKE; }
            else if token == 4 { mode = SWEEP; }
            else if running && horizontal == dir { mode = RUSH; }
            else if token == 3 { mode = THRUST; }
            if mode == RUSH || mode == THRUST {
                let stride = if mode == RUSH { speed * 3 } else { speed };
                x += dir * clamp(dir * (other.x - x) - 64, 0, stride);
            }
            lock = if token == 2 { 8 } else { 5 };
            if mode == RUSH && token != 2 { lock = 6; }
            ecs::emit(w, 2, id, ecs::Value { x: token, .. });
        }
    }
    ecs::put(w, id, HERO, h.x, decay(h.y));
    ecs::put(w, id, POS, clamp(x, 55, 905), clamp(y, 380, 492));
    ecs::put(w, id, TIMER, lock, cd);
    ecs::put(w, id, VITAL, v.x, mana);
    ecs::put(w, id, POSE, mode, jump);
    ecs::put(w, id, BUFF, b.x, decay(b.y));
    ecs::put(w, id, DEBUFF, decay(d.x), decay(d.y));
    ecs::put(w, id, CHAIN, if combo.y > 1 { combo.x } else { 0 }, decay(combo.y));
}

struct Hit {
    damage: i64 = 0,
    push: i64 = 0,
    stun: i64 = 0,
    drain: i64 = 0,
    slow: i64 = 0,
    seal: i64 = 0,
    heal: i64 = 0,
    armor: i64 = 0,
    haste: i64 = 0,
    gain: i64 = 0,
    token: i64 = 0,
    finished: bool = false,
}

// Evaluate both contacts against the same post-movement snapshot.
fn contact(w: const ecs::World&, id: i64, token: i64) -> Hit {
    let special = token == 5;
    let target = 3 - id;
    let p = ecs::get(w, id, POS);
    let q = ecs::get(w, target, POS);
    let s = skill(ecs::get(w, id, HERO).x);
    let pose = ecs::get(w, target, POSE);
    let range = if special { s.reach } else { 134 };
    let mode = ecs::get(w, id, POSE).x;
    let depth = if special && s.style == 4 { 120 } else { if mode == SWEEP { 54 } else { 42 } };
    var hit = Hit { token: token, .. };
    if distance(p.x - q.x) > range || distance(p.y - q.y) > depth { return hit; }
    if pose.y > 0 && mode == SWEEP { return hit; }
    if pose.y >= 4 && pose.y <= 11 && mode != AIR_STRIKE && !(special && s.style == 8) { return hit; }
    let dir = if p.x < q.x { 1 } else { -1 };
    if pose.x == 4 && !(special && s.style == 2) {
        hit.damage = if special { 4 } else { 1 };
        hit.push = dir * 6;
        return hit;
    }
    let combo = ecs::get(w, id, CHAIN).x;
    hit.damage = if token == 2 { 11 } else { 7 + combo % 3 };
    hit.push = dir * (if token == 2 { 9 } else { 5 });
    hit.stun = 2;
    hit.gain = 9;
    if mode == RUSH { hit.damage += 3; hit.push = dir * 14; }
    if mode == AIR_STRIKE { hit.damage += 2; hit.push = dir * 10; }
    if mode == THRUST { hit.push = dir * 11; }
    if mode == SWEEP { hit.push = 0; hit.slow = 10; }
    // A confirmed route keeps the opponent in hitstun just through the
    // first possible follow-up. Repeating a starter can't lock them down.
    let step = ecs::get(w, id, ROUTE).x;
    if !special && token == expected(s, step) && (step > 0 || combo == 0) {
        hit.stun = if token == 2 { 4 } else { 3 };
    }
    if special {
        hit.damage = s.damage;
        hit.stun = 4;
        hit.gain = 0;
        hit.push = dir * 32;
        // Faction passives apply only to a clean special hit.
        if s.faction == 0 { hit.armor = 9; }
        if s.faction == 1 { hit.heal = 7; }
        if s.faction == 2 { hit.drain = 18; }
        if s.faction == 3 { hit.haste = 40; }
        if s.style == 0 { hit.stun = 9; }
        if s.style == 1 { hit.push = dir * 70; }
        if s.style == 3 { hit.slow = 30; }
        if s.style == 5 { hit.seal = 35; }
        if s.style == 6 { hit.push = dir * 145; }
        if s.style == 9 { hit.damage += (100 - ecs::get(w, id, VITAL).x) / 6; }
        if step == 3 {
            hit.finished = true;
            hit.damage += 5;
            if s.finish == 0 { hit.damage += s.power; }
            if s.finish == 1 { hit.stun = s.power; }
            if s.finish == 2 { hit.heal += s.power; }
            if s.finish == 3 { hit.armor += s.power; }
            if s.finish == 4 { hit.drain += s.power; }
            if s.finish == 5 { hit.slow += s.power * 2; }
            if s.finish == 6 { hit.push += dir * s.power * 10; }
            if s.finish == 7 { hit.seal += s.power * 2; }
        }
    }
    return hit;
}

fn resolve(w: ecs::World&, id: i64, own: Hit, incoming: Hit) {
    let v = ecs::get(w, id, VITAL);
    let b = ecs::get(w, id, BUFF);
    let p = ecs::get(w, id, POS);
    let h = ecs::get(w, id, HERO);
    let armor = b.x + own.armor - incoming.damage;
    let loss = clamp(-armor, 0, 100);
    ecs::put(w, id, VITAL, clamp(v.x + own.heal - loss, 0, 100),
        clamp(v.y + own.gain - incoming.drain, 0, 100));
    ecs::put(w, id, BUFF, clamp(armor, 0, 25), clamp(b.y + own.haste, 0, 40));
    ecs::put(w, id, POS, clamp(p.x + incoming.push, 55, 905), p.y);
    if incoming.stun > 0 {
        ecs::put(w, id, HERO, h.x, incoming.stun);
        let pose = ecs::get(w, id, POSE);
        ecs::put(w, id, POSE, 5, pose.y);
    }
    if incoming.slow + incoming.seal > 0 {
        let old = ecs::get(w, id, DEBUFF);
        ecs::put(w, id, DEBUFF, max(old.x, incoming.slow), max(old.y, incoming.seal));
    }
    let path = ecs::get(w, id, ROUTE);
    if own.token > 0 || incoming.stun > 0 {
        let s = skill(h.x);
        var next: i64 = 0;
        if own.stun > 0 && incoming.stun == 0 && own.token != 5 {
            if own.token == expected(s, path.x) { next = path.x + 1; }
            else if own.token == expected(s, 0) { next = 1; }
        }
        ecs::put(w, id, ROUTE, next, if own.finished { 14 } else { path.y });
    }
    if own.stun > 0 && incoming.stun == 0 && own.token != 5 && ecs::get(w, id, ROUTE).x > 0 {
        let timer = ecs::get(w, id, TIMER);
        ecs::put(w, id, TIMER, if own.token == 2 { 4 } else { 3 }, timer.y);
    }
    if incoming.stun > 0 || (own.token > 0 && own.stun == 0) {
        ecs::put(w, id, CHAIN, 0, 0);
    } else if own.stun > 0 {
        let combo = ecs::get(w, id, CHAIN);
        ecs::put(w, id, CHAIN, combo.x + 1, 17);
    }
}

fn move_both(w: ecs::World&) {
    let masks = ecs::get(w, 0, INPUT);
    let p = ecs::get(w, 1, POS);
    let q = ecs::get(w, 2, POS);
    let left_stunned = ecs::get(w, 1, HERO).y > 0;
    let right_stunned = ecs::get(w, 2, HERO).y > 0;
    move_player(w, 1, masks.x, q, right_stunned);
    move_player(w, 2, masks.y, p, left_stunned);
    let a = ecs::get(w, 1, POS);
    let b = ecs::get(w, 2, POS);
    if distance(a.x - b.x) < 64 && distance(a.y - b.y) < 40 &&
       ecs::get(w, 1, POSE).y == 0 && ecs::get(w, 2, POSE).y == 0 {
        let middle = clamp((a.x + b.x) / 2, 87, 873);
        let sign = if p.x <= q.x { 1 } else { -1 };
        ecs::put(w, 1, POS, middle - sign * 32, a.y);
        ecs::put(w, 2, POS, middle + sign * 32, b.y);
    }
}

// One drop per twelve-second interval. Equidistant claims leave the
// drop untouched so simultaneous arrival cannot favor either seat.
fn supply(w: ecs::World&) {
    let age = w.tick % 240;
    if age == 40 {
        let wave = w.tick / 240;
        let x = if wave == 0 { 480 } else { if wave % 2 == 1 { 310 } else { 650 } };
        let y = if wave % 2 == 0 { 480 } else { 385 };
        ecs::put(w, 0, SUPPLY, 1 + wave % 3, 0);
        ecs::put(w, 0, DROP_POS, x, y);
    }
    if age == 220 { ecs::put(w, 0, SUPPLY, 0); }
    let item = ecs::get(w, 0, SUPPLY);
    if item.x == 0 || item.y != 0 { return; }
    let point = ecs::get(w, 0, DROP_POS);
    var best: i64 = 1000;
    var winner: i64 = 0;
    for i in 2 {
        let id = i + 1;
        let p = ecs::get(w, id, POS);
        let dx = distance(p.x - point.x);
        let dy = distance(p.y - point.y);
        if dx <= 44 && dy <= 24 && ecs::get(w, id, POSE).y == 0 {
            let score = dx + 2 * dy;
            if score == best { winner = 0; }
            if score < best { best = score; winner = id; }
        }
    }
    if winner == 0 { return; }
    let v = ecs::get(w, winner, VITAL);
    let b = ecs::get(w, winner, BUFF);
    if item.x == 1 { ecs::put(w, winner, VITAL, v.x, clamp(v.y + 25, 0, 100)); }
    if item.x == 2 { ecs::put(w, winner, VITAL, clamp(v.x + 15, 0, 100), v.y); }
    if item.x == 3 { ecs::put(w, winner, BUFF, clamp(b.x + 12, 0, 25), b.y); }
    ecs::put(w, 0, SUPPLY, item.x, winner);
}

fn settle(w: ecs::World&) {
    supply(w);
    var a = Hit { .. };
    var b = Hit { .. };
    for msg in w.messages {
        if msg.entity == 1 { a = contact(w, 1, msg.data.x); }
        else { b = contact(w, 2, msg.data.x); }
    }
    resolve(w, 1, a, b);
    resolve(w, 2, b, a);
    let left = ecs::get(w, 1, VITAL).x;
    let right = ecs::get(w, 2, VITAL).x;
    if left == 0 || right == 0 || w.tick >= LIMIT {
        var win: i64 = 3;
        if left > right { win = 1; }
        if left < right { win = 2; }
        ecs::put(w, 0, END, win);
    }
}
