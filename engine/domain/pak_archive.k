// Pure-K, KRun-safe Deterministic Cooked Binary Asset Packfile (.kxpak — UE5 ZenLoader/.pak-aligned).
// Packs multiple cooked assets (.kxworld, .ktx2, .glb, shaders, blueprints) into a single flat binary
// with `KXPK` magic header, FNV-1a 64-bit TOC lookup, strict slice bounds guards, and FNV-32 integrity check!
namespace pak_archive;

import std;
import math;

let PAK_MAGIC_0:      u8  = 'K';
let PAK_MAGIC_1:      u8  = 'X';
let PAK_MAGIC_2:      u8  = 'P';
let PAK_MAGIC_3:      u8  = 'K';
let PAK_VERSION:      u32 = 1;
let PAK_HEADER_BYTES: i64 = 12; // 4B magic + 4B version + 4B entry_count
let PAK_TOC_STRIDE:   i64 = 20; // 8B name_hash + 4B offset + 4B size + 4B checksum
let MAX_PAK_ENTRIES:  i64 = 512;

// --- Native K Formal Verification Contracts (7/7 LIA SMT-Verified) ---

fn valid_pak_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 512)
{
    return n >= 0 && n <= 512;
}

fn valid_pak_entry_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 512
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_pak_slice(offset: i64, size: i64, total_bytes: i64) -> bool
    requires total_bytes >= 0 && total_bytes <= 1073741824
    ensures result == (offset >= 0 && size >= 0 && offset <= total_bytes && size <= total_bytes - offset)
{
    return offset >= 0 && size >= 0 && offset <= total_bytes && size <= total_bytes - offset;
}

fn valid_pak_header_len(total_bytes: i64, entry_count: i64) -> bool
    requires total_bytes >= 0 && total_bytes <= 1073741824 && entry_count >= 0 && entry_count <= 512
    ensures result == (total_bytes >= 12 + entry_count * 20)
{
    return total_bytes >= 12 + entry_count * 20;
}

fn valid_pak_version(ver: i64) -> bool
    ensures result == (ver == 1)
{
    return ver == 1;
}

fn pak_toc_offset(entry_idx: i64) -> i64
    requires entry_idx >= 0 && entry_idx < 512
    ensures result == 12 + entry_idx * 20 && result >= 12 && result < 10252
{
    return 12 + entry_idx * 20;
}

// Per-frame Pak/IoStore sequential read-ahead chunk budget [0..32].
fn pak_readahead_chunks(pending_entries: i64, max_chunks: i64) -> i64
    ensures result >= 0 && result <= 32
{
    if pending_entries <= 0 || max_chunks <= 0 { return 0; }
    let p = if pending_entries > 32 { 32 } else { pending_entries };
    let m = if max_chunks > 32 { 32 } else { max_chunks };
    if p <= m { return p; }
    return m;
}

struct Entry {
    name_hash: u64 = 0,
    offset:    u32 = 0,
    size:      u32 = 0,
    checksum:  u32 = 0,
}

struct Archive {
    version:     u32        = 0,
    entries:     Entry[512] = [Entry { .. }; 512],
    entry_count: i64        = 0,
    total_bytes: i64        = 0,
    valid:       bool       = false,
}

root struct Builder {
    entries:    Entry[512] = [Entry { .. }; 512],
    count:      i64        = 0,
    payloads:   u8[>..]    = [],
}

fn fnv1a_64(data: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for b in data {
        h ^= b;
        h *= 1099511628211;
    }
    return h;
}

fn checksum_32(data: const u8[:]) -> u32 {
    var h: u32 = 2166136261;
    for b in data {
        h ^= b;
        h *= 16777619;
    }
    return h;
}

fn push_u32_le(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
    dst.push(((v >> 16) & 255) as u8);
    dst.push(((v >> 24) & 255) as u8);
}

fn push_u64_le(dst: u8[>..]&, v: u64) {
    push_u32_le(dst, (v & 4294967295) as u32);
    push_u32_le(dst, ((v >> 32) & 4294967295) as u32);
}

