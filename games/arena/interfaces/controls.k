namespace controls;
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

// Record edges instead of sampled directions. This accepts a rolled
// diagonal or two short taps, including taps between network frames.
var prefix:  i64 = 0;
var front:   i64 = 0;
var started: i64 = 0;
var command: i64 = 0;
var ready:   i64 = 0;

fn clear_motion() { prefix = 0; command = 0; }
fn reset() { tap = 0; stamp = -500; running = 0; slide = 0; released = -500; clear_motion(); }

fn direction_edge(key: i64, now: i64, face: i64) {
    let forward = if face < 0 { 1 } else { 2 };
    command = 0;
    // Facing is relative to the start of the command. The first tap
    // may already have turned the actor by the time the second arrives.
    if prefix != 0 && now - started <= 280 {
        if prefix == 8 && key == 4 { command = technique::RISE; }
        if prefix == 4 && key == 8 { command = technique::REVERSE; }
        if key == front && prefix == 8 { command = technique::DRIVE; }
        if key == front && prefix == 3 - front { command = spin::BUTTON; }
        if command != 0 {
            ready = now; prefix = 0;
            return;
        }
    }
    prefix = 0;
    if key == 4 || key == 8 || key == 3 - forward {
        prefix = key; front = forward; started = now;
    }
}

fn button(key: i64, held: i64, now: i64, boosted: bool, shift: bool) -> i64 {
    let coast = if running == 0 && now - released <= 140 && (held & 15) == 0 { slide } else { 0 };
    slide = 0; tap = 0;
    let special = command != 0 && now - ready <= 160 && now - started <= 380;
    let action = command;
    clear_motion();
    if special && action == spin::BUTTON {
        if key == 512 { return spin::BUTTON; }
        if key == 16 && boosted { return 64; }
    } else if key == 16 && special { return action; }
    if key == 512 && special && action == technique::RISE { return duel::SUPER; }
    if key == advance::BUTTON {
        let dir = held & 3;
        return key | (if dir == 3 { 0 } else { dir });
    }
    if key == projectile::BUTTON || key == spin::BUTTON || technique::command(key) { return key; }
    if key == 1024 || key == duel::BURST || key == duel::TURN { return key; }
    if coast != 0 && (key == 16 || key == 512) { return key | coast | duel::DASH; }
    let dash = if shift || running != 0 { duel::DASH } else { 0 };
    return key | (held & 15) | dash;
}

fn directions() -> i64 {
    var bits: i64 = 0;
    if gfx::key_down("A") || gfx::key_down("Left") { bits |= 1; }
    if gfx::key_down("D") || gfx::key_down("Right") { bits |= 2; }
    if gfx::key_down("W") || gfx::key_down("Up") { bits |= 4; }
    if gfx::key_down("S") || gfx::key_down("Down") { bits |= 8; }
    if gfx::key_down("Space") { bits |= 128; }
    if gfx::key_down("I") { bits |= 256; }
    if gfx::key_down("O") { bits |= duel::CHARGE; }
    if (bits & running) == 0 { running = 0; }
    if running != 0 || gfx::key_down("Left Shift") || gfx::key_down("Right Shift") { bits |= duel::DASH; }
    return bits;
}

fn input_events(pending: i64[>..]&, held: i64&, now: i64, face: i64 = 1, boosted: bool = false) {
    let keys: const u8[:][21] = ["A", "D", "W", "S", "Left", "Right", "Up", "Down", "J", "U", "L", "K", "H", "P", "C", "Z", "X", "V", "R", "E", "Y"];
    let bits: i64[21]         = [1, 2, 4, 8, 1, 2, 4, 8, 16, 512, 64, 32, 1024, duel::BURST, duel::TURN, technique::RISE, technique::DRIVE, technique::REVERSE, spin::BUTTON, advance::BUTTON, projectile::BUTTON];
    let shift = gfx::key_down("Left Shift") || gfx::key_down("Right Shift");
    for e in gfx::events() {
        if e.kind == gfx::EVENT_FOCUS_LOST { reset(); held = 0; pending.clear(); continue; }
        if e.kind != gfx::EVENT_KEY || e.repeat { continue; }
        if e.down && e.scancode == gfx::scancode("Space") { reset(); pending.clear(); continue; }
        for i in keys.len {
            if e.scancode != gfx::scancode(keys[i]) { continue; }
            if i < 8 {
                if e.down {
                    if (held & bits[i]) == 0 {
                        slide = 0;
                        if bits[i] > 2 { tap = 0; }
                        direction_edge(bits[i], now, face);
                    }
                    if bits[i] <= 2 && (held & bits[i]) == 0 {
                        running = if tap == bits[i] && now - stamp <= 245 { bits[i] } else { 0 };
                        slide = running;
                        tap = bits[i]; stamp = now;
                    }
                    held |= bits[i];
                } else {
                    held &= ~bits[i];
                    if running == bits[i] { running = 0; released = now; }
                }
            } else if e.down {
                let key = button(bits[i], held, now, boosted, shift);
                if pending.len < 6 { pending.push(key); }
            }
        }
    }
    held = directions();
    if (held & 128) != 0 { reset(); pending.clear(); }
    if !gfx::focused() { reset(); held = 0; pending.clear(); }
}
