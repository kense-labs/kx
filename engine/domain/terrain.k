// Pure-K deformable crater heightfield terrain model (KRun-compatible).
namespace terrain;

import std;
import vec;
import math;

let GRID:      i64 = 48;          // 48 x 48 height samples
let CELLS:     i64 = 2304;        // GRID * GRID
let CELL_SIZE: f32 = 1.6;         // meters per grid step (75.2m x 75.2m arena)
let HALF_SPAN: f32 = 37.6;        // (GRID - 1) * CELL_SIZE * 0.5
let MIN_H:     f32 = -4.5;
let MAX_H:     f32 = 4.5;

root struct Field {
    heights:      f32[>..] = [],
    scorch:       f32[>..] = [],
    crater_count: i64      = 0,
    dirty:        bool     = true,
}

// Bounds-checked flat index for (gx, gz). Returns -1 if out of range.
fn cell_index(gx: i64, gz: i64) -> i64 {
    if gx < 0 || gx >= GRID || gz < 0 || gz >= GRID { return -1; }
    return gz * GRID + gx;
}

fn grid_x_world(gx: i64) -> f32 {
    return gx * CELL_SIZE - HALF_SPAN;
}

fn grid_z_world(gz: i64) -> f32 {
    return gz * CELL_SIZE - HALF_SPAN;
}

fn init(f: Field&) {
    f.heights.clear();
    f.scorch.clear();
    f.heights.resize(CELLS, 0.0);
    f.scorch.resize(CELLS, 0.0);
    f.crater_count = 0;
    f.dirty = true;
}

// Carve a Frostbite-style blast crater with a smooth concave bowl, subtle raised rim,
// and persistent scorch darkening.
fn deform_crater(f: Field&, wx: f32, wz: f32, radius: f32, depth: f32) -> i64 {
    if f.heights.len != CELLS || radius <= 0.1 || depth <= 0.01 { return 0; }
    let r = clamp(radius, 0.5, 16.0);
    let d = clamp(depth, 0.05, 2.8);
    let rim_r = r * 1.32;
    let gx0 = clamp(trunc((wx - rim_r + HALF_SPAN) / CELL_SIZE) as i64 - 1, 0, GRID - 1);
    let gx1 = clamp(trunc((wx + rim_r + HALF_SPAN) / CELL_SIZE) as i64 + 1, 0, GRID - 1);
    let gz0 = clamp(trunc((wz - rim_r + HALF_SPAN) / CELL_SIZE) as i64 - 1, 0, GRID - 1);
    let gz1 = clamp(trunc((wz + rim_r + HALF_SPAN) / CELL_SIZE) as i64 + 1, 0, GRID - 1);

    var modified: i64 = 0;
    var gz = gz0;
    while gz <= gz1 {
        let pz = grid_z_world(gz);
        var gx = gx0;
        while gx <= gx1 {
            let px = grid_x_world(gx);
            let dx = px - wx;
            let dz = pz - wz;
            let dist = sqrt(dx * dx + dz * dz);
            let idx = cell_index(gx, gz);
            if idx >= 0 && dist < rim_r {
                if dist < r {
                    let t = dist / r;
                    let bowl = (0.5 + 0.5 * cos(t * 3.14159265)) * d;
                    f.heights[idx] = clamp(f.heights[idx] - bowl, MIN_H, MAX_H);
                    let burn = clamp((1.0 - t) * 1.15, 0.0, 1.0);
                    f.scorch[idx] = max(f.scorch[idx], burn);
                    modified += 1;
                } else {
                    let rt = (dist - r) / (rim_r - r);
                    let rim = sin(rt * 3.14159265) * d * 0.14;
                    f.heights[idx] = clamp(f.heights[idx] + rim, MIN_H, MAX_H);
                    f.scorch[idx] = max(f.scorch[idx], (1.0 - rt) * 0.35);
                    modified += 1;
                }
            }
            gx += 1;
        }
        gz += 1;
    }
    if modified > 0 {
        f.crater_count += 1;
        f.dirty = true;
    }
    return modified;
}

