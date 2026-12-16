namespace snapshot;

import engine.domain.ecs;

// Frame-boundary snapshot for built-in components. The scheduler, messages,
// and any external typed columns are caller-owned. Preserve tombstones so an
// old entity handle never resolves to a different live entity after restore.
struct Entry {
    id:      i64,
    kind:    i64,
    value:   ecs::Value,
    changed: i64,
}

root struct State {
    tick:     i64        = 0,
    revision: i64        = 0,
    alive:    bool[>..]  = [],
    entries:  Entry[>..] = [],
}

fn capture(w: const ecs::World&, s: State&) -> bool {
    if w.pending.len != 0 { return false; }
    s.tick = w.tick;
    s.revision = w.revision;
    s.alive.clear();
    s.entries.clear();
    for id in w.entities.len {
        s.alive.push(w.entities[id].alive);
        var slot = w.entities[id].first;
        while slot >= 0 {
            let c = w.cells[slot];
            s.entries.push(Entry { id: id, kind: c.kind, value: c.value, changed: c.changed });
            slot = c.next;
        }
    }
    return true;
}

fn restore(s: const State&, w: ecs::World&) {
    ecs::reset(w);
    for i in s.alive.len {
        let id = ecs::allocate(w);
        w.entities[id].alive = s.alive[i];
    }
    for i in s.entries.len {
        let e = s.entries[s.entries.len - 1 - i];
        ecs::put(w, e.id, e.kind, e.value.x, e.value.y);
        let slot = ecs::locate(w, e.id, e.kind);
        w.cells[slot].changed = e.changed;
    }
    w.tick = s.tick;
    w.revision = s.revision;
}
