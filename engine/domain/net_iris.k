// Pure-K UE5 Iris-Class Reflection-Driven Bit-Packed Delta Property Replication (KRun-safe).
// Tracks per-object dirty field bitmasks per connection and packs only mutated fields via `net_bitstream`
// (quantized positions, 47-bit smallest-three quaternions, health/tags) with Ack baseline recovery!
namespace net_iris;

import std;
import vec;
import math;
import engine.domain.net_bitstream;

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
    dirty_conn: u32[64] = [0; 64], // per-connection unacked dirty field bitmask!
}

root struct ReplicationState {
    objs:        RepObject[256] = [RepObject { .. }; 256],
    bytes_sent:  i64            = 0,
    fields_sent: i64            = 0,
    schema_version:       u32      = REPLICATION_SCHEMA_VERSION,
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
    if !ok_min || !ok_max || !ok_digest || peer_digest != REPLICATION_SCHEMA_DIGEST {
        rs.schema_compatible = false;
        rs.negotiated_schema_version = 0;
        return false;
    }
    return negotiate_schema(rs, peer_min, peer_max);
}

fn spawn_obj(rs: ReplicationState&, slot: i64, net_id: u32, pos: float3, rot: float4, health: i32, tags: u32) -> bool {
    if !valid_rep_slot(slot) { return false; }
    var obj = RepObject { active: true, net_id: net_id, pos: pos, rot: rot, health: health, tags: tags, .. };
    for c in MAX_CONNS { obj.dirty_conn[c] = FIELD_ALL; }
    rs.objs[slot] = obj;
    return true;
}

fn set_pos(rs: ReplicationState&, slot: i64, p: float3) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if length(p - rs.objs[slot].pos) > 0.002 {
        rs.objs[slot].pos = p;
        for c in MAX_CONNS { rs.objs[slot].dirty_conn[c] |= FIELD_POS; }
    }
}

fn set_rot(rs: ReplicationState&, slot: i64, q: float4) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    rs.objs[slot].rot = q;
    for c in MAX_CONNS { rs.objs[slot].dirty_conn[c] |= FIELD_ROT; }
}

fn set_health(rs: ReplicationState&, slot: i64, hp: i32) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if hp != rs.objs[slot].health {
        rs.objs[slot].health = hp;
        for c in MAX_CONNS { rs.objs[slot].dirty_conn[c] |= FIELD_HEALTH; }
    }
}

