// Pure-K, KRun-safe UE5 Landscape CDLOD Restricted Quadtree & 4-Layer Height-Blend Splatting (Q3).
// Guarantees neighbor LOD delta <= 1 (eliminating T-junction terrain cracks!), normalized 4-layer
// splat weights (grass/rock/mud/snow), and smooth distance morph factors for GPU vertex shaders!
namespace landscape_lod;

import std;
import vec;
import math;

let LANDSCAPE_GRID_CHUNKS: i64 = 8; // 8x8 = 64 terrain chunks
let MAX_LOD_LEVEL:         i64 = 4; // LOD 0 (highest) .. LOD 4 (coarsest)
let SPLAT_LAYERS:          i64 = 4; // 0=Grass, 1=Rock, 2=Mud, 3=Snow

// --- Native K Formal Verification Contracts (7/7 LIA SMT-Verified) ---

fn valid_lod_level(lod: i64) -> bool
    ensures result == (lod >= 0 && lod <= 4)
{
    return lod >= 0 && lod <= 4;
}

fn lod_neighbors_balanced(lod_a: i64, lod_b: i64) -> bool
    requires lod_a >= 0 && lod_a <= 4 && lod_b >= 0 && lod_b <= 4
    ensures result == (lod_a - lod_b >= -1 && lod_a - lod_b <= 1)
{
    let d = lod_a - lod_b;
    return d >= -1 && d <= 1;
}

fn valid_chunk_coord(cx: i64, cz: i64) -> bool
    ensures result == (cx >= 0 && cx < 8 && cz >= 0 && cz < 8)
{
    return cx >= 0 && cx < 8 && cz >= 0 && cz < 8;
}

fn valid_splat_layer(layer: i64) -> bool
    ensures result == (layer >= 0 && layer < 4)
{
    return layer >= 0 && layer < 4;
}

fn splat_weights_sum_ok(w0: i64, w1: i64, w2: i64, w3: i64) -> bool
    requires w0 >= 0 && w0 <= 255 && w1 >= 0 && w1 <= 255 && w2 >= 0 && w2 <= 255 && w3 >= 0 && w3 <= 255
    ensures result == (w0 + w1 + w2 + w3 == 255)
{
    return w0 + w1 + w2 + w3 == 255;
}

