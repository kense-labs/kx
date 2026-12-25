// Pure-K, KRun-safe Deterministic Lockstep Networking & Desync Detection Engine.
// Complements `net_udp.k` (FPS client-prediction) for high-entity-count multiplayer simulations:
// transmits only compact player/AI command turns + periodic 64-bit state hashes.
namespace net_lockstep;

import std;

let MAX_PEERS:       i64 = 8;
let TURN_WINDOW:     i64 = 64;
let MAX_CMDS_PER_IN: i64 = 8;

// Bounds-checked lockstep turn ring slot (native K prover target).
fn turn_ring_slot(turn: i64) -> i64
    requires turn >= 0
    ensures result >= 0 && result < 64
{
    return turn % 64;
}

// Bounds-checked peer slot validator (native K prover target).
fn valid_peer(peer_id: i64, peer_count: i64) -> bool
    requires peer_count > 0 && peer_count <= 8
    ensures result == (peer_id >= 0 && peer_id < peer_count)
{
    return peer_id >= 0 && peer_id < peer_count;
}

struct TurnCmd {
    peer_id: i32 = 0,
    kind:    i32 = 0,
    arg0:    i64 = 0,
    arg1:    i64 = 0,
    arg2:    i64 = 0,
}

struct TurnSlot {
    turn:           i64        = -1,
    received_mask:  u32        = 0,  // bitmask of peers whose turn input arrived
    hash_mask:      u32        = 0,  // bitmask of peers whose state_hash arrived
    peer_hashes:    u64[8]     = [0; 8],
    cmds:           TurnCmd[8] = [TurnCmd { .. }; 8],
    cmd_count:      i32        = 0,
}

root struct Session {
    peer_count:      i64          = 2,
    input_delay:     i64          = 2, // schedule local inputs at exec_turn + input_delay
    exec_turn:       i64          = 0,
    active_mask:     u32          = 3,
    slots:           TurnSlot[64] = [TurnSlot { .. }; 64],
    desync_detected: bool         = false,
    desync_turn:     i64          = -1,
}

fn init(s: Session&, peer_count: i64, input_delay: i64 = 2) -> bool {
    if peer_count <= 0 || peer_count > MAX_PEERS || input_delay < 0 || input_delay >= 16 {
        return false;
    }
    s.peer_count = peer_count;
    s.input_delay = input_delay;
    s.exec_turn = 0;
    s.active_mask = ((1 as u32) << (peer_count as u32)) - 1;
    s.desync_detected = false;
    s.desync_turn = -1;
    for i in TURN_WINDOW { s.slots[i] = TurnSlot { .. }; }
    return true;
}

fn submit_peer_turn(s: Session&, peer_id: i64, turn: i64, cmd: TurnCmd, has_cmd: bool) -> bool {
    if !valid_peer(peer_id, s.peer_count) || turn < s.exec_turn || turn >= s.exec_turn + TURN_WINDOW {
        return false;
    }
    let idx = turn_ring_slot(turn);
    if s.slots[idx].turn != turn {
        s.slots[idx] = TurnSlot { turn: turn, .. };
    }
    let pbit = (1 as u32) << (peer_id as u32);
    if (s.slots[idx].received_mask & pbit) != 0 { return true; } // idempotent duplicate
    s.slots[idx].received_mask |= pbit;
    if has_cmd && s.slots[idx].cmd_count < MAX_CMDS_PER_IN {
        var c = cmd;
        c.peer_id = peer_id as i32;
        s.slots[idx].cmds[s.slots[idx].cmd_count] = c;
        s.slots[idx].cmd_count += 1;
    }
    return true;
}

fn can_advance(s: const Session&) -> bool {
    if s.desync_detected { return false; }
    let idx = turn_ring_slot(s.exec_turn);
    let sl = s.slots[idx];
    return sl.turn == s.exec_turn && (sl.received_mask & s.active_mask) == s.active_mask;
}

// Consume current turn commands in deterministic peer_id order and advance exec_turn by 1.
fn pop_ready_turn(s: Session&, out_cmds: TurnCmd[>..]&) -> bool {
    out_cmds.clear();
    if !can_advance(s) { return false; }
    let idx = turn_ring_slot(s.exec_turn);
    let sl = s.slots[idx];
    for i in sl.cmd_count { out_cmds.push(sl.cmds[i]); }
    // Deterministic sort by peer_id ascending so all peers apply commands in identical order.
    for i in 1..out_cmds.len {
        let key = out_cmds[i];
        var j = i - 1;
        while j >= 0 && out_cmds[j].peer_id > key.peer_id {
            out_cmds[j + 1] = out_cmds[j];
            j -= 1;
        }
        out_cmds[j + 1] = key;
    }
    s.exec_turn += 1;
    return true;
}

// Record a peer's state hash for a completed turn and immediately flag any cross-peer divergence!
fn report_state_hash(s: Session&, peer_id: i64, turn: i64, state_hash: u64) -> bool {
    if !valid_peer(peer_id, s.peer_count) || turn < 0 { return false; }
    let idx = turn_ring_slot(turn);
    if s.slots[idx].turn != turn { return false; }
    let pbit = (1 as u32) << (peer_id as u32);
    s.slots[idx].peer_hashes[peer_id] = state_hash;
    s.slots[idx].hash_mask |= pbit;
    for p in s.peer_count {
        let obit = (1 as u32) << (p as u32);
        if (s.slots[idx].hash_mask & obit) != 0 && s.slots[idx].peer_hashes[p] != state_hash {
            s.desync_detected = true;
            if s.desync_turn < 0 || turn < s.desync_turn { s.desync_turn = turn; }
        }
    }
    return !s.desync_detected;
}
