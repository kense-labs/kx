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

// Deterministic 64-bit FNV-1a checksum over built-in ECS world state (for lockstep/replay/AI verification).
fn hash_mix_u64(h: u64, v: u64) -> u64 {
    return (h ^ v) * 1099511628211;
}

fn state_hash(w: const ecs::World&) -> u64 {
    var h: u64 = 14695981039346656037;
    h = hash_mix_u64(h, w.tick as u64);
    h = hash_mix_u64(h, w.entities.len as u64);
    for id in w.entities.len {
        let e = w.entities[id];
        h = hash_mix_u64(h, if e.alive { 1 } else { 0 });
        h = hash_mix_u64(h, e.sig.lo);
        h = hash_mix_u64(h, e.sig.hi);
        for k in ecs::WIDTH {
            if ecs::has(w, id, k) {
                let v = ecs::get(w, id, k);
                h = hash_mix_u64(h, k as u64);
                h = hash_mix_u64(h, v.x as u64);
                h = hash_mix_u64(h, v.y as u64);
            }
        }
    }
    return h;
}

// Incremental delta snapshot capturing only changes since `base.revision`.
root struct Delta {
    base_revision: i64        = 0,
    end_revision:  i64        = 0,
    tick:          i64        = 0,
    entity_count:  i64        = 0,
    alive:         bool[>..]  = [],
    upserts:       Entry[>..] = [],
    erased_ids:    i64[>..]   = [],
    erased_kinds:  i64[>..]   = [],
}

fn capture_delta(w: const ecs::World&, base: const State&, d: Delta&) -> bool {
    if w.pending.len != 0 { return false; }
    d.base_revision = base.revision;
    d.end_revision = w.revision;
    d.tick = w.tick;
    d.entity_count = w.entities.len;
    d.alive.clear();
    d.upserts.clear();
    d.erased_ids.clear();
    d.erased_kinds.clear();
    for id in w.entities.len {
        d.alive.push(w.entities[id].alive);
        var slot = w.entities[id].first;
        while slot >= 0 {
            let c = w.cells[slot];
            if c.changed > base.revision {
                d.upserts.push(Entry { id: id, kind: c.kind, value: c.value, changed: c.changed });
            }
            slot = c.next;
        }
    }
    // Record components that existed in `base` but were removed in `w`.
    for be in base.entries {
        if !ecs::has(w, be.id, be.kind) {
            d.erased_ids.push(be.id);
            d.erased_kinds.push(be.kind);
        }
    }
    return true;
}

fn apply_delta(base: const State&, d: const Delta&, w: ecs::World&) {
    restore(base, w);
    while w.entities.len < d.entity_count {
        let _ = ecs::allocate(w);
    }
    let n_alive = if w.entities.len < d.alive.len { w.entities.len } else { d.alive.len };
    for i in n_alive {
        w.entities[i].alive = d.alive[i];
    }
    for i in d.erased_ids.len {
        let eid = d.erased_ids[i];
        let ek = d.erased_kinds[i];
        if eid >= 0 && eid < w.entities.len && ek >= 0 && ek < ecs::WIDTH {
            ecs::erase(w, eid, ek);
        }
    }
    for u in d.upserts {
        if u.id >= 0 && u.id < w.entities.len && w.entities[u.id].alive {
            ecs::put(w, u.id, u.kind, u.value.x, u.value.y);
            let slot = ecs::locate(w, u.id, u.kind);
            if slot >= 0 { w.cells[slot].changed = u.changed; }
        }
    }
    w.tick = d.tick;
    w.revision = d.end_revision;
}

// Validated branch slot lookup (native K formal verification target).
fn valid_branch_id(id: i64, count: i64) -> bool
    requires count >= 0
    ensures result == (id >= 0 && id < count)
{
    return id >= 0 && id < count;
}

// Flat-arena branch header for zero-nested-allocation counterfactual AI rollouts / MCTS / dry-run transactions.
struct BranchHeader {
    base_revision: i64 = 0,
    end_revision:  i64 = 0,
    tick:          i64 = 0,
    entity_count:  i64 = 0,
    alive_start:   i64 = 0,
    alive_len:     i64 = 0,
    upsert_start:  i64 = 0,
    upsert_len:    i64 = 0,
    erased_start:  i64 = 0,
    erased_len:    i64 = 0,
}

