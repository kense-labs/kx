namespace session;

import engine.domain.input;

// Two-seat authoritative session. A client-generated positive id identifies
// a seat for the lifetime of the room. All time values are host monotonic ms.
struct Seat {
    client:   i64            = 0,
    choice:   i64            = 0,
    ready:    bool           = false,
    controls: input::Channel = input::Channel { .. },
}

let LOBBY:     i64 = 0;
let COUNTDOWN: i64 = 1;
let PLAY:      i64 = 2;
let RESULT:    i64 = 3;

struct Room {
    left:     Seat = Seat { .. },
    right:    Seat = Seat { .. },
    phase:    i64  = 0,
    arena:    i64  = 0,
    epoch:    i64  = 0,
    deadline: i64  = 0,
    tick:     i64  = 0,
    step_ms:  i64  = 50,
    grace_ms: i64  = 5000,
}

// Formal seat-slot & phase invariants (native K compiler + SMT verified).
fn resolve_seat(client: i64, left_client: i64, right_client: i64) -> i64
    ensures result >= 0 && result <= 2
{
    if client <= 0 { return 0; }
    if left_client == client { return 1; }
    if right_client == client { return 2; }
    return 0;
}

fn checked_phase(phase: i64) -> i64
    ensures result == -1 || (result >= LOBBY && result <= RESULT)
{
    if phase < LOBBY || phase > RESULT { return -1; }
    return phase;
}

fn seat(r: const Room&, client: i64) -> i64 {
    return resolve_seat(client, r.left.client, r.right.client);
}

fn create(r: Room&, client: i64, now: i64) -> i64 {
    if client <= 0 || r.left.client != 0 || r.phase != LOBBY { return 0; }
    r.left = Seat { client: client, controls: input::Channel { received: now, .. }, .. };
    return 1;
}

fn join(r: Room&, client: i64, now: i64) -> i64 {
    if client <= 0 { return 0; }
    let current = seat(r, client);
    if current != 0 { return current; }
    if r.left.client == 0 || r.phase != LOBBY { return 0; }
    let player = Seat { client: client, controls: input::Channel { received: now, .. }, .. };
    if r.right.client == 0 { r.right = player; return 2; }
    return 0;
}

fn leave(r: Room&, client: i64) {
    let slot = seat(r, client);
    if slot == 0 { return; }
    if slot == 1 { r.left = Seat { .. }; r.arena = 0; }
    r.right = Seat { .. };
    r.left.ready = false;
    r.right.ready = false;
    r.phase = LOBBY;
    r.tick = 0;
}

fn update(r: Room&, client: i64, seq: i64, now: i64, keys: i64, choice: i64,
          arena: i64, ready: bool) -> bool {
    let slot = seat(r, client);
    if slot == 0 { return false; }
    let selecting = r.phase == LOBBY || r.phase == RESULT;
    let mask = if r.phase == PLAY { keys } else { 0 };
    if slot == 1 {
        if !input::submit(r.left.controls, seq, mask, now) { return false; }
        if selecting {
            r.left.choice = choice;
            r.left.ready = ready && r.right.client != 0;
            r.arena = arena;
        }
    } else {
        if !input::submit(r.right.controls, seq, mask, now) { return false; }
        if selecting {
            r.right.choice = choice;
            r.right.ready = ready;
        }
    }
    if selecting && r.left.ready && r.right.ready {
        r.phase = COUNTDOWN;
        r.deadline = now + 2000;
        r.epoch += 1;
        r.tick = 0;
    }
    return true;
}

fn finish(r: Room&) {
    r.phase = RESULT;
    r.left.ready = false;
    r.right.ready = false;
}

fn poll(r: Room&, now: i64) -> input::Frame, bool {
    let idle = input::Frame { tick: 0, left: 0, right: 0 };
    if r.left.client != 0 && now - r.left.controls.received >= r.grace_ms { leave(r, r.left.client); }
    if r.right.client != 0 && now - r.right.controls.received >= r.grace_ms { leave(r, r.right.client); }
    if now < r.deadline { return idle, false; }
    if r.phase == COUNTDOWN {
        r.phase = PLAY;
        r.left.controls.held = 0;
        r.right.controls.held = 0;
        r.left.controls.pressed = 0;
        r.right.controls.pressed = 0;
    }
    if r.phase != PLAY { return idle, false; }
    r.deadline += r.step_ms;
    if now - r.deadline > r.step_ms * 3 { r.deadline = now + r.step_ms; }
    r.tick += 1;
    let a = input::sample(r.left.controls, now, 240);
    let b = input::sample(r.right.controls, now, 240);
    return input::Frame { tick: r.tick, left: a, right: b }, true;
}
