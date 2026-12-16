namespace controls;
import games.arena.domain.agility;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;

import gfx;
import games.arena.domain.duel;

var tap:     i64 = 0;
var stamp:   i64 = -500;
var running: i64 = 0;
// A double tap arms one attack. Releasing the second press stops actual
// movement immediately, but briefly preserves the attack direction.
var slide:    i64 = 0;
var released: i64 = -500;

// Guard is a held input, including when both edges arrive in one frame.
// Resetting the deadline also disarms a key carried in from the last round.
var guard_until: i64 = 0;

var prefix:  i64 = 0;
var front:   i64 = 0;
var started: i64 = 0;
var ready:   i64 = 0;

fn stop_motion() {
    tap = 0; stamp = -500; running = 0; slide = 0; released = -500;
    prefix = 0;
}

// Capture directions on the down edge, even if released before the
// second half of a chord. A quick tap dispatches immediately on release.
let CHORD: i64 = 48;
var arrows:     i64  = 0;
var first:      i64  = 0;
var start:      i64  = 0;
var command:    i64  = 0;
var intent:     i64  = 0;
var crouching:  bool = false;
var defense:    i64  = 0;
var guard_time: i64  = -500;
fn reset() { crouching = false; guard_until = 0; guard_time = -500; defense = 0; arrows = 0; first = 0; stop_motion(); }

// Numpad notation relative to the facing when the first key went down.
// Only direction presses advance the sequence. Rolling across a diagonal
// and releasing each direction separately give the same command.
fn digit(key: i64, forward: i64) -> i64 {
    if key == 8 { return 2; }
    if key == 4 { return 8; }
    return if key == forward { 6 } else { 4 };
}

fn direction_edge(key: i64, now: i64, face: i64) {
    if prefix != 0 && now - started <= 650 {
        let next = prefix * 10 + digit(key, front);
        // 26 and 82 are complete motions and prefixes of longer ones.
        let short = (next == 28 || next == 46) && now - started <= 280;
        if short || next == 26 || next == 82 ||
           next == 268 || next == 822 || next == 826 || next == 828 || next == 8282 {
            prefix = next;
            ready = now;
            return;
        }
    }
    // An unexpected direction can itself open a fresh sequence.
    front = if face < 0 { 1 } else { 2 };
    started = now;
    let start = digit(key, front);
    prefix = if start == 6 { 0 } else { start };
}

fn motion_button(key: i64, now: i64, boosted: bool) -> i64 {
    let code = prefix;
    prefix = 0;
    if code < 10 || now - ready > 160 { return 0; }
    if code >= 100 {
        if key != 16 || now - started > 650 { return 0; }
        if code == 268 || code == 828 { return technique::RISE; }
        if code == 822 || code == 826 || code == 8282 { return technique::DRIVE; }
        return 0;
    }
    if ready - started > 280 || now - started > 380 { return 0; }
    if key == 16 {
        if code == 26 { return technique::DOWN_FORWARD; }
        if code == 28 { return technique::RISE; }
        if code == 82 { return technique::REVERSE; }
        if code == 46 && boosted { return 64; }
    }
    if key == 512 && code == 46 { return spin::BUTTON; }
    if key == 512 && code == 28 { return duel::SUPER; }
    return 0;
}

fn single(key: i64, held: i64, now: i64, boosted: bool) -> i64 {
    let coast = if running == 0 && now - released <= 140 && (held == 0 || (held == 8 && key == 16)) { slide } else { 0 };
    slide = 0; tap = 0;
    let motion = motion_button(key, now, boosted);
    if motion != 0 { return motion; }
    if key == 32 {
        if (held & 4) != 0 { return advance::BUTTON | (if (held & 3) == 3 { 0 } else { held & 3 }); }
        if (held & 8) != 0 { return duel::CROUCH_KEYS; }
    }
    if key == 512 {
        if (held & 8) != 0 { return projectile::BUTTON; }
        if (held & 4) != 0 { return 1024; }
    }
    if coast != 0 && key != 32 { return key | held | coast | duel::DASH; }
    return key | held | (if running != 0 { duel::DASH } else { 0 });
}