root struct BranchPool {
    base_tick:     i64               = 0,
    base_revision: i64               = 0,
    base_alive:    bool[>..]         = [],
    base_entries:  Entry[>..]        = [],
    has_base:      bool              = false,
    headers:       BranchHeader[>..] = [],
    alive_arena:   bool[>..]         = [],
    upsert_arena:  Entry[>..]        = [],
    erased_ids:    i64[>..]          = [],
    erased_kinds:  i64[>..]          = [],
}

fn pool_set_base(p: BranchPool&, w: const ecs::World&) -> bool {
    if w.pending.len != 0 { return false; }
    p.headers.clear();
    p.alive_arena.clear();
    p.upsert_arena.clear();
    p.erased_ids.clear();
    p.erased_kinds.clear();
    p.base_tick = w.tick;
    p.base_revision = w.revision;
    p.base_alive.clear();
    p.base_entries.clear();
    for id in w.entities.len {
        p.base_alive.push(w.entities[id].alive);
        var slot = w.entities[id].first;
        while slot >= 0 {
            let c = w.cells[slot];
            p.base_entries.push(Entry { id: id, kind: c.kind, value: c.value, changed: c.changed });
            slot = c.next;
        }
    }
    p.has_base = true;
    return true;
}

fn pool_restore_base(p: const BranchPool&, w: ecs::World&) {
    ecs::reset(w);
    for i in p.base_alive.len {
        let id = ecs::allocate(w);
        w.entities[id].alive = p.base_alive[i];
    }
    for i in p.base_entries.len {
        let e = p.base_entries[p.base_entries.len - 1 - i];
        ecs::put(w, e.id, e.kind, e.value.x, e.value.y);
        let slot = ecs::locate(w, e.id, e.kind);
        w.cells[slot].changed = e.changed;
    }
    w.tick = p.base_tick;
    w.revision = p.base_revision;
}

fn pool_fork(p: BranchPool&, w: const ecs::World&) -> i64 {
    if w.pending.len != 0 { return -1; }
    if !p.has_base {
        if !pool_set_base(p, w) { return -1; }
    }
    let alive_start = p.alive_arena.len;
    let upsert_start = p.upsert_arena.len;
    let erased_start = p.erased_ids.len;
    for id in w.entities.len {
        p.alive_arena.push(w.entities[id].alive);
        var slot = w.entities[id].first;
        while slot >= 0 {
            let c = w.cells[slot];
            if c.changed > p.base_revision {
                p.upsert_arena.push(Entry { id: id, kind: c.kind, value: c.value, changed: c.changed });
            }
            slot = c.next;
        }
    }
    for be in p.base_entries {
        if !ecs::has(w, be.id, be.kind) {
            p.erased_ids.push(be.id);
            p.erased_kinds.push(be.kind);
        }
    }
    let hdr = BranchHeader {
        base_revision: p.base_revision,
        end_revision:  w.revision,
        tick:          w.tick,
        entity_count:  w.entities.len,
        alive_start:   alive_start,
        alive_len:     p.alive_arena.len - alive_start,
        upsert_start:  upsert_start,
        upsert_len:    p.upsert_arena.len - upsert_start,
        erased_start:  erased_start,
        erased_len:    p.erased_ids.len - erased_start,
    };
    let idx = p.headers.len;
    p.headers.push(hdr);
    return idx;
}

fn pool_restore(p: const BranchPool&, branch_id: i64, w: ecs::World&) -> bool {
    if !p.has_base || !valid_branch_id(branch_id, p.headers.len) { return false; }
    let hdr = p.headers[branch_id];
    pool_restore_base(p, w);
    while w.entities.len < hdr.entity_count {
        let _ = ecs::allocate(w);
    }
    let alive_n = if w.entities.len < hdr.alive_len { w.entities.len } else { hdr.alive_len };
    for i in alive_n {
        w.entities[i].alive = p.alive_arena[hdr.alive_start + i];
    }
    for i in hdr.erased_len {
        let eid = p.erased_ids[hdr.erased_start + i];
        let ek = p.erased_kinds[hdr.erased_start + i];
        if eid >= 0 && eid < w.entities.len && ek >= 0 && ek < ecs::WIDTH {
            ecs::erase(w, eid, ek);
        }
    }
    for i in hdr.upsert_len {
        let u = p.upsert_arena[hdr.upsert_start + i];
        if u.id >= 0 && u.id < w.entities.len && w.entities[u.id].alive {
            ecs::put(w, u.id, u.kind, u.value.x, u.value.y);
            let slot = ecs::locate(w, u.id, u.kind);
            if slot >= 0 { w.cells[slot].changed = u.changed; }
        }
    }
    w.tick = hdr.tick;
    w.revision = hdr.end_revision;
    return true;
}
