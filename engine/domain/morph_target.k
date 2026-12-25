// Pure-K UE5 Morph Target / BlendShape Facial & Muscle Deformation System (up to 32 active channels).
namespace morph_target;

import std;
import vec;
import math;
import engine.domain.geometry;

let MAX_CHANNELS: i64 = 32;

// Formal morph channel validator (native K SMT target).
fn valid_channel(ch: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (ch >= 0 && ch < count)
{
    return ch >= 0 && ch < count;
}

// Formal morph vertex delta index validator (native K SMT target).
fn valid_delta_vert(vert_idx: i64, vert_count: i64) -> bool
    requires vert_count >= 0 && vert_count <= 262144
    ensures result == (vert_idx >= 0 && vert_idx < vert_count)
{
    return vert_idx >= 0 && vert_idx < vert_count;
}

struct VertexDelta {
    vert_idx:     i32    = 0,
    delta_pos:    float3 = float3 { 0.0, 0.0, 0.0 },
    delta_normal: float3 = float3 { 0.0, 0.0, 0.0 },
}

struct Channel {
    delta_start:  i64    = 0,
    delta_count:  i64    = 0,
    weight:       f32    = 0.0,
    name:         u8[32] = [0; 32],
    name_len:     i32    = 0,
}

root struct MorphSet {
    channels: Channel[>..]     = [],
    deltas:   VertexDelta[>..] = [],
}

fn add_channel(ms: MorphSet&, name: const u8[:], deltas: const VertexDelta[:]) -> i64 {
    if ms.channels.len >= MAX_CHANNELS { return -1; }
    let start = ms.deltas.len;
    for d in deltas { ms.deltas.push(d); }
    var nm: u8[32] = [0; 32];
    let nlen = min(name.len, 32);
    for i in nlen { nm[i] = name[i]; }
    let idx = ms.channels.len;
    ms.channels.push(Channel { delta_start: start, delta_count: deltas.len, weight: 0.0, name: nm, name_len: nlen as i32 });
    return idx;
}

fn set_weight(ms: MorphSet&, ch: i64, w: f32) -> bool {
    if !valid_channel(ch, ms.channels.len) { return false; }
    ms.channels[ch].weight = clamp(w, 0.0, 1.0);
    return true;
}

// Evaluate all weighted Morph Target deltas onto `base_mesh` into `out_mesh` (ready for GPU upload/skinning!).
fn evaluate(ms: const MorphSet&, base_mesh: const geometry::MeshData&, out_mesh: geometry::MeshData&) -> i64 {
    geometry::clear(out_mesh);
    out_mesh.verts.append(base_mesh.verts[..]);
    out_mesh.indices.append(base_mesh.indices[..]);
    var applied: i64 = 0;
    let vcnt = out_mesh.verts.len;
    for c in ms.channels {
        if c.weight <= 0.0001 { continue; }
        let w = c.weight;
        let end = min(ms.deltas.len, c.delta_start + c.delta_count);
        for di in c.delta_start..end {
            let d = ms.deltas[di];
            let vi = d.vert_idx as i64;
            if !valid_delta_vert(vi, vcnt) { continue; }
            out_mesh.verts[vi].pos = out_mesh.verts[vi].pos + d.delta_pos * float3 { w, w, w };
            let nn = out_mesh.verts[vi].normal + d.delta_normal * float3 { w, w, w };
            let nl = length(nn);
            if nl > 0.0001 {
                out_mesh.verts[vi].normal = nn * float3 { 1.0 / nl, 1.0 / nl, 1.0 / nl };
            }
            applied += 1;
        }
    }
    geometry::compute_bounds(out_mesh);
    return applied;
}
