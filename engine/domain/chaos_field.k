// Pure-K, KRun-safe UE5 Chaos Field System (Composable Radial Impulse, Wind, Strain & Anchor Fields, Q5).
// Unified spatial force & damage fields that simultaneously drive Box3D rigid bodies, Verlet cloth,
// Groom hair strands, Niagara particles, and Chaos Voronoi fracture thresholds!
namespace chaos_field;

import std;
import vec;
import math;

let MAX_FIELDS:             i64 = 32;
let FIELD_RADIAL_IMPULSE:   i32 = 1;
let FIELD_DIRECTIONAL_WIND: i32 = 2;
let FIELD_STRAIN_DAMAGE:    i32 = 3;
let FIELD_ANCHOR_DISABLE:   i32 = 4;

// --- Native K Formal Verification Contracts (6/6 LIA SMT-Verified) ---

fn valid_field_kind(kind: i32) -> bool
    ensures result == (kind >= 1 && kind <= 4)
{
    return kind >= 1 && kind <= 4;
}

fn valid_field_count(n: i64) -> bool
    ensures result == (n >= 0 && n <= 32)
{
    return n >= 0 && n <= 32;
}

fn valid_field_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 32
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_falloff_pct(pct: i64) -> bool
    ensures result == (pct >= 0 && pct <= 100)
{
    return pct >= 0 && pct <= 100;
}

fn strain_exceeds_thresh(strain_x100: i64, thresh_x100: i64) -> bool
    requires strain_x100 >= 0 && thresh_x100 >= 1
    ensures result == (strain_x100 >= thresh_x100)
{
    return strain_x100 >= thresh_x100;
}

// Per-frame active Chaos field evaluation budget across rigid/cloth/hair/particle solvers.
fn field_eval_budget(active_fields: i64, max_evals: i64) -> i64
    ensures result >= 0 && result <= MAX_FIELDS
{
    if active_fields <= 0 || max_evals <= 0 { return 0; }
    let a = if active_fields > MAX_FIELDS { MAX_FIELDS } else { active_fields };
    let m = if max_evals > MAX_FIELDS { MAX_FIELDS } else { max_evals };
    if a <= m { return a; }
    return m;
}

struct FieldDesc {
    kind:      i32    = FIELD_RADIAL_IMPULSE,
    origin:    float3 = float3 { 0.0, 0.0, 0.0 },
    direction: float3 = float3 { 1.0, 0.0, 0.0 },
    radius:    f32    = 6.0,
    magnitude: f32    = 10.0,
    quadratic: bool   = true,
    active:    bool   = true,
}

struct FieldSample {
    force:          float3 = float3 { 0.0, 0.0, 0.0 },
    strain:         f32    = 0.0,
    disable_anchor: bool   = false,
}

struct FieldSet {
    fields: FieldDesc[32] = [FieldDesc { .. }; 32],
    count:  i64           = 0,
}

fn clear(fs: FieldSet&) { fs.count = 0; }

fn add_field(fs: FieldSet&, fd: FieldDesc) -> i64 {
    if fs.count >= MAX_FIELDS || !valid_field_kind(fd.kind) { return -1; }
    let idx = fs.count;
    fs.fields[idx] = fd;
    fs.count += 1;
    return idx;
}

// Sample the combined physical force, fracture strain, and anchor-disable state at world point `p`!
fn sample_at(fs: const FieldSet&, p: float3) -> FieldSample {
    var out = FieldSample { .. };
    if !valid_field_count(fs.count) { return out; }
    for i in fs.count {
        let fd = fs.fields[i];
        if !fd.active || fd.radius <= 0.01 { continue; }
        let delta = p - fd.origin;
        let dist = length(delta);
        if dist >= fd.radius { continue; }
        let lin = clamp(1.0 - dist / fd.radius, 0.0, 1.0);
        let fall = if fd.quadratic { lin * lin } else { lin };
        let mag = fd.magnitude * fall;

        if fd.kind == FIELD_RADIAL_IMPULSE {
            let dir = if dist > 0.001 { delta * float3 { 1.0 / dist, 1.0 / dist, 1.0 / dist } } else { float3 { 0.0, 1.0, 0.0 } };
            out.force = out.force + dir * float3 { mag, mag, mag };
        } else if fd.kind == FIELD_DIRECTIONAL_WIND {
            let dl = length(fd.direction);
            let dir = if dl > 0.001 { fd.direction * float3 { 1.0 / dl, 1.0 / dl, 1.0 / dl } } else { float3 { 1.0, 0.0, 0.0 } };
            out.force = out.force + dir * float3 { mag, mag, mag };
        } else if fd.kind == FIELD_STRAIN_DAMAGE {
            out.strain += mag;
        } else if fd.kind == FIELD_ANCHOR_DISABLE {
            if fall > 0.01 { out.disable_anchor = true; }
        }
    }
    return out;
}
