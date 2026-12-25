namespace ecs;

// Entity 0 owns singleton resources. Positive handles are never reused.
struct Value {
    x: i64 = 0,
    y: i64 = 0,
}

struct Sig128 {
    lo: u64 = 0,
    hi: u64 = 0,
}

let MAX_SIG_KINDS: i64 = 128;

fn sig_zero() -> Sig128 {
    return Sig128 { lo: 0, hi: 0 };
}

fn sig_bit(kind: i64) -> Sig128
    requires kind >= 0 && kind < 128
{
    if kind < 64 {
        return Sig128 { lo: (1 as u64) << (kind as u64), hi: 0 };
    }
    return Sig128 { lo: 0, hi: (1 as u64) << ((kind - 64) as u64) };
}

fn sig_or(a: Sig128, b: Sig128) -> Sig128 {
    return Sig128 { lo: a.lo | b.lo, hi: a.hi | b.hi };
}

fn sig_and(a: Sig128, b: Sig128) -> Sig128 {
    return Sig128 { lo: a.lo & b.lo, hi: a.hi & b.hi };
}

fn sig_clear(a: Sig128, kind: i64) -> Sig128
    requires kind >= 0 && kind < 128
{
    let b = sig_bit(kind);
    return Sig128 { lo: a.lo & (~b.lo), hi: a.hi & (~b.hi) };
}

fn sig_has(a: Sig128, kind: i64) -> bool
    requires kind >= 0 && kind < 128
{
    let b = sig_bit(kind);
    return ((a.lo & b.lo) | (a.hi & b.hi)) != 0;
}

fn sig_matches(mask: Sig128, required: Sig128, excluded: Sig128) -> bool {
    let req_ok = (mask.lo & required.lo) == required.lo && (mask.hi & required.hi) == required.hi;
    let exc_ok = (mask.lo & excluded.lo) == 0 && (mask.hi & excluded.hi) == 0;
    return req_ok && exc_ok;
}

fn sig_overlaps(a: Sig128, b: Sig128) -> bool {
    return ((a.lo & b.lo) | (a.hi & b.hi)) != 0;
}

struct Entity {
    mask:  i64    = 0,
    sig:   Sig128 = Sig128 { .. },
    alive: bool   = true,
    first: i64    = -1,
}

struct Cell {
    kind:    i64,
    value:   Value,
    next:    i64,
    changed: i64,
}

struct Message {
    topic:  i64,
    entity: i64,
    data:   Value = Value { .. },
}

struct Command {
    entity: i64,
    kind:   i64,
    data:   Value = Value { .. },
    remove: bool  = false,
}

root struct World {
    entities: Entity[>..]  = [],
    cells:    Cell[>..]    = [],
    free:     i64          = -1,
    revision: i64          = 0,
    pending:  Command[>..] = [],
    messages: Message[>..] = [],
    tick:     i64          = 0,
}

let WIDTH: i64 = 32;

fn bit(kind: i64) -> i64 {
    assert(kind >= 0 && kind < WIDTH);
    return 1 << kind;
}

fn allocate(w: World&) -> i64 {
    let id = w.entities.len;
    w.entities.push(Entity { .. });
    return id;
}

fn spawn(w: World&) -> i64 {
    if w.entities.len == 0 { let _ = allocate(w); }
    return allocate(w);
}

fn live(w: const World&, id: i64) -> bool {
    return id >= 0 && id < w.entities.len && w.entities[id].alive;
}

fn reset(w: World&) {
    w.entities.clear();
    w.cells.clear();
    w.pending.clear();
    w.messages.clear();
    w.free = -1;
    w.revision = 0;
    w.tick = 0;
}

// Sparse rows: only installed components occupy cells. Each search is bounded
// by WIDTH and removals return storage to a world-local free list.
fn locate(w: const World&, id: i64, kind: i64) -> i64 {
    var slot = w.entities[id].first;
    while slot >= 0 {
        if w.cells[slot].kind == kind { return slot; }
        slot = w.cells[slot].next;
    }
    return -1;
}