fn height_at_grid(f: const Field&, gx: i64, gz: i64) -> f32 {
    let cx = clamp(gx, 0, GRID - 1);
    let cz = clamp(gz, 0, GRID - 1);
    let idx = cell_index(cx, cz);
    if idx < 0 || idx >= f.heights.len { return 0.0; }
    return f.heights[idx];
}

fn sample_height(f: const Field&, wx: f32, wz: f32) -> f32 {
    if f.heights.len != CELLS { return 0.0; }
    let fx = clamp((wx + HALF_SPAN) / CELL_SIZE, 0.0, GRID - 1);
    let fz = clamp((wz + HALF_SPAN) / CELL_SIZE, 0.0, GRID - 1);
    let x0 = clamp(floor(fx) as i64, 0, GRID - 2);
    let z0 = clamp(floor(fz) as i64, 0, GRID - 2);
    let tx = clamp(fx - x0, 0.0, 1.0);
    let tz = clamp(fz - z0, 0.0, 1.0);
    let h00 = height_at_grid(f, x0, z0);
    let h10 = height_at_grid(f, x0 + 1, z0);
    let h01 = height_at_grid(f, x0, z0 + 1);
    let h11 = height_at_grid(f, x0 + 1, z0 + 1);
    let hx0 = h00 + (h10 - h00) * tx;
    let hx1 = h01 + (h11 - h01) * tx;
    return hx0 + (hx1 - hx0) * tz;
}

fn sample_normal(f: const Field&, gx: i64, gz: i64) -> float3 {
    let hl = height_at_grid(f, gx - 1, gz);
    let hr = height_at_grid(f, gx + 1, gz);
    let hd = height_at_grid(f, gx, gz - 1);
    let hu = height_at_grid(f, gx, gz + 1);
    return normalize(float3 { hl - hr, 2.0 * CELL_SIZE, hd - hu });
}

// --- Chunked Large-World Deformable Terrain (arbitrary km-scale worlds + dirty-chunk sync) ---

let CHUNK_RES:     i64 = 64;   // 64 x 64 samples per chunk (4096 samples)
let CHUNK_CELLS:   i64 = 4096;
let MAX_CHUNKS_1D: i64 = 32;   // up to 32 x 32 chunks (1024 chunks, e.g. 2km x 2km @ 1m)
let DIRTY_RENDER:  u32 = 1;
let DIRTY_PHYSICS: u32 = 2;
let DIRTY_NAV:     u32 = 4;
let DIRTY_AI_GRID: u32 = 8;
let DIRTY_ALL:     u32 = 15;

// Bounds-checked local chunk sample index (native K formal verification target).
fn chunk_sample_index(lx: i64, lz: i64) -> i64
    ensures result == -1 || (result >= 0 && result < 4096)
{
    if lx < 0 || lx >= 64 || lz < 0 || lz >= 64 { return -1; }
    return lz * 64 + lx;
}

// Bounds-checked global grid index for chunked terrain (native K formal verification target).
fn chunk_id_checked(cx: i64, cz: i64, chunks_x: i64, chunks_z: i64) -> i64
    requires chunks_x > 0 && chunks_x <= 32 && chunks_z > 0 && chunks_z <= 32
    ensures result == -1 || (result >= 0 && result < 1024)
{
    if cx < 0 || cx >= chunks_x || cz < 0 || cz >= chunks_z { return -1; }
    return cz * chunks_x + cx;
}

