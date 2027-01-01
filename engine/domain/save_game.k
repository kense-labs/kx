// Pure-K, KRun-safe Versioned Binary SaveGame Checkpoint Codec (UE5 USaveGame-aligned, R3).
// Supports v1 -> v2 automatic schema migration, deterministic little-endian serialization,
// GAS attribute/tag persistence, player transform, and FNV-32 tamper detection!
namespace save_game;

import std;
import vec;
import math;

let SAVE_MAGIC_0:    u8  = 'K';
let SAVE_MAGIC_1:    u8  = 'X';
let SAVE_MAGIC_2:    u8  = 'S';
let SAVE_MAGIC_3:    u8  = 'V';
let SAVE_VER_V1:     i64 = 1;
let SAVE_VER_CUR:    i64 = 2;
let MAX_SAVE_SLOTS:  i64 = 16;
let MAX_SAVE_ATTRS:  i64 = 8;
let SAVE_V1_BYTES:   i64 = 48; // 4B magic + 4B ver + 4B slot + 12B pos + 4B yaw + 4B health + 4B score + 8B tags + 4B checksum = 44..48B
let SAVE_V2_BYTES:   i64 = 64; // V1 + 4B stamina + 4B chapter + 4B flags + 4B checksum

// --- Native K Formal Verification Contracts (7/7 LIA SMT-Verified) ---

fn valid_save_slot(slot: i64) -> bool
    ensures result == (slot >= 0 && slot < 16)
{
    return slot >= 0 && slot < 16;
}

fn valid_save_version(ver: i64) -> bool
    ensures result == (ver >= 1 && ver <= 2)
{
    return ver >= 1 && ver <= 2;
}

fn needs_save_migration(ver: i64) -> bool
    requires ver >= 1 && ver <= 2
    ensures result == (ver < 2)
{
    return ver < 2;
}

fn valid_save_attr_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 8)
{
    return n >= 0 && n <= 8;
}

fn valid_save_payload_len(len: i64, ver: i64) -> bool
    requires len >= 0 && len <= 65536 && ver >= 1 && ver <= 2
    ensures result == ((ver == 1 && len >= 48) || (ver == 2 && len >= 64))
{
    return (ver == 1 && len >= 48) || (ver == 2 && len >= 64);
}

fn clamp_save_health_pct(hp: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if hp < 0 { return 0; }
    if hp > 100 { return 100; }
    return hp;
}

// Safe autosave ring-slot rotation strictly within [0..ring_slots-1].
fn next_autosave_slot(cur_slot: i64, ring_slots: i64) -> i64
    requires cur_slot >= 0 && cur_slot < MAX_SAVE_SLOTS && ring_slots >= 1 && ring_slots <= MAX_SAVE_SLOTS
    ensures result >= 0 && result < ring_slots
{
    let nxt = cur_slot + 1;
    if nxt >= ring_slots { return 0; }
    return nxt;
}

struct SaveData {
    version:     i64    = SAVE_VER_CUR,
    slot_id:     i64    = 0,
    player_pos:  float3 = float3 { 0.0, 0.0, 0.0 },
    player_yaw:  f32    = 0.0,
    health_pct:  i64    = 100,
    score:       i64    = 0,
    gas_tags:    u64    = 0,
    stamina_pct: i64    = 100, // Added in V2 (migrated default = 100 from V1!)
    chapter_id:  i64    = 1,   // Added in V2 (migrated default = 1 from V1!)
    flags:       u32    = 0,   // Added in V2
    migrated:    bool   = false,
}

fn fnv32(data: const u8[:]) -> u32 {
    var h: u32 = 2166136261;
    for b in data {
        h ^= b;
        h *= 16777619;
    }
    return h;
}

fn push_u32(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
    dst.push(((v >> 16) & 255) as u8);
    dst.push(((v >> 24) & 255) as u8);
}

fn push_i32(dst: u8[>..]&, v: i64) {
    let bits: u32 = (v & 4294967295) as u32;
    push_u32(dst, bits);
}

