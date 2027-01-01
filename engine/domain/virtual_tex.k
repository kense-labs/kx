// Pure-K UE5 Streaming Virtual Texturing (SVT) Physical Tile Atlas & LRU Feedback Scheduler.
// Manages a bounded 4096x4096 physical tile atlas (32x32 = 1,024 tiles of 128x128 px) with
// per-frame upload budget throttling so 4K/8K textures stream smoothly with zero VRAM spikes!
namespace virtual_tex;

import std;

let VT_ATLAS_TILES_X: i64 = 32;
let VT_ATLAS_TILES_Y: i64 = 32;
let VT_PHYS_SLOTS:    i64 = 1024; // 32 * 32
let VT_TILE_PX:       i64 = 128;
let VT_ATLAS_PX:      i64 = 4096;
let VT_MAX_UPLOAD_PER_FRAME: i64 = 8;
let VT_MAX_MIP:       i64 = 12;

// Formal physical tile slot validator (native K SMT target).
fn valid_phys_slot(slot: i64) -> bool
    ensures result == (slot >= 0 && slot < 1024)
{
    return slot >= 0 && slot < 1024;
}

// Formal physical atlas pixel bounds proof: guaranteed inside [0, 4096 - 128] (native K SMT target).
fn slot_origin_x(slot: i64) -> i64
    requires slot >= 0 && slot < 1024
    ensures result >= 0 && result <= 3968
{
    let tx = slot - (slot / 32) * 32;
    return tx * 128;
}

fn slot_origin_y(slot: i64) -> i64
    requires slot >= 0 && slot < 1024
    ensures result >= 0 && result <= 3968
{
    let ty = slot / 32;
    return ty * 128;
}

struct TileKey {
    tex_id: i32 = -1,
    mip:    i32 = 0,
    tx:     i32 = 0,
    ty:     i32 = 0,
}

fn key_eq(a: TileKey, b: TileKey) -> bool {
    return a.tex_id == b.tex_id && a.mip == b.mip && a.tx == b.tx && a.ty == b.ty;
}

struct PhysTile {
    resident:      bool    = false,
    key:           TileKey = TileKey { .. },
    last_frame:    i64     = 0,
    fence_serial:  i64     = 0,
    source_digest: u64     = 0,
}

struct UploadTask {
    slot: i64     = -1,
    key:  TileKey = TileKey { .. },
}

struct PageCache {
    slots:          PhysTile[1024] = [PhysTile { .. }; 1024],
    frame_idx:      i64            = 0,
    uploads_budget: i64            = VT_MAX_UPLOAD_PER_FRAME,
    uploads_used:   i64            = 0,
    hits:              i64            = 0,
    misses:            i64            = 0,
    evictions:         i64            = 0,
    corrupt_fallbacks: i64            = 0,
}

fn reset(c: PageCache&) {
    for i in VT_PHYS_SLOTS { c.slots[i] = PhysTile { .. }; }
    c.frame_idx = 0;
    c.uploads_used = 0;
    c.hits = 0;
    c.misses = 0;
    c.evictions = 0;
}

fn begin_frame(c: PageCache&, max_uploads: i64 = VT_MAX_UPLOAD_PER_FRAME) {
    c.frame_idx += 1;
    c.uploads_budget = max(1, min(64, max_uploads));
    c.uploads_used = 0;
}

