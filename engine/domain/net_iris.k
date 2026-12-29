// Pure-K UE5 Iris-Class Reflection-Driven Bit-Packed Delta Property Replication (KRun-safe).
// Tracks per-object dirty field bitmasks per connection and packs only mutated fields via `net_bitstream`
// (quantized positions, 47-bit smallest-three quaternions, health/tags) with Ack baseline recovery!
namespace net_iris;

import std;
import vec;
import math;
import engine.domain.net_bitstream;
import engine.domain.net_iris_link;

let MAX_REP_OBJS:  i64 = 256;
let MAX_CONNS:     i64 = 64;
let REPLICATION_SCHEMA_VERSION: u32 = 1;
let REPLICATION_HEADER_BITS: i64 = 72; // schema:8, sequence:32, baseline:32
let REPLICATION_PROTOCOL_MIN_VERSION: u32 = 1;
let REPLICATION_PROTOCOL_MAX_VERSION: u32 = 1;
let REPLICATION_SCHEMA_DIGEST: u32 = 0x49525331; // "IRS1"

let FIELD_POS:     u32 = 1;  // bit 0
let FIELD_ROT:     u32 = 2;  // bit 1
let FIELD_HEALTH:  u32 = 4;  // bit 2
let FIELD_TAGS:    u32 = 8;  // bit 3
let FIELD_ALL:     u32 = 15;

// Formal replicated object slot validator (native K SMT target).
fn valid_rep_slot(id: i64) -> bool
    ensures result == (id >= 0 && id < 256)
{
    return id >= 0 && id < 256;
}

// Formal dirty mask subset guard (native K SMT target).
fn valid_field_mask(mask: u32) -> bool
    ensures result == (mask <= 15)
{
    return mask <= 15;
}

fn valid_conn_id(conn_id: i64) -> bool
    ensures result == (conn_id >= 0 && conn_id < MAX_CONNS)
{
    return conn_id >= 0 && conn_id < MAX_CONNS;
}

fn valid_replication_sequence(sequence: u32) -> bool
    ensures result == (sequence > 0)
{
    return sequence > 0;
}

fn valid_schema_range(min_version: u32, max_version: u32) -> bool
    ensures result == (min_version > 0 && max_version >= min_version &&
                       max_version <= 255)
{
    return min_version > 0 && max_version >= min_version && max_version <= 255;
}

fn schema_ranges_overlap(local_min: u32, local_max: u32,
                         peer_min: u32, peer_max: u32) -> bool
    requires local_min > 0 && local_max >= local_min && local_max <= 255 &&
             peer_min > 0 && peer_max >= peer_min && peer_max <= 255
    ensures result == (local_min <= peer_max && peer_min <= local_max)
{
    return local_min <= peer_max && peer_min <= local_max;
}

struct RepObject {
    active:     bool   = false,
    net_id:     u32    = 0,
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    rot:        float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    health:     i32    = 100,
    tags:       u32    = 0,
    changed_after_send: u32[64] = [0; 64],
    dirty_conn: u32[64] = [0; 64], // per-connection unacked dirty field bitmask!
}

// Client shadows share the decoder, but never carry the authority's two
// 64-way dirty masks per object. Value storage keeps endpoint histories distinct.
struct ShadowObject {
    active: bool = false,
    pos: float3 = float3 { 0,0,0 },
    rot: float4 = float4 { 0,0,0,1 },
    health: i32 = 100,
    tags: u32 = 0,
}

// One bounded reassembly window per receiving endpoint. No allocations
// or offsets depend on lengths supplied by a peer.
struct Assembly {
    conn: i64 = -1,
    epoch: i64 = 0,
    sequence: u32 = 0,
    baseline: u32 = 0,
    expected: u32 = 0,
    seen: u32 = 0,
    count: i64 = 0,
    attempt: i64 = -1,
    started: i64 = 0,
    latest: i64 = 0,
    expired: bool = false,
    committed: bool = false,
    pages: net_bitstream::BitWriter[4] = [net_bitstream::BitWriter { .. }; 4],
}

struct ClientShadow {
    objs: ShadowObject[256] = [ShadowObject { .. }; 256],
    schema_version: u32 = REPLICATION_SCHEMA_VERSION,
    negotiated_schema_version: u32 = REPLICATION_SCHEMA_VERSION,
    schema_compatible: bool = true,
    compact_v1: bool[64] = [false; 64],
    peer_schema: i32[64] = [0; 64],
    generation: u32[64] = [0; 64],
    closed: bool[64] = [false; 64],
    fragment_epoch: i64[64] = [0; 64],
    incoming: Assembly = Assembly { .. },
    receive_conn: i64 = -1,
    last_applied_sequence: u32 = 0,
    last_applied_baseline: u32 = 0,
    received_delta: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
}

root struct ReplicationState {
    objs:        RepObject[256] = [RepObject { .. }; 256],
    bytes_sent:  i64            = 0,
    fields_sent: i64            = 0,
    schema_version:       u32      = REPLICATION_SCHEMA_VERSION,
    compact_v1: bool[64] = [false; 64],
    // 0 retains the original full-packet API, -1 quarantines only the
    // incompatible connection. Confirmed delivery requires a positive version.
    peer_schema: i32[64] = [0; 64],
    generation: u32[64] = [0; 64],
    closed: bool[64] = [false; 64],
    fragment_epoch: i64[64] = [0; 64],
    incoming: Assembly = Assembly { .. },
    received_delta: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
    // One receiving shadow owns one object namespace and one sequence history.
    receive_conn: i64 = -1,
    fragment_pending: bool[64] = [false; 64],
    next_sequence:        u32[64]  = [1; 64],
    last_sent_sequence:   u32[64]  = [0; 64],
    last_ack_sequence:    u32[64]  = [0; 64],
    baseline_sequence:    u32[64]  = [0; 64],
    last_applied_sequence: u32     = 0,
    last_applied_baseline: u32     = 0,
    peer_min_schema_version: u32   = REPLICATION_PROTOCOL_MIN_VERSION,
    peer_max_schema_version: u32   = REPLICATION_PROTOCOL_MAX_VERSION,
    negotiated_schema_version: u32 = REPLICATION_SCHEMA_VERSION,
    schema_compatible:      bool    = true,
}