fn read_u32(src: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > src.len { return 0; }
    let b0: u32 = src[off];
    let b1: u32 = src[off + 1];
    let b2: u32 = src[off + 2];
    let b3: u32 = src[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn read_i32(src: const u8[:], off: i64) -> i64 {
    let u = read_u32(src, off) as i64;
    return if u >= 2147483648 { u - 4294967296 } else { u };
}

// Encode SaveData into versioned binary buffer (supports both V1 legacy fixture & V2 current!)
fn encode_version(sd: const SaveData&, ver: i64, out: u8[>..]&) -> bool {
    out.clear();
    if !valid_save_version(ver) || !valid_save_slot(sd.slot_id) { return false; }
    if !is_finite(sd.player_pos.x) || !is_finite(sd.player_pos.y) || !is_finite(sd.player_pos.z) || !is_finite(sd.player_yaw) {
        return false;
    }
    if abs(sd.player_pos.x) > 2000000.0 || abs(sd.player_pos.y) > 2000000.0 || abs(sd.player_pos.z) > 2000000.0 || abs(sd.player_yaw) > 2000000.0 {
        return false;
    }
    if sd.score < -2147483648 || sd.score > 2147483647 { return false; }
    out.push(SAVE_MAGIC_0); out.push(SAVE_MAGIC_1);
    out.push(SAVE_MAGIC_2); out.push(SAVE_MAGIC_3);
    push_u32(out, ver as u32);
    push_u32(out, sd.slot_id as u32);
    // Millimeter-quantized position + milli-radian yaw for bit-exact deterministic save/load!
    push_i32(out, round(sd.player_pos.x * 1000.0) as i64);
    push_i32(out, round(sd.player_pos.y * 1000.0) as i64);
    push_i32(out, round(sd.player_pos.z * 1000.0) as i64);
    push_i32(out, round(sd.player_yaw * 1000.0) as i64);
    push_i32(out, clamp_save_health_pct(sd.health_pct));
    push_i32(out, sd.score);
    push_u32(out, (sd.gas_tags & 4294967295) as u32);
    push_u32(out, ((sd.gas_tags >> 32) & 4294967295) as u32);
    if ver == SAVE_VER_V1 {
        let cs = fnv32(out[..]);
        push_u32(out, cs);
        return out.len == SAVE_V1_BYTES;
    }
    push_i32(out, clamp(sd.stamina_pct, 0, 100));
    push_i32(out, max(1, sd.chapter_id));
    push_u32(out, sd.flags);
    push_u32(out, 0); // reserved alignment pad
    let cs = fnv32(out[..]);
    push_u32(out, cs);
    return out.len == SAVE_V2_BYTES;
}

fn encode(sd: const SaveData&, out: u8[>..]&) -> bool {
    return encode_version(sd, SAVE_VER_CUR, out);
}

// Decode & verify FNV-32 integrity; automatically migrates V1 saves to V2 without data loss!
fn decode(raw: const u8[:], out: SaveData&) -> bool {
    if raw.len < SAVE_V1_BYTES || raw.len > 65536 { return false; }
    if raw[0] != SAVE_MAGIC_0 || raw[1] != SAVE_MAGIC_1 || raw[2] != SAVE_MAGIC_2 || raw[3] != SAVE_MAGIC_3 {
        return false;
    }
    let ver = read_u32(raw, 4) as i64;
    let slot = read_u32(raw, 8) as i64;
    if !valid_save_version(ver) || !valid_save_slot(slot) || !valid_save_payload_len(raw.len, ver) {
        return false;
    }
    let body_len = if ver == SAVE_VER_V1 { SAVE_V1_BYTES - 4 } else { SAVE_V2_BYTES - 4 };
    let expected_cs = read_u32(raw, body_len);
    if fnv32(raw[..body_len]) != expected_cs { return false; }

    let px = (read_i32(raw, 12) as f32) * 0.001;
    let py = (read_i32(raw, 16) as f32) * 0.001;
    let pz = (read_i32(raw, 20) as f32) * 0.001;
    let yaw = (read_i32(raw, 24) as f32) * 0.001;
    let hp = clamp_save_health_pct(read_i32(raw, 28));
    let sc = read_i32(raw, 32);
    let t_lo = read_u32(raw, 36) as u64;
    let t_hi = read_u32(raw, 40) as u64;

    out = SaveData {
        version: SAVE_VER_CUR,
        slot_id: slot,
        player_pos: float3 { px, py, pz },
        player_yaw: yaw,
        health_pct: hp,
        score: sc,
        gas_tags: t_lo | (t_hi << 32),
        stamina_pct: 100,
        chapter_id: 1,
        flags: 0,
        migrated: needs_save_migration(ver),
    };
    if ver == SAVE_VER_CUR {
        out.stamina_pct = clamp(read_i32(raw, 44), 0, 100);
        out.chapter_id  = max(1, read_i32(raw, 48));
        out.flags       = read_u32(raw, 52);
    }
    return true;
}