fn emit(pending: i64[>..]&, key: i64) {
    if pending.len < 6 { pending.push(key); }
    first = 0;
}
fn attack(pending: i64[>..]&, bit: i64, now: i64, boosted: bool) {
    if first != 0 {
        let pair = first | bit;
        if now - start <= CHORD && (pair == 48 || pair == 528) {
            let dir = arrows | intent;
            let horizontal = if (dir & 3) == 3 { 0 } else { dir & 3 };
            emit(pending, if pair == 528 { 64 } else { agility::BUTTON | (if (dir & 4) != 0 { 4 } else { horizontal }) });
            stop_motion();
            return;
        }
        emit(pending, command);
    }
    start = now; first = bit; intent = arrows;
    command = single(bit, arrows, now, boosted);
}

fn defend(pending: i64[>..]&, now: i64) {
    stop_motion(); pending.clear(); first = 0;
    guard_time = now; guard_until = 0;
    if (arrows & 4) != 0 { defense = 0; emit(pending, duel::BURST); }
    else if (arrows & 8) != 0 { defense = duel::CHARGE; }
    else { defense = 128; guard_until = now + 120; }
}

fn input_events(pending: i64[>..]&, held: i64&, now: i64, face: i64 = 1, boosted: bool = false) {
    let keys: const u8[:][8] = ["A", "D", "W", "S", "J", "K", "L", "I"];
    let bits: i64[8]         = [1, 2, 4, 8, 16, 32, 512, 128];
    if first != 0 && now - start > CHORD { emit(pending, command); }
    var fresh = false;
    for e in gfx::events() {
        if e.kind == gfx::EVENT_FOCUS_LOST { reset(); held = 0; pending.clear(); continue; }
        if e.kind != gfx::EVENT_KEY || e.repeat { continue; }
        // F is only a forward alias within W S F J. Use the facing
        // captured at W, without moving or arming a double tap.
        if e.down && e.scancode == gfx::scancode("F") && prefix == 82 && now - started <= 650 {
            direction_edge(front, now, face);
            continue;
        }
        for i in keys.len {
            if e.scancode != gfx::scancode(keys[i]) { continue; }
            let bit = bits[i];
            if !e.down && (bit == 8 || bit == 32) && crouching {
                crouching = false;
                if fresh { emit(pending, duel::CROUCH_KEYS); fresh = false; }
            }
            if i < 4 {
                if e.down && (arrows & bit) == 0 {
                    if bit != 8 { slide = 0; }
                    if bit > 2 { tap = 0; }
                    direction_edge(bit, now, face);
                    if bit <= 2 {
                        running = if tap == bit && now - stamp <= 245 { bit } else { 0 };
                        slide = running; tap = bit; stamp = now;
                    }
                    arrows |= bit;
                    if bit == 8 && first == 32 {
                        first = 0; crouching = true; fresh = true; stop_motion();
                    }
                    // The two keys of a running S+J may arrive in either
                    // order. Preserve the direction captured on the J edge.
                    if bit == 8 && first == 16 && (command & duel::DASH) != 0 {
                        command |= 8;
                        prefix = 0;
                    }
                    if defense == 128 && bit >= 4 && now - guard_time <= CHORD { defend(pending, now); }
                } else if !e.down {
                    arrows &= ~bit;
                    if running == bit { running = 0; released = now; }
                    if bit == 8 && running == 0 { slide = 0; }
                    if bit == 8 && defense == duel::CHARGE { defense = 0; }
                }
            } else if bit == 128 {
                if e.down { defend(pending, now); } else { defense = 0; }
            } else if e.down {
                if defense == 0 && now >= guard_until {
                    attack(pending, bit, now, boosted);
                    if first == 32 && command == duel::CROUCH_KEYS {
                        first = 0; crouching = true; fresh = true; stop_motion();
                    }
                }
            } else if first == bit { emit(pending, command); }
        }
    }
    held = arrows | (if running != 0 { duel::DASH } else { 0 });
    if crouching { held = duel::CROUCH_KEYS; }
    // Don't change lanes during the chord window before the slide starts.
    if first == 16 && (command & duel::DASH) != 0 { held &= ~8; }
    if defense == 128 || now < guard_until {
        held = 128 | (arrows & 3);
        stop_motion(); pending.clear(); first = 0;
    } else if defense == duel::CHARGE { held = duel::CHARGE; }
    if !gfx::focused() { reset(); held = 0; pending.clear(); }
}