root struct ChunkedField {
    chunks_x:    i64       = 0,
    chunks_z:    i64       = 0,
    cell_size:   f32       = 1.0,
    origin_x:    f32       = 0.0,
    origin_z:    f32       = 0.0,
    min_h:       f32       = -32.0,
    max_h:       f32       = 128.0,
    heights:     f32[>..]  = [], // flat [chunk_id * CHUNK_CELLS + lz * CHUNK_RES + lx]
    splat_mat:   u8[>..]   = [], // primary surface material ID per sample
    dirty_masks: u32[>..]  = [], // per-chunk dirty flags (DIRTY_RENDER | PHYSICS | NAV | AI_GRID)
    version:     i64       = 0,
}

fn chunked_init(f: ChunkedField&, chunks_x: i64, chunks_z: i64, cell_size: f32 = 1.0,
                origin_x: f32 = 0.0, origin_z: f32 = 0.0) -> bool {
    if chunks_x <= 0 || chunks_x > MAX_CHUNKS_1D || chunks_z <= 0 || chunks_z > MAX_CHUNKS_1D {
        return false;
    }
    f.chunks_x = chunks_x;
    f.chunks_z = chunks_z;
    f.cell_size = max(0.25, cell_size);
    f.origin_x = origin_x;
    f.origin_z = origin_z;
    let total_chunks = chunks_x * chunks_z;
    let total_samples = total_chunks * CHUNK_CELLS;
    f.heights.clear();
    f.splat_mat.clear();
    f.dirty_masks.clear();
    f.heights.resize(total_samples, 0.0);
    f.splat_mat.resize(total_samples, 0);
    f.dirty_masks.resize(total_chunks, DIRTY_ALL);
    f.version = 1;
    return true;
}

fn chunked_flat_index(f: const ChunkedField&, gx: i64, gz: i64) -> i64, i64 {
    let gw = f.chunks_x * CHUNK_RES;
    let gh = f.chunks_z * CHUNK_RES;
    if gx < 0 || gx >= gw || gz < 0 || gz >= gh { return -1, -1; }
    let cx = gx / CHUNK_RES;
    let cz = gz / CHUNK_RES;
    let lx = gx % CHUNK_RES;
    let lz = gz % CHUNK_RES;
    let cid = cz * f.chunks_x + cx;
    let lidx = chunk_sample_index(lx, lz);
    if lidx < 0 { return -1, -1; }
    return cid * CHUNK_CELLS + lidx, cid;
}

fn chunked_sample_height(f: const ChunkedField&, wx: f32, wz: f32) -> f32 {
    if f.chunks_x <= 0 || f.chunks_z <= 0 { return 0.0; }
    let gw = f.chunks_x * CHUNK_RES;
    let gh = f.chunks_z * CHUNK_RES;
    let fx = clamp((wx - f.origin_x) / f.cell_size, 0.0, gw - 1);
    let fz = clamp((wz - f.origin_z) / f.cell_size, 0.0, gh - 1);
    let x0 = clamp(floor(fx) as i64, 0, gw - 2);
    let z0 = clamp(floor(fz) as i64, 0, gh - 2);
    let tx = clamp(fx - x0, 0.0, 1.0);
    let tz = clamp(fz - z0, 0.0, 1.0);
    let i00, _ = chunked_flat_index(f, x0, z0);
    let i10, _ = chunked_flat_index(f, x0 + 1, z0);
    let i01, _ = chunked_flat_index(f, x0, z0 + 1);
    let i11, _ = chunked_flat_index(f, x0 + 1, z0 + 1);
    let h00 = if i00 >= 0 { f.heights[i00] } else { 0.0 };
    let h10 = if i10 >= 0 { f.heights[i10] } else { 0.0 };
    let h01 = if i01 >= 0 { f.heights[i01] } else { 0.0 };
    let h11 = if i11 >= 0 { f.heights[i11] } else { 0.0 };
    let hx0 = h00 + (h10 - h00) * tx;
    let hx1 = h01 + (h11 - h01) * tx;
    return hx0 + (hx1 - hx0) * tz;
}