fn erase(w: World&, id: i64, kind: i64) {
    var prev: i64 = -1;
    var slot = w.entities[id].first;
    while slot >= 0 {
        let next = w.cells[slot].next;
        if w.cells[slot].kind == kind {
            if prev < 0 { w.entities[id].first = next; }
            else { w.cells[prev].next = next; }
            w.cells[slot].next = w.free;
            w.free = slot;
            w.entities[id].mask &= ~bit(kind);
            w.entities[id].sig = sig_clear(w.entities[id].sig, kind);
            w.revision += 1;
            return;
        }
        prev = slot;
        slot = next;
    }
}

fn put(w: World&, id: i64, kind: i64, x: i64, y: i64 = 0) {
    if id == 0 && w.entities.len == 0 { let _ = allocate(w); }
    assert(live(w, id));
    let mask = bit(kind);
    w.revision += 1;
    let value = Value { x: x, y: y };
    if (w.entities[id].mask & mask) != 0 {
        let i = locate(w, id, kind);
        w.cells[i].value = value;
        w.cells[i].changed = w.revision;
        return;
    }
    let cell = Cell { kind: kind, value: value, next: w.entities[id].first, changed: w.revision };
    var slot = w.free;
    if slot < 0 {
        slot = w.cells.len;
        w.cells.push(cell);
    } else {
        w.free = w.cells[slot].next;
        w.cells[slot] = cell;
    }
    w.entities[id].first = slot;
    w.entities[id].mask |= mask;
    w.entities[id].sig = sig_or(w.entities[id].sig, sig_bit(kind));
}

fn has(w: const World&, id: i64, kind: i64) -> bool {
    return live(w, id) && (w.entities[id].mask & bit(kind)) != 0;
}

fn get(w: const World&, id: i64, kind: i64) -> Value {
    assert(has(w, id, kind));
    return w.cells[locate(w, id, kind)].value;
}

fn changed(w: const World&, id: i64, kind: i64, since: i64) -> bool {
    return has(w, id, kind) && w.cells[locate(w, id, kind)].changed > since;
}

// Pass the last result as cursor. Zero starts and ends a scan.
fn query(w: const World&, cursor: i64, required: i64, excluded: i64 = 0) -> i64 {
    var id = cursor + 1;
    while id < w.entities.len {
        let e = w.entities[id];
        if e.alive && (e.mask & required) == required && (e.mask & excluded) == 0 {
            return id;
        }
        id += 1;
    }
    return 0;
}

fn emit(w: World&, topic: i64, id: i64, data: Value) {
    w.messages.push(Message { topic: topic, entity: id, data: data });
}

fn defer_put(w: World&, id: i64, kind: i64, data: Value) {
    w.pending.push(Command { entity: id, kind: kind, data: data, .. });
}

fn remove(w: World&, id: i64, kind: i64) {
    assert(kind >= 0 && kind < WIDTH);
    w.pending.push(Command { entity: id, kind: kind, remove: true, .. });
}

fn despawn(w: World&, id: i64) {
    assert(id > 0);
    w.pending.push(Command { entity: id, kind: -1, remove: true, .. });
}

fn flush(w: World&) {
    for i in w.pending.len {
        let c = w.pending[i];
        if !live(w, c.entity) { continue; }
        if c.kind == -1 {
            while w.entities[c.entity].first >= 0 {
                let kind = w.cells[w.entities[c.entity].first].kind;
                erase(w, c.entity, kind);
            }
            w.entities[c.entity].alive = false;
        } else if c.remove {
            erase(w, c.entity, c.kind);
        } else {
            put(w, c.entity, c.kind, c.data.x, c.data.y);
        }
    }
    w.pending.clear();
}

// A column binds one component key to a game-defined copyable type.
// Keep one column per (world, key) and reserve its key for this API.
struct Column<T> {
    kind:  i64,
    items: T[>..] = [],
}

fn insert<T>(w: World&, column: Column<T>&, id: i64, value: T) {
    assert(live(w, id));
    if has(w, id, column.kind) {
        let slot = get(w, id, column.kind).x;
        column.items[slot] = value;
    } else {
        put(w, id, column.kind, column.items.len);
        column.items.push(value);
    }
}

fn read_component<T>(w: const World&, column: const Column<T>&, id: i64) -> T {
    return column.items[get(w, id, column.kind).x];
}