// Negotiate the highest schema shared with a peer. A failed negotiation
// invalidates the state so pack/apply cannot silently downgrade or reinterpret
// fields under an incompatible wire contract.
fn negotiate_schema(rs: ReplicationState&, peer_min: u32, peer_max: u32) -> bool {
    rs.compact_v1 = [false; 64];
    rs.peer_schema = [0; 64];
    rs.fragment_epoch = [0; 64];
    rs.incoming = Assembly { .. };
    rs.schema_compatible = false;
    rs.negotiated_schema_version = 0;
    if !valid_schema_range(peer_min, peer_max) ||
       !schema_ranges_overlap(REPLICATION_PROTOCOL_MIN_VERSION,
                              REPLICATION_PROTOCOL_MAX_VERSION,
                              peer_min, peer_max) {
        return false;
    }
    rs.peer_min_schema_version = peer_min;
    rs.peer_max_schema_version = peer_max;
    rs.negotiated_schema_version = min(REPLICATION_PROTOCOL_MAX_VERSION, peer_max);
    rs.schema_version = rs.negotiated_schema_version;
    rs.schema_compatible = true;
    return true;
}

fn pack_schema_hello(out_bw: net_bitstream::BitWriter&) -> bool {
    out_bw = net_bitstream::BitWriter { .. };
    return net_bitstream::write_bits(out_bw, REPLICATION_PROTOCOL_MIN_VERSION, 8) &&
           net_bitstream::write_bits(out_bw, REPLICATION_PROTOCOL_MAX_VERSION, 8) &&
           net_bitstream::write_bits(out_bw, REPLICATION_SCHEMA_DIGEST, 32);
}

fn apply_schema_hello(rs: ReplicationState&, bw: const net_bitstream::BitWriter&) -> bool {
    var br = net_bitstream::reader_from_writer(bw);
    let peer_min, ok_min = net_bitstream::read_bits(br, 8);
    let peer_max, ok_max = net_bitstream::read_bits(br, 8);
    let peer_digest, ok_digest = net_bitstream::read_bits(br, 32);
    if bw.error || bw.bit_pos != 48 || !ok_min || !ok_max || !ok_digest || peer_digest != REPLICATION_SCHEMA_DIGEST {
        rs.compact_v1 = [false; 64];
        rs.peer_schema = [0; 64];
        rs.fragment_epoch = [0; 64];
        rs.incoming = Assembly { .. };
        rs.schema_compatible = false;
        rs.negotiated_schema_version = 0;
        return false;
    }
    return negotiate_schema(rs, peer_min, peer_max);
}

// A shared authority must never renegotiate all peers on one client's hello.
// A failed hello blocks data and ACKs for that slot until a valid new hello.
fn apply_schema_hello_for<T>(rs: T&, conn_id: i64, bw: const net_bitstream::BitWriter&) -> bool {
    if !matches_generation(rs,conn_id,0) { return false; }
    rs.peer_schema[conn_id] = -1;
    rs.fragment_epoch[conn_id] = 0;
    if rs.incoming.conn == conn_id { rs.incoming = Assembly { .. }; }
    rs.compact_v1[conn_id] = false;
    if !rs.schema_compatible || rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION || bw.error || bw.bit_pos != 48 { return false; }
    var br = net_bitstream::reader_from_writer(bw);
    let lo, a = net_bitstream::read_bits(br, 8);
    let hi, b = net_bitstream::read_bits(br, 8);
    let digest, c = net_bitstream::read_bits(br, 32);
    if !(a && b && c) || !valid_schema_range(lo, hi) || digest != REPLICATION_SCHEMA_DIGEST ||
       lo > REPLICATION_SCHEMA_VERSION || hi < REPLICATION_SCHEMA_VERSION { return false; }
    rs.peer_schema[conn_id] = REPLICATION_SCHEMA_VERSION as i32;
    return true;
}

// Optional, separate extension after the legacy schema hello. Both endpoints
// advertise it. An absent or malformed offer never enables compact decoding.
fn pack_compact_hello(out_bw: net_bitstream::BitWriter&) -> bool {
    return pack_schema_hello(out_bw) && net_bitstream::write_bits(out_bw, 1, 8);
}

fn accept_compact_hello<T>(rs: T&, conn_id: i64, bw: const net_bitstream::BitWriter&) -> bool {
    if !matches_generation(rs,conn_id,0) { return false; }
    rs.compact_v1[conn_id] = false;
    if rs.peer_schema[conn_id] < 0 || !rs.schema_compatible || rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION || bw.error || bw.bit_pos != 56 { return false; }
    var expected = net_bitstream::BitWriter { .. };
    if !pack_compact_hello(expected) { return false; }
    for i in 7 { if bw.bytes[i] != expected.bytes[i] { return false; } }
    rs.compact_v1[conn_id] = true;
    return true;
}

// High bit identifies compact IRS1. The other seven bits are the absolute
// sequence, never a residue. Only an ACKed predecessor can be implicit.
fn compact_pair(sequence: u32, baseline: u32) -> bool
    ensures result == (sequence >= 2 && sequence <= 127 && baseline == sequence - 1)
{
    return sequence >= 2 && sequence <= 127 && baseline == sequence - 1;
}

fn mark_dirty(obj: RepObject&, mask: u32) {
    for c in MAX_CONNS {
        obj.dirty_conn[c] |= mask;
        obj.changed_after_send[c] |= mask;
    }
}

fn spawn_obj(rs: ReplicationState&, slot: i64, net_id: u32, pos: float3, rot: float4, health: i32, tags: u32) -> bool {
    if !valid_rep_slot(slot) { return false; }
    var obj = RepObject { active: true, net_id: net_id, pos: pos, rot: rot, health: health, tags: tags, .. };
    mark_dirty(obj, FIELD_ALL);
    rs.objs[slot] = obj;
    return true;
}

fn set_pos(rs: ReplicationState&, slot: i64, p: float3) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if length(p - rs.objs[slot].pos) > 0.002 {
        rs.objs[slot].pos = p;
        mark_dirty(rs.objs[slot], FIELD_POS);
    }
}

fn set_rot(rs: ReplicationState&, slot: i64, q: float4) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    rs.objs[slot].rot = q;
    mark_dirty(rs.objs[slot], FIELD_ROT);
}

fn set_health(rs: ReplicationState&, slot: i64, hp: i32) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if hp != rs.objs[slot].health {
        rs.objs[slot].health = hp;
        mark_dirty(rs.objs[slot], FIELD_HEALTH);
    }
}

fn set_tags(rs: ReplicationState&, slot: i64, tags: u32) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if tags != rs.objs[slot].tags {
        rs.objs[slot].tags = tags;
        mark_dirty(rs.objs[slot], FIELD_TAGS);
    }
}

// Bit-pack ONLY dirty fields for connection `conn_id` into `out_bw`! Returns number of dirty objects packed.
fn dirty_object_count(rs: const ReplicationState&, conn_id: i64) -> i64 {
    if !valid_conn_id(conn_id) { return 0; }
    var count: i64 = 0;
    for i in MAX_REP_OBJS {
        if rs.objs[i].active && (rs.objs[i].dirty_conn[conn_id] & FIELD_ALL) != 0 { count += 1; }
    }
    return count;
}

