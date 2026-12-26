// Pure-K Binary UDP Packet Codec & Client-Side Prediction / Server Reconciliation (KRun-safe).
// Fixed 24-byte little-endian binary header with 20-bit ACK mask field, strictly bounds-
// and overflow-checked for arbitrary untrusted datagrams (verified by CBMC Rule R6 & TLA+).
namespace net_udp;

import std;
import vec;
import math;

let MAGIC:          u32 = 1264077875; // "KXU3"
let PROTO_VER:      u32 = 1;
let HEADER_BYTES:   i64 = 24;
let MAX_PACKET:     i64 = 1200;
let MAX_PENDING:    i64 = 64;

let PKT_INPUT:      u32 = 1;
let PKT_SNAPSHOT:   u32 = 2;
let PKT_EVENT:      u32 = 3;
let PKT_ACK_ONLY:   u32 = 4;

struct Header {
    magic:    u32 = 0,
    version:  u32 = 0,
    kind:     u32 = 0,
    epoch:    u32 = 0,
    seq:      u32 = 0,
    ack:      u32 = 0,
    ack_bits: u32 = 0,
    payload:  u32 = 0,
}

struct InputCmd {
    seq:      u32 = 0,
    tick:     u32 = 0,
    move_x:   i32 = 0, // fixed-point mm/s [-20000, 20000]
    move_z:   i32 = 0,
    buttons:  u32 = 0, // bit0=fire, bit1=jump, bit2=detonate
}

struct EntityState {
    tick:     u32 = 0,
    ack_seq:  u32 = 0,
    epoch:    u32 = 1,
    pos_x_mm: i64 = 0,
    pos_z_mm: i64 = 0,
    vel_x_mm: i64 = 0,
    vel_z_mm: i64 = 0,
    digest:   u64 = 0,
}

root struct Predictor {
    state:         EntityState     = EntityState { .. },
    pending:       InputCmd[>..]   = [],
    next_seq:      u32             = 1,
    last_ack:      u32             = 0,
    ack_bits:      u32             = 0,
    reconciles:    i64             = 0,
    replayed_cmds: i64             = 0,
}

fn push_u32_le(out: u8[>..]&, v: u32) {
    out.push((v & 255) as u8);
    out.push(((v >> 8) & 255) as u8);
    out.push(((v >> 16) & 255) as u8);
    out.push(((v >> 24) & 255) as u8);
}

fn push_u64_le(out: u8[>..]&, v: u64) {
    push_u32_le(out, (v & 4294967295) as u32);
    push_u32_le(out, ((v >> 32) & 4294967295) as u32);
}

fn read_u32_le(buf: const u8[:], off: i64) -> u32 {
    let b0 = buf[off] as u32;
    let b1 = (buf[off + 1] as u32) << 8;
    let b2 = (buf[off + 2] as u32) << 16;
    let b3 = (buf[off + 3] as u32) << 24;
    return b0 | b1 | b2 | b3;
}

fn read_u64_le(buf: const u8[:], off: i64) -> u64 {
    let lo = read_u32_le(buf, off) as u64;
    let hi = read_u32_le(buf, off + 4) as u64;
    return lo | (hi << 32);
}

fn encode_header(h: Header, out: u8[>..]&) {
    // 24 bytes: magic(4) | ver<<16|kind(4) | epoch(4) | seq(4) | ack(4) | (ack_bits<<12|payload)(4)
    push_u32_le(out, MAGIC);
    push_u32_le(out, ((h.version & 65535) << 16) | (h.kind & 65535));
    push_u32_le(out, h.epoch);
    push_u32_le(out, h.seq);
    push_u32_le(out, h.ack);
    push_u32_le(out, ((h.ack_bits & 1048575) << 12) | (h.payload & 4095));
}

// Formal packet-length guard (native K compiler + SMT verified).
fn checked_packet_len(len: i64) -> i64
    ensures result == -1 || (result >= HEADER_BYTES && result <= MAX_PACKET)
{
    if len < HEADER_BYTES || len > MAX_PACKET { return -1; }
    return len;
}

