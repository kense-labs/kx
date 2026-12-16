namespace duel;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import games.arena.domain.agility;
import games.arena.domain.footwork;
import std;

import engine.domain.ecs;
import games.arena.domain.roster;

// 20 Hz. Only input masks cross from players into simulation.
let POS:         i64 = 0;  // arena x, depth
let VITAL:       i64 = 1;  // hp, spirit
let TIMER:       i64 = 2;  // recovery, skill cooldown
let POSE:        i64 = 3;  // stance, jump frames left
let HERO:        i64 = 4;  // roster index, stun
let BUFF:        i64 = 5;  // shield, haste ticks
let DEBUFF:      i64 = 6;  // slow, seal
let CHAIN:       i64 = 7;  // hit count and window, or guard rearm ticks at count zero
let ROUTE:       i64 = 8;  // confirmed steps, finisher display ticks
let STANCE:      i64 = 14; // facing (1 right, 2 left), empowered ticks
let RECOVERY:    i64 = 15; // knockdown, wake-up protection
let PARRY:       i64 = 26; // First-frame guard. Published only on a successful contact.
let PARRY_GAP:   i64 = 6;
let PARRY_GAIN:  i64 = 12;
let PARRY_PUSH:  i64 = 16;
let FORM:        i64 = 24; // Grounded third-hit technique, still a heavy input for routes.
let CHARGE:      i64 = 8192;
let BURST:       i64 = 16384;
let SUPER:       i64 = 32768;
let TURN:        i64 = 65536;
let CHARGING:    i64 = 12;
let BURSTING:    i64 = 13;
let DOWN_TICKS:  i64 = 18;
let RISE_TICKS:  i64 = 7;
let BURST_TICKS: i64 = 100;
let BURST_RANGE: i64 = 148;
let BURST_DEPTH: i64 = 54;
let BURST_PUSH:  i64 = 88;
let BURST_STUN:  i64 = 4;
let SUPPLY:      i64 = 12; // Reserved with DROP_POS for older snapshots.
let DROP_POS:    i64 = 13;
let INPUT:       i64 = 10;
let END:         i64 = 11;
let MAX_HP:      i64 = 200;
let LIMIT:       i64 = 1200;
let STAGES:      i64 = 6;
// Host-only rule bit recorded with the second seat's replay input. This
// remains independent of the AI button, which both players can use in PK.
let PRACTICE: i64 = 4096;

// These poses reuse the normal route tokens. A running thrust, for example,
// counts as forward-J even if the dash key is released before the next tick.
let DASH:         i64 = 2048;
let RUN:          i64 = 7;
let RUSH:         i64 = 8;
let SLIDE:        i64 = 25; // Running attack with contact still pending.
let AIR_STRIKE:   i64 = 9;
let THRUST:       i64 = 10;
let SWEEP:        i64 = 11;
let CROUCH_KEYS:  i64 = 8 | 32; // S + K
let CROUCH:       i64 = 30;
let DASH_STRIKE:  i64 = 31;
let DASH_PENDING: i64 = 32;

// Keep the height of a running attack through its two delayed contact
// checks. The pose is in the match snapshot, so neither peer needs to
// sample held keys again to finish an attack.
fn running_pose(mode: i64) -> i64 {
    if mode == DASH_PENDING { return DASH_STRIKE; }
    return if mode == SLIDE { RUSH } else { mode };
}

fn running_attack(mode: i64) -> bool {
    let pose = running_pose(mode);
    return pose == DASH_STRIKE || pose == RUSH;
}

// Only an opponent ahead can shorten a running attack. Keep the original
// direction even if a later input or a crossover changes the target side.
fn run_stride(x: i64, other: i64, facing: i64, stride: i64, stop: i64) -> i64 {
    let dir = if facing == 1 { 1 } else { -1 };
    let gap = dir * (other - x);
    return x + dir * (if gap < 0 { stride } else { clamp(gap - stop, 0, stride) });
}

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

fn cast_ticks(hero: i64, empowered: bool) -> i64 {
    return 13 + footwork::weight[hero] + (if empowered { 2 } else { 0 });
}

fn interval(hero: i64, step: i64, mode: i64, token: i64, landed: bool) -> i64 {
    if mode == 2 || mode == 6 || mode == FORM {
        return footwork::interval(hero, step, token == 2, landed);
    }
    if landed { return if token == 2 { 4 } else { 3 }; }
    if token == 2 { return 8; }
    return if running_attack(mode) { 6 } else { 5 };
}

