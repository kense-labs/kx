// Deterministic local-space binary partitions of boxes and cylindrical bands.
// The leaves tile the parent. Every split shares one cut plane between siblings.
namespace fracture;

import std;
import vec;
import math;

let MAX_CELLS: i64 = 8;

struct CellShard {
    center:    float3 = float3 { 0.0, 0.0, 0.0 },
    half:      float3 = float3 { 0.2, 0.2, 0.2 },
    velocity:  float3 = float3 { 0.0, 0.0, 0.0 },
    mass_frac: f32    = 1.0,
    // Binary heap indices preserve ancestry. Root = 1, children = 2n, 2n+1.
    node:      i64    = 1,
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

recursive fn partition(center: float3, half: float3, impact: float3, seed: u32,
                       levels: i64, cylinder: bool, node: i64, fraction: f32,
                       out: CellShard[>..]&) {
    var axis = float3 { 0.0, 1.0, 0.0 };
    if !cylinder {
        if half.x >= max(half.y, half.z) { axis = float3 { 1.0, 0.0, 0.0 }; }
        else if half.z > half.y { axis = float3 { 0.0, 0.0, 1.0 }; }
    }
    let extent = dot(half, axis);
    if levels <= 0 || extent < 0.16 {
        out.push(CellShard { center: center, half: half, mass_frac: fraction, node: node, .. });
        return;
    }
    let bias = clamp(dot(impact - center, axis) / extent, -1.0, 1.0);
    let t = 0.5 + bias * 0.09 + (hash_f32(seed ^ (node as u32)) - 0.5) * 0.14;
    let x = extent * t;
    let y = extent - x;
    let lo = axis * float3 { x, x, x };
    let hi = axis * float3 { y, y, y };
    partition(center - hi, half - hi, impact, seed, levels - 1, cylinder, node * 2,
              fraction * t, out);
    partition(center + lo, half - lo, impact, seed, levels - 1, cylinder, node * 2 + 1,
              fraction * (1.0 - t), out);
}

// Remove center-of-mass drift from the separation velocities. Net impulse
// (if any) is applied by the host to the intact body once, before subdivision.
fn subdivide_block(center: float3, half: float3, impact: float3,
                   blast_speed: f32, seed: u32, out: CellShard[>..]&,
                   levels: i64 = 3, cylinder: bool = false) {
    out.clear();
    if min(half.x, min(half.y, half.z)) <= 0.0 { return; }
    partition(center, half, impact, seed, clamp(levels, 0, 3), cylinder, 1, 1.0, out);
    var mean = float3 { 0.0, 0.0, 0.0 };
    for i in out.len {
        let away = out[i].center - impact;
        let d = max(0.1, length(away));
        let s = clamp(blast_speed, 0.0, 6.0) / (d * (1.0 + d * 0.22));
        let v = away * float3 { s, s, s };
        let f = out[i].mass_frac;
        out[i].velocity = v;
        mean += v * float3 { f, f, f };
    }
    for i in out.len { out[i].velocity -= mean; }
}
