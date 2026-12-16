namespace wire;

import games.arena.application.snapshot;
import engine.domain.ecs;

fn encode(w: const ecs::World&, out: u8[>..]&) {
    var data: i64[>..] = [];
    match_state::capture(w, data);
    for i in data.len {
        if i > 0 { out.push(44); }
        format(out, data[i]);
    }
}

fn numbers(s: const u8[:], out: i64[>..]&) -> bool {
    var n:      i64 = 0;
    var digits: i64 = 0;
    for c in s {
        if c == ',' {
            if digits == 0 { return false; }
            out.push(n);
            n = 0;
            digits = 0;
        } else {
            if c < '0' || c > '9' || digits >= 15 { return false; }
            n = n * 10 + c - 48;
            digits += 1;
        }
    }
    if digits == 0 { return false; }
    out.push(n);
    return true;
}