fn clear_supply(w: ecs::World&) {
    ecs::put(w, 0, SUPPLY, 0);
    ecs::put(w, 0, DROP_POS, 0);
}

fn init(w: ecs::World&, p1: i64, p2: i64) {
    ecs::put(w, 0, END, 0);
    clear_supply(w);
    for i in 2 {
        let id = ecs::spawn(w);
        for kind in ROUTE + 1 { ecs::put(w, id, kind, 0); }
        ecs::put(w, id, HERO, if i == 0 { p1 } else { p2 });
        ecs::put(w, id, POS, 275 + 410 * i, 420);
        ecs::put(w, id, VITAL, MAX_HP, 60);
        ecs::put(w, id, STANCE, i + 1, 0);
        ecs::put(w, id, RECOVERY, 0, 0);
        projectile::clear(w, id);
    }
}

fn committed(mode: i64, timer: i64) -> bool {
    return timer > 1 && (technique::active(mode) || spin::active(mode) || mode == projectile::CAST ||
        mode == 3 || mode == FORM || mode == BURSTING);
}

fn move_player(w: ecs::World&, id: i64, raw: i64, other: ecs::Value, stunned: bool) {
    let h = ecs::get(w, id, HERO);
    let s = skill(h.x);
    let v = ecs::get(w, id, VITAL);
    let t = ecs::get(w, id, TIMER);
    let p = ecs::get(w, id, POS);
    let old = ecs::get(w, id, POSE);
    let keys = if committed(old.x, t.x) { 0 } else { raw };
    let b = ecs::get(w, id, BUFF);
    let d = ecs::get(w, id, DEBUFF);
    let combo = ecs::get(w, id, CHAIN);
    let path = ecs::get(w, id, ROUTE);
    ecs::put(w, id, ROUTE, if combo.y > 1 { path.x } else { 0 }, decay(path.y));
    var cd = decay(t.y);
    var lock = decay(t.x);
    var jump = decay(old.y);
    var mana = clamp(v.y + (w.tick % 2), 0, 100);
    var mode:  i64 = 0;
    var speed: i64 = 12;
    if b.y > 0 { speed += 6; }
    if d.x > 0 { speed /= 2; }
    let toward = if p.x <= other.x { 1 } else { 2 };
    let horizontal = if (keys & 3) == 1 { -1 } else { if (keys & 3) == 2 { 1 } else { 0 } };
    let stance = ecs::get(w, id, STANCE);
    let recovery = ecs::get(w, id, RECOVERY);
    var protection = decay(recovery.y);
    var facing = stance.x;
    var empowered = decay(stance.y);
    let dir = if facing == 1 { 1 } else { -1 };
    let power = (keys & SUPER) != 0 && mana == 100;
    var x = p.x;
    var y = p.y;
    let sliding = advance::active(old.x);
    let blocking = (keys & 128) != 0 && jump == 0;
    // A guard can cover the last two recovery ticks, but tapping it
    // cannot shorten the interval to the next attack.
    let can_block = blocking && (sliding || t.x <= 3);
    if can_block && sliding { lock = 0; facing = toward; }
    if can_block && agility::active(old.x) { facing = toward; }
    if recovery.x > 0 {
        mode = 5;
        lock = 0;
        jump = 0;
        if recovery.x == 1 {
            mode = 0;
            facing = toward;
            protection = RISE_TICKS;
        }
    } else if h.y > 0 {
        mode = 5;
    } else if lock > 0 && !can_block {
        if lock >= 2 || committed(old.x, t.x) { mode = old.x; }
        // Release is another contact, never deferred damage. An interruption
        // replaces WIND and cancels this branch, including across snapshots.
        // Only the forward shadow makes contact. Turning, lane changes
        // and guarding by the defender are resolved on this tick.
        if h.x == 10 && old.x == technique::FIRST && lock == technique::CRANE - technique::RELEASE {
            ecs::emit(w, 2, id, ecs::Value { x: old.x, .. });
        }
        if old.x == spin::WIND && lock == 5 {
            mode = spin::RELEASE;
            ecs::emit(w, 2, id, ecs::Value { x: mode, .. });
        }
        if old.x == AIR_STRIKE && jump > 0 { x += horizontal * speed / 2; }
        if old.x == SLIDE || old.x == DASH_PENDING {
            // Heavy slide starts at recovery 8, J at 6. Each keeps its original
            // token for exactly two more contact checks, even after release.
            let first = t.x == 8 || t.x == 6;
            let token = if t.x >= 7 { 2 } else { 3 };
            mode = if first { old.x } else { running_pose(old.x) };
            let stride = if first { speed * 2 } else { speed * 4 / 3 };
            x = run_stride(x, other.x, facing, stride, 78);
            ecs::emit(w, 2, id, ecs::Value { x: token, .. });
        } else if running_attack(old.x) && facing == toward && combo.y >= 16 {
            // After a hit only the body coasts. Never emit another hit,
            // even when the target is still inside attack range.
            let coast = if combo.y == 17 { speed } else { speed / 2 };
            x += dir * clamp(distance(other.x - p.x) - 84, 0, coast);
        }
        if sliding {
            mode = old.x;
            x = advance::slide(p.x, other.x, facing, lock, speed, h.x);
        }
        if agility::active(old.x) {
            mode = old.x;
            x = agility::travel(mode, x, other.x, facing, lock, speed);
            if lock == 1 { facing = toward; }
        }
    } else if (keys & TURN) != 0 {
        facing = 3 - facing;
    } else if blocking {
        if horizontal != 0 { facing = if horizontal == 1 { 1 } else { 2 }; }
        let rearming = combo.x == 0 && combo.y > 1;
        mode = if old.x != 4 && old.x != PARRY && old.x != 5 && !rearming { PARRY } else { 4 };
    } else if agility::command(keys) && jump == 0 {
        mode = agility::action(keys);
        facing = if mode == agility::ROLL { if horizontal == 1 { 1 } else { 2 } } else { toward };
        protection = 0;
        lock = agility::ticks(mode);
        if mode == agility::POUNCE { jump = lock; lock = agility::STARTUP; }
        x = agility::travel(mode, x, other.x, facing, lock, speed);
    } else if advance::command(keys) && jump == 0 {
        if old.x == advance::REPEAT {
            // A third consecutive tap must break the sequence.
            lock = 2;
        } else {
            mode = if old.x == advance::STEP { advance::REPEAT } else { advance::STEP };
            facing = if horizontal == 0 { toward } else { if horizontal == 1 { 1 } else { 2 } };
            protection = 0;
            lock = advance::TICKS;
            x = advance::slide(p.x, other.x, facing, lock, speed, h.x);
        }
    } else if sliding && t.x == 1 && (keys & ~3) == 0 {
        // One stationary tick of grace after the moving frames. On the
        // next idle tick t.x is zero, so the follow-up window closes.
        mode = old.x;
    } else if (keys & BURST) != 0 && mana == 100 && stance.y == 0 && jump == 0 && d.y == 0 {
        mana = 0;
        cd = 0;
        empowered = BURST_TICKS;
        mode = BURSTING;
        lock = BURST_STUN;
        protection = 0;
        ecs::emit(w, 2, id, ecs::Value { x: BURSTING, .. });
    } else if (keys & CHARGE) != 0 && (keys & (624 | SUPER)) == 0 && jump == 0 {
        // Rooted and vulnerable while building spirit. Releasing has no lock.
        mana = clamp(v.y + 2, 0, 100);
        mode = CHARGING;
        protection = 0;
    } else if jump == 0 && (keys & CROUCH_KEYS) == CROUCH_KEYS {
        // Consume the chord before either lane movement or takeoff.
        mode = CROUCH;
    } else {
        if (keys & 32) != 0 && jump == 0 { jump = 14; }
        let running = jump == 0 && (keys & DASH) != 0 && horizontal != 0;
        let sprint = running && (keys & 528) != 0;
        let attack = (keys & (528 | 64 | SUPER)) != 0 || technique::command(keys) || keys == spin::BUTTON || keys == projectile::BUTTON;
        if horizontal != 0 && (!attack || sprint) { facing = if horizontal == 1 { 1 } else { 2 }; }
        let forward = if facing == 1 { 1 } else { -1 };
        if old.x == agility::POUNCE && jump > 0 {
            mode = agility::POUNCE;
            x += horizontal * speed / 2;
        } else {
            x += horizontal * speed * (if running { 2 } else { 1 });
            if (keys & 4) != 0 { y -= speed / 2; }
            if (keys & 8) != 0 && (keys & 16) == 0 { y += speed / 2; }
            if x != p.x || y != p.y { mode = if running { RUN } else { 1 }; }
        }
        // The farthest heavy rush lands at 134 and pushes another 28.
        // Its route may close that gap only while the target is stunned.
        let follow = if stunned { 162 } else { 148 };
        if forward * (other.x - x) > 0 && path.x > 0 && combo.y > 1 && (keys & 592) != 0 &&
           distance(other.x - x) <= follow && distance(other.y - y) <= 54 {
            let direction = forward;
            x += direction * clamp(distance(other.x - x) - 90, 0, 48);
            // A low sweep can catch the edge of a lane. Only track while
            // the opponent is still reeling, so a sidestep remains viable.
            if stunned { y += clamp(other.y - y, -12, 12); }
        }
        // Keep a confirmed pursuit link available until its target recovers.
        // Movement is still sampled while waiting for the next J.
        if (old.x == technique::FIRST || old.x == technique::SECOND) &&
           combo.x > 0 && stunned && jump == 0 && (keys & ~15) == 0 {
            mode = old.x;
        }
        let charged = stance.y > 0 || power;
        let action = technique::select(keys, old.x, !sprint && combo.y > 1 && stunned, mana, d.y > 0, h.x, stance.y > 0);
        if keys == projectile::BUTTON && d.y == 0 && jump == 0 &&
           mana >= projectile::COST && ecs::get(w, id, projectile::FLIGHT).x == 0 {
            protection = 0;
            mode = projectile::CAST;
            mana -= projectile::COST;
            lock = 7;
            projectile::start(w, id, p, facing);
        } else if keys == spin::BUTTON && d.y == 0 && mana >= spin::COST {
            let turn = spin::style(h.x);
            mode = spin::WIND;
            mana -= spin::COST;
            protection = 0;
            lock = 8;
            x += dir * clamp(dir * (other.x - x) - 96, 0, turn.advance);
            ecs::emit(w, 2, id, ecs::Value { x: mode, .. });
        } else if action != 0 {
            let move = technique::profile(h.x, action);
            protection = 0;
            mode = action;
            if mode == technique::SLAM { mana -= technique::COST; }
            x += dir * clamp(dir * (other.x - x) - 96, 0, move.advance);
            lock = move.recovery;
            if h.x != 10 || action != technique::FIRST {
                ecs::emit(w, 2, id, ecs::Value { x: action, .. });
            }
        } else if ((keys & 64) != 0 || ((keys & SUPER) != 0 && charged)) &&
           (cd == 0 || charged) && (mana >= s.cost || charged) && d.y == 0 {
            mode = 3;
            lock = cast_ticks(h.x, charged);
            protection = 0;
            if charged {
                if stance.y == 0 { mana = 0; }
                empowered = 0;
            } else { mana -= s.cost; }
            cd = s.cooldown;
            // A buffered finisher on the first legal beat can follow the
            // shockwave. Close only the distance it added. A delayed or
            // unconfirmed burst grants no extra reach.
            if stance.y == BURST_TICKS - BURST_STUN + 1 && stunned &&
               distance(other.x - x) <= BURST_RANGE + BURST_PUSH && distance(other.y - y) <= BURST_DEPTH {
                x += dir * clamp(dir * (other.x - x) - 90, 0, BURST_PUSH);
            }
            if s.style == 1 { x += dir * clamp(dir * (other.x - x) - 56, 0, 105); }
            if s.style == 7 && dir * (other.x - x) > 0 { x += dir * max(0, dir * (other.x - x) - 70); y = other.y; }
            ecs::emit(w, 3, id, ecs::Value { x: if charged { 6 } else { 5 }, .. });
        } else if (keys & 528) != 0 {
            protection = 0;
            var token: i64 = 1;
            if (keys & 512) != 0 { token = 2; }
            else if !sprint && (keys & 8) != 0 { token = 4; }
            else if sprint || sliding || horizontal == dir { token = 3; }
            mode = if token == 2 { 6 } else { 2 };
            if jump > 0 {
                mode = AIR_STRIKE;
                if stunned && combo.y > 1 {
                    x += dir * clamp(dir * (other.x - x) - 94, 0, 22);
                }
            }
            else if token == 4 { mode = SWEEP; }
            else if sprint {
                mode = if token == 3 && (keys & 8) == 0 { DASH_PENDING } else { SLIDE };
            }
            else if sliding { mode = RUSH; }
            else if token == 3 { mode = THRUST; }
            else if token == 2 && combo.x == 2 && combo.y > 1 && d.y == 0 {
                mode = FORM;
                x += dir * clamp(dir * (other.x - x) - 96, 0, 18);
            }
            if mode == 2 || mode == 6 {
                let step = footwork::advance(h.x, combo.x, mode == 6);
                x += dir * clamp(dir * (other.x - x) - 90, 0, step);
            } else if sprint {
                x = run_stride(x, other.x, facing, speed * 3, 64);
            } else if mode == RUSH || mode == THRUST {
                let stride = if mode == THRUST { speed } else { speed * 3 };
                x += dir * clamp(dir * (other.x - x) - 64, 0, stride);
            }
            lock = interval(h.x, combo.x, mode, token, false);
            ecs::emit(w, 2, id, ecs::Value { x: token, .. });
        }
    }
    ecs::put(w, id, STANCE, facing, empowered);
    ecs::put(w, id, RECOVERY, decay(recovery.x), protection);
    ecs::put(w, id, HERO, h.x, decay(h.y));
    ecs::put(w, id, POS, clamp(x, 55, 905), clamp(y, 380, 492));
    ecs::put(w, id, TIMER, lock, cd);
    ecs::put(w, id, VITAL, v.x, mana);
    ecs::put(w, id, POSE, mode, jump);
    ecs::put(w, id, BUFF, b.x, decay(b.y));
    ecs::put(w, id, DEBUFF, decay(d.x), decay(d.y));
    // A guard attempt closes our own string. Its otherwise empty combo
    // window carries the rearm time across snapshots, including a whiff.
    if blocking && mode != 4 {
        ecs::put(w, id, CHAIN, 0, PARRY_GAP);
        ecs::put(w, id, ROUTE, 0, 0);
    } else {
        ecs::put(w, id, CHAIN, if combo.y > 1 { combo.x } else { 0 }, decay(combo.y));
    }
}