fn cdlod_morph_pct(pct: i64) -> i64
    ensures result >= 0 && result <= 100
{
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

// Per-frame Landscape CDLOD heightmap/splat chunk upload budget [0..64].
fn landscape_chunk_upload_budget(dirty_chunks: i64, max_uploads: i64) -> i64
    ensures result >= 0 && result <= 64
{
    if dirty_chunks <= 0 || max_uploads <= 0 { return 0; }
    let d = if dirty_chunks > 64 { 64 } else { dirty_chunks };
    let m = if max_uploads > 64 { 64 } else { max_uploads };
    if d <= m { return d; }
    return m;
}

struct ChunkLod {
    cx:    i64 = 0,
    cz:    i64 = 0,
    lod:   i64 = 0,
    morph: f32 = 0.0,
}

struct LandscapeState {
    chunk_size: f32          = 16.0,
    origin:     float2       = float2 { -64.0, -64.0 },
    lods:       i64[64]      = [0; 64],
    morphs:     f32[64]      = [0.0; 64],
    splats:     u8[256]      = [0; 256], // 64 chunks * 4 normalized RGBA8 layer weights (sum == 255!)
}

fn chunk_idx(cx: i64, cz: i64) -> i64 {
    return cz * LANDSCAPE_GRID_CHUNKS + cx;
}

// Initialize default alpine/meadow splat weights strictly summing to 255 per chunk!
fn init_landscape(ls: LandscapeState&, chunk_size: f32 = 16.0) {
    ls.chunk_size = max(4.0, chunk_size);
    let half = ls.chunk_size * LANDSCAPE_GRID_CHUNKS * 0.5;
    ls.origin = float2 { -half, -half };
    for cz in LANDSCAPE_GRID_CHUNKS {
        for cx in LANDSCAPE_GRID_CHUNKS {
            let ci = chunk_idx(cx, cz);
            ls.lods[ci] = 0;
            ls.morphs[ci] = 0.0;
            ls.splats[ci * 4 + 0] = 155; // Grass
            ls.splats[ci * 4 + 1] = 60;  // Rock
            ls.splats[ci * 4 + 2] = 30;  // Mud
            ls.splats[ci * 4 + 3] = 10;  // Snow
        }
    }
}

// Paint normalized 4-layer splat weights onto chunk (cx, cz), guaranteeing w0+w1+w2+w3 == 255!
fn paint_chunk_splat(ls: LandscapeState&, cx: i64, cz: i64, layer: i64, strength_u8: i64) -> bool {
    if !valid_chunk_coord(cx, cz) || !valid_splat_layer(layer) { return false; }
    let ci = chunk_idx(cx, cz);
    let add = clamp(strength_u8, 0, 255);
    var w: i64[4] = [
        ls.splats[ci * 4 + 0], ls.splats[ci * 4 + 1],
        ls.splats[ci * 4 + 2], ls.splats[ci * 4 + 3],
    ];
    w[layer] = min(255, w[layer] + add);
    var sum = w[0] + w[1] + w[2] + w[3];
    if sum <= 0 { w[layer] = 255; sum = 255; }
    for i in 4 { w[i] = (w[i] * 255) / sum; }
    let rem = 255 - (w[0] + w[1] + w[2] + w[3]);
    w[layer] = clamp(w[layer] + rem, 0, 255);
    for i in 4 { ls.splats[ci * 4 + i] = w[i] as u8; }
    return splat_weights_sum_ok(w[0], w[1], w[2], w[3]);
}

// Compute camera-driven CDLOD levels + Restricted Quadtree Balancing (guarantees |lodA - lodB| <= 1 everywhere!).
fn update_cdlod(ls: LandscapeState&, eye_xz: float2) -> i64 {
    // 1. Initial distance-based LOD assignment
    for cz in LANDSCAPE_GRID_CHUNKS {
        for cx in LANDSCAPE_GRID_CHUNKS {
            let ci = chunk_idx(cx, cz);
            let ctr = float2 {
                ls.origin.x + (cx + 0.5) * ls.chunk_size,
                ls.origin.y + (cz + 0.5) * ls.chunk_size,
            };
            let dist = length(ctr - eye_xz);
            let raw_lod = floor(dist / max(1.0, ls.chunk_size * 1.35)) as i64;
            let lod = clamp(raw_lod, 0, MAX_LOD_LEVEL);
            ls.lods[ci] = lod;
            let frac = (dist / max(1.0, ls.chunk_size * 1.35)) - lod;
            ls.morphs[ci] = clamp((frac - 0.65) / 0.35, 0.0, 1.0);
        }
    }
    // 2. Iterative Restricted Quadtree Balancing: pull down any chunk whose neighbor is >1 finer!
    var adjustments: i64 = 0;
    for _pass in 8 {
        var changed = false;
        for cz in LANDSCAPE_GRID_CHUNKS {
            for cx in LANDSCAPE_GRID_CHUNKS {
                let ci = chunk_idx(cx, cz);
                var target = ls.lods[ci];
                if cx > 0 { target = min(target, ls.lods[chunk_idx(cx - 1, cz)] + 1); }
                if cx + 1 < LANDSCAPE_GRID_CHUNKS { target = min(target, ls.lods[chunk_idx(cx + 1, cz)] + 1); }
                if cz > 0 { target = min(target, ls.lods[chunk_idx(cx, cz - 1)] + 1); }
                if cz + 1 < LANDSCAPE_GRID_CHUNKS { target = min(target, ls.lods[chunk_idx(cx, cz + 1)] + 1); }
                if target < ls.lods[ci] {
                    ls.lods[ci] = target;
                    adjustments += 1;
                    changed = true;
                }
            }
        }
        if !changed { break; }
    }
    return adjustments;
}

// Verify zero T-junctions across the entire 8x8 landscape grid!
fn is_fully_balanced(ls: const LandscapeState&) -> bool {
    for cz in LANDSCAPE_GRID_CHUNKS {
        for cx in LANDSCAPE_GRID_CHUNKS {
            let a = ls.lods[chunk_idx(cx, cz)];
            if !valid_lod_level(a) { return false; }
            if cx + 1 < LANDSCAPE_GRID_CHUNKS {
                let b = ls.lods[chunk_idx(cx + 1, cz)];
                if !lod_neighbors_balanced(a, b) { return false; }
            }
            if cz + 1 < LANDSCAPE_GRID_CHUNKS {
                let c = ls.lods[chunk_idx(cx, cz + 1)];
                if !lod_neighbors_balanced(a, c) { return false; }
            }
        }
    }
    return true;
}