// Formal payload-length calculation (native K SMT target).
fn expected_payload_len(packet_len: i64) -> i64
    requires packet_len >= HEADER_BYTES && packet_len <= MAX_PACKET
    ensures result == packet_len - HEADER_BYTES && result >= 0 && result <= MAX_PACKET - HEADER_BYTES
{
    return packet_len - HEADER_BYTES;
}

// Formal fixed-point velocity axis clamp (native K SMT target).
fn clamp_move_axis(v: i64) -> i64
    ensures result >= -20000 && result <= 20000
{
    if v < -20000 { return -20000; }
    if v > 20000 { return 20000; }
    return v;
}

// Strictly bounds- and domain-checked binary UDP header decoder (CBMC Rule R6 target).
// Returns (Header, true) iff buf is a valid KX UDP packet of length [24, 1200] whose
// magic, version, kind (1..4), epoch (>0), seq (>0), and exact payload length match.
fn decode_header(buf: const u8[:]) -> Header, bool {
    var h = Header { .. };
    let plen = checked_packet_len(buf.len);
    if plen < 0 {
        return h, false;
    }
    let magic = read_u32_le(buf, 0);
    if magic != MAGIC { return h, false; }
    let vk = read_u32_le(buf, 4);
    let ver = (vk >> 16) & 65535;
    let kind = vk & 65535;
    if ver != PROTO_VER || kind < PKT_INPUT || kind > PKT_ACK_ONLY {
        return h, false;
    }
    let epoch = read_u32_le(buf, 8);
    let seq = read_u32_le(buf, 12);
    let ack = read_u32_le(buf, 16);
    let ap = read_u32_le(buf, 20);
    let ack_bits = (ap >> 12) & 1048575;
    let payload = ap & 4095;
    if epoch == 0 || seq == 0 { return h, false; }
    if payload != expected_payload_len(plen) { return h, false; }
    h = Header {
        magic: magic, version: ver, kind: kind, epoch: epoch,
        seq: seq, ack: ack, ack_bits: ack_bits, payload: payload,
    };
    return h, true;
}

fn encode_input(epoch: u32, ack: u32, ack_bits: u32, cmd: InputCmd, out: u8[>..]&) {
    out.clear();
    encode_header(Header {
        magic: MAGIC, version: PROTO_VER, kind: PKT_INPUT,
        epoch: epoch, seq: cmd.seq, ack: ack, ack_bits: ack_bits, payload: 16,
    }, out);
    push_u32_le(out, cmd.tick);
    push_u32_le(out, cmd.move_x as! u32);
    push_u32_le(out, cmd.move_z as! u32);
    push_u32_le(out, cmd.buttons);
}

fn decode_input(buf: const u8[:], hdr: Header&, cmd: InputCmd&) -> bool {
    let h, ok = decode_header(buf);
    if !ok || h.kind != PKT_INPUT || h.payload != 16 { return false; }
    hdr = h;
    let raw_mx = read_u32_le(buf, 28) as! i32;
    let raw_mz = read_u32_le(buf, 32) as! i32;
    cmd = InputCmd {
        seq: h.seq,
        tick: read_u32_le(buf, 24),
        move_x: clamp(raw_mx, -20000, 20000),
        move_z: clamp(raw_mz, -20000, 20000),
        buttons: read_u32_le(buf, 36),
    };
    return true;
}

fn encode_snapshot(seq: u32, ack: u32, ack_bits: u32, st: EntityState, out: u8[>..]&) {
    out.clear();
    encode_header(Header {
        magic: MAGIC, version: PROTO_VER, kind: PKT_SNAPSHOT,
        epoch: st.epoch, seq: seq, ack: ack, ack_bits: ack_bits, payload: 32,
    }, out);
    push_u32_le(out, st.tick);
    push_u32_le(out, st.ack_seq);
    push_u32_le(out, st.pos_x_mm as! u32);
    push_u32_le(out, st.pos_z_mm as! u32);
    push_u32_le(out, st.vel_x_mm as! u32);
    push_u32_le(out, st.vel_z_mm as! u32);
    push_u64_le(out, st.digest);
}