fn write_records(rs: const ReplicationState&, conn_id: i64, out_bw: net_bitstream::BitWriter&,
                 first: i64, limit: i64, fields: i64&) -> i64 {
    if !valid_conn_id(conn_id) || first < 0 || first >= limit || limit > MAX_REP_OBJS { return 0; }
    var packed: i64 = 0;
    for i in first..limit {
        if !rs.objs[i].active { continue; }
        let mask = rs.objs[i].dirty_conn[conn_id] & FIELD_ALL;
        if mask == 0 { continue; }
        let _ = net_bitstream::write_bits(out_bw, 1, 1); // has_more = 1
        let _ = net_bitstream::write_bits(out_bw, i as u32, 8);
        let _ = net_bitstream::write_bits(out_bw, mask, 4);
        if (mask & FIELD_POS) != 0 {
            let _ = net_bitstream::write_quantized_f32(out_bw, rs.objs[i].pos.x, -512.0, 512.0, 16);
            let _ = net_bitstream::write_quantized_f32(out_bw, rs.objs[i].pos.y, -256.0, 256.0, 16);
            let _ = net_bitstream::write_quantized_f32(out_bw, rs.objs[i].pos.z, -512.0, 512.0, 16);
            fields += 1;
        }
        if (mask & FIELD_ROT) != 0 {
            let _ = net_bitstream::write_quat_smallest3(out_bw, rs.objs[i].rot);
            fields += 1;
        }
        if (mask & FIELD_HEALTH) != 0 {
            let _ = net_bitstream::write_bits(out_bw, clamp(rs.objs[i].health, 0, 1023) as u32, 10);
            fields += 1;
        }
        if (mask & FIELD_TAGS) != 0 {
            let _ = net_bitstream::write_bits(out_bw, rs.objs[i].tags, 16);
            fields += 1;
        }
        packed += 1;
    }
    return packed;
}

fn pack_delta(rs: ReplicationState&, conn_id: i64, out_bw: net_bitstream::BitWriter&,
              budget: i64 = net_bitstream::MAX_PACKET_BYTES, generation: u32 = 0) -> i64 {
    out_bw = net_bitstream::BitWriter { .. };
    if !matches_generation(rs,conn_id,generation) || rs.peer_schema[conn_id] < 0 || !rs.schema_compatible ||
       rs.fragment_pending[conn_id] || budget < 1 || budget > net_bitstream::MAX_PACKET_BYTES ||
       rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION { return 0; }
    if dirty_object_count(rs, conn_id) <= 0 { return 0; }
    let sequence = rs.next_sequence[conn_id];
    if !valid_replication_sequence(sequence) || sequence <= rs.last_sent_sequence[conn_id] { return 0; }
    let baseline = rs.last_ack_sequence[conn_id];
    if baseline >= sequence { return 0; }
    if rs.compact_v1[conn_id] && compact_pair(sequence, baseline) {
        if !net_bitstream::write_bits(out_bw, 128 | sequence, 8) { return 0; }
    } else if !net_bitstream::write_bits(out_bw, rs.schema_version, 8) ||
       !net_bitstream::write_bits(out_bw, sequence, 32) ||
       !net_bitstream::write_bits(out_bw, baseline, 32) { return 0; }
    var fields: i64 = 0;
    let packed = write_records(rs, conn_id, out_bw, 0, MAX_REP_OBJS, fields);
    // Do not advance a sequence or retire its dirty snapshot if the
    // transport cannot frame this payload within the datagram budget.
    if out_bw.error || !net_bitstream::write_bits(out_bw, 0, 1) ||
       net_bitstream::writer_bytes_used(out_bw) > budget {
        out_bw = net_bitstream::BitWriter { .. };
        return 0;
    }
    commit_send(rs, conn_id, sequence, fields, net_bitstream::writer_bytes_used(out_bw));
    return packed;
}

fn commit_send(rs: ReplicationState&, conn_id: i64, sequence: u32, fields: i64, octets: i64) {
    for i in MAX_REP_OBJS { rs.objs[i].changed_after_send[conn_id] = 0; }
    rs.fields_sent += fields;
    rs.last_sent_sequence[conn_id] = sequence;
    rs.next_sequence[conn_id] = if sequence == 4294967295 { 0 } else { sequence + 1 };
    rs.bytes_sent += octets;
}

fn ack_conn_sequence(rs: ReplicationState&, conn_id: i64, sequence: u32) -> bool {
    if !matches_generation(rs,conn_id,0) || rs.fragment_pending[conn_id] { return false; }
    return retire_sequence(rs, conn_id, sequence);
}

fn retire_sequence(rs: ReplicationState&, conn_id: i64, sequence: u32, generation: u32 = 0) -> bool {
    if !matches_generation(rs,conn_id,generation) || !valid_replication_sequence(sequence) || !rs.schema_compatible ||
       rs.peer_schema[conn_id] < 0 || rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION { return false; }
    if sequence != rs.last_sent_sequence[conn_id] || sequence <= rs.last_ack_sequence[conn_id] { return false; }
    for i in MAX_REP_OBJS { rs.objs[i].dirty_conn[conn_id] = rs.objs[i].changed_after_send[conn_id]; }
    rs.last_ack_sequence[conn_id] = sequence;
    rs.baseline_sequence[conn_id] = sequence;
    return true;
}

// Backwards-compatible Ack API. It acknowledges the latest emitted packet.
fn ack_conn(rs: ReplicationState&, conn_id: i64) {
    if !valid_conn_id(conn_id) { return; }
    let _ = ack_conn_sequence(rs, conn_id, rs.last_sent_sequence[conn_id]);
}

fn last_sent_sequence(rs: const ReplicationState&, conn_id: i64) -> u32 {
    if !valid_conn_id(conn_id) { return 0; }
    return rs.last_sent_sequence[conn_id];
}

fn last_ack_sequence(rs: const ReplicationState&, conn_id: i64) -> u32 {
    if !valid_conn_id(conn_id) { return 0; }
    return rs.last_ack_sequence[conn_id];
}

// A root struct assignment may alias the destination. Stage only wire fields
// in value storage until every record and the terminator have been validated.
struct PendingFields {
    mask: u32 = 0,
    pos: float3 = float3 { 0.0, 0.0, 0.0 },
    rot: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    health: i32 = 0,
    tags: u32 = 0,
}

fn apply_delta(dst: ReplicationState&, bw: const net_bitstream::BitWriter&) -> i64 {
    return apply_delta_for(dst, 0, bw);
}