// Process a virtual tile request from GPU feedback buffer:
// Returns (phys_slot, needs_gpu_copy). Respects per-frame upload budget to avoid frame hitches!
fn request_tile(c: PageCache&, key: TileKey) -> i64, bool {
    if key.tex_id < 0 { return -1, false; }
    for i in VT_PHYS_SLOTS {
        if c.slots[i].resident && key_eq(c.slots[i].key, key) {
            c.slots[i].last_frame = c.frame_idx;
            c.hits += 1;
            return i, false;
        }
    }
    if c.uploads_used >= c.uploads_budget {
        return -1, false; // Deferred to next frame (fallback to coarser mip!)
    }

    var chosen: i64 = -1;
    var oldest: i64 = c.frame_idx + 1;
    for i in VT_PHYS_SLOTS {
        if !c.slots[i].resident { chosen = i; break; }
        if c.slots[i].last_frame < oldest {
            oldest = c.slots[i].last_frame;
            chosen = i;
        }
    }
    if !valid_phys_slot(chosen) { return -1, false; }
    if c.slots[chosen].resident { c.evictions += 1; }
    c.slots[chosen] = PhysTile { resident: true, key: key, last_frame: c.frame_idx };
    c.uploads_used += 1;
    c.misses += 1;
    return chosen, true;
}

// Pack a resident slot into a single u32 Virtual Page Table entry: bit 31 = valid, [15..8]=ty, [7..0]=tx.
fn pack_page_table_entry(slot: i64) -> u32 {
    if !valid_phys_slot(slot) { return 0; }
    let tx = (slot - (slot / 32) * 32) as u32;
    let ty = (slot / 32) as u32;
    return (1 << 31) | (ty << 8) | tx;
}

// Formal GPU feedback word index guard (native K SMT target).
fn valid_feedback_idx(idx: i64, cap: i64) -> bool
    requires cap >= 0 && cap <= 4096
    ensures result == (idx >= 0 && idx < cap)
{
    return idx >= 0 && idx < cap;
}

// Decode packed GPU SVT feedback word: [31:24]=tex_id+1 (0=empty), [23:16]=mip, [15:8]=ty, [7:0]=tx.
fn decode_feedback_word(word: u32) -> TileKey, bool {
    let tid_p1 = ((word >> 24) & 255) as i32;
    if tid_p1 <= 0 { return TileKey { .. }, false; }
    return TileKey {
        tex_id: tid_p1 - 1,
        mip:    ((word >> 16) & 15) as i32,
        tx:     (word & 255) as i32,
        ty:     ((word >> 8) & 255) as i32,
    }, true;
}

// Encode a GPU SVT feedback word (for CPU tests & shader convention alignment).
fn encode_feedback_word(k: TileKey) -> u32 {
    if k.tex_id < 0 || k.tex_id > 254 { return 0; }
    let t = ((k.tex_id + 1) & 255) as u32;
    let m = (k.mip & 15) as u32;
    let y = (k.ty & 255) as u32;
    let x = (k.tx & 255) as u32;
    return (t << 24) | (m << 16) | (y << 8) | x;
}

// Formal SVT tile border-padding validator (native K SMT target):
// Ensures bilinear border padding never eats more than half a physical tile width.
fn valid_tile_border_px(tile_px: i64, border_px: i64) -> bool
    ensures result == (tile_px >= 16 && tile_px <= 256 && border_px >= 0 && border_px <= 64 && border_px * 4 < tile_px)
{
    return tile_px >= 16 && tile_px <= 256 && border_px >= 0 && border_px <= 64 && border_px * 4 < tile_px;
}

// Formal SVT physical atlas pixel origin proof (native K SMT target):
// For a 32x32 grid of 64px tiles (2048x2048 atlas), guarantees pixel offset lies strictly in [0, 2048).
fn svt_atlas_offset_x(slot: i64) -> i64
    requires slot >= 0 && slot < 1024
    ensures result >= 0 && result < 2048
{
    let col = slot - (slot / 32) * 32;
    return col * 64;
}

// Deduplicate GPU feedback words and schedule physical tile uploads within per-frame budget!
fn consume_gpu_feedback(c: PageCache&, words: const u32[:], out_uploads: UploadTask[>..]&) -> i64 {
    out_uploads.clear();
    let lim = min(words.len, 4096);
    for i in lim {
        let w = words[i];
        if w == 0 { continue; }
        let key, ok = decode_feedback_word(w);
        if !ok { continue; }
        let slot, need = request_tile(c, key);
        if valid_phys_slot(slot) && need {
            out_uploads.push(UploadTask { slot: slot, key: key });
        }
    }
    return out_uploads.len;
}