fn set_tags(rs: ReplicationState&, slot: i64, tags: u32) {
    if !valid_rep_slot(slot) || !rs.objs[slot].active { return; }
    if tags != rs.objs[slot].tags {
        rs.objs[slot].tags = tags;
        for c in MAX_CONNS { rs.objs[slot].dirty_conn[c] |= FIELD_TAGS; }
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

fn pack_delta(rs: ReplicationState&, conn_id: i64, out_bw: net_bitstream::BitWriter&) -> i64 {
    out_bw = net_bitstream::BitWriter { .. };
    if !valid_conn_id(conn_id) || !rs.schema_compatible ||
       rs.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       rs.schema_version != REPLICATION_SCHEMA_VERSION { return 0; }
    if dirty_object_count(rs, conn_id) <= 0 { return 0; }
    var sequence = rs.next_sequence[conn_id];
    if !valid_replication_sequence(sequence) { sequence = 1; }
    let baseline = rs.last_ack_sequence[conn_id];
    if !net_bitstream::write_bits(out_bw, rs.schema_version, 8) ||
       !net_bitstream::write_bits(out_bw, sequence, 32) ||
       !net_bitstream::write_bits(out_bw, baseline, 32) { return 0; }
    var packed: i64 = 0;
    for i in MAX_REP_OBJS {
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
            rs.fields_sent += 1;
        }
        if (mask & FIELD_ROT) != 0 {
            let _ = net_bitstream::write_quat_smallest3(out_bw, rs.objs[i].rot);
            rs.fields_sent += 1;
        }
        if (mask & FIELD_HEALTH) != 0 {
            let _ = net_bitstream::write_bits(out_bw, clamp(rs.objs[i].health, 0, 1023) as u32, 10);
            rs.fields_sent += 1;
        }
        if (mask & FIELD_TAGS) != 0 {
            let _ = net_bitstream::write_bits(out_bw, rs.objs[i].tags, 16);
            rs.fields_sent += 1;
        }
        packed += 1;
    }
    let _ = net_bitstream::write_bits(out_bw, 0, 1); // terminator
    rs.last_sent_sequence[conn_id] = sequence;
    rs.next_sequence[conn_id] = if sequence >= 4294967294 { 1 } else { sequence + 1 };
    rs.bytes_sent += net_bitstream::writer_bytes_used(out_bw);
    return packed;
}

fn ack_conn_sequence(rs: ReplicationState&, conn_id: i64, sequence: u32) -> bool {
    if !valid_conn_id(conn_id) || !valid_replication_sequence(sequence) { return false; }
    if sequence != rs.last_sent_sequence[conn_id] || sequence <= rs.last_ack_sequence[conn_id] { return false; }
    for i in MAX_REP_OBJS { rs.objs[i].dirty_conn[conn_id] = 0; }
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

// Apply received bit-packed delta packet onto client shadow `ReplicationState`.
fn apply_delta(dst: ReplicationState&, bw: const net_bitstream::BitWriter&) -> i64 {
    var br = net_bitstream::reader_from_writer(bw);
    let schema, ok_schema = net_bitstream::read_bits(br, 8);
    let sequence, ok_sequence = net_bitstream::read_bits(br, 32);
    let baseline, ok_baseline = net_bitstream::read_bits(br, 32);
    if !ok_schema || !ok_sequence || !ok_baseline || !dst.schema_compatible ||
       dst.negotiated_schema_version != REPLICATION_SCHEMA_VERSION ||
       dst.schema_version != REPLICATION_SCHEMA_VERSION ||
       schema != REPLICATION_SCHEMA_VERSION ||
       !valid_replication_sequence(sequence) || sequence <= dst.last_applied_sequence ||
       baseline > sequence || baseline > dst.last_applied_sequence { return 0; }
    var shadow = dst;
    var applied: i64 = 0;
    loop {
        let more, ok0 = net_bitstream::read_bits(br, 1);
        if !ok0 || more == 0 { break; }
        let slot_u, ok1 = net_bitstream::read_bits(br, 8);
        let mask, ok2 = net_bitstream::read_bits(br, 4);
        if !ok1 || !ok2 { break; }
        let slot = slot_u as i64;
        if !valid_rep_slot(slot) || mask == 0 || !valid_field_mask(mask) { break; }
        shadow.objs[slot].active = true;
        if (mask & FIELD_POS) != 0 {
            let px, o1 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            let py, o2 = net_bitstream::read_quantized_f32(br, -256.0, 256.0, 16);
            let pz, o3 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            if !(o1 && o2 && o3) { break; }
            shadow.objs[slot].pos = float3 { px, py, pz };
        }
        if (mask & FIELD_ROT) != 0 {
            let q, oq = net_bitstream::read_quat_smallest3(br);
            if !oq { break; }
            shadow.objs[slot].rot = q;
        }
        if (mask & FIELD_HEALTH) != 0 {
            let hp, oh = net_bitstream::read_bits(br, 10);
            if !oh { break; }
            shadow.objs[slot].health = hp as i32;
        }
        if (mask & FIELD_TAGS) != 0 {
            let tg, ot = net_bitstream::read_bits(br, 16);
            if !ot { break; }
            shadow.objs[slot].tags = tg;
        }
        applied += 1;
    }
    if br.error || applied <= 0 { return 0; }
    shadow.last_applied_sequence = sequence;
    shadow.last_applied_baseline = baseline;
    dst.objs = shadow.objs;
    dst.bytes_sent = shadow.bytes_sent;
    dst.fields_sent = shadow.fields_sent;
    dst.schema_version = shadow.schema_version;
    dst.next_sequence = shadow.next_sequence;
    dst.last_sent_sequence = shadow.last_sent_sequence;
    dst.last_ack_sequence = shadow.last_ack_sequence;
    dst.baseline_sequence = shadow.baseline_sequence;
    dst.last_applied_sequence = shadow.last_applied_sequence;
    dst.last_applied_baseline = shadow.last_applied_baseline;
    dst.peer_min_schema_version = shadow.peer_min_schema_version;
    dst.peer_max_schema_version = shadow.peer_max_schema_version;
    dst.negotiated_schema_version = shadow.negotiated_schema_version;
    dst.schema_compatible = shadow.schema_compatible;
    return applied;
}
