// Pure-K, KRun-safe Bit-Level Network Packet Codec:
// Exact 1..32-bit packing, ZigZag signed ints, bounded float quantization,
// and Smallest-Three 47-bit Quaternion compression (63.3% bandwidth savings).
namespace net_bitstream;

import std;
import vec;
import math;

let MAX_PACKET_BYTES: i64 = 1400;
let MAX_PACKET_BITS:  i64 = 11200; // 1400 * 8

// A transport envelope carries the exact bit length before the bounded payload.
// Keeping this codec beside the bit writer prevents each server path from
// inventing a subtly different packet framing rule.
fn valid_packet_bits(bits: i64) -> bool
    ensures result == (bits >= 1 && bits <= MAX_PACKET_BITS)
{
    return bits >= 1 && bits <= MAX_PACKET_BITS;
}

// Formal bit-width validator (native K verification target).
fn valid_bit_count(bits: i64) -> bool
    ensures result == (bits >= 1 && bits <= 32)
{
    return bits >= 1 && bits <= 32;
}

// Overflow-free bit-cursor advance guard (native K formal verification target).
fn can_advance_bits(bit_pos: i64, bits: i64, cap_bits: i64) -> bool
    requires bit_pos >= 0 && cap_bits >= 0 && cap_bits <= 11200
    ensures result == (bits >= 1 && bits <= 32 && bit_pos <= cap_bits && bits <= cap_bits - bit_pos)
{
    return bits >= 1 && bits <= 32 && bit_pos <= cap_bits && bits <= cap_bits - bit_pos;
}

// Formal quantized integer clamp (native K verification target).
fn clamp_quant_int(q: i64, max_q: i64) -> i64
    requires max_q >= 1 && max_q <= 16777215
    ensures result >= 0 && result <= max_q
{
    if q < 0 { return 0; }
    if q > max_q { return max_q; }
    return q;
}

struct BitWriter {
    bytes:   u8[1400] = [0; 1400],
    bit_pos: i64      = 0,
    error:   bool     = false,
}

struct BitReader {
    bytes:    u8[1400] = [0; 1400],
    bit_len:  i64      = 0,
    bit_pos:  i64      = 0,
    error:    bool     = false,
}

fn writer_bytes_used(bw: const BitWriter&) -> i64 {
    return (bw.bit_pos + 7) / 8;
}

fn valid_packet_extent(bits: i64, octets: i64) -> bool
    ensures exact: result == (octets > 0 && octets <= MAX_PACKET_BYTES &&
                              bits > (octets - 1) * 8 && bits <= octets * 8)
{
    if octets <= 0 || octets > MAX_PACKET_BYTES { return false; }
    return bits > (octets - 1) * 8 && bits <= octets * 8;
}

// Exact framing has only one representation. The writer fills the low bits
// first, so any unused bits in the final octet must be zero on the wire.
fn canonical_tail(last: u8, bits: i64) -> bool {
    if !valid_packet_bits(bits) { return false; }
    let used = (bits % 8) as u32;
    return used == 0 || ((last as u32) >> used) == 0;
}

// Encode a bitstream as [little-endian bit length, packed bytes].
// Empty, failed, and over-sized writers fail closed without emitting bytes.
fn encode_packet_bytes(bw: const BitWriter&, out: u8[>..]&) -> bool
{
    out.clear();
    if bw.error || !valid_packet_bits(bw.bit_pos) { return false; }
    let bits = bw.bit_pos;
    if !canonical_tail(bw.bytes[(bits-1)/8], bits) { return false; }
    out.push((bits & 255) as u8);
    out.push(((bits >> 8) & 255) as u8);
    out.push(((bits >> 16) & 255) as u8);
    out.push(((bits >> 24) & 255) as u8);
    let n = writer_bytes_used(bw);
    if n <= 0 || n > MAX_PACKET_BYTES { out.clear(); return false; }
    for i in n { out.push(bw.bytes[i]); }
    return true;
}

// Decode the exact envelope emitted by `encode_packet_bytes`.
// Trailing bytes are rejected so authenticated callers cannot smuggle an
// unaccounted extension past the replication decoder.
fn decode_packet_bytes(payload: const u8[:], out: BitWriter&) -> bool {
    out = BitWriter { .. };
    if payload.len < 4 { return false; }
    let bits: i64 = payload[0] | ((payload[1] as i64) << 8) |
                   ((payload[2] as i64) << 16) | ((payload[3] as i64) << 24);
    let n = payload.len - 4;
    if !valid_packet_extent(bits, n) { return false; }
    if !canonical_tail(payload[3+n], bits) { return false; }
    out.bit_pos = bits;
    for i in n { out.bytes[i] = payload[4 + i]; }
    return true;
}

fn reader_from_writer(bw: const BitWriter&) -> BitReader {
    let bits = clamp(bw.bit_pos, 0, MAX_PACKET_BITS);
    var br = BitReader { bit_len: bits, bit_pos: 0, error: false, .. };
    let n = min((bits + 7) / 8, MAX_PACKET_BYTES);
    for i in n { br.bytes[i] = bw.bytes[i]; }
    return br;
}