fn apply_delta_for<T>(dst: T&, conn_id: i64, bw: const net_bitstream::BitWriter&, generation: u32 = 0) -> i64 {
    if !matches_generation(dst,conn_id,generation) || dst.peer_schema[conn_id] < 0 || (dst.receive_conn != -1 && dst.receive_conn != conn_id) ||
       bw.error || !net_bitstream::valid_packet_bits(bw.bit_pos) || !dst.schema_compatible ||
       dst.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       dst.schema_version != REPLICATION_SCHEMA_VERSION { return 0; }
    if dst.incoming.sequence != 0 && !dst.incoming.committed { return 0; }
    var br = net_bitstream::reader_from_writer(bw);
    let header, ok = net_bitstream::read_bits(br, 8);
    if !ok { return 0; }
    var sequence: u32 = 0;
    var baseline: u32 = 0;
    if header == REPLICATION_SCHEMA_VERSION {
        let seq, ok_seq = net_bitstream::read_bits(br, 32);
        let base, ok_base = net_bitstream::read_bits(br, 32);
        if !ok_seq || !ok_base { return 0; }
        sequence = seq;
        baseline = base;
    } else {
        if header < 128 || !dst.compact_v1[conn_id] { return 0; }
        sequence = header & 127;
        baseline = dst.last_applied_sequence;
        if !compact_pair(sequence, baseline) { return 0; }
    }
    if sequence <= dst.last_applied_sequence || baseline != dst.last_applied_sequence { return 0; }
    var pending: PendingFields[256] = [PendingFields { .. }; 256];
    let applied = stage_records(dst, br, pending, 0, MAX_REP_OBJS, true);
    if applied <= 0 { return 0; }
    commit_receive(dst, pending, conn_id, sequence, baseline);
    dst.incoming = Assembly { .. };
    return applied;
}

fn stage_records<T>(dst: const T&, br: net_bitstream::BitReader&, pending: PendingFields[256]&,
                    first: i64, limit: i64, allow_padding: bool) -> i64 {
    var previous: i64 = -1;
    var applied: i64 = 0;
    loop {
        let more, ok0 = net_bitstream::read_bits(br, 1);
        if !ok0 { return 0; }
        if more == 0 { break; }
        let slot_u, ok1 = net_bitstream::read_bits(br, 8);
        let mask, ok2 = net_bitstream::read_bits(br, 4);
        if !ok1 || !ok2 { return 0; }
        let slot = slot_u as i64;
        if !valid_rep_slot(slot) || mask == 0 || !valid_field_mask(mask) { return 0; }
        if slot < first || slot >= limit || slot <= previous || (!dst.objs[slot].active && mask != FIELD_ALL) { return 0; }
        previous = slot;
        pending[slot].mask = mask;
        if (mask & FIELD_POS) != 0 {
            let px, o1 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            let py, o2 = net_bitstream::read_quantized_f32(br, -256.0, 256.0, 16);
            let pz, o3 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            if !(o1 && o2 && o3) { return 0; }
            pending[slot].pos = float3 { px, py, pz };
        }
        if (mask & FIELD_ROT) != 0 {
            let q, oq = net_bitstream::read_quat_smallest3(br);
            if !oq { return 0; }
            pending[slot].rot = q;
        }
        if (mask & FIELD_HEALTH) != 0 {
            let hp, oh = net_bitstream::read_bits(br, 10);
            if !oh { return 0; }
            pending[slot].health = hp as i32;
        }
        if (mask & FIELD_TAGS) != 0 {
            let tg, ot = net_bitstream::read_bits(br, 16);
            if !ot { return 0; }
            pending[slot].tags = tg;
        }
        applied += 1;
    }
    if br.error || applied <= 0 { return 0; }
    // Exact bit framing or the zero padding of a byte-aligned UDP datagram.
    let padding = br.bit_len - br.bit_pos;
    if padding > 0 {
        if !allow_padding || padding > 7 || br.bit_len % 8 != 0 { return 0; }
        let tail, ok_tail = net_bitstream::read_bits(br, padding);
        if !ok_tail || tail != 0 { return 0; }
    }
    return applied;
}

fn commit_receive<T>(dst: T&, pending: const PendingFields[256]&, conn_id: i64,
                     sequence: u32, baseline: u32) {
    for slot in MAX_REP_OBJS {
        let mask = pending[slot].mask;
        if mask == 0 { continue; }
        dst.objs[slot].active = true;
        if (mask & FIELD_POS) != 0 { dst.objs[slot].pos = pending[slot].pos; }
        if (mask & FIELD_ROT) != 0 { dst.objs[slot].rot = pending[slot].rot; }
        if (mask & FIELD_HEALTH) != 0 { dst.objs[slot].health = pending[slot].health; }
        if (mask & FIELD_TAGS) != 0 { dst.objs[slot].tags = pending[slot].tags; }
    }
    // A direct apply through the legacy API invalidates any previous retry.
    dst.received_delta.bit_pos = 0;
    dst.receive_conn = conn_id;
    dst.last_applied_sequence = sequence;
    dst.last_applied_baseline = baseline;
}

// One immutable outstanding delta per link. Retry the same Iris bits in a
// fresh transport datagram. A later mutation stays dirty across this ACK.
let ACK_MAGIC: u32 = 0x31415249; // IRA1
let MAX_DELIVERY_RETRIES: i64 = 3;

struct Delivery {
    conn: i64 = -1,
    sequence: u32 = 0,
    retries: i64 = 0,
    generation: u32 = 0,
    final_send_tick: i64 = -1,
    epoch: i64 = 0,
    baseline: u32 = 0,
    page_mask: u32 = 0,
    pages: net_bitstream::BitWriter[4] = [net_bitstream::BitWriter { .. }; 4],
    packet: net_bitstream::BitWriter = net_bitstream::BitWriter { .. },
}

fn can_retry(pending: u32, sent: u32, acked: u32, retries: i64) -> bool
    ensures live: result == (pending == sent && pending > acked &&
                             retries >= 0 && retries < MAX_DELIVERY_RETRIES)
{
    return pending == sent && pending > acked && retries >= 0 && retries < MAX_DELIVERY_RETRIES;
}

fn delivery_ready<T>(rs: const T&, conn: i64) -> bool {
    return valid_conn_id(conn) && !rs.closed[conn] && rs.schema_compatible &&
           rs.schema_version == REPLICATION_SCHEMA_VERSION &&
           rs.negotiated_schema_version == REPLICATION_SCHEMA_VERSION &&
           rs.peer_schema[conn] == (REPLICATION_SCHEMA_VERSION as i32);
}