// Build RGBA8 indirection lookup table (16x16 virtual tiles for a given `tex_id`, mip 0)
// where R=phys_tx, G=phys_ty, B=mip, A=255 (resident) or 0 (fallback to coarsest resident mip).
fn build_indirection_rgba8(c: const PageCache&, tex_id: i32, grid_dim: i64, out_rgba: u8[>..]&) {
    let dim = clamp(grid_dim, 1, 32);
    out_rgba.clear();
    out_rgba.resize(dim * dim * 4, 0);
    // Find coarsest resident fallback tile for this virtual texture
    var fb_tx: u8 = 0;
    var fb_ty: u8 = 0;
    var fb_mip: i32 = -1;
    for i in VT_PHYS_SLOTS {
        if c.slots[i].resident && c.slots[i].key.tex_id == tex_id && c.slots[i].key.mip > fb_mip {
            fb_mip = c.slots[i].key.mip;
            fb_tx = (i - (i / 32) * 32) as u8;
            fb_ty = (i / 32) as u8;
        }
    }
    if fb_mip >= 0 {
        for p in (dim * dim) {
            out_rgba[p * 4 + 0] = fb_tx;
            out_rgba[p * 4 + 1] = fb_ty;
            out_rgba[p * 4 + 2] = fb_mip as u8;
            out_rgba[p * 4 + 3] = 128; // Fallback mip resident
        }
    }
    for i in VT_PHYS_SLOTS {
        if !c.slots[i].resident || c.slots[i].key.tex_id != tex_id || c.slots[i].key.mip != 0 { continue; }
        let vx = c.slots[i].key.tx as i64;
        let vy = c.slots[i].key.ty as i64;
        if vx < 0 || vx >= dim || vy < 0 || vy >= dim { continue; }
        let p = (vy * dim + vx) * 4;
        out_rgba[p + 0] = (i - (i / 32) * 32) as u8;
        out_rgba[p + 1] = (i / 32) as u8;
        out_rgba[p + 2] = 0;
        out_rgba[p + 3] = 255; // Exact mip-0 tile resident
    }
}

// --- Tile Manifest Admission with Digest, Fence Owner, and Corrupt-Tile Coarser-Mip Fallback ---

fn valid_vt_mip(mip: i64) -> bool
    ensures result == (mip >= 0 && mip <= VT_MAX_MIP)
{
    return mip >= 0 && mip <= VT_MAX_MIP;
}

struct TileManifestEntry {
    key:           TileKey = TileKey { .. },
    source_digest: u64     = 0,
    fence_serial:  i64     = 0,
    corrupt:       bool    = false,
}

// Admit a tile with digest/corruption checks. Corrupt or zero-digest tiles fail closed
// and fall back to a coarser mip level while recording `corrupt_fallbacks`.
fn admit_tile_checked(c: PageCache&, entry: TileManifestEntry) -> i64, bool {
    let mip_i64: i64 = entry.key.mip;
    if !valid_vt_mip(mip_i64) || entry.key.tex_id < 0 { return -1, false; }
    if entry.corrupt || entry.source_digest == 0 {
        c.corrupt_fallbacks += 1;
        let fb_mip = min(VT_MAX_MIP, mip_i64 + 1) as i32;
        let fb_key = TileKey {
            tex_id: entry.key.tex_id,
            mip:    fb_mip,
            tx:     entry.key.tx / 2,
            ty:     entry.key.ty / 2,
        };
        return request_tile(c, fb_key);
    }
    let slot, needs_copy = request_tile(c, entry.key);
    if valid_phys_slot(slot) {
        c.slots[slot].source_digest = entry.source_digest;
        c.slots[slot].fence_serial = entry.fence_serial;
    }
    return slot, needs_copy;
}
