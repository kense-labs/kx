// Deterministic runtime object registry for the KX core runtime.
//
// The registry is deliberately independent from SceneTree and ECS storage. It
// owns stable object identity, generation checks, and destruction bookkeeping
// so gameplay, replication, save/restore, and resource references can share a
// single anti-ABA handle contract.
namespace runtime_object;

let MAX_OBJECT_TYPES: i64 = 4096;
let MAX_OBJECT_SLOTS: i64 = 1000000;
let MAX_OBJECT_GENERATION: u32 = 0xFFFFFFFF;

struct ObjectId {
    slot:       i32 = -1,
    generation: u32 = 0,
    type_id:    i32 = -1,
}

struct ObjectSlot {
    alive:      bool = false,
    generation: u32 = 0,
    type_id:    i32 = -1,
    flags:      i32 = 0,
}

struct Registry {
    live_count:   i64 = 0,
    created_count:i64 = 0,
    destroyed_count:i64 = 0,
    slots:        ObjectSlot[>..] = [],
}

let INVALID_OBJECT: ObjectId = ObjectId { slot: -1, generation: 0, type_id: -1 };

fn valid_type_id(type_id: i64) -> bool
    ensures result == (type_id >= 0 && type_id < MAX_OBJECT_TYPES)
{
    return type_id >= 0 && type_id < MAX_OBJECT_TYPES;
}

fn valid_slot(slot: i64, pool_len: i64) -> bool
    requires pool_len >= 0 && pool_len <= MAX_OBJECT_SLOTS
    ensures result == (slot >= 0 && slot < pool_len)
{
    return slot >= 0 && slot < pool_len;
}

fn valid_live_count(live_count: i64, slot_len: i64) -> bool
    requires slot_len >= 0 && slot_len <= MAX_OBJECT_SLOTS
    ensures result == (live_count >= 0 && live_count <= slot_len)
{
    return live_count >= 0 && live_count <= slot_len;
}

fn next_generation(previous: u32) -> u32
    requires previous < MAX_OBJECT_GENERATION
    ensures result == previous + 1 && result > 0
{
    return previous + 1;
}

fn validate_id(reg: const Registry&, id: ObjectId) -> bool {
    if id.slot < 0 || id.slot >= reg.slots.len || id.generation == 0 { return false; }
    let slot = reg.slots[id.slot];
    return slot.alive && slot.generation == id.generation && slot.type_id == id.type_id;
}

fn reset(reg: Registry&) {
    reg.slots.clear();
    reg.live_count = 0;
    reg.created_count = 0;
    reg.destroyed_count = 0;
}

fn create(reg: Registry&, type_id: i32, flags: i32 = 0) -> ObjectId {
    if !valid_type_id(type_id) { return INVALID_OBJECT; }

    var slot: i64 = -1;
    for i in reg.slots.len {
        if !reg.slots[i].alive && reg.slots[i].generation < MAX_OBJECT_GENERATION {
            slot = i;
            break;
        }
    }
    if slot < 0 {
        if reg.slots.len >= MAX_OBJECT_SLOTS { return INVALID_OBJECT; }
        slot = reg.slots.len;
        reg.slots.push(ObjectSlot { .. });
    }

    if reg.slots[slot].generation >= MAX_OBJECT_GENERATION { return INVALID_OBJECT; }
    let generation = next_generation(reg.slots[slot].generation);
    reg.slots[slot] = ObjectSlot {
        alive: true,
        generation: generation,
        type_id: type_id,
        flags: flags,
    };
    reg.live_count += 1;
    reg.created_count += 1;
    return ObjectId { slot: slot as i32, generation: generation, type_id: type_id };
}

fn destroy(reg: Registry&, id: ObjectId) -> bool {
    if !validate_id(reg, id) { return false; }
    reg.slots[id.slot].alive = false;
    reg.slots[id.slot].type_id = -1;
    reg.slots[id.slot].flags = 0;
    if reg.live_count > 0 { reg.live_count -= 1; }
    reg.destroyed_count += 1;
    return true;
}

fn set_flags(reg: Registry&, id: ObjectId, flags: i32) -> bool {
    if !validate_id(reg, id) { return false; }
    reg.slots[id.slot].flags = flags;
    return true;
}

fn flags(reg: const Registry&, id: ObjectId) -> i32 {
    if !validate_id(reg, id) { return 0; }
    return reg.slots[id.slot].flags;
}

fn live_count(reg: const Registry&) -> i64 {
    return reg.live_count;
}

fn is_clean(reg: const Registry&) -> bool {
    return reg.live_count == 0 && audit(reg);
}

// Cross-check the bookkeeping before a snapshot, world handoff, or shutdown.
// This is intentionally linear and bounded by the registry capacity. Runtime
// hot paths use validate_id directly and do not pay this audit cost.
fn audit(reg: const Registry&) -> bool {
    if !valid_live_count(reg.live_count, reg.slots.len) { return false; }
    var counted_live: i64 = 0;
    for i in reg.slots.len {
        let slot = reg.slots[i];
        if slot.alive {
            if !valid_type_id(slot.type_id) || slot.generation == 0 { return false; }
            counted_live += 1;
        }
    }
    if counted_live != reg.live_count { return false; }
    return counted_live == reg.live_count;
}

// --- World Hot-Unload (Generation-Preserving Anti-ABA Invalidation) ---

fn can_hot_unload_count(live_cnt: i64, slot_len: i64) -> bool
    requires slot_len >= 0 && slot_len <= MAX_OBJECT_SLOTS
    ensures result == (live_cnt >= 0 && live_cnt <= slot_len)
{
    return live_cnt >= 0 && live_cnt <= slot_len;
}

// Destroy every live object while preserving slot generation counters so stale
// handles held across a world hot-unload are strictly rejected on reuse.
fn hot_unload_world(reg: Registry&) -> i64 {
    if !can_hot_unload_count(reg.live_count, reg.slots.len) { return 0; }
    var unloaded: i64 = 0;
    for i in reg.slots.len {
        if reg.slots[i].alive {
            reg.slots[i].alive = false;
            reg.slots[i].type_id = -1;
            reg.slots[i].flags = 0;
            unloaded += 1;
        }
    }
    reg.live_count = 0;
    reg.destroyed_count += unloaded;
    return unloaded;
}

fn validate_id_typed(reg: const Registry&, id: ObjectId, expected_type: i32) -> bool {
    id.type_id == expected_type && validate_id(reg, id)
}
