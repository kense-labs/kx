namespace competition;
import games.arena.domain.technique;
import games.arena.domain.spin;
import games.arena.domain.projectile;
import games.arena.domain.advance;
import games.arena.domain.agility;

import games.arena.application.snapshot;
import engine.domain.input;
import engine.domain.session;
import engine.domain.ecs;
import games.arena.domain.duel;

// Above the wire parser's 15-digit client range. Only a waiting host
// can invite the local controller into the second seat.
let BOT:    i64 = 1000000000000000;
let BUFFER: i64 = 4; // Each tap waits up to 200 ms for an action.

// Native key-down events are queued separately from held movement. Preserve
// the direction at the instant of the attack, even if released before a tick.
struct Commands {
    masks:   i64[6] = [0; 6],
    expires: i64[6] = [0; 6],
    length:  i64    = 0,
    link:    i64    = 0,
}

fn discard(q: Commands&, count: i64) {
    q.length -= count;
    for i in q.length {
        q.masks[i] = q.masks[i + count];
        q.expires[i] = q.expires[i + count];
    }
}

fn expire(q: Commands&, tick: i64) {
    var count: i64 = 0;
    while count < q.length && tick > q.expires[count] { count += 1; }
    if count > 0 { discard(q, count); }
}

fn enqueue(q: Commands&, mask: i64, tick: i64, mode: i64 = 0) {
    expire(q, tick + 1);
    if q.length == q.masks.len { return; }
    if agility::command(mask) {
        if agility::active(mode) { return; }
        for i in q.length { if agility::command(q.masks[i]) { return; } }
    }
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
    q.expires[q.length] = max(q.link, tick + BUFFER);
    q.length += 1;
}

fn consume(q: Commands&, state: const i64[:], index: i64, tick: i64, held: i64) -> i64 {
    let base = match_state::fighter(index);
    let down = state[match_state::extra(index) + 2];
    let stun = state[base + 9];
    if down > 2 { q.length = 0; q.link = 0; return held; }
    if down > 0 { return held; }
    expire(q, tick);
    if duel::committed(state[base + 6], state[base + 4]) { return 0; }
    if stun > 2 || (held & 384) != 0 { q.length = 0; q.link = 0; }
    // Buffer a fresh tap in the final 100 ms of hitstun. Older presses were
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
    // A tap packet replaces the held mask. Complete at most three more
    // charge ticks for an almost-ready burst or super, without spending
    // the queued input or inventing spirit. A guard or hit still cancels it.
    let spirit = state[base + 3];
    if (result == duel::BURST || result == duel::SUPER) && state[base + 6] == duel::CHARGING &&
       spirit >= 94 && spirit < 100 && state[base + 13] == 0 && state[match_state::extra(index) + 1] == 0 {
        return duel::CHARGE;
    }
    // A special tapped up to 150 ms early fires on its first legal tick.
    // Don't stall a later, different command behind a cooling skill.
    let cooldown = state[base + 5];
    if (result & 64) != 0 && q.length == 1 && cooldown > 1 && cooldown <= 4 {
        q.masks[0] = result;
        return held;
    }
    discard(q, 1);
    return result;
}

// Only a confirmed hit or a completed step input earns enough time for
// its next link. New taps cannot refresh earlier ones. Knockdown closes
// the string, so spare taps cannot attack the invulnerable opponent.
fn confirm(q: Commands&, before: const i64[:], after: const i64[:], side: i64, key: i64) {
    let base = match_state::fighter(side);
    let down = match_state::extra(1 - side) + 2;
    let interrupted = after[base + 9] > 0 && (after[base + 9] != before[base + 9] - 1 ||
        after[base + 2] < before[base + 2] || after[base + 10] < before[base + 10]);
    if interrupted || (after[down] > 0 && before[down] == 0) {
        q.length = 0;
        q.link = 0;
        return;
    }
    let hit = after[base + 14] > before[base + 14];
    let step = advance::command(key) && advance::active(after[base + 6]);
    let pounce = agility::command(key) && after[base + 6] == agility::POUNCE;
    if hit || step || pounce {
        q.link = after[0] + after[base + 4];
        for i in q.length { q.expires[i] = max(q.expires[i], q.link); }
    }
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
    confirm(first, m.state, data, 0, frame.left);
    confirm(second, m.state, data, 1, frame.right);
    if !input::record(m.history, frame) { return false; }
    m.state.clear();
    m.state.append(data);
    m.first = first;
    m.second = second;
    m.room = next;
    if data[1] != 0 { session::finish(m.room); }
    return true;
}

// A later chord packet can refine an unsampled I press. Keep its
// cancellation of older attacks, but do not also send a guard this tick.
fn complete_chord(c: input::Channel&, q: Commands&) {
    if (c.pressed & 128) == 0 || (c.held & 128) != 0 { return; }
    c.pressed &= ~128;
    q.length = 0;
    q.link = 0;
}

fn submit(m: Match&, client: i64, seq: i64, op: i64, choice: i64, arena: i64, ready: bool, keys: i64, now: i64) -> i64 {
    if client <= 0 || op < 0 || op > 6 || choice < 0 || choice >= 40 || arena < 0 || arena >= duel::STAGES || keys < 0 { return -1; }
    let button = op == 5 && (agility::command(keys) || advance::command(keys) || technique::command(keys) || keys == spin::BUTTON || keys == projectile::BUTTON || keys == 1024 || keys == duel::BURST || keys == duel::SUPER || keys == duel::TURN);
    if (keys & ~(1023 | duel::DASH | duel::CHARGE)) != 0 && !button { return -1; }
    let epoch = m.room.epoch;
    if op == 1 { let _ = session::create(m.room, client, now); }
    if op == 3 { let _ = session::join(m.room, client, now); }
    let slot = session::seat(m.room, client);
    if slot != 0 {
        let base = match_state::fighter(slot - 1);
        let locked = m.room.phase == session::PLAY && duel::committed(m.state[base + 6], m.state[base + 4]);
        let held = if locked { 0 } else if op != 5 { keys } else if agility::command(keys) { 0 } else { keys & (15 | duel::DASH) };
        let accepted = session::update(m.room, client, seq, now, held, choice, arena, ready && op != 2);
        if accepted && !locked && m.room.phase == session::PLAY && (keys == duel::BURST || (op == 0 && keys == duel::CHARGE)) {
            if slot == 1 { complete_chord(m.room.left.controls, m.first); }
            else { complete_chord(m.room.right.controls, m.second); }
        }
        if accepted && !locked && op == 5 && m.room.phase == session::PLAY && ((keys & 1648) != 0 || button) {
            let mode = m.state[base + 6];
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