fn prepare_delivery(rs: ReplicationState&, conn: i64, pending: Delivery&, budget: i64,
                    epoch: i64 = 0) -> bool {
    if !delivery_ready(rs, conn) || budget <= 0 || budget > net_bitstream::MAX_PACKET_BYTES { return false; }
    let generation = rs.generation[conn];
    if generation != 0 && (epoch <= 0 || rs.fragment_epoch[conn] != epoch) { return false; }
    let room = net_iris_link::payload_budget(budget,generation);
    if room == 0 { return false; }
    if pending.sequence != 0 {
        if pending.generation != generation || (generation != 0 && pending.epoch != epoch) { return false; }
        if pending.conn != conn || !can_retry(pending.sequence, rs.last_sent_sequence[conn],
            rs.last_ack_sequence[conn], pending.retries) ||
            net_bitstream::writer_bytes_used(pending.packet) > room ||
            (pending.packet.bytes[0] >= 128 && !rs.compact_v1[conn]) { return false; }
        if pending.page_mask != 0 {
            if epoch <= 0 || pending.epoch != epoch || rs.fragment_epoch[conn] != epoch ||
               !rs.fragment_pending[conn] { return false; }
            for i in 4 {
                if net_bitstream::writer_bytes_used(pending.pages[i]) > room { return false; }
            }
        }
        pending.retries += 1;
        return true;
    }
    if rs.last_sent_sequence[conn] != rs.last_ack_sequence[conn] { return false; }
    if pack_delta(rs, conn, pending.packet, room, generation) == 0 {
        return prepare_fragments(rs, conn, pending, room, epoch, generation);
    }
    pending.generation = generation;
    pending.epoch = epoch;
    pending.conn = conn;
    pending.sequence = rs.last_sent_sequence[conn];
    pending.retries = 0;
    return true;
}

// A retry after ACK loss is acknowledged but never applied a second time.
// An older or merely similar packet gets neither an ACK nor a state change.
fn receive_delivery<T>(dst: T&, conn: i64, packet: const net_bitstream::BitWriter&,
                    ack: net_bitstream::BitWriter&, epoch: i64 = 0, tick: i64 = -1) -> i64 {
    ack = net_bitstream::BitWriter { .. };
    if !delivery_ready(dst,conn) { return 0; }
    let generation = dst.generation[conn];
    if generation == 0 { return receive_body(dst,conn,packet,ack,epoch,tick,0); }
    var body = net_bitstream::BitWriter { .. };
    if epoch != dst.fragment_epoch[conn] ||
       !net_iris_link::unwrap(conn,epoch,generation,net_iris_link::DATA,packet,body) { return 0; }
    var raw = net_bitstream::BitWriter { .. };
    let n = receive_body(dst,conn,body,raw,epoch,tick,generation);
    if raw.bit_pos > 0 { let _ = net_iris_link::wrap(conn,epoch,generation,net_iris_link::ACK,raw,ack); }
    return n;
}

fn receive_body<T>(dst: T&, conn: i64, packet: const net_bitstream::BitWriter&,
                   ack: net_bitstream::BitWriter&, epoch: i64, tick: i64, generation: u32) -> i64 {
    ack = net_bitstream::BitWriter { .. };
    if !matches_generation(dst,conn,generation) || !delivery_ready(dst, conn) || packet.error || !net_bitstream::valid_packet_bits(packet.bit_pos) ||
       (packet.bytes[0] >= 128 && !dst.compact_v1[conn]) { return 0; }
    let n = net_bitstream::writer_bytes_used(packet);
    if !net_bitstream::canonical_tail(packet.bytes[n-1], packet.bit_pos) { return 0; }
    if packet.bytes[0] == 0 { return receive_fragment(dst, conn, epoch, tick, packet, ack, generation); }
    if dst.incoming.sequence != 0 && !dst.incoming.committed { return 0; }
    let applied = apply_delta_for(dst, conn, packet, generation);
    if applied > 0 {
        dst.received_delta = packet;
    } else if dst.receive_conn != conn || dst.last_applied_sequence == 0 ||
              dst.received_delta.bit_pos != packet.bit_pos || dst.received_delta.bytes[..n] != packet.bytes[..n] {
        return 0;
    }
    let _ = net_bitstream::write_bits(ack, ACK_MAGIC, 32);
    let _ = net_bitstream::write_bits(ack, conn as u32, 8);
    let _ = net_bitstream::write_bits(ack, dst.last_applied_sequence, 32);
    return applied;
}

// IRA1 and IRG1 are byte aligned. A reused slot additionally requires IRL1.
// Check the exact length before reading any byte or changing the ACK history.
fn receipt_bits(group: bool, generation: u32) -> i64
    ensures original: generation != 0 || ((group && result == 128) || (!group && result == 72))
    ensures rejoined: generation == 0 || ((group && result == 224) || (!group && result == 168))
{
    let body: i64 = if group { 128 } else { 72 };
    if generation == 0 { return body; }
    return body + 8*net_iris_link::LINK_HEADER_BYTES;
}

fn accept_delivery_ack(rs: ReplicationState&, conn: i64, pending: Delivery&,
                       wire: const net_bitstream::BitWriter&, epoch: i64 = 0) -> bool {
    let group = pending.page_mask != 0;
    let gen = pending.generation;
    if !delivery_ready(rs,conn) || pending.conn != conn || pending.sequence == 0 ||
       gen != rs.generation[conn] || group != rs.fragment_pending[conn] ||
       wire.error || wire.bit_pos != receipt_bits(group,gen) { return false; }
    if (group || gen != 0) && (epoch <= 0 || epoch > 65535 || pending.epoch != epoch ||
       rs.fragment_epoch[conn] != epoch) { return false; }
    if gen != 0 && !net_iris_link::matches_header(conn,epoch,gen,net_iris_link::ACK,wire) { return false; }
    let off: i64 = if gen == 0 { 0 } else { net_iris_link::LINK_HEADER_BYTES };
    if wire.bytes[off+4] != conn { return false; }
    let magic = net_iris_link::u32_at(wire,off);
    if group {
        let mask = pending.page_mask;
        if magic != FRAGMENT_ACK || mask > 15 || (mask & (mask-1)) == 0 ||
           pending.baseline != rs.last_ack_sequence[conn] || pending.baseline != pending.sequence-1 ||
           net_iris_link::u16_at(wire,off+5) != epoch ||
           net_iris_link::u32_at(wire,off+7) != pending.sequence ||
           net_iris_link::u32_at(wire,off+11) != pending.baseline || wire.bytes[off+15] != mask { return false; }
    } else if magic != ACK_MAGIC || net_iris_link::u32_at(wire,off+5) != pending.sequence { return false; }
    if !retire_sequence(rs,conn,pending.sequence,gen) { return false; }
    rs.fragment_pending[conn] = false;
    pending = Delivery { .. };
    return true;
}