struct Hit {
    parried:  bool = false,
    recoil:   i64  = 0,
    wave:     bool = false,
    damage:   i64  = 0,
    push:     i64  = 0,
    stun:     i64  = 0,
    drain:    i64  = 0,
    slow:     i64  = 0,
    seal:     i64  = 0,
    heal:     i64  = 0,
    armor:    i64  = 0,
    haste:    i64  = 0,
    gain:     i64  = 0,
    token:    i64  = 0,
    finished: bool = false,
    down:     bool = false,
    lift:     i64  = 0,
}

fn protected(w: const ecs::World&, target: i64) -> bool {
    let recovery = ecs::get(w, target, RECOVERY);
    if recovery.x > 0 || recovery.y > 0 { return true; }
    return agility::evades(ecs::get(w, target, POSE).x, ecs::get(w, target, TIMER).x);
}

// Evaluate both contacts against the same post-movement snapshot.
fn contact(w: const ecs::World&, id: i64, token: i64) -> Hit {
    let special = token == 5 || token == 6;
    let target = 3 - id;
    let p = ecs::get(w, id, POS);
    let q = ecs::get(w, target, POS);
    let hero = ecs::get(w, id, HERO).x;
    let s = skill(hero);
    let pose = ecs::get(w, target, POSE);
    let mode = ecs::get(w, id, POSE).x;
    let technique_hit = technique::active(token);
    let combo = ecs::get(w, id, CHAIN).x;
    var range = if special { s.reach } else { 134 };
    if technique_hit { range = technique::profile(hero, mode).reach; }
    if spin::active(token) { range = spin::style(hero).radius + (if token == spin::RELEASE { 8 } else { 0 }); }
    var depth = if special && s.style == 4 { 120 } else { if mode == SWEEP { 54 } else { 42 } };
    if mode == 2 || mode == 6 { depth = footwork::width(hero, combo, mode == 6); }
    // A burst's wave is a displacement, never an attack or a route token.
    if token == BURSTING { range = BURST_RANGE; depth = BURST_DEPTH; }
    var hit = Hit { token: if token == BURSTING { 0 } else { token }, .. };
    if protected(w, target) { return hit; }
    if distance(p.x - q.x) > range || distance(p.y - q.y) > depth { return hit; }
    let forward = if ecs::get(w, id, STANCE).x == 1 { 1 } else { -1 };
    if (q.x - p.x) * forward <= 0 { return hit; }
    if pose.y > 0 && mode == SWEEP { return hit; }
    if pose.y >= 4 && pose.y <= 11 && mode != AIR_STRIKE && mode != technique::LAUNCH && !((technique_hit || spin::active(token)) && ecs::get(w, id, POSE).y > 0) && !(special && s.style == 8) { return hit; }
    let dir = if p.x < q.x { 1 } else { -1 };
    if token == BURSTING {
        return Hit { wave: true, push: dir * BURST_PUSH, stun: BURST_STUN, .. };
    }
    let facing = ecs::get(w, target, STANCE).x;
    if (pose.x == 4 || pose.x == PARRY) && facing == (if dir > 0 { 2 } else { 1 }) && !(special && s.style == 2) {
        hit.parried = pose.x == PARRY;
        if hit.parried { hit.recoil = -dir * PARRY_PUSH; }
        else {
            hit.damage = if special { 4 } else { 1 };
            hit.push = dir * 6;
        }
        return hit;
    }
    hit.down = combo >= 3 || token == 6;
    hit.damage = if token == 2 { 11 } else { 7 + combo % 3 };
    hit.push = dir * (if token == 2 { 20 } else { 5 });
    hit.stun = 2;
    hit.gain = 9;
    if mode == FORM {
        let form = spin::style(hero);
        hit.damage += 2 + form.damage / 3;
        hit.stun = 4;
        hit.push = dir * (22 + form.advance / 6);
    }
    if running_attack(mode) {
        hit.damage += 3;
        hit.push = dir * (if token == 2 { 28 } else { 14 });
    }
    // Only confirmed contact refreshes airtime. A late tap, a whiff,
    // blocking or leaving the lane consumes recovery without suspending gravity.
    let relay = pose.y > 0 && ecs::get(w, target, HERO).y > 0 && combo > 0;
    if mode == AIR_STRIKE {
        hit.damage += 2;
        hit.push = dir * 10;
        if relay {
            hit.down = combo + 1 >= technique::AIR_LIMIT || token == 2;
            hit.stun = 7;
            hit.lift = if hit.down { 0 } else { 9 };
            hit.damage = if token == 2 { 13 } else { 5 };
        }
    }
    if technique_hit {
        let move = technique::profile(hero, mode);
        hit.damage = move.damage;
        hit.push = dir * move.push;
        hit.stun = if hit.down && technique::extended(hero, mode) { 5 } else { move.stun };
        hit.gain = if mode == technique::SLAM { 0 } else { 5 };
        if mode == technique::SLAM { hit.down = true; hit.push += dir * 24; }
        if mode == technique::LAUNCH && !hit.down { hit.lift = if relay { 10 } else { 14 }; }
        if relay && mode >= technique::FIRST && mode <= technique::THIRD {
            hit.down = combo + 1 >= technique::AIR_LIMIT;
            if !hit.down { hit.lift = 9; }
        }
    }
    if spin::active(token) {
        let turn = spin::style(hero);
        let release = token == spin::RELEASE;
        hit.damage = if release { turn.damage } else { 3 };
        hit.push = dir * (if release { turn.push } else { 4 });
        hit.stun = if release { 3 } else { 4 };
        hit.gain = 0;
        if relay {
            hit.down = combo + 1 >= technique::AIR_LIMIT;
            if !hit.down { hit.lift = 9; hit.stun = 6; }
        }
    }
    if mode == THRUST { hit.push = dir * 11; }
    if mode == SWEEP { hit.push = 0; hit.slow = 10; }
    // A confirmed route keeps the opponent in hitstun just through the
    // first possible follow-up. Repeating a starter can't lock them down.
    let step = ecs::get(w, id, ROUTE).x;
    if !special && !relay && token == expected(s, step) && (step > 0 || combo == 0) {
        hit.stun = interval(hero, combo, mode, token, true);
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
        if s.style == 9 {
            let missing = MAX_HP - ecs::get(w, id, VITAL).x;
            hit.damage += missing * 100 / MAX_HP / 6;
        }
        if step == 3 || token == 6 {
            hit.finished = true;
            hit.damage += if token == 6 { 10 } else { 5 };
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
    if hit.down {
        var floor: i64 = 64;
        if token == 2 { floor = 88; }
        // Finish a grounded string with this officer's displacement.
        // This is the fourth hit itself, not an extra damage event.
        if combo == 3 && (mode == 2 || mode == 6 || mode == THRUST) {
            floor += spin::style(hero).push / 2;
        }
        if special { floor = if hit.finished { 124 } else { 96 }; }
        hit.push = dir * max(floor, distance(hit.push));
    }
    return hit;
}

fn resolve(w: ecs::World&, id: i64, own: Hit, incoming: Hit) {
    let v = ecs::get(w, id, VITAL);
    let b = ecs::get(w, id, BUFF);
    let p = ecs::get(w, id, POS);
    let h = ecs::get(w, id, HERO);
    let perfect = incoming.parried && incoming.stun == 0;
    if !perfect && ecs::get(w, id, POSE).x == PARRY { ecs::put(w, id, POSE, 4); }
    let armor = b.x + own.armor - incoming.damage;
    let loss = clamp(-armor, 0, MAX_HP);
    ecs::put(w, id, VITAL, clamp(v.x + own.heal - loss, 0, MAX_HP),
        clamp(v.y + own.gain - incoming.drain + (if perfect { PARRY_GAIN } else { 0 }), 0, 100));
    ecs::put(w, id, BUFF, clamp(armor, 0, 25), clamp(b.y + own.haste, 0, 40));
    ecs::put(w, id, POS, clamp(p.x + incoming.push + own.recoil, 55, 905), p.y);
    if incoming.stun > 0 {
        if incoming.down || v.x + own.heal <= loss { ecs::put(w, id, RECOVERY, DOWN_TICKS, 0); }
        ecs::put(w, id, HERO, h.x, incoming.stun);
        let pose = ecs::get(w, id, POSE);
        if technique::extended(h.x, pose.x) {
            let timer = ecs::get(w, id, TIMER);
            ecs::put(w, id, TIMER, 0, timer.y);
        }
        ecs::put(w, id, POSE, 5, if incoming.lift > 0 { incoming.lift } else { pose.y });
    } else if own.lift > 0 {
        let pose = ecs::get(w, id, POSE);
        ecs::put(w, id, POSE, pose.x, own.lift);
        if pose.x == AIR_STRIKE {
            let timer = ecs::get(w, id, TIMER);
            ecs::put(w, id, TIMER, 3, timer.y);
        }
    }
    if incoming.slow + incoming.seal > 0 {
        let old = ecs::get(w, id, DEBUFF);
        ecs::put(w, id, DEBUFF, max(old.x, incoming.slow), max(old.y, incoming.seal));
    }
    let path = ecs::get(w, id, ROUTE);
    let normal = own.token > 0 && own.token < 5 && own.stun > 0 && incoming.stun == 0;
    if own.token > 0 || incoming.stun > 0 {
        let s = skill(h.x);
        var next: i64 = 0;
        if normal {
            if own.token == expected(s, path.x) { next = path.x + 1; }
            else if own.token == expected(s, 0) { next = 1; }
        }
        ecs::put(w, id, ROUTE, next, if own.finished { 14 } else { path.y });
    }
    // A clean grounded normal can chain even off-route. Only the correct
    // route earns the matching hitstun, so a repeated opener can be guarded.
    if own.parried && own.token != projectile::CAST {
        let timer = ecs::get(w, id, TIMER);
        // A parried wind-up cannot also emit its timed second contact.
        let recoil = if own.token == spin::WIND { 5 } else { max(5, timer.x) };
        ecs::put(w, id, TIMER, recoil, timer.y);
    } else if normal && own.lift == 0 &&
              (ecs::get(w, id, POSE).y == 0 || ecs::get(w, id, ROUTE).x > 0) {
        let timer = ecs::get(w, id, TIMER);
        let mode = ecs::get(w, id, POSE).x;
        let step = ecs::get(w, id, CHAIN).x;
        ecs::put(w, id, TIMER, interval(h.x, step, mode, own.token, true), timer.y);
    }
    if incoming.stun > 0 || (own.token > 0 && own.stun == 0) {
        ecs::put(w, id, CHAIN, 0, 0);
    } else if own.stun > 0 && own.token > 0 {
        let combo = ecs::get(w, id, CHAIN);
        let window = if technique::extended(h.x, own.token) { ecs::get(w, id, TIMER).x + 14 } else { 17 };
        ecs::put(w, id, CHAIN, combo.x + 1, window);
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
    // Only a confirmed launch carries both fighters. Keep the existing
    // jump scale so a fresh airborne J can take over at recovery.
    for id in [1, 2] {
        let pose = ecs::get(w, id, POSE);
        let remaining = ecs::get(w, id, TIMER).x;
        if pose.x != technique::LAUNCH || pose.y == 0 || ecs::get(w, id, HERO).x != 10 || remaining >= technique::PENG { continue; }
        let victim = ecs::get(w, 3 - id, POSE);
        if victim.x == 5 && victim.y == pose.y && ecs::get(w, id, CHAIN).x > 0 {
            let age = technique::PENG - remaining;
            let arc = if age < 14 { 13 - age / 2 } else if remaining < 12 { 5 + remaining / 4 } else { 7 };
            ecs::put(w, id, POSE, pose.x, arc);
            ecs::put(w, 3 - id, POSE, victim.x, arc);
        }
    }
    let first = ecs::get(w, 1, POSE);
    let second = ecs::get(w, 2, POSE);
    // Two simultaneous lunges read the same starting positions. Keep
    // their landing lanes apart even before their jump timers run out.
    if distance(a.x - b.x) < 64 && distance(a.y - b.y) < 40 &&
       (first.y == 0 || first.x == agility::POUNCE) && (second.y == 0 || second.x == agility::POUNCE) {
        let middle = clamp((a.x + b.x) / 2, 87, 873);
        let sign = if p.x <= q.x { 1 } else { -1 };
        ecs::put(w, 1, POS, middle - sign * 32, a.y);
        ecs::put(w, 2, POS, middle + sign * 32, b.y);
    }
}

// Each player can keep one travelling effect alive after recovery.
// Merge simultaneous contacts into one reaction per target and tick.
fn flight(w: ecs::World&, id: i64, hit: Hit&) {
    let target = 3 - id;
    let hero = ecs::get(w, id, HERO).x;
    let q = ecs::get(w, target, POS);
    let pose = ecs::get(w, target, POSE);
    let vulnerable = !protected(w, target) && (pose.y < 4 || pose.y > 11);
    let dir = projectile::step(w, id, hero, q, vulnerable);
    if dir == 0 { return; }
    if hit.token == 0 { hit.token = projectile::CAST; }
    if (pose.x == 4 || pose.x == PARRY) && ecs::get(w, target, STANCE).x == (if dir > 0 { 2 } else { 1 }) {
        if pose.x == PARRY { hit.parried = true; }
        else { hit.damage += 1; }
        return;
    }
    hit.damage += projectile::damage(hero);
    hit.stun = max(hit.stun, 3);
    if ecs::get(w, id, CHAIN).x >= 3 { hit.down = true; }
    if hit.down { hit.push = dir * max(64, distance(hit.push)); }
    else if hit.push == 0 { hit.push = dir * 23; }
}

// A guarded strike also consumes the contact. Check before merging a
// projectile so an unrelated ranged hit cannot end a running attack.
fn confirm_run(w: ecs::World&, id: i64, hit: Hit&) {
    let pose = ecs::get(w, id, POSE).x;
    if pose != SLIDE && pose != DASH_PENDING { return; }
    if hit.damage > 0 || hit.parried { ecs::put(w, id, POSE, running_pose(pose)); }
    else { hit.token = 0; }
}

fn settle(w: ecs::World&) {
    clear_supply(w);
    var a = Hit { .. };
    var b = Hit { .. };
    for msg in w.messages {
        if msg.entity == 1 { a = contact(w, 1, msg.data.x); }
        else { b = contact(w, 2, msg.data.x); }
    }
    // Resolve waves symmetrically before merging live projectiles. A wave
    // interrupts a nearby strike, while simultaneous bursts push both out.
    if a.wave && !b.wave { b = Hit { .. }; }
    if b.wave && !a.wave { a = Hit { .. }; }
    confirm_run(w, 1, a);
    confirm_run(w, 2, b);
    flight(w, 1, a);
    flight(w, 2, b);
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