// Generic radial height stamp (negative delta = excavate/crater, positive = raise berm/hill).
fn chunked_deform_stamp(f: ChunkedField&, wx: f32, wz: f32, radius: f32, delta_h: f32,
                        rim_ratio: f32 = 0.0, paint_mat: i64 = -1) -> i64 {
    if f.chunks_x <= 0 || f.chunks_z <= 0 || radius <= 0.05 { return 0; }
    let gw = f.chunks_x * CHUNK_RES;
    let gh = f.chunks_z * CHUNK_RES;
    let outer_r = if rim_ratio > 0.01 { radius * 1.35 } else { radius };
    let gx0 = clamp(trunc((wx - outer_r - f.origin_x) / f.cell_size) as i64 - 1, 0, gw - 1);
    let gx1 = clamp(trunc((wx + outer_r - f.origin_x) / f.cell_size) as i64 + 1, 0, gw - 1);
    let gz0 = clamp(trunc((wz - outer_r - f.origin_z) / f.cell_size) as i64 - 1, 0, gh - 1);
    let gz1 = clamp(trunc((wz + outer_r - f.origin_z) / f.cell_size) as i64 + 1, 0, gh - 1);
    var modified: i64 = 0;
    var gz = gz0;
    while gz <= gz1 {
        let pz = f.origin_z + gz * f.cell_size;
        var gx = gx0;
        while gx <= gx1 {
            let px = f.origin_x + gx * f.cell_size;
            let dist = sqrt((px - wx) * (px - wx) + (pz - wz) * (pz - wz));
            if dist < outer_r {
                let flat, cid = chunked_flat_index(f, gx, gz);
                if flat >= 0 && cid >= 0 {
                    if dist < radius {
                        let t = dist / radius;
                        let w = 0.5 + 0.5 * cos(t * 3.14159265);
                        f.heights[flat] = clamp(f.heights[flat] + delta_h * w, f.min_h, f.max_h);
                        if paint_mat >= 0 && paint_mat < 256 { f.splat_mat[flat] = paint_mat as u8; }
                    } else if rim_ratio > 0.01 {
                        let rt = (dist - radius) / max(0.01, outer_r - radius);
                        let rw = sin(rt * 3.14159265) * (-delta_h) * rim_ratio;
                        f.heights[flat] = clamp(f.heights[flat] + rw, f.min_h, f.max_h);
                    }
                    f.dirty_masks[cid] |= DIRTY_ALL;
                    modified += 1;
                }
            }
            gx += 1;
        }
        gz += 1;
    }
    if modified > 0 { f.version += 1; }
    return modified;
}

// Generic polyline spline terrain carving/raising (channels, roads, trenches, earthworks, riverbeds).
fn chunked_deform_spline(f: ChunkedField&, pts: const float2[:], half_width: f32,
                         delta_h: f32, berm_ratio: f32 = 0.15, paint_mat: i64 = -1) -> i64 {
    if pts.len < 2 || half_width <= 0.05 || f.chunks_x <= 0 { return 0; }
    var total_mod: i64 = 0;
    let step = max(0.25, half_width * 0.45);
    for i in pts.len - 1 {
        let a = pts[i];
        let b = pts[i + 1];
        let dx = b.x - a.x;
        let dz = b.y - a.y;
        let seg_len = sqrt(dx * dx + dz * dz);
        let n_steps = max(1, floor(seg_len / step) as i64);
        for s in n_steps + 1 {
            let u = (s as f32) / n_steps;
            total_mod += chunked_deform_stamp(f, a.x + dx * u, a.y + dz * u, half_width, delta_h, berm_ratio, paint_mat);
        }
    }
    return total_mod;
}

fn chunked_consume_dirty(f: ChunkedField&, mask: u32, out_chunk_ids: i64[>..]&) -> i64 {
    out_chunk_ids.clear();
    for cid in f.dirty_masks.len {
        if (f.dirty_masks[cid] & mask) != 0 {
            out_chunk_ids.push(cid);
            f.dirty_masks[cid] &= ~mask;
        }
    }
    return out_chunk_ids.len;
}
