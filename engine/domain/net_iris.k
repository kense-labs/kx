// Pure-K UE5 Iris-Class Reflection-Driven Bit-Packed Delta Property Replication (KRun-safe).
// Tracks per-object dirty field bitmasks per connection and packs only mutated fields via `net_bitstream`
// (quantized positions, 47-bit smallest-three quaternions, health/tags) with Ack baseline recovery!
namespace net_iris;

import std;
import vec;
import math;
import engine.domain.net_bitstream;

let MAX_REP_OBJS:  i64 = 256;
let MAX_CONNS:     i64 = 8;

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

struct RepObject {
    active:     bool   = false,
    net_id:     u32    = 0,
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    rot:        float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    health:     i32    = 100,
    tags:       u32    = 0,
    dirty_conn: u32[8] = [0; 8], // per-connection unacked dirty field bitmask!
}

root struct ReplicationState {
    objs:        RepObject[256] = [RepObject { .. }; 256],
    bytes_sent:  i64            = 0,
    fields_sent: i64            = 0,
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
fn pack_delta(rs: ReplicationState&, conn_id: i64, out_bw: net_bitstream::BitWriter&) -> i64 {
    out_bw = net_bitstream::BitWriter { .. };
    if conn_id < 0 || conn_id >= MAX_CONNS { return 0; }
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
    rs.bytes_sent += net_bitstream::writer_bytes_used(out_bw);
    return packed;
}

// Clear dirty bits on connection Ack (on packet drop, leave dirty bits set so next packet auto-resends!).
fn ack_conn(rs: ReplicationState&, conn_id: i64) {
    if conn_id < 0 || conn_id >= MAX_CONNS { return; }
    for i in MAX_REP_OBJS { rs.objs[i].dirty_conn[conn_id] = 0; }
}

// Apply received bit-packed delta packet onto client shadow `ReplicationState`.
fn apply_delta(dst: ReplicationState&, bw: const net_bitstream::BitWriter&) -> i64 {
    var br = net_bitstream::reader_from_writer(bw);
    var applied: i64 = 0;
    loop {
        let more, ok0 = net_bitstream::read_bits(br, 1);
        if !ok0 || more == 0 { break; }
        let slot_u, ok1 = net_bitstream::read_bits(br, 8);
        let mask, ok2 = net_bitstream::read_bits(br, 4);
        if !ok1 || !ok2 { break; }
        let slot = slot_u as i64;
        if !valid_rep_slot(slot) { break; }
        dst.objs[slot].active = true;
        if (mask & FIELD_POS) != 0 {
            let px, o1 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            let py, o2 = net_bitstream::read_quantized_f32(br, -256.0, 256.0, 16);
            let pz, o3 = net_bitstream::read_quantized_f32(br, -512.0, 512.0, 16);
            if !(o1 && o2 && o3) { break; }
            dst.objs[slot].pos = float3 { px, py, pz };
        }
        if (mask & FIELD_ROT) != 0 {
            let q, oq = net_bitstream::read_quat_smallest3(br);
            if !oq { break; }
            dst.objs[slot].rot = q;
        }
        if (mask & FIELD_HEALTH) != 0 {
            let hp, oh = net_bitstream::read_bits(br, 10);
            if !oh { break; }
            dst.objs[slot].health = hp as i32;
        }
        if (mask & FIELD_TAGS) != 0 {
            let tg, ot = net_bitstream::read_bits(br, 16);
            if !ot { break; }
            dst.objs[slot].tags = tg;
        }
        applied += 1;
    }
    return applied;
}
