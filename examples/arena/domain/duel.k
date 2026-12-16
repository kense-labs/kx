namespace duel;

import src.domain.ecs;

// 20 Hz. Only input masks cross from players into simulation.
let POS: i64 = 0;       // arena x, depth
let VITAL: i64 = 1;     // hp, spirit
let TIMER: i64 = 2;     // recovery, skill cooldown
let POSE: i64 = 3;      // stance, jump frames left
let HERO: i64 = 4;      // roster index, stun
let BUFF: i64 = 5;      // shield, haste ticks
let DEBUFF: i64 = 6;    // slow, seal
let CHAIN: i64 = 7;     // combo count, window
let FIELDS: i64 = 8;
let INPUT: i64 = 10;
let END: i64 = 11;
let LIMIT: i64 = 1200;

struct Skill {
    style: i64,
    faction: i64,
    reach: i64,
    damage: i64,
    cost: i64,
    cooldown: i64,
}

fn skill(hero: i64) -> Skill {
    assert(hero >= 0 && hero < 40);
    let style = hero % 10;
    let faction = hero / 10;
    let reach: i64[10] = [160, 120, 110, 265, 185, 215, 95, 145, 175, 130];
    let damage: i64[10] = [19, 16, 23, 14, 15, 13, 26, 16, 18, 20];
    return Skill { style: style, faction: faction, reach: reach[style],
        damage: damage[style], cost: 32 + style + faction * 2, cooldown: 50 + style * 2 };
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
    for i in 2 {
        let id = ecs::spawn(w);
        for kind in FIELDS { ecs::put(w, id, kind, 0); }
        ecs::put(w, id, HERO, if i == 0 { p1 } else { p2 });
        ecs::put(w, id, POS, 275 + 410 * i, 420);
        ecs::put(w, id, VITAL, 100, 60);
    }
}

fn move_player(w: ecs::World&, id: i64, keys: i64, other: ecs::Value) {
    let h = ecs::get(w, id, HERO);
    let s = skill(h.x);
    let v = ecs::get(w, id, VITAL);
    let t = ecs::get(w, id, TIMER);
    let p = ecs::get(w, id, POS);
    let old = ecs::get(w, id, POSE);
    let b = ecs::get(w, id, BUFF);
    let d = ecs::get(w, id, DEBUFF);
    let combo = ecs::get(w, id, CHAIN);
    var cd = decay(t.y);
    var lock = decay(t.x);
    var jump = decay(old.y);
    var mana = clamp(v.y + (w.tick % 2), 0, 100);
    var mode: i64 = 0;
    var speed: i64 = 12;
    if b.y > 0 { speed += 6; }
    if d.x > 0 { speed /= 2; }
    var x = p.x;
    var y = p.y;
    if h.y > 0 {
        mode = 5;
    } else if lock > 0 {
        if lock >= 3 { mode = old.x; }
    } else if (keys & 128) != 0 && jump == 0 {
        mode = 4;
    } else {
        if (keys & 32) != 0 && jump == 0 { jump = 14; }
        if (keys & 1) != 0 { x -= speed; }
        if (keys & 2) != 0 { x += speed; }
        if (keys & 4) != 0 { y -= speed / 2; }
        if (keys & 8) != 0 { y += speed / 2; }
        if x != p.x || y != p.y { mode = 1; }
        if (keys & 64) != 0 && cd == 0 && mana >= s.cost && d.y == 0 {
            mode = 3;
            lock = 10;
            mana -= s.cost;
            cd = s.cooldown;
            let dir = if other.x > p.x { 1 } else { -1 };
            if s.style == 1 { x += dir * 105; }
            if s.style == 7 { x = other.x - dir * 70; y = other.y; }
            ecs::emit(w, 3, id, ecs::Value { .. });
        } else if (keys & 16) != 0 {
            mode = 2;
            lock = 6;
            ecs::emit(w, 2, id, ecs::Value { .. });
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
}

// Evaluate both contacts against the same post-movement snapshot.
fn contact(w: const ecs::World&, id: i64, special: bool) -> Hit {
    let target = 3 - id;
    let p = ecs::get(w, id, POS);
    let q = ecs::get(w, target, POS);
    let s = skill(ecs::get(w, id, HERO).x);
    let pose = ecs::get(w, target, POSE);
    let range = if special { s.reach } else { 108 };
    let depth = if special && s.style == 4 { 120 } else { 42 };
    var hit = Hit { .. };
    if distance(p.x - q.x) > range || distance(p.y - q.y) > depth { return hit; }
    if pose.y >= 4 && pose.y <= 11 && !(special && s.style == 8) { return hit; }
    let dir = if p.x < q.x { 1 } else { -1 };
    if pose.x == 4 && !(special && s.style == 2) {
        hit.damage = if special { 4 } else { 1 };
        hit.push = dir * 6;
        return hit;
    }
    let combo = ecs::get(w, id, CHAIN).x;
    hit.damage = 7 + combo % 3;
    hit.push = dir * 12;
    hit.stun = 2;
    hit.gain = 9;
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
        ecs::put(w, id, DEBUFF, incoming.slow, incoming.seal);
    }
    if own.stun > 0 {
        let combo = ecs::get(w, id, CHAIN);
        ecs::put(w, id, CHAIN, combo.x + 1, 17);
    }
}

fn move_both(w: ecs::World&) {
    let masks = ecs::get(w, 0, INPUT);
    let p = ecs::get(w, 1, POS);
    let q = ecs::get(w, 2, POS);
    move_player(w, 1, masks.x, q);
    move_player(w, 2, masks.y, p);
}

fn settle(w: ecs::World&) {
    var a = Hit { .. };
    var b = Hit { .. };
    for msg in w.messages {
        if msg.entity == 1 { a = contact(w, 1, msg.topic == 3); }
        else { b = contact(w, 2, msg.topic == 3); }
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