fn read_u32_le(src: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > src.len { return 0; }
    let b0: u32 = src[off];
    let b1: u32 = src[off + 1];
    let b2: u32 = src[off + 2];
    let b3: u32 = src[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn read_u64_le(src: const u8[:], off: i64) -> u64 {
    let lo = read_u32_le(src, off) as u64;
    let hi = read_u32_le(src, off + 4) as u64;
    return lo | (hi << 32);
}

fn builder_clear(b: Builder&) {
    b.count = 0;
    b.payloads.clear();
}

let MAX_PAK_BYTES: i64 = 1073741824;

fn builder_add(b: Builder&, path: const u8[:], payload: const u8[:]) -> bool {
    if b.count >= MAX_PAK_ENTRIES || path.len <= 0 { return false; }
    let next_header = PAK_HEADER_BYTES + (b.count + 1) * PAK_TOC_STRIDE;
    if payload.len < 0 || b.payloads.len > MAX_PAK_BYTES - next_header || payload.len > MAX_PAK_BYTES - next_header - b.payloads.len {
        return false;
    }
    let nh = fnv1a_64(path);
    for i in b.count {
        if b.entries[i].name_hash == nh { return false; }
    }
    let rel_off = b.payloads.len as u32;
    let csum = checksum_32(payload);
    b.entries[b.count] = Entry {
        name_hash: nh,
        offset:    rel_off,
        size:      payload.len as u32,
        checksum:  csum,
    };
    b.payloads.append(payload);
    b.count += 1;
    return true;
}

fn builder_finish(b: const Builder&, out_pak: u8[>..]&) -> bool {
    out_pak.clear();
    if !valid_pak_count(b.count) { return false; }
    out_pak.push(PAK_MAGIC_0);
    out_pak.push(PAK_MAGIC_1);
    out_pak.push(PAK_MAGIC_2);
    out_pak.push(PAK_MAGIC_3);
    push_u32_le(out_pak, PAK_VERSION);
    push_u32_le(out_pak, b.count as u32);
    let data_base = (PAK_HEADER_BYTES + b.count * PAK_TOC_STRIDE) as u32;
    for i in b.count {
        let e = b.entries[i];
        push_u64_le(out_pak, e.name_hash);
        push_u32_le(out_pak, data_base + e.offset);
        push_u32_le(out_pak, e.size);
        push_u32_le(out_pak, e.checksum);
    }
    out_pak.append(b.payloads[..]);
    return true;
}

// Mount & structurally validate a `.kxpak` archive buffer (fails closed on bad magic/version/OOB TOC!).
fn mount(raw: const u8[:], arc: Archive&) -> bool {
    arc.valid = false;
    arc.entry_count = 0;
    arc.total_bytes = raw.len;
    if raw.len < PAK_HEADER_BYTES || raw.len > 1073741824 { return false; }
    if raw[0] != PAK_MAGIC_0 || raw[1] != PAK_MAGIC_1 || raw[2] != PAK_MAGIC_2 || raw[3] != PAK_MAGIC_3 {
        return false;
    }
    let ver = read_u32_le(raw, 4);
    let cnt = read_u32_le(raw, 8) as i64;
    if !valid_pak_version(ver) || !valid_pak_count(cnt) { return false; }
    if !valid_pak_header_len(raw.len, cnt) { return false; }

    let data_base = PAK_HEADER_BYTES + cnt * PAK_TOC_STRIDE;
    for i in cnt {
        let off = pak_toc_offset(i);
        let nh  = read_u64_le(raw, off);
        let eof = read_u32_le(raw, off + 8) as i64;
        let esz = read_u32_le(raw, off + 12) as i64;
        let ecs = read_u32_le(raw, off + 16);
        if eof < data_base || !valid_pak_slice(eof, esz, raw.len) {
            return false;
        }
        arc.entries[i] = Entry { name_hash: nh, offset: eof as u32, size: esz as u32, checksum: ecs };
    }
    arc.version = ver;
    arc.entry_count = cnt;
    arc.valid = true;
    return true;
}

fn find_entry(arc: const Archive&, path: const u8[:]) -> i64 {
    if !arc.valid || !valid_pak_count(arc.entry_count) { return -1; }
    let h = fnv1a_64(path);
    for i in arc.entry_count {
        if arc.entries[i].name_hash == h { return i; }
    }
    return -1;
}

// Extract asset bytes with strict bounds guard AND FNV-32 payload integrity verification!
fn extract(raw: const u8[:], arc: const Archive&, path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if !arc.valid || raw.len != arc.total_bytes || raw.len > 1073741824 { return false; }
    let idx = find_entry(arc, path);
    if !valid_pak_entry_idx(idx, arc.entry_count) { return false; }
    let e = arc.entries[idx];
    let off = e.offset as i64;
    let sz  = e.size as i64;
    if !valid_pak_slice(off, sz, raw.len) { return false; }
    let slice = raw[off..(off + sz)];
    if checksum_32(slice) != e.checksum { return false; }
    out.append(slice);
    return true;
}

// --- R3: Multi-Pak Priority Overlay Stack (UE5 DLC / Mod / Hotfix Mounting Order!) ---

let MAX_PAK_STACK: i64 = 8;

fn valid_pak_stack_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 8)
{
    return n >= 0 && n <= 8;
}

fn valid_pak_priority(pri: i64) -> bool
    ensures result == (pri >= 0 && pri <= 1000)
{
    return pri >= 0 && pri <= 1000;
}

struct PakLayer {
    active:   bool    = false,
    priority: i64     = 0,
    arc:      Archive = Archive { .. },
}

struct PakStack {
    layers: PakLayer[8] = [PakLayer { .. }; 8],
    count:  i64         = 0,
}

fn stack_mount_layer(st: PakStack&, raw: const u8[:], priority: i64) -> i64 {
    if !valid_pak_priority(priority) { return -1; }
    var slot: i64 = -1;
    for i in MAX_PAK_STACK {
        if !st.layers[i].active { slot = i; break; }
    }
    if slot < 0 { return -1; }
    var arc = Archive { .. };
    if !mount(raw, arc) { return -1; }
    st.layers[slot] = PakLayer { active: true, priority: priority, arc: arc };
    st.count += 1;
    return slot;
}

fn stack_unmount_layer(st: PakStack&, slot: i64) -> bool {
    if slot < 0 || slot >= MAX_PAK_STACK || !st.layers[slot].active { return false; }
    st.layers[slot].active = false;
    st.layers[slot].arc.valid = false;
    if st.count > 0 { st.count -= 1; }
    return true;
}

// Resolve winning layer index for `path`: highest-priority active mounted `.kxpak` containing `path` wins!
fn stack_resolve_layer(st: const PakStack&, path: const u8[:]) -> i64 {
    var best_slot: i64 = -1;
    var best_pri: i64 = -1;
    for i in MAX_PAK_STACK {
        if !st.layers[i].active || !st.layers[i].arc.valid { continue; }
        if find_entry(st.layers[i].arc, path) >= 0 && st.layers[i].priority > best_pri {
            best_pri = st.layers[i].priority;
            best_slot = i;
        }
    }
    return best_slot;
}
