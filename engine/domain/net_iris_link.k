// Generation framing for Iris when a dedicated server reuses a client
// slot. The session owner supplies the expected binding. A datagram never
// selects a new generation, connection or world.
namespace net_iris_link;

import std;
import engine.domain.net_bitstream;

let LINK_MAGIC: u32 = 0x314c5249; // IRL1
let HELLO: u32 = 1;
let DATA: u32 = 2;
let ACK: u32 = 3;
let LINK_HEADER_BYTES: i64 = 12;

fn valid_binding(conn: i64, epoch: i64, generation: u32, kind: u32) -> bool
    ensures result == (conn >= 0 && conn < 64 && epoch >= 1 && epoch <= 65535 &&
                       generation > 0 && kind >= 1 && kind <= 3)
{
    return conn >= 0 && conn < 64 && epoch > 0 && epoch <= 65535 &&
           generation != 0 && kind >= HELLO && kind <= ACK;
}

fn payload_budget(budget: i64, generation: u32) -> i64
    requires budget > 0 && budget <= 1400
    ensures range: result >= 0 && result <= budget
    ensures base: generation != 0 || result == budget
    ensures fit: generation == 0 || budget <= 12 || result + 12 == budget
    ensures small: generation == 0 || budget > 12 || result == 0
{
    if generation == 0 { return budget; }
    if budget <= LINK_HEADER_BYTES { return 0; }
    return budget - LINK_HEADER_BYTES;
}

fn header(conn: i64, epoch: i64, generation: u32, kind: u32, out: net_bitstream::BitWriter&) -> bool {
    out = net_bitstream::BitWriter { .. };
    return valid_binding(conn,epoch,generation,kind) &&
           net_bitstream::write_bits(out,LINK_MAGIC,32) &&
           net_bitstream::write_bits(out,kind,8) &&
           net_bitstream::write_bits(out,conn as u32,8) &&
           net_bitstream::write_bits(out,epoch as u32,16) &&
           net_bitstream::write_bits(out,generation,32);
}

fn wrap(conn: i64, epoch: i64, generation: u32, kind: u32,
        body: const net_bitstream::BitWriter&, wire: net_bitstream::BitWriter&) -> bool {
    wire = net_bitstream::BitWriter { .. };
    if body.error || !net_bitstream::valid_packet_bits(body.bit_pos) ||
       body.bit_pos > net_bitstream::MAX_PACKET_BITS - 8*LINK_HEADER_BYTES { return false; }
    let len = net_bitstream::writer_bytes_used(body);
    if !net_bitstream::canonical_tail(body.bytes[len-1],body.bit_pos) ||
       !header(conn,epoch,generation,kind,wire) { return false; }
    for i in len { wire.bytes[LINK_HEADER_BYTES+i] = body.bytes[i]; }
    wire.bit_pos += body.bit_pos;
    return true;
}

// Byte-aligned receipt fields. Check framing before accessing the wire.
// Read explicitly in little-endian order, including unaligned offsets.
fn u16_at(wire: const net_bitstream::BitWriter&, off: i64) -> u32
    requires off >= 0 && off <= 1398
{
    return wire.bytes[off] | ((wire.bytes[off+1] as u32) << 8);
}

fn u32_at(wire: const net_bitstream::BitWriter&, off: i64) -> u32
    requires off >= 0 && off <= 1396
{
    return u16_at(wire,off) | (u16_at(wire,off+2) << 16);
}

fn matches_header(conn: i64, epoch: i64, generation: u32, kind: u32,
                  wire: const net_bitstream::BitWriter&) -> bool {
    return valid_binding(conn,epoch,generation,kind) && !wire.error &&
           net_bitstream::valid_packet_bits(wire.bit_pos) && wire.bit_pos > 8*LINK_HEADER_BYTES &&
           u32_at(wire,0) == LINK_MAGIC && wire.bytes[4] == kind && wire.bytes[5] == conn &&
           u16_at(wire,6) == epoch && u32_at(wire,8) == generation;
}

fn unwrap(conn: i64, epoch: i64, generation: u32, kind: u32,
          wire: const net_bitstream::BitWriter&, body: net_bitstream::BitWriter&) -> bool {
    body = net_bitstream::BitWriter { .. };
    if !matches_header(conn,epoch,generation,kind,wire) { return false; }
    let len = net_bitstream::writer_bytes_used(wire);
    if !net_bitstream::canonical_tail(wire.bytes[len-1],wire.bit_pos) { return false; }
    body.bit_pos = wire.bit_pos - 8*LINK_HEADER_BYTES;
    for i in len-LINK_HEADER_BYTES { body.bytes[i] = wire.bytes[LINK_HEADER_BYTES+i]; }
    return true;
}
