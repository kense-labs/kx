// Pure-K, KRun-safe Generic 2D Scalar Influence Fields & Team Visibility/Exploration Grids.
// Game-agnostic spatial reasoning substrate: influence/heat/density maps, LOS raycasting,
// Fog-of-War / sensor visibility bitmasks, and GPU texture export helpers.
namespace ai_grid;

import std;
import vec;
import math;

let MAX_GRID_DIM:   i64 = 256;
let MAX_GRID_CELLS: i64 = 65536;

let VIS_UNSEEN:   u8 = 0;
let VIS_EXPLORED: u8 = 1;
let VIS_VISIBLE:  u8 = 2;

// Bounds-checked 2D grid index (native K formal verification target).
fn cell_index(gx: i64, gz: i64, w: i64, h: i64) -> i64
    requires w > 0 && w <= 256 && h > 0 && h <= 256
    ensures result == -1 || (result >= 0 && result < 65536)
{
    if gx < 0 || gx >= w || gz < 0 || gz >= h { return -1; }
    return gz * w + gx;
}

root struct ScalarField {
    w:         i64      = 0,
    h:         i64      = 0,
    cell_size: f32      = 2.0,
    origin_x:  f32      = 0.0,
    origin_z:  f32      = 0.0,
    values:    f32[>..] = [],
    scratch:   f32[>..] = [],
}

fn scalar_init(f: ScalarField&, w: i64, h: i64, cell_size: f32 = 2.0,
               origin_x: f32 = 0.0, origin_z: f32 = 0.0) -> bool {
    if w <= 0 || w > MAX_GRID_DIM || h <= 0 || h > MAX_GRID_DIM { return false; }
    f.w = w;
    f.h = h;
    f.cell_size = max(0.25, cell_size);
    f.origin_x = origin_x;
    f.origin_z = origin_z;
    f.values.clear();
    f.scratch.clear();
    f.values.resize(w * h, 0.0);
    f.scratch.resize(w * h, 0.0);
    return true;
}

fn scalar_clear(f: ScalarField&) {
    for i in f.values.len { f.values[i] = 0.0; }
}

fn scalar_world_to_cell(f: const ScalarField&, wx: f32, wz: f32) -> i64, i64 {
    let gx = floor((wx - f.origin_x) / f.cell_size) as i64;
    let gz = floor((wz - f.origin_z) / f.cell_size) as i64;
    return gx, gz;
}

fn scalar_stamp_radial(f: ScalarField&, wx: f32, wz: f32, radius: f32, strength: f32) {
    if f.w <= 0 || f.h <= 0 || radius <= 0.05 { return; }
    let x0 = clamp(floor((wx - radius - f.origin_x) / f.cell_size) as i64, 0, f.w - 1);
    let x1 = clamp(floor((wx + radius - f.origin_x) / f.cell_size) as i64, 0, f.w - 1);
    let z0 = clamp(floor((wz - radius - f.origin_z) / f.cell_size) as i64, 0, f.h - 1);
    let z1 = clamp(floor((wz + radius - f.origin_z) / f.cell_size) as i64, 0, f.h - 1);
    var gz = z0;
    while gz <= z1 {
        let pz = f.origin_z + (gz + 0.5) * f.cell_size;
        var gx = x0;
        while gx <= x1 {
            let px = f.origin_x + (gx + 0.5) * f.cell_size;
            let d = sqrt((px - wx) * (px - wx) + (pz - wz) * (pz - wz));
            if d < radius {
                let idx = cell_index(gx, gz, f.w, f.h);
                if idx >= 0 {
                    let falloff = 1.0 - (d / radius);
                    f.values[idx] += strength * falloff;
                }
            }
            gx += 1;
        }
        gz += 1;
    }
}

// 4-neighbor isotropic diffusion + exponential decay step for dynamic influence/heat/scent maps.
fn scalar_diffuse_decay(f: ScalarField&, diffuse: f32, decay: f32) {
    if f.w <= 0 || f.h <= 0 || f.values.len != f.w * f.h { return; }
    if f.scratch.len != f.values.len { f.scratch.resize(f.values.len, 0.0); }
    let df = clamp(diffuse, 0.0, 0.5);
    let keep = clamp(1.0 - decay, 0.0, 1.0);
    for gz in f.h {
        for gx in f.w {
            let idx = cell_index(gx, gz, f.w, f.h);
            let c = f.values[idx];
            var sum: f32 = 0.0;
            var cnt: f32 = 0.0;
            if gx > 0       { sum += f.values[idx - 1];   cnt += 1.0; }
            if gx + 1 < f.w { sum += f.values[idx + 1];   cnt += 1.0; }
            if gz > 0       { sum += f.values[idx - f.w]; cnt += 1.0; }
            if gz + 1 < f.h { sum += f.values[idx + f.w]; cnt += 1.0; }
            let avg = if cnt > 0.0 { sum / cnt } else { c };
            f.scratch[idx] = (c + (avg - c) * df) * keep;
        }
    }
    for i in f.values.len { f.values[i] = f.scratch[i]; }
}

fn scalar_sample(f: const ScalarField&, wx: f32, wz: f32) -> f32 {
    if f.w <= 0 || f.h <= 0 { return 0.0; }
    let gx, gz = scalar_world_to_cell(f, wx, wz);
    let idx = cell_index(gx, gz, f.w, f.h);
    return if idx >= 0 && idx < f.values.len { f.values[idx] } else { 0.0 };
}

