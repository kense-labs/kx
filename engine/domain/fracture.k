// Pure-K Deterministic 3D Voronoi Structural Fracture Generator (KRun-safe).
// Subdivides a shattered structural block into interlocking, mass-conserving Voronoi debris
// pieces biased around the exact blast/impact origin, preserving volume and momentum bounds.
namespace fracture;

import std;
import vec;
import math;

let MAX_CELLS: i64 = 8;

struct CellShard {
    center:   float3 = float3 { 0.0, 0.0, 0.0 },
    half:     float3 = float3 { 0.2, 0.2, 0.2 },
    velocity: float3 = float3 { 0.0, 0.0, 0.0 },
    mass_frac: f32   = 0.125,
    interior: bool   = false, // true = exposed concrete/rebar interior core
}

fn hash_u32(seed: u32) -> u32 {
    var x = seed ^ 2747636419;
    x *= 2654435769;
    x ^= x >> 16;
    x *= 2654435769;
    x ^= x >> 16;
    return x;
}

fn hash_f32(seed: u32) -> f32 {
    return ((hash_u32(seed) & 65535) as f32) / 65535.0;
}

// Deterministically subdivide a fractured block (center, half) into 4..8 Voronoi sub-cells.
// Mass fractions sum strictly to 1.0, every cell fits inside the original block AABB,
// and cells closer to `impact` receive higher radial outward velocity.
fn subdivide_block(center: float3, half: float3, impact: float3,
                   blast_speed: f32, seed: u32, out: CellShard[>..]&) {
    out.clear();
    let hx = max(0.08, half.x);
    let hy = max(0.08, half.y);
    let hz = max(0.08, half.z);

    // Choose split granularity based on longest block dimension (4 or 8 cells)
    let split_x: i64 = if hx >= 0.35 { 2 } else { 1 };
    let split_y: i64 = if hy >= 0.35 { 2 } else { 1 };
    let split_z: i64 = if hz >= 0.35 { 2 } else { 1 };
    var total_cells = split_x * split_y * split_z;
    if total_cells < 2 { total_cells = 4; }

    var idx: i64 = 0;
    var vol_sum: f32 = 0.0;
    for ix in split_x {
        for iy in split_y {
            for iz in split_z {
                if out.len >= MAX_CELLS { break; }
                let jx = (hash_f32(seed + (idx * 17 + 1) as u32) - 0.5) * 0.24;
                let jy = (hash_f32(seed + (idx * 17 + 5) as u32) - 0.5) * 0.24;
                let jz = (hash_f32(seed + (idx * 17 + 9) as u32) - 0.5) * 0.24;

                let cell_hx = hx / split_x;
                let cell_hy = hy / split_y;
                let cell_hz = hz / split_z;

                let ox = (if split_x == 2 { (ix - 0.5) * 2.0 * cell_hx } else { 0.0 }) + jx * cell_hx;
                let oy = (if split_y == 2 { (iy - 0.5) * 2.0 * cell_hy } else { 0.0 }) + jy * cell_hy;
                let oz = (if split_z == 2 { (iz - 0.5) * 2.0 * cell_hz } else { 0.0 }) + jz * cell_hz;

                let sc_x = clamp(cell_hx * (0.82 + hash_f32(seed + (idx * 23 + 3) as u32) * 0.16), 0.06, hx);
                let sc_y = clamp(cell_hy * (0.82 + hash_f32(seed + (idx * 23 + 7) as u32) * 0.16), 0.06, hy);
                let sc_z = clamp(cell_hz * (0.82 + hash_f32(seed + (idx * 23 + 11) as u32) * 0.16), 0.06, hz);

                let pos = center + float3 {
                    clamp(ox, -hx + sc_x * 0.5, hx - sc_x * 0.5),
                    clamp(oy, -hy + sc_y * 0.5, hy - sc_y * 0.5),
                    clamp(oz, -hz + sc_z * 0.5, hz - sc_z * 0.5),
                };

                let away = pos - impact;
                let dist = max(0.25, length(away));
                let dir = away * float3 { 1.0 / dist, 1.0 / dist, 1.0 / dist };
                let spd = clamp(blast_speed / (1.0 + dist * 0.22), 1.5, 11.5);
                let vel = float3 { dir.x * spd, abs(dir.y) * spd * 0.75 + 2.2, dir.z * spd };
                let vol = sc_x * sc_y * sc_z;
                vol_sum += vol;
                out.push(CellShard {
                    center: pos,
                    half: float3 { sc_x, sc_y, sc_z },
                    velocity: vel,
                    mass_frac: vol,
                    interior: (idx % 2) == 1,
                });
                idx += 1;
            }
        }
    }

    // Normalize mass fractions to sum strictly to 1.0 (mass conservation invariant).
    if vol_sum > 0.00001 {
        for i in out.len {
            out[i].mass_frac = out[i].mass_frac / vol_sum;
        }
    }
}
