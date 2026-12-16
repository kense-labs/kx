namespace wire;

import src.domain.ecs;
import examples.arena.domain.duel;

fn encode(w: const ecs::World&, out: u8[>..]&) {
    format(out, w.tick, ",", ecs::get(w, 0, duel::END).x);
    for i in 2 {
        for k in duel::FIELDS {
            let value = ecs::get(w, i + 1, k);
            format(out, ",", value.x, ",", value.y);
        }
    }
    let item = ecs::get(w, 0, duel::SUPPLY);
    let pos = ecs::get(w, 0, duel::DROP_POS);
    format(out, ",", item.x, ",", item.y, ",", pos.x, ",", pos.y);
}

fn numbers(s: const u8[:], out: i64[>..]&) -> bool {
    var n: i64 = 0;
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

fn restore(w: ecs::World&, data: const i64[:]) {
    assert(data.len == duel::STATE_SIZE);
    let last = duel::STATE_SIZE - 4;
    ecs::put(w, 0, duel::SUPPLY, data[last], data[last + 1]);
    ecs::put(w, 0, duel::DROP_POS, data[last + 2], data[last + 3]);
    w.tick = data[0];
    ecs::put(w, 0, duel::END, data[1]);
    for i in 2 {
        let id = ecs::spawn(w);
        for k in duel::FIELDS {
            let index = 2 + i * 2 * duel::FIELDS + k * 2;
            ecs::put(w, id, k, data[index], data[index + 1]);
        }
    }
}
