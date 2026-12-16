namespace competition;

import src.domain.input;
import src.domain.session;
import src.domain.ecs;
import examples.arena.domain.duel;

// Above the wire parser's 15-digit client range. Only a waiting host
// can invite the local controller into the second seat.
let BOT: i64 = 1000000000000000;

root struct Match {
    room: session::Room = session::Room { .. },
    state: i64[>..] = [],
    history: input::History = input::History { .. },
}

fn start(m: Match&) {
    var w = ecs::World { .. };
    duel::init(w, m.room.left.choice, m.room.right.choice);
    m.state.clear();
    m.state.push(0);
    m.state.push(0);
    for i in 2 {
        for k in duel::FIELDS {
            let value = ecs::get(w, i + 1, k);
            m.state.push(value.x);
            m.state.push(value.y);
        }
    }
    for i in 4 { m.state.push(0); }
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
    if next.right.client == BOT {
        frame.right = if frame.tick >= 25 && (frame.tick - 25) % 52 < 15 { 256 } else { 0 };
    }
    var data: i64[>..] = [];
    if !Execute(m.state, frame, data) || data.len != duel::STATE_SIZE || data[0] != frame.tick { return false; }
    if !input::record(m.history, frame) { return false; }
    m.state.clear();
    m.state.append(data);
    m.room = next;
    if data[1] != 0 { session::finish(m.room); }
    return true;
}

fn submit(m: Match&, client: i64, seq: i64, op: i64, choice: i64, arena: i64, ready: bool, keys: i64, now: i64) -> i64 {
    if client <= 0 || op < 0 || op > 4 || choice < 0 || choice >= 40 || arena < 0 || arena >= 4 || keys < 0 || keys > 1023 { return -1; }
    let epoch = m.room.epoch;
    if op == 1 { let _ = session::create(m.room, client, now); }
    if op == 3 { let _ = session::join(m.room, client, now); }
    let slot = session::seat(m.room, client);
    if slot != 0 {
        let accepted = session::update(m.room, client, seq, now, keys, choice, arena, ready && op != 2);
        if accepted && op == 2 { session::leave(m.room, client); return 0; }
        if accepted && slot == 1 {
            if op == 4 && m.room.right.client == 0 {
                let _ = session::join(m.room, BOT, now);
            }
            if m.room.right.client == BOT {
                let rival = (choice + 10) % 40;
                let _ = session::update(m.room, BOT, seq, now, 0, rival, arena, true);
            }
        }
    }
    if epoch != m.room.epoch { start(m); }
    return slot;
}