fn write_bits(bw: BitWriter&, val: u32, bits: i64) -> bool {
    if !can_advance_bits(bw.bit_pos, bits, MAX_PACKET_BITS) {
        bw.error = true;
        return false;
    }
    for i in bits {
        let bit = (val >> (i as u32)) & 1;
        let byte_i = bw.bit_pos / 8;
        let bit_i = (bw.bit_pos % 8) as u32;
        if bit != 0 {
            bw.bytes[byte_i] = bw.bytes[byte_i] | ((1 as u32 << bit_i) as u8);
        } else {
            bw.bytes[byte_i] = bw.bytes[byte_i] & (~((1 as u32 << bit_i) as u8));
        }
        bw.bit_pos += 1;
    }
    return true;
}

fn read_bits(br: BitReader&, bits: i64) -> u32, bool {
    if !can_advance_bits(br.bit_pos, bits, br.bit_len) {
        br.error = true;
        return 0, false;
    }
    var out: u32 = 0;
    for i in bits {
        let byte_i = br.bit_pos / 8;
        let bit_i = (br.bit_pos % 8) as u32;
        let b = ((br.bytes[byte_i] as u32) >> bit_i) & 1;
        out |= b << (i as u32);
        br.bit_pos += 1;
    }
    return out, true;
}

fn write_bool(bw: BitWriter&, v: bool) -> bool {
    return write_bits(bw, if v { 1 } else { 0 }, 1);
}

fn read_bool(br: BitReader&) -> bool, bool {
    let v, ok = read_bits(br, 1);
    return v != 0, ok;
}

fn zigzag_encode(v: i32) -> u32 {
    let uv = v as! u32;
    let mask = if v < 0 { 4294967295 as u32 } else { 0 as u32 };
    return (uv << 1) ^ mask;
}

fn zigzag_decode(u: u32) -> i32 {
    let half = (u >> 1) as! i32;
    let sign = if (u & 1) != 0 { -1 as i32 } else { 0 as i32 };
    return half ^ sign;
}

fn write_quantized_f32(bw: BitWriter&, val: f32, lo: f32, hi: f32, bits: i64) -> bool {
    if !is_finite(val) || !is_finite(lo) || !is_finite(hi) || hi <= lo {
        bw.error = true;
        return false;
    }
    let b = clamp(bits, 1, 24);
    let max_q: i64 = (1 << (b as u64)) - 1;
    let span = max(0.00001, hi - lo);
    let norm = clamp((val - lo) / span, 0.0, 1.0);
    let q = clamp_quant_int(round(norm * max_q) as i64, max_q);
    return write_bits(bw, q as u32, b);
}

fn read_quantized_f32(br: BitReader&, lo: f32, hi: f32, bits: i64) -> f32, bool {
    if !is_finite(lo) || !is_finite(hi) || hi <= lo {
        br.error = true;
        return 0.0, false;
    }
    let b = clamp(bits, 1, 24);
    let max_q: i64 = (1 << (b as u64)) - 1;
    let raw, ok = read_bits(br, b);
    if !ok { return lo, false; }
    let norm = (raw as f32) / max_q;
    return lo + norm * (hi - lo), true;
}

// Smallest-Three 47-bit Unit Quaternion Compression (2-bit largest index + 3x15-bit components).
fn write_quat_smallest3(bw: BitWriter&, q_in: float4) -> bool {
    let l = sqrt(q_in.x * q_in.x + q_in.y * q_in.y + q_in.z * q_in.z + q_in.w * q_in.w);
    let q = if l > 0.00001 {
        float4 { q_in.x / l, q_in.y / l, q_in.z / l, q_in.w / l }
    } else {
        float4 { 0.0, 0.0, 0.0, 1.0 }
    };
    let c: f32[4] = [q.x, q.y, q.z, q.w];
    var best: i64 = 3;
    var best_abs: f32 = abs(c[3]);
    for i in 3 {
        if abs(c[i]) > best_abs { best_abs = abs(c[i]); best = i; }
    }
    let sign: f32 = if c[best] < 0.0 { -1.0 } else { 1.0 };
    if !write_bits(bw, best as u32, 2) { return false; }
    let lim: f32 = 0.70710678;
    for i in 4 {
        if i == best { continue; }
        if !write_quantized_f32(bw, c[i] * sign, -lim, lim, 15) { return false; }
    }
    return true;
}

fn read_quat_smallest3(br: BitReader&) -> float4, bool {
    let best_u, ok0 = read_bits(br, 2);
    if !ok0 { return float4 { 0.0, 0.0, 0.0, 1.0 }, false; }
    let best = best_u as i64;
    let lim: f32 = 0.70710678;
    var c: f32[4] = [0.0; 4];
    var sum_sq: f32 = 0.0;
    for i in 4 {
        if i == best { continue; }
        let v, ok = read_quantized_f32(br, -lim, lim, 15);
        if !ok { return float4 { 0.0, 0.0, 0.0, 1.0 }, false; }
        c[i] = v;
        sum_sq += v * v;
    }
    c[best] = sqrt(max(0.0, 1.0 - sum_sq));
    return float4 { c[0], c[1], c[2], c[3] }, true;
}