// IRF1 is a separate opt-in extension of IRS1. Version 1 partitions the
// 256 slots into four fixed ranges. The wire header occupies 18 bytes:
// marker 0, schema, connection, epoch16, sequence32, baseline32, page,
// page mask, total record count16 and retry index. Bit length is external.
let FRAGMENT_HELLO: u32 = 0x31465249;
let FRAGMENT_ACK: u32 = 0x31475249;
let FRAGMENT_TIMEOUT_TICKS: i64 = 8;
let FRAGMENT_HEADER_BITS: i64 = 144;
let PAGE_SLOTS: i64 = 64;

fn page_start(page: i64) -> i64
    requires page >= 0 && page < 4
    ensures start: result == page * 64
    ensures range: result >= 0 && result + 64 <= MAX_REP_OBJS
{
    return page * PAGE_SLOTS;
}

fn fragment_expired(started: i64, tick: i64) -> bool
    requires started >= 0 && tick >= 0
    ensures result == (tick >= started && tick - started >= 8)
{
    return tick >= started && tick - started >= FRAGMENT_TIMEOUT_TICKS;
}

fn valid_page_count(pages: i64, count: i64) -> bool
    requires pages >= 0 && pages <= 4
    ensures result == (pages >= 2 && count >= pages && count <= pages * 64)
{
    return pages >= 2 && count >= pages && count <= pages * PAGE_SLOTS;
}

// Each other advertised page must still be able to contain between one
// and 64 records. Reject an impossible total before opening a window.
fn fits_remaining_pages(pages: i64, total: i64, records: i64) -> bool
    requires pages >= 2 && pages <= 4 && total >= 2 && total <= 256
    ensures result == (records >= 1 && records <= 64 &&
                       total >= records + (pages-1) && total <= records + 64 * (pages-1))
{
    return records >= 1 && records <= PAGE_SLOTS &&
           total >= records + pages-1 && total <= records + PAGE_SLOTS*(pages-1);
}

// Travel is a drain barrier. No in-flight record set may be abandoned or
// silently re-issued against a new world and a different ACK history.
fn travel_ready(rs: const ReplicationState&) -> bool {
    for conn in MAX_CONNS {
        if rs.fragment_pending[conn] || rs.last_sent_sequence[conn] != rs.last_ack_sequence[conn] {
            return false;
        }
    }
    return true;
}

fn pack_fragment_hello(conn: i64, epoch: i64, out: net_bitstream::BitWriter&) -> bool {
    out = net_bitstream::BitWriter { .. };
    return valid_conn_id(conn) && epoch > 0 && epoch <= 65535 &&
           pack_schema_hello(out) && net_bitstream::write_bits(out, FRAGMENT_HELLO, 32) &&
           net_bitstream::write_bits(out, conn as u32, 8) && net_bitstream::write_bits(out, epoch as u32, 16);
}

fn accept_fragment_hello<T>(rs: T&, conn: i64, epoch: i64, offer: const net_bitstream::BitWriter&) -> bool {
    if !matches_generation(rs,conn,0) { return false; }
    let prior = rs.fragment_epoch[conn];
    rs.fragment_epoch[conn] = 0;
    var expected = net_bitstream::BitWriter { .. };
    if !delivery_ready(rs, conn) || offer.error || offer.bit_pos != 104 ||
       !pack_fragment_hello(conn, epoch, expected) || offer.bytes[..13] != expected.bytes[..13] { return false; }
    if prior != epoch && rs.incoming.conn == conn && rs.incoming.epoch != epoch {
        rs.incoming = Assembly { .. };
    }
    rs.fragment_epoch[conn] = epoch;
    return true;
}

fn page_bit(page: i64) -> u32 {
    if page < 0 || page >= 4 { return 0; }
    return (1 as u32) << (page as u32);
}

fn page_count(mask: u32) -> i64 {
    var count: i64 = 0;
    for i in 4 { if (mask & page_bit(i)) != 0 { count += 1; } }
    return count;
}

fn prepare_fragments(rs: ReplicationState&, conn: i64, pending: Delivery&, budget: i64, epoch: i64,
                     generation: u32 = 0) -> bool {
    if !matches_generation(rs,conn,generation) { return false; }
    if !delivery_ready(rs, conn) || epoch <= 0 || rs.fragment_epoch[conn] != epoch ||
       pending.sequence != 0 || rs.fragment_pending[conn] || budget <= 0 ||
       budget > net_bitstream::MAX_PACKET_BYTES { return false; }
    let seq = rs.next_sequence[conn];
    let base = rs.last_ack_sequence[conn];
    if seq == 0 || seq-1 != base || rs.last_sent_sequence[conn] != base { return false; }
    var mask: u32 = 0;
    var count: i64 = 0;
    for slot in MAX_REP_OBJS {
        if rs.objs[slot].active && (rs.objs[slot].dirty_conn[conn] & FIELD_ALL) != 0 {
            mask |= page_bit(slot / PAGE_SLOTS);
            count += 1;
        }
    }
    if !valid_page_count(page_count(mask), count) { return false; }
    var staged = Delivery { conn: conn, sequence: seq, generation: generation, baseline: base, page_mask: mask, epoch: epoch, .. };
    var fields: i64 = 0;
    var octets: i64 = 0;
    var records: i64 = 0;
    for i in 4 {
        if (mask & page_bit(i)) == 0 { continue; }
        var bw = net_bitstream::BitWriter { .. };
        let _ = net_bitstream::write_bits(bw, 0, 8);
        let _ = net_bitstream::write_bits(bw, rs.schema_version, 8);
        let _ = net_bitstream::write_bits(bw, conn as u32, 8);
        let _ = net_bitstream::write_bits(bw, epoch as u32, 16);
        let _ = net_bitstream::write_bits(bw, seq, 32);
        let _ = net_bitstream::write_bits(bw, base, 32);
        let _ = net_bitstream::write_bits(bw, i as u32, 8);
        let _ = net_bitstream::write_bits(bw, mask, 8);
        let _ = net_bitstream::write_bits(bw, count as u32, 16);
        let _ = net_bitstream::write_bits(bw, 0, 8);
        let n = write_records(rs, conn, bw, page_start(i), page_start(i)+PAGE_SLOTS, fields);
        if n <= 0 || bw.error || !net_bitstream::write_bits(bw, 0, 1) ||
           net_bitstream::writer_bytes_used(bw) > budget { return false; }
        staged.pages[i] = bw;
        records += n;
        octets += net_bitstream::writer_bytes_used(bw);
    }
    if records != count { return false; }
    // Reserve exactly one sequence only after every fragment fits.
    pending = staged;
    commit_send(rs, conn, seq, fields, octets);
    rs.fragment_pending[conn] = true;
    return true;
}

