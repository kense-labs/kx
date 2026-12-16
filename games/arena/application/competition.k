namespace competition;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;

import games.arena.application.snapshot;
import engine.domain.input;
import engine.domain.session;
import engine.domain.ecs;
import games.arena.domain.duel;

// Above the wire parser's 15-digit client range. Only a waiting host
// can invite the local controller into the second seat.
let BOT: i64 = 1000000000000000;

// Native key-down events are queued separately from held movement. Preserve
// the direction at the instant of the attack, even if released before a tick.
struct Commands {
    masks:   i64[6] = [0; 6],
    length:  i64    = 0,
    expires: i64    = 0,
}

fn enqueue(q: Commands&, mask: i64, tick: i64, mode: i64 = 0) {
    if tick > q.expires { q.length = 0; }
    if q.length == q.masks.len { return; }
    if advance::command(mask) {
        // Ignore excess taps instead of filling the buffer or postponing
        // the next attack until a new pair of steps becomes legal.
        var steps = if mode == advance::STEP { 1 } else { if mode == advance::REPEAT { 2 } else { 0 } };
        for i in q.length {
            if advance::command(q.masks[i]) { steps += 1; } else { steps = 0; }
        }
        if steps >= 2 { return; }
    }
    q.masks[q.length] = mask;
    q.length += 1;
    q.expires = tick + 22;
}

fn consume(q: Commands&, state: const i64[:], index: i64, tick: i64, held: i64) -> i64 {
    let base = match_state::fighter(index);
    let down = state[match_state::extra(index) + 2];
    let stun = state[base + 9];
    if down > 2 { q.length = 0; return held; }
    if down > 0 { return held; }
    if tick > q.expires || stun > 1 || (held & 384) != 0 { q.length = 0; }
    // Accept a new tap on the last frame of hitstun. Older presses were
    // cleared at impact and cannot accidentally launch a counterattack.
    if q.length == 0 || state[base + 4] > 1 || stun > 0 { return held; }
    let mask = q.masks[0];
    var result = mask;
    if mask == 1024 {
        // One assisted press requests one input, never a free hit. Re-evaluate
        // facing and route progress at execution, including after a cross-up.
        let skill = duel::skill(state[base + 8]);
        let step = if state[base + 15] > 1 { state[base + 16] } else { 0 };
        let token = duel::expected(skill, step);
        let enemy = match_state::fighter(1 - index);
        result = [16, 512, if state[base] <= state[enemy] { 18 } else { 17 }, 24, 64][token - 1];
    }
    // A special tapped up to 150 ms early fires on its first legal tick.
    // Don't stall a later, different command behind a cooling skill.
    let cooldown = state[base + 5];
    if (result & 64) != 0 && q.length == 1 && cooldown > 1 && cooldown <= 4 {
        q.masks[0] = result;
        return held;
    }
    q.length -= 1;
    for i in q.length { q.masks[i] = q.masks[i + 1]; }
    return result;
}

root struct Match {
    dummy:   bool           = false,
    first:   Commands       = Commands { .. },
    second:  Commands       = Commands { .. },
    room:    session::Room  = session::Room { .. },
    state:   i64[>..]       = [],
    history: input::History = input::History { .. },
}

fn start(m: Match&) {
    m.first = Commands { .. };
    m.second = Commands { .. };
    var w = ecs::World { .. };
    duel::init(w, m.room.left.choice, m.room.right.choice);
    match_state::capture(w, m.state);
    m.history.frames.clear();
    m.history.last = 0;
}

fn advance<Execute: fn(const i64[:], input::Frame, i64[>..]&) -> bool>(m: Match&, now: i64) -> bool {
    var next = m.room;
    let sampled, due = session::poll(next, now);
    if !due { m.room = next; return true; }
    // Give the player a readable opening. Record the actual button mask
    // so replay doesn't depend on whether a practice seat is still present.
    var frame = sampled;
    var first = m.first;
    var second = m.second;
    frame.left = consume(first, m.state, 0, frame.tick, frame.left);
    frame.right = consume(second, m.state, 1, frame.tick, frame.right);
    if next.right.client == BOT {
        frame.right = duel::PRACTICE;
        if !m.dummy && frame.tick >= 25 && (frame.tick - 25) % 52 < 15 { frame.right |= 256; }
    }
    var data: i64[>..] = [];
    if !Execute(m.state, frame, data) || data.len != match_state::STATE_SIZE || data[0] != frame.tick { return false; }
    if !input::record(m.history, frame) { return false; }
    m.state.clear();
    m.state.append(data);
    m.first = first;
    m.second = second;
    m.room = next;
    if data[1] != 0 { session::finish(m.room); }
    return true;
}

fn submit(m: Match&, client: i64, seq: i64, op: i64, choice: i64, arena: i64, ready: bool, keys: i64, now: i64) -> i64 {
    if client <= 0 || op < 0 || op > 6 || choice < 0 || choice >= 40 || arena < 0 || arena >= duel::STAGES || keys < 0 { return -1; }
    let button = op == 5 && (advance::command(keys) || technique::command(keys) || keys == spin::BUTTON || keys == projectile::BUTTON || keys == 1024 || keys == duel::BURST || keys == duel::SUPER || keys == duel::TURN);
    if (keys & ~(1023 | duel::DASH | duel::CHARGE)) != 0 && !button { return -1; }
    let epoch = m.room.epoch;
    if op == 1 { let _ = session::create(m.room, client, now); }
    if op == 3 { let _ = session::join(m.room, client, now); }
    let slot = session::seat(m.room, client);
    if slot != 0 {
        let held = if op == 5 { keys & (15 | duel::DASH) } else { keys };
        let accepted = session::update(m.room, client, seq, now, held, choice, arena, ready && op != 2);
        if accepted && op == 5 && m.room.phase == session::PLAY && ((keys & 1648) != 0 || button) {
            let mode = m.state[match_state::fighter(slot - 1) + 6];
            if slot == 1 { enqueue(m.first, keys, m.room.tick, mode); }
            else { enqueue(m.second, keys, m.room.tick, mode); }
        }
        if accepted && op == 2 { session::leave(m.room, client); return 0; }
        if accepted && slot == 1 {
            if op == 4 && m.room.right.client == 0 {
                m.dummy = false;
                let _ = session::join(m.room, BOT, now);
            }
            if m.room.right.client == BOT {
                if op == 6 { m.dummy = !m.dummy; }
                let rival = (choice + 10) % 40;
                let _ = session::update(m.room, BOT, seq, now, 0, rival, arena, true);
            }
        }
    }
    if epoch != m.room.epoch { start(m); }
    return slot;
}
