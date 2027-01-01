// Real-Time 3D Procedural Mesh Plane Slicing & Watertight Cap Triangulation (UE5 SliceProceduralMesh — Wave 13 Y2).
namespace mesh_slice;

import std;
import math;
import vec;

const MAX_SLICE_TRIS: i64 = 4096;
const MAX_CUT_POINTS: i64 = 128;

fn valid_slice_tri(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_SLICE_TRIS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn classify_halfspace(dist_mm: i64) -> i64
    ensures result >= -1 && result <= 1 && ((dist_mm > 0) == (result == 1)) && ((dist_mm < 0) == (result == -1))
{
    if dist_mm > 0 { return 1; }
    if dist_mm < 0 { return -1; }
    return 0;
}

fn clip_splits_bounded(pos_cnt: i64, neg_cnt: i64) -> bool
    ensures result == (pos_cnt >= 0 && pos_cnt <= 2 && neg_cnt >= 0 && neg_cnt <= 2 && (pos_cnt + neg_cnt) <= 3)
{
    return pos_cnt >= 0 && pos_cnt <= 2 && neg_cnt >= 0 && neg_cnt <= 2 && (pos_cnt + neg_cnt) <= 3;
}

fn cap_fan_tri_count(ring_pts: i64) -> i64
    requires ring_pts >= 0 && ring_pts <= MAX_CUT_POINTS
    ensures (ring_pts < 3 && result == 0) || (ring_pts >= 3 && result == ring_pts - 2)
{
    if ring_pts < 3 { return 0; }
    return ring_pts - 2;
}

fn valid_cut_point_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_CUT_POINTS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn slice_total_nonneg(pos_n: i64, neg_n: i64, cap_n: i64) -> i64
    requires pos_n >= 0 && pos_n <= MAX_SLICE_TRIS
    requires neg_n >= 0 && neg_n <= MAX_SLICE_TRIS
    requires cap_n >= 0 && cap_n <= MAX_CUT_POINTS
    ensures result == pos_n + neg_n + cap_n * 2 && result >= 0
{
    return pos_n + neg_n + cap_n * 2;
}

// Per-frame real-time procedural mesh slicing budget [0..16].
fn slice_ops_budget(pending_cuts: i64, max_cuts: i64) -> i64
    ensures result >= 0 && result <= 16
{
    if pending_cuts <= 0 || max_cuts <= 0 { return 0; }
    let p = if pending_cuts > 16 { 16 } else { pending_cuts };
    let m = if max_cuts > 16 { 16 } else { max_cuts };
    if p <= m { return p; }
    return m;
}

struct SliceTri {
    a: float3 = float3 { 0.0, 0.0, 0.0 },
    b: float3 = float3 { 0.0, 0.0, 0.0 },
    c: float3 = float3 { 0.0, 0.0, 0.0 },
}

root struct SliceMesh {
    tris: SliceTri[>..] = [],
}

struct SliceResult {
    pos_tris:  i64 = 0,
    neg_tris:  i64 = 0,
    cap_tris:  i64 = 0,
    cut_edges: i64 = 0,
}

fn push_quad(m: SliceMesh&, p0: float3, p1: float3, p2: float3, p3: float3) {
    m.tris.push(SliceTri { a: p0, b: p1, c: p2 });
    m.tris.push(SliceTri { a: p0, b: p2, c: p3 });
}

// Build a watertight 12-triangle unit/sized AABB box mesh for testing & runtime destructibles.
fn build_box_mesh(center: float3, half: float3, out_m: SliceMesh&) {
    out_m.tris.clear();
    let x0 = center.x - half.x; let x1 = center.x + half.x;
    let y0 = center.y - half.y; let y1 = center.y + half.y;
    let z0 = center.z - half.z; let z1 = center.z + half.z;
    let v000 = float3 { x0, y0, z0 }; let v100 = float3 { x1, y0, z0 };
    let v110 = float3 { x1, y1, z0 }; let v010 = float3 { x0, y1, z0 };
    let v001 = float3 { x0, y0, z1 }; let v101 = float3 { x1, y0, z1 };
    let v111 = float3 { x1, y1, z1 }; let v011 = float3 { x0, y1, z1 };
    push_quad(out_m, v001, v101, v111, v011); // +Z
    push_quad(out_m, v100, v000, v010, v110); // -Z
    push_quad(out_m, v101, v100, v110, v111); // +X
    push_quad(out_m, v000, v001, v011, v010); // -X
    push_quad(out_m, v011, v111, v110, v010); // +Y
    push_quad(out_m, v000, v100, v101, v001); // -Y
}

fn interp_edge(p0: float3, p1: float3, d0: f32, d1: f32) -> float3 {
    let denom = d0 - d1;
    let t = if abs(denom) < 1.0e-6 { 0.5 } else { clamp(d0 / denom, 0.0, 1.0) };
    return p0 + (p1 - p0) * float3 { t, t, t };
}

fn add_unique_cut_pt(pts: float3[128]&, cnt: i64&, pt: float3) {
    if cnt >= MAX_CUT_POINTS { return; }
    for i in cnt {
        if length(pts[i] - pt) < 1.0e-3 { return; }
    }
    pts[cnt] = pt;
    cnt += 1;
}

// Slice `src` along plane `(plane_pt, plane_n)` into `out_pos` (d >= 0) and `out_neg` (d < 0) with optional cap triangulation!
fn slice_mesh_plane(src: const SliceMesh&, plane_pt: float3, plane_n_in: float3, create_cap: bool,
                    out_pos: SliceMesh&, out_neg: SliceMesh&) -> SliceResult {
    out_pos.tris.clear();
    out_neg.tris.clear();
    let n_len = length(plane_n_in);
    if n_len < 1.0e-5 { return SliceResult { .. }; }
    let n = plane_n_in / float3 { n_len, n_len, n_len };
    let tc = min(src.tris.len, MAX_SLICE_TRIS);

    var cut_pts: float3[128] = [float3 { 0.0, 0.0, 0.0 }; 128];
    var cut_cnt: i64 = 0;
    var cut_edges: i64 = 0;

    for ti in tc {
        if !valid_slice_tri(ti, tc) { continue; }
        let tri = src.tris[ti];
        let v: float3[3] = [tri.a, tri.b, tri.c];
        let d: f32[3] = [
            dot(v[0] - plane_pt, n),
            dot(v[1] - plane_pt, n),
            dot(v[2] - plane_pt, n),
        ];
        let s0 = classify_halfspace(round(d[0] * 1000.0) as i64);
        let s1 = classify_halfspace(round(d[1] * 1000.0) as i64);
        let s2 = classify_halfspace(round(d[2] * 1000.0) as i64);

        let p0 = s0 >= 0; let p1 = s1 >= 0; let p2 = s2 >= 0;
        let pos_v = (if p0 { 1 } else { 0 }) + (if p1 { 1 } else { 0 }) + (if p2 { 1 } else { 0 });
        if pos_v == 3 {
            out_pos.tris.push(tri);
            continue;
        }
        if pos_v == 0 {
            out_neg.tris.push(tri);
            continue;
        }

        // Rotate indices so index `i0` is the lone vertex on its side of the plane (preserves CCW winding!).
        var i0: i64 = 0;
        var lone_pos: bool = false;
        if pos_v == 1 {
            lone_pos = true;
            if p0 { i0 = 0; } else if p1 { i0 = 1; } else { i0 = 2; }
        } else {
            lone_pos = false;
            if !p0 { i0 = 0; } else if !p1 { i0 = 1; } else { i0 = 2; }
        }
        let i1 = (i0 + 1) % 3;
        let i2 = (i0 + 2) % 3;

        let q01 = interp_edge(v[i0], v[i1], d[i0], d[i1]);
        let q02 = interp_edge(v[i0], v[i2], d[i0], d[i2]);
        add_unique_cut_pt(cut_pts, cut_cnt, q01);
        add_unique_cut_pt(cut_pts, cut_cnt, q02);
        cut_edges += 1;

        let t_lone = SliceTri { a: v[i0], b: q01, c: q02 };
        let t_q1   = SliceTri { a: q01,   b: v[i1], c: v[i2] };
        let t_q2   = SliceTri { a: q01,   b: v[i2], c: q02 };
        if lone_pos {
            if clip_splits_bounded(1, 2) {
                out_pos.tris.push(t_lone);
                out_neg.tris.push(t_q1);
                out_neg.tris.push(t_q2);
            }
        } else {
            if clip_splits_bounded(2, 1) {
                out_neg.tris.push(t_lone);
                out_pos.tris.push(t_q1);
                out_pos.tris.push(t_q2);
            }
        }
    }

    var cap_tris: i64 = 0;
    if create_cap && cut_cnt >= 3 {
        // Compute centroid and local plane tangent basis (u_ax, v_ax) to sort ring points by polar angle
        var cen = float3 { 0.0, 0.0, 0.0 };
        for i in cut_cnt { cen = cen + cut_pts[i]; }
        let inv_c: f32 = cut_cnt;
        cen = cen / float3 { inv_c, inv_c, inv_c };

        let up_ref = if abs(n.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
        let u_ax = normalize(cross(up_ref, n));
        let v_ax = normalize(cross(n, u_ax));

        var ang: f32[128] = [0.0; 128];
        for i in cut_cnt {
            let rel = cut_pts[i] - cen;
            ang[i] = atan2(dot(rel, v_ax), dot(rel, u_ax));
        }
        // Insertion sort cut points in cyclic polar order around centroid
        var i: i64 = 1;
        while i < cut_cnt {
            let ka = ang[i];
            let kp = cut_pts[i];
            var j = i - 1;
            while j >= 0 && ang[j] > ka {
                ang[j + 1] = ang[j];
                cut_pts[j + 1] = cut_pts[j];
                j -= 1;
            }
            ang[j + 1] = ka;
            cut_pts[j + 1] = kp;
            i += 1;
        }

        let fan_n = cap_fan_tri_count(cut_cnt);
        for k in fan_n {
            if !valid_cut_point_idx(k + 2, cut_cnt) { continue; }
            let p0 = cut_pts[0];
            let p1 = cut_pts[k + 1];
            let p2 = cut_pts[k + 2];
            // Positive side cap faces -n (CW in u,v); negative side cap faces +n (CCW in u,v)
            out_pos.tris.push(SliceTri { a: p0, b: p2, c: p1 });
            out_neg.tris.push(SliceTri { a: p0, b: p1, c: p2 });
            cap_tris += 1;
        }
    }

    let _ = slice_total_nonneg(min(out_pos.tris.len, MAX_SLICE_TRIS), min(out_neg.tris.len, MAX_SLICE_TRIS), min(cap_tris, MAX_CUT_POINTS));
    return SliceResult {
        pos_tris: out_pos.tris.len,
        neg_tris: out_neg.tris.len,
        cap_tris: cap_tris,
        cut_edges: cut_edges,
    };
}