// Application code sends each populated slot inside a fresh session packet.
// Only the retry index changes. Payload, record set and baseline are immutable.
fn delivery_piece(pending: const Delivery&, page: i64, out: net_bitstream::BitWriter&) -> bool {
    out = net_bitstream::BitWriter { .. };
    if pending.sequence == 0 || page < 0 || page >= 4 { return false; }
    if pending.page_mask == 0 {
        if page != 0 { return false; }
        out = pending.packet;
    } else {
        if (pending.page_mask & page_bit(page)) == 0 { return false; }
        out = pending.pages[page];
        out.bytes[17] = pending.retries as u8;
    }
    if pending.generation != 0 {
        let body = out;
        return net_iris_link::wrap(pending.conn,pending.epoch,pending.generation,net_iris_link::DATA,body,out);
    }
    return !out.error && net_bitstream::valid_packet_bits(out.bit_pos);
}

fn fragment_ack(conn: i64, epoch: i64, sequence: u32, baseline: u32, mask: u32,
                ack: net_bitstream::BitWriter&) -> bool {
    ack = net_bitstream::BitWriter { .. };
    return net_bitstream::write_bits(ack, FRAGMENT_ACK, 32) &&
           net_bitstream::write_bits(ack, conn as u32, 8) &&
           net_bitstream::write_bits(ack, epoch as u32, 16) &&
           net_bitstream::write_bits(ack, sequence, 32) &&
           net_bitstream::write_bits(ack, baseline, 32) &&
           net_bitstream::write_bits(ack, mask, 8);
}

// Use the receiver's monotonic simulation tick. Keep a tombstone so late
// pages cannot restart the same attempt after its window has closed.
fn expire_fragments<T>(dst: T&, conn: i64, epoch: i64, tick: i64) -> bool {
    if !valid_conn_id(conn) || epoch <= 0 || tick < 0 || dst.incoming.conn != conn ||
       dst.incoming.epoch != epoch || dst.incoming.expired ||
       dst.incoming.seen == dst.incoming.expected || tick < dst.incoming.latest ||
       !fragment_expired(dst.incoming.started, tick) { return false; }
    dst.incoming.expired = true;
    dst.incoming.seen = 0;
    dst.incoming.latest = tick;
    if !dst.incoming.committed {
        dst.incoming.pages = [net_bitstream::BitWriter { .. }; 4];
    }
    return true;
}

fn same_fragment(a: const net_bitstream::BitWriter&, b: const net_bitstream::BitWriter&) -> bool {
    if a.bit_pos != b.bit_pos || a.bit_pos <= FRAGMENT_HEADER_BITS { return false; }
    let n = net_bitstream::writer_bytes_used(a);
    return a.bytes[..17] == b.bytes[..17] && a.bytes[18..n] == b.bytes[18..n];
}

fn receive_fragment<T>(dst: T&, conn: i64, epoch: i64, tick: i64, packet: const net_bitstream::BitWriter&,
                       ack: net_bitstream::BitWriter&, generation: u32 = 0) -> i64 {
    ack = net_bitstream::BitWriter { .. };
    if !matches_generation(dst,conn,generation) || !delivery_ready(dst,conn) || epoch <= 0 || dst.fragment_epoch[conn] != epoch ||
       tick < 0 || tick < dst.incoming.latest || packet.error || packet.bit_pos <= FRAGMENT_HEADER_BITS ||
       !net_bitstream::valid_packet_bits(packet.bit_pos) || packet.bytes[0] != 0 ||
       (dst.receive_conn != -1 && dst.receive_conn != conn) { return 0; }
    let size = net_bitstream::writer_bytes_used(packet);
    if !net_bitstream::canonical_tail(packet.bytes[size-1], packet.bit_pos) { return 0; }
    var br = net_bitstream::reader_from_writer(packet);
    br.bit_pos = 8;
    let version, _ = net_bitstream::read_bits(br, 8);
    let peer, _ = net_bitstream::read_bits(br, 8);
    let world, _ = net_bitstream::read_bits(br, 16);
    let seq, _ = net_bitstream::read_bits(br, 32);
    let base, _ = net_bitstream::read_bits(br, 32);
    let index, _ = net_bitstream::read_bits(br, 8);
    let mask, _ = net_bitstream::read_bits(br, 8);
    let total, _ = net_bitstream::read_bits(br, 16);
    let retry, _ = net_bitstream::read_bits(br, 8);
    let page = index as i64;
    let bit = page_bit(page);
    let attempt = retry as i64;
    if br.error || version != REPLICATION_SCHEMA_VERSION || peer != conn || world != epoch ||
       seq == 0 || seq-1 != base || (mask & bit) == 0 || mask > 15 ||
       !valid_page_count(page_count(mask), total as i64) || attempt > MAX_DELIVERY_RETRIES { return 0; }
    let replay = seq == dst.last_applied_sequence;
    if replay {
        if !dst.incoming.committed || seq != dst.incoming.sequence { return 0; }
    } else if base != dst.last_applied_sequence { return 0; }

    let _ = expire_fragments(dst, conn, epoch, tick);
    var group = dst.incoming;
    if group.sequence != seq || (!group.committed && group.expired && attempt > group.attempt) {
        if replay || (group.sequence != 0 && group.sequence != seq && !group.committed) { return 0; }
        group = Assembly { conn: conn, epoch: epoch, sequence: seq, baseline: base,
                           expected: mask, count: total as i64, .. };
    }
    if group.conn != conn || group.epoch != epoch || group.expected != mask || group.count != total ||
       attempt < group.attempt || (attempt == group.attempt && group.expired) { return 0; }
    if group.committed && !same_fragment(group.pages[page], packet) { return 0; }
    if !group.committed && group.pages[page].bit_pos != 0 &&
       !same_fragment(group.pages[page], packet) { return 0; }
    if attempt > group.attempt {
        group.seen = 0;
        group.attempt = attempt;
        group.started = tick;
        group.expired = false;
    }
    // Duplicates neither extend the deadline nor replace an accepted page.
    if (group.seen & bit) != 0 { return 0; }
    var staged: PendingFields[256] = [PendingFields { .. }; 256];
    let n = stage_records(dst, br, staged, page_start(page), page_start(page)+PAGE_SLOTS, false);
    if !fits_remaining_pages(page_count(mask), total as i64, n) { return 0; }
    if !group.committed { group.pages[page] = packet; }
    group.seen |= bit;
    group.latest = tick;
    if group.seen != mask {
        dst.incoming = group;
        return 0;
    }
    // Recheck all disjoint slot ranges before touching the receiving shadow.
    var records = n;
    for i in 4 {
        if page == i || (mask & page_bit(i)) == 0 { continue; }
        var other = net_bitstream::reader_from_writer(group.pages[i]);
        other.bit_pos = FRAGMENT_HEADER_BITS;
        let num = stage_records(dst, other, staged, page_start(i), page_start(i)+PAGE_SLOTS, false);
        if num <= 0 { return 0; }
        records += num;
    }
    if records != group.count || !fragment_ack(conn, epoch, seq, base, mask, ack) { return 0; }
    if !replay { commit_receive(dst, staged, conn, seq, base); }
    group.committed = true;
    dst.incoming = group;
    return if replay { 0 } else { records };
}