// --- Generic Line-of-Sight & Exploration Visibility Grid ---

root struct VisibilityGrid {
    w:          i64      = 0,
    h:          i64      = 0,
    cell_size:  f32      = 2.0,
    origin_x:   f32      = 0.0,
    origin_z:   f32      = 0.0,
    occluder_h: f32[>..] = [], // terrain + obstacle top height per cell
    state:      u8[>..]  = [], // VIS_UNSEEN / VIS_EXPLORED / VIS_VISIBLE
}

fn vis_init(g: VisibilityGrid&, w: i64, h: i64, cell_size: f32 = 2.0,
            origin_x: f32 = 0.0, origin_z: f32 = 0.0) -> bool {
    if w <= 0 || w > MAX_GRID_DIM || h <= 0 || h > MAX_GRID_DIM { return false; }
    g.w = w;
    g.h = h;
    g.cell_size = max(0.25, cell_size);
    g.origin_x = origin_x;
    g.origin_z = origin_z;
    g.occluder_h.clear();
    g.state.clear();
    g.occluder_h.resize(w * h, 0.0);
    g.state.resize(w * h, VIS_UNSEEN);
    return true;
}

fn vis_set_occluder(g: VisibilityGrid&, gx: i64, gz: i64, height: f32) {
    if g.w <= 0 || g.h <= 0 { return; }
    let idx = cell_index(gx, gz, g.w, g.h);
    if idx >= 0 && idx < g.occluder_h.len { g.occluder_h[idx] = height; }
}

// Demote all currently visible cells to explored before re-stamping active observers.
fn vis_begin_frame(g: VisibilityGrid&) {
    for i in g.state.len {
        if g.state[i] == VIS_VISIBLE { g.state[i] = VIS_EXPLORED; }
    }
}

// Fast 2.5D grid Line-of-Sight check between two world positions (checks intermediate occluder heights).
fn vis_has_los(g: const VisibilityGrid&, from_pos: float3, to_pos: float3) -> bool {
    if g.w <= 0 || g.h <= 0 { return true; }
    let x0 = floor((from_pos.x - g.origin_x) / g.cell_size) as i64;
    let z0 = floor((from_pos.z - g.origin_z) / g.cell_size) as i64;
    let x1 = floor((to_pos.x - g.origin_x) / g.cell_size) as i64;
    let z1 = floor((to_pos.z - g.origin_z) / g.cell_size) as i64;
    let steps = max(abs(x1 - x0), abs(z1 - z0));
    if steps <= 1 { return true; }
    for s in 1..steps {
        let u = (s as f32) / steps;
        let gx = round(x0 + (x1 - x0) * u) as i64;
        let gz = round(z0 + (z1 - z0) * u) as i64;
        let idx = cell_index(gx, gz, g.w, g.h);
        if idx >= 0 && idx < g.occluder_h.len {
            let ray_y = from_pos.y + (to_pos.y - from_pos.y) * u;
            if g.occluder_h[idx] > ray_y { return false; }
        }
    }
    return true;
}

// Stamp radial LOS-checked vision from an observer position.
fn vis_stamp_observer(g: VisibilityGrid&, eye_pos: float3, range: f32, target_y_bias: f32 = 0.5) -> i64 {
    if g.w <= 0 || g.h <= 0 || range <= 0.1 { return 0; }
    let x0 = clamp(floor((eye_pos.x - range - g.origin_x) / g.cell_size) as i64, 0, g.w - 1);
    let x1 = clamp(floor((eye_pos.x + range - g.origin_x) / g.cell_size) as i64, 0, g.w - 1);
    let z0 = clamp(floor((eye_pos.z - range - g.origin_z) / g.cell_size) as i64, 0, g.h - 1);
    let z1 = clamp(floor((eye_pos.z + range - g.origin_z) / g.cell_size) as i64, 0, g.h - 1);
    let r2 = range * range;
    var lit: i64 = 0;
    var gz = z0;
    while gz <= z1 {
        let pz = g.origin_z + (gz + 0.5) * g.cell_size;
        var gx = x0;
        while gx <= x1 {
            let px = g.origin_x + (gx + 0.5) * g.cell_size;
            let dx = px - eye_pos.x;
            let dz = pz - eye_pos.z;
            if dx * dx + dz * dz <= r2 {
                let idx = cell_index(gx, gz, g.w, g.h);
                if idx >= 0 {
                    let tgt = float3 { px, g.occluder_h[idx] + target_y_bias, pz };
                    if vis_has_los(g, eye_pos, tgt) {
                        g.state[idx] = VIS_VISIBLE;
                        lit += 1;
                    }
                }
            }
            gx += 1;
        }
        gz += 1;
    }
    return lit;
}

fn vis_state_at(g: const VisibilityGrid&, wx: f32, wz: f32) -> u8 {
    if g.w <= 0 || g.h <= 0 { return VIS_UNSEEN; }
    let gx = floor((wx - g.origin_x) / g.cell_size) as i64;
    let gz = floor((wz - g.origin_z) / g.cell_size) as i64;
    let idx = cell_index(gx, gz, g.w, g.h);
    return if idx >= 0 && idx < g.state.len { g.state[idx] } else { VIS_UNSEEN };
}
