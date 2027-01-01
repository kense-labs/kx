// Pure-K shadow-cascade box-group culling and span classification helpers.
// Extracted from render3d.k as Step 2 of Phase 1 modularization.
// Kept free of graphics backend imports so architecture boundaries stay strict.
namespace render_cull_plan;

import vec;
import math;
import engine.domain.culling;

let BOX_GROUP_SIZE: i64 = 16;

struct BoxGroup {
    center:       float3,
    half:         float3,
    wind:         f32,
    common_shape: bool,
}

struct ShadowSpan {
    end:  i64,
    kind: i32,
}

// Outside (-1), intersecting (0), inside (1). Only a straddling group
// needs per-instance tests, and the two cascades classify independently.
fn shadow_group_side(f: const culling::Frustum&, g: BoxGroup) -> i32 {
    var side: i32 = 1;
    for p in f.planes {
        let reach = abs(p.n.x) * g.half.x + abs(p.n.y) * g.half.y + abs(p.n.z) * g.half.z;
        let distance = dot(p.n, g.center) + p.d;
        if distance < -reach { return -1; }
        if distance <= reach { side = 0; }
    }
    side
}

fn shadow_class(near: bool, mid: bool, interior: bool) -> i32
    ensures near_range: near == (result >= 0 && result <= 2)
    ensures mid_range: mid == (result >= 1 && result <= 4)
    ensures compact_range: (mid && interior) == (result == 2 || result == 3)
{
    if near { if !mid { 0 } else if interior { 2 } else { 1 } }
    else { if !mid { 5 } else if interior { 3 } else { 4 } }
}

fn shadow_span(spans: ShadowSpan[>..]&, end: i64, kind: i32) {
    let last = spans.len - 1;
    if last >= 0 && spans[last].kind == kind {
        spans[last].end = end;
    } else {
        spans.push(ShadowSpan { end: end, kind: kind });
    }
}

struct ShadowFaces {
    first: i64 = 0,
    count: i64 = 0,
}

struct ShadowSubset {
    faces: ShadowFaces = ShadowFaces { .. },
    begin: i64 = 0,
    end:   i64 = 0,
}

// Conservative 1/16-pixel error-bounded clockwise backface check for directional shadow meshes.
fn shadow_backface(a: float2, b: float2, c: float2) -> bool {
    let u = b - a;
    let v = c - a;
    let error: f32 = 0.125;
    let bound = error * (abs(u.x) + abs(u.y) + abs(v.x) + abs(v.y) + 2.0 * error);
    return u.x * v.y - u.y * v.x < -bound;
}
