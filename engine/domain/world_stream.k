// Pure-K World Partition Cell Streamer & Double-Precision Origin Rebasing (KRun-safe).
// Partitions multi-kilometer worlds into 64m x 64m spatial cells with load/unload hysteresis
// and converts f64 absolute world coordinates into jitter-free f32 camera-local coordinates.
namespace world_stream;

import std;
import vec;
import math;

let CELL_SIZE:    f64 = 64.0;
let MAX_RESIDENT: i64 = 64;

let HLOD_FULL:     i32 = 0; // dist <= 1: full detail meshes & physics
let HLOD_MED:      i32 = 1; // dist == 2: medium LOD meshes
let HLOD_PROXY:    i32 = 2; // dist == 3: merged HLOD proxy imposter
let HLOD_UNLOADED: i32 = 3; // dist > 3: evicted from resident memory

// Deterministic HLOD tier selector for World Partition cells (native K formal verification target).
fn select_cell_hlod(dist_cells: i64) -> i32
    requires dist_cells >= 0
    ensures result >= 0 && result <= 3
{
    if dist_cells <= 1 { return HLOD_FULL; }
    if dist_cells == 2 { return HLOD_MED; }
    if dist_cells == 3 { return HLOD_PROXY; }
    return HLOD_UNLOADED;
}

// Formal LWC origin rebase threshold predicate (native K SMT target):
// Triggers atomic floating-origin rebasing iff horizontal drift exceeds threshold meters.
fn needs_origin_rebase(abs_dx_m: i64, abs_dz_m: i64, thresh_m: i64) -> bool
    requires abs_dx_m >= 0 && abs_dz_m >= 0 && thresh_m > 0 && thresh_m <= 10000
    ensures result == (abs_dx_m > thresh_m || abs_dz_m > thresh_m)
{
    return abs_dx_m > thresh_m || abs_dz_m > thresh_m;
}

// Formal World Partition HLOD visibility selector (native K SMT target):
// Full/Med tiers draw detailed cell meshes; Proxy tier draws merged HLOD imposters; Unloaded draws neither.
fn hlod_batch_visible(hlod_tier: i64, is_proxy: bool) -> bool
    requires hlod_tier >= 0 && hlod_tier <= 3
    ensures result == ((hlod_tier <= 1 && !is_proxy) || (hlod_tier == 2 && is_proxy))
{
    if hlod_tier <= 1 { return !is_proxy; }
    if hlod_tier == 2 { return is_proxy; }
    return false;
}

struct CellId {
    cx: i64 = 0,
    cz: i64 = 0,
}

struct WorldPos64 {
    x: f64 = 0.0,
    y: f64 = 0.0,
    z: f64 = 0.0,
}

root struct Streamer {
    origin:        WorldPos64  = WorldPos64 { .. },
    load_radius:   i64         = 2, // Load cells within Chebyshev distance <= 2 (5x5 = 25 cells)
    unload_radius: i64         = 3, // Hysteresis: unload only once distance > 3
    resident:      CellId[>..] = [],
    hlod_tiers:    i32[>..]    = [], // HLOD tier per resident cell (0=FULL, 1=MED, 2=PROXY)
    to_load:       CellId[>..] = [],
    to_unload:     CellId[>..] = [],
    rebases:       i64         = 0,
}

fn cell_of(p: WorldPos64) -> CellId {
    return CellId {
        cx: floor(p.x / CELL_SIZE) as i64,
        cz: floor(p.z / CELL_SIZE) as i64,
    };
}

fn chebyshev(a: CellId, b: CellId) -> i64 {
    let dx = if a.cx >= b.cx { a.cx - b.cx } else { b.cx - a.cx };
    let dz = if a.cz >= b.cz { a.cz - b.cz } else { b.cz - a.cz };
    return if dx >= dz { dx } else { dz };
}

fn has_cell(s: const Streamer&, id: CellId) -> bool {
    for c in s.resident {
        if c.cx == id.cx && c.cz == id.cz { return true; }
    }
    return false;
}

// Convert double-precision global world coordinate to jitter-free f32 relative to current floating origin.
fn to_local_f32(s: const Streamer&, p: WorldPos64) -> float3 {
    return float3 {
        (p.x - s.origin.x) as f32,
        (p.y - s.origin.y) as f32,
        (p.z - s.origin.z) as f32,
    };
}

// Direct Camera-Relative f64 Large World Coordinate (LWC) projection:
// Subtracting camera_pos_f64 in 64-bit precision before converting to f32 eliminates precision jitter
// even 100+ km from world origin (identical pixel output to rendering at origin!).
fn camera_relative_f32(world_pos: WorldPos64, camera_pos: WorldPos64) -> float3 {
    return float3 {
        (world_pos.x - camera_pos.x) as f32,
        (world_pos.y - camera_pos.y) as f32,
        (world_pos.z - camera_pos.z) as f32,
    };
}

// Update active streaming cell set and floating-origin rebasing around camera/focus position.
fn update(s: Streamer&, focus: WorldPos64) {
    s.to_load.clear();
    s.to_unload.clear();

    // Floating-origin rebase when focus drifts > 256m from current local origin (eliminates f32 precision jitter!)
    let dx = focus.x - s.origin.x;
    let dz = focus.z - s.origin.z;
    if dx * dx + dz * dz > 256.0 * 256.0 {
        s.origin = WorldPos64 {
            x: floor(focus.x / CELL_SIZE) * CELL_SIZE,
            y: 0.0,
            z: floor(focus.z / CELL_SIZE) * CELL_SIZE,
        };
        s.rebases += 1;
    }

    let center = cell_of(focus);

    // 1. Evict cells outside unload_radius (hysteresis prevents thrashing on cell borders)
    var keep: i64 = 0;
    for i in s.resident.len {
        let c = s.resident[i];
        if chebyshev(c, center) > s.unload_radius {
            s.to_unload.push(c);
        } else {
            if keep != i { s.resident[keep] = c; }
            keep += 1;
        }
    }
    s.resident.resize(keep, CellId { .. });

    // 2. Load cells inside load_radius up to MAX_RESIDENT cap
    let r = clamp(s.load_radius, 0, 3);
    var dz_i = -r;
    while dz_i <= r {
        var dx_i = -r;
        while dx_i <= r {
            let cid = CellId { cx: center.cx + dx_i, cz: center.cz + dz_i };
            if !has_cell(s, cid) && s.resident.len < MAX_RESIDENT {
                s.resident.push(cid);
                s.to_load.push(cid);
            }
            dx_i += 1;
        }
        dz_i += 1;
    }

    // 3. Recompute deterministic HLOD tier for every resident cell
    s.hlod_tiers.clear();
    for c in s.resident {
        s.hlod_tiers.push(select_cell_hlod(chebyshev(c, center)));
    }
}
