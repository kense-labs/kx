// Pure-K, KRun-safe Godot-Aligned Typed Signal Bus.
// Features anti-ABA generational ConnId, immediate/deferred/one-shot connections,
// disconnect-during-emit safety, and hard anti-reentrancy depth bounds.
namespace signal_bus;

import std;
import vec;

let MAX_CONNS:      i64 = 256;
let MAX_DEFERRED:   i64 = 128;
let MAX_DELIVERIES: i64 = 128;
let MAX_EMIT_DEPTH: i64 = 8;

let CONNECT_IMMEDIATE: u32 = 0;
let CONNECT_DEFERRED:  u32 = 1 << 0;
let CONNECT_ONE_SHOT:  u32 = 1 << 1;

// Built-in engine lifecycle signal IDs (0..15 reserved; >=16 user-defined)
let SIG_NODE_ENTERED: i32 = 1;
let SIG_NODE_READY:   i32 = 2;
let SIG_NODE_EXITED:  i32 = 3;
let SIG_GROUP_CALL:   i32 = 4;
let SIG_TRIGGER_ENTER: i32 = 5;
let SIG_TRIGGER_EXIT:  i32 = 6;

// Bounded reentrancy depth guard (native K formal verification target).
fn can_emit_depth(depth: i64) -> bool
    ensures result == (depth >= 0 && depth < 8)
{
    return depth >= 0 && depth < 8;
}

// Anti-ABA generational connection handle validator (native K formal verification target).
fn valid_conn_rid(slot: i64, gen: u32, count: i64, alive: bool, slot_gen: u32) -> bool
    requires count >= 0 && count <= 256
    ensures result == (slot >= 0 && slot < count && alive && slot_gen == gen)
{
    return slot >= 0 && slot < count && alive && slot_gen == gen;
}

// Deferred queue slot validator (native K formal verification target).
fn valid_deferred_slot(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 128
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

struct ConnId {
    slot: i32 = -1,
    gen:  u32 = 0,
}

struct SignalPayload {
    sender_id: i64    = -1,
    int_arg:   i64    = 0,
    float_arg: f32    = 0.0,
    vec_arg:   float3 = float3 { 0.0, 0.0, 0.0 },
}

struct Connection {
    alive:       bool = false,
    gen:         u32  = 1,
    signal_id:   i32  = 0,
    receiver_id: i64  = -1,
    handler_id:  i32  = 0,
    flags:       u32  = CONNECT_IMMEDIATE,
    fired_count: i64  = 0,
}

struct QueuedSignal {
    signal_id: i32           = 0,
    conn_slot: i32           = -1,
    conn_gen:  u32           = 0,
    payload:   SignalPayload = SignalPayload { .. },
}

struct Delivery {
    signal_id:   i32           = 0,
    receiver_id: i64           = -1,
    handler_id:  i32           = 0,
    payload:     SignalPayload = SignalPayload { .. },
}

root struct Bus {
    conns:               Connection[>..] = [],
    deferred:            QueuedSignal[128] = [QueuedSignal { .. }; 128],
    def_count:           i64 = 0,
    deliveries:          Delivery[128] = [Delivery { .. }; 128],
    deliv_count:         i64 = 0,
    emit_depth:          i64 = 0,
    total_emitted:       i64 = 0,
    total_dropped_depth: i64 = 0,
}

fn is_connected(b: const Bus&, cid: ConnId) -> bool {
    if cid.slot < 0 || cid.slot >= b.conns.len { return false; }
    let c = b.conns[cid.slot];
    return valid_conn_rid(cid.slot, cid.gen, b.conns.len, c.alive, c.gen);
}

fn connect(b: Bus&, signal_id: i32, receiver_id: i64, handler_id: i32, flags: u32 = CONNECT_IMMEDIATE) -> ConnId {
    for i in b.conns.len {
        if !b.conns[i].alive {
            let ng = b.conns[i].gen + 1;
            b.conns[i] = Connection {
                alive: true, gen: ng, signal_id: signal_id,
                receiver_id: receiver_id, handler_id: handler_id, flags: flags, fired_count: 0,
            };
            return ConnId { slot: i as i32, gen: ng };
        }
    }
    if b.conns.len >= MAX_CONNS { return ConnId { .. }; }
    let idx = b.conns.len;
    b.conns.push(Connection {
        alive: true, gen: 1, signal_id: signal_id,
        receiver_id: receiver_id, handler_id: handler_id, flags: flags, fired_count: 0,
    });
    return ConnId { slot: idx as i32, gen: 1 };
}

fn disconnect(b: Bus&, cid: ConnId) -> bool {
    if !is_connected(b, cid) { return false; }
    b.conns[cid.slot].alive = false;
    return true;
}

fn disconnect_receiver(b: Bus&, receiver_id: i64) -> i64 {
    var removed: i64 = 0;
    for i in b.conns.len {
        if b.conns[i].alive && b.conns[i].receiver_id == receiver_id {
            b.conns[i].alive = false;
            removed += 1;
        }
    }
    return removed;
}

fn clear_deliveries(b: Bus&) { b.deliv_count = 0; }

fn deliver_slot(b: Bus&, slot: i64, payload: SignalPayload) -> bool {
    if slot < 0 || slot >= b.conns.len || !b.conns[slot].alive { return false; }
    let c = b.conns[slot];
    // Disable ONE_SHOT atomically BEFORE recording delivery to prevent reentrant double-fire!
    if (c.flags & CONNECT_ONE_SHOT) != 0 {
        b.conns[slot].alive = false;
    }
    b.conns[slot].fired_count += 1;
    if b.deliv_count < MAX_DELIVERIES {
        b.deliveries[b.deliv_count] = Delivery {
            signal_id: c.signal_id, receiver_id: c.receiver_id,
            handler_id: c.handler_id, payload: payload,
        };
        b.deliv_count += 1;
    }
    return true;
}

fn emit(b: Bus&, signal_id: i32, payload: SignalPayload) -> i64 {
    if !can_emit_depth(b.emit_depth) {
        b.total_dropped_depth += 1;
        return 0;
    }
    b.emit_depth += 1;
    b.total_emitted += 1;
    var count: i64 = 0;
    let snap_len = b.conns.len;
    for i in snap_len {
        let c = b.conns[i];
        if !c.alive || c.signal_id != signal_id { continue; }
        if (c.flags & CONNECT_DEFERRED) != 0 {
            if b.def_count < MAX_DEFERRED {
                b.deferred[b.def_count] = QueuedSignal {
                    signal_id: signal_id, conn_slot: i as i32, conn_gen: c.gen, payload: payload,
                };
                b.def_count += 1;
                count += 1;
            }
        } else {
            if deliver_slot(b, i, payload) { count += 1; }
        }
    }
    b.emit_depth -= 1;
    return count;
}

fn flush_deferred(b: Bus&) -> i64 {
    if !can_emit_depth(b.emit_depth) || b.def_count == 0 { return 0; }
    var batch: QueuedSignal[128] = [QueuedSignal { .. }; 128];
    let n = if b.def_count < MAX_DEFERRED { b.def_count } else { MAX_DEFERRED };
    for i in n { batch[i] = b.deferred[i]; }
    b.def_count = 0;

    b.emit_depth += 1;
    var delivered: i64 = 0;
    for i in n {
        let q = batch[i];
        if is_connected(b, ConnId { slot: q.conn_slot, gen: q.conn_gen }) {
            if deliver_slot(b, q.conn_slot, q.payload) { delivered += 1; }
        }
    }
    b.emit_depth -= 1;
    return delivered;
}