fn decode_snapshot(buf: const u8[:], hdr: Header&, st: EntityState&) -> bool {
    let h, ok = decode_header(buf);
    if !ok || h.kind != PKT_SNAPSHOT || h.payload != 32 { return false; }
    hdr = h;
    st = EntityState {
        tick: read_u32_le(buf, 24),
        ack_seq: read_u32_le(buf, 28),
        epoch: h.epoch,
        pos_x_mm: read_u32_le(buf, 32) as! i32,
        pos_z_mm: read_u32_le(buf, 36) as! i32,
        vel_x_mm: read_u32_le(buf, 40) as! i32,
        vel_z_mm: read_u32_le(buf, 44) as! i32,
        digest: read_u64_le(buf, 48),
    };
    return true;
}

// Deterministic fixed-step kinematics shared identically by client prediction & server authority.
fn step_entity(st: EntityState&, cmd: InputCmd) {
    let mx = clamp_move_axis(cmd.move_x);
    let mz = clamp_move_axis(cmd.move_z);
    // 60 Hz step (16 ms) with deterministic integer fixed-point damping & bounds
    st.vel_x_mm = (st.vel_x_mm * 7 + mx * 3) / 10;
    st.vel_z_mm = (st.vel_z_mm * 7 + mz * 3) / 10;
    st.pos_x_mm = clamp(st.pos_x_mm + (st.vel_x_mm * 16) / 1000, -1000000, 1000000);
    st.pos_z_mm = clamp(st.pos_z_mm + (st.vel_z_mm * 16) / 1000, -1000000, 1000000);
    st.tick += 1;
    // Update running FNV-1a state digest
    var h: u64 = if st.digest == 0 { 14695981039346656037 } else { st.digest };
    h = (h ^ (st.pos_x_mm as! u64)) * 1099511628211;
    h = (h ^ (st.pos_z_mm as! u64)) * 1099511628211;
    h = (h ^ cmd.buttons) * 1099511628211;
    st.digest = h;
}

// Wire sequences start at one. Zero denotes local exhaustion until the next
// epoch, never a packet sequence. Clients must skip sending an empty result.
fn successor(seq: u32) -> u32
    ensures (seq == 4294967295 && result == 0) || (seq < 4294967295 && result == seq + 1)
{
    if seq == 4294967295 { return 0; }
    return seq + 1;
}

// Client-side prediction: record input in bounded ring buffer and step local state immediately.
fn predict_input(p: Predictor&, move_x: i32, move_z: i32, buttons: u32) -> InputCmd {
    if p.next_seq == 0 { return InputCmd { .. }; }
    let cmd = InputCmd {
        seq: p.next_seq,
        tick: p.state.tick + 1,
        move_x: clamp(move_x, -20000, 20000),
        move_z: clamp(move_z, -20000, 20000),
        buttons: buttons,
    };
    p.next_seq = successor(p.next_seq);
    if p.pending.len >= MAX_PENDING {
        for i in 1..p.pending.len { p.pending[i - 1] = p.pending[i]; }
        p.pending.resize(p.pending.len - 1, InputCmd { .. });
    }
    p.pending.push(cmd);
    step_entity(p.state, cmd);
    return cmd;
}

// Server reconciliation: adopt authoritative state, drop acked inputs (seq <= auth.ack_seq),
// and deterministically replay remaining unacked pending inputs for zero-rubberband convergence!
fn reconcile(p: Predictor&, auth: EntityState) -> bool {
    if auth.epoch < p.state.epoch { return false; }
    if auth.epoch > p.state.epoch {
        // Epoch reset discards stale pending inputs cleanly.
        p.state = auth;
        p.pending.clear();
        p.next_seq = successor(auth.ack_seq);
        p.ack_bits = 0;
        p.last_ack = auth.ack_seq;
        p.reconciles += 1;
        return true;
    }
    if auth.ack_seq < p.last_ack { return false; } // Ignore out-of-order older snapshot
    p.last_ack = auth.ack_seq;
    p.state = auth;

    // Compact unacknowledged inputs (seq > auth.ack_seq) and replay deterministically.
    var keep: i64 = 0;
    for i in p.pending.len {
        if p.pending[i].seq > auth.ack_seq {
            if keep != i { p.pending[keep] = p.pending[i]; }
            keep += 1;
        }
    }
    p.pending.resize(keep, InputCmd { .. });
    for i in p.pending.len {
        step_entity(p.state, p.pending[i]);
        p.replayed_cmds += 1;
    }
    p.reconciles += 1;
    return true;
}
