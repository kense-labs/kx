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