// A disconnect is local to one slot. Generation zero denotes the original
// wire contract. Only the session owner may move a closed slot to the next
// generation. Neither a hello nor a data packet can create a new link.
fn generation_follows(old: u32, next: u32) -> bool
    ensures result == (next > 0 && next-1 == old)
{
    return next != 0 && next-1 == old;
}

fn matches_generation<T>(rs: const T&, conn: i64, generation: u32) -> bool {
    return valid_conn_id(conn) && !rs.closed[conn] && rs.generation[conn] == generation;
}

fn owns_delivery(rs: const ReplicationState&, conn: i64, generation: u32, pending: const Delivery&) -> bool {
    if !matches_generation(rs,conn,generation) { return false; }
    if pending.sequence == 0 {
        return !rs.fragment_pending[conn] && rs.last_sent_sequence[conn] == rs.last_ack_sequence[conn];
    }
    return pending.conn == conn && pending.generation == generation &&
           pending.sequence == rs.last_sent_sequence[conn] && pending.sequence > rs.last_ack_sequence[conn] &&
           rs.fragment_pending[conn] == (pending.page_mask != 0);
}

// Start the final grace period once, after the last retry was actually
// emitted. An ACK arriving during the period can still complete normally.
fn mark_final_send(rs: const ReplicationState&, conn: i64, generation: u32, pending: Delivery&, tick: i64) -> bool {
    if tick < 0 || !owns_delivery(rs,conn,generation,pending) || pending.sequence == 0 ||
       pending.retries != MAX_DELIVERY_RETRIES || pending.final_send_tick >= 0 { return false; }
    pending.final_send_tick = tick;
    return true;
}

fn exhausted(rs: const ReplicationState&, conn: i64, generation: u32, pending: const Delivery&, tick: i64) -> bool {
    if tick < 0 || !owns_delivery(rs,conn,generation,pending) { return false; }
    if pending.sequence == 0 {
        return rs.next_sequence[conn] == 0 && rs.last_ack_sequence[conn] == 4294967295;
    }
    return pending.retries == MAX_DELIVERY_RETRIES && pending.final_send_tick >= 0 &&
           fragment_expired(pending.final_send_tick,tick);
}

fn close_link(rs: ReplicationState&, conn: i64, generation: u32, pending: Delivery&) -> bool {
    if !owns_delivery(rs,conn,generation,pending) { return false; }
    rs.closed[conn] = true;
    rs.peer_schema[conn] = -1;
    rs.compact_v1[conn] = false;
    rs.fragment_epoch[conn] = 0;
    rs.fragment_pending[conn] = false;
    rs.next_sequence[conn] = 0;
    rs.last_sent_sequence[conn] = 0;
    rs.last_ack_sequence[conn] = 0;
    rs.baseline_sequence[conn] = 0;
    pending = Delivery { .. };
    return true;
}

fn reopen_link(rs: ReplicationState&, conn: i64, generation: u32) -> bool {
    if !valid_conn_id(conn) || !rs.closed[conn] || !generation_follows(rs.generation[conn],generation) {
        return false;
    }
    // A reconnect is a fresh snapshot, including objects changed while
    // offline and fields previously considered clean on this connection.
    for slot in MAX_REP_OBJS {
        rs.objs[slot].dirty_conn[conn] = if rs.objs[slot].active { FIELD_ALL } else { 0 };
        rs.objs[slot].changed_after_send[conn] = 0;
    }
    rs.generation[conn] = generation;
    rs.next_sequence[conn] = 1;
    rs.closed[conn] = false;
    rs.peer_schema[conn] = -1;
    return true;
}

// Receivers obtain this generation from the established session, never from
// an untrusted datagram. A newly allocated shadow can join any live generation.
fn restart_shadow(dst: ClientShadow&, conn: i64, generation: u32) -> bool {
    if !valid_conn_id(conn) || generation == 0 ||
       (dst.receive_conn != -1 && (dst.receive_conn != conn || generation <= dst.generation[conn])) { return false; }
    dst = ClientShadow { .. };
    dst.receive_conn = conn;
    dst.generation[conn] = generation;
    dst.peer_schema[conn] = -1;
    return true;
}

fn pack_resume_hello(conn: i64, epoch: i64, generation: u32, compact: bool, out: net_bitstream::BitWriter&) -> bool {
    var body = net_bitstream::BitWriter { .. };
    return pack_schema_hello(body) &&
           net_bitstream::write_bits(body,if compact { 3 } else { 2 },8) &&
           net_iris_link::wrap(conn,epoch,generation,net_iris_link::HELLO,body,out);
}

// Both sides must explicitly agree on IRF1 and the optional compact header.
// Stale hellos cannot revoke an already active link or clear a partial group.
fn accept_resume_hello<T>(rs: T&, conn: i64, epoch: i64, compact: bool,
                          wire: const net_bitstream::BitWriter&) -> bool {
    if !valid_conn_id(conn) || rs.closed[conn] || rs.generation[conn] == 0 || !rs.schema_compatible ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION || rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       epoch < rs.fragment_epoch[conn] || wire.error || wire.bit_pos != 152 { return false; }
    var expected = net_bitstream::BitWriter { .. };
    if !pack_resume_hello(conn,epoch,rs.generation[conn],compact,expected) ||
       wire.bytes[..19] != expected.bytes[..19] { return false; }
    if rs.fragment_epoch[conn] == epoch { return rs.compact_v1[conn] == compact; }
    if rs.incoming.conn == conn { rs.incoming = Assembly { .. }; }
    rs.fragment_epoch[conn] = epoch;
    rs.compact_v1[conn] = compact;
    rs.peer_schema[conn] = REPLICATION_SCHEMA_VERSION as i32;
    return true;
}