// Bounds-checked O(1) sparse-set index resolution (native K formal verification target).
fn sparse_lookup_index(id: i64, sparse_len: i64, dense_slot: i64, dense_len: i64) -> i64
    requires sparse_len >= 0 && dense_len >= 0
    ensures result == -1 || (result >= 0 && result < dense_len)
{
    if id < 0 || id >= sparse_len { return -1; }
    if dense_slot < 0 || dense_slot >= dense_len { return -1; }
    return dense_slot;
}

// O(1) dense SoA component storage supporting all 128 component keys (0..127).
root struct SparseSet<T> {
    kind:     i64      = 0,
    sparse:   i64[>..] = [], // entity id -> dense index (-1 if absent)
    dense_id: i64[>..] = [], // dense index -> entity id
    values:   T[>..]   = [], // contiguous SoA component payload
    changed:  i64[>..] = [], // revision at last write
}

fn sparse_reset<T>(s: SparseSet<T>&) {
    s.sparse.clear();
    s.dense_id.clear();
    s.values.clear();
    s.changed.clear();
}

fn sparse_index<T>(s: const SparseSet<T>&, id: i64) -> i64 {
    if id < 0 || id >= s.sparse.len { return -1; }
    return sparse_lookup_index(id, s.sparse.len, s.sparse[id], s.values.len);
}

fn sparse_has<T>(w: const World&, s: const SparseSet<T>&, id: i64) -> bool {
    if !live(w, id) { return false; }
    return sparse_index(s, id) >= 0;
}

fn sparse_insert<T>(w: World&, s: SparseSet<T>&, id: i64, value: T) {
    assert(live(w, id) && s.kind >= 0 && s.kind < MAX_SIG_KINDS);
    while s.sparse.len <= id { s.sparse.push(-1); }
    w.revision += 1;
    let existing = sparse_index(s, id);
    if existing >= 0 {
        s.values[existing] = value;
        s.changed[existing] = w.revision;
        return;
    }
    let idx = s.values.len;
    s.sparse[id] = idx;
    s.dense_id.push(id);
    s.values.push(value);
    s.changed.push(w.revision);
    w.entities[id].sig = sig_or(w.entities[id].sig, sig_bit(s.kind));
}

fn sparse_remove<T>(w: World&, s: SparseSet<T>&, id: i64) -> bool {
    let idx = sparse_index(s, id);
    if idx < 0 { return false; }
    let last = s.values.len - 1;
    if idx != last {
        let moved_id = s.dense_id[last];
        s.dense_id[idx] = moved_id;
        s.values[idx] = s.values[last];
        s.changed[idx] = s.changed[last];
        s.sparse[moved_id] = idx;
    }
    s.sparse[id] = -1;
    let _ = s.dense_id.pop();
    let _ = s.values.pop();
    let _ = s.changed.pop();
    if id >= 0 && id < w.entities.len {
        w.entities[id].sig = sig_clear(w.entities[id].sig, s.kind);
    }
    w.revision += 1;
    return true;
}

fn sparse_get<T>(s: const SparseSet<T>&, id: i64) -> T {
    let idx = sparse_index(s, id);
    assert(idx >= 0);
    return s.values[idx];
}

fn sparse_changed<T>(s: const SparseSet<T>&, id: i64, since: i64) -> bool {
    let idx = sparse_index(s, id);
    return idx >= 0 && s.changed[idx] > since;
}

// Revision-cached 128-bit signature query for O(matched) hot-loop iteration.
struct QueryCache {
    required:      Sig128   = Sig128 { .. },
    excluded:      Sig128   = Sig128 { .. },
    last_revision: i64      = -1,
    entities:      i64[>..] = [],
}

fn query_cached(w: const World&, q: QueryCache&) -> i64 {
    if q.last_revision == w.revision { return q.entities.len; }
    q.entities.clear();
    for id in 1..w.entities.len {
        let e = w.entities[id];
        if e.alive && sig_matches(e.sig, q.required, q.excluded) {
            q.entities.push(id);
        }
    }
    q.last_revision = w.revision;
    return q.entities.len;
}
