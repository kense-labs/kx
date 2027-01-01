// Pure-K UE5.5 Geometry Script Auto Box-Projection UV Unwrap, Tangent Basis & Watertight Mesh QA (KRun-safe).
// Computes box-projected UVs, Gram-Schmidt orthogonal tangent frames, and full topology audits
// (degenerate triangles, open boundary edges, non-manifold edges) as an AI 3D asset QA gate.
namespace mesh_uv_check;

import std;
import vec;

let MAX_QA_VERTS: i64 = 128;
let MAX_QA_TRIS:  i64 = 128;

// --- Formally Verified Contracts (Native K Built-In SMT Prover: 7 Obligations) ---

fn valid_qa_vert(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_QA_VERTS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn valid_qa_tri(idx: i64, cnt: i64) -> bool
    requires cnt >= 0 && cnt <= MAX_QA_TRIS
    ensures result == (idx >= 0 && idx < cnt)
{
    return idx >= 0 && idx < cnt;
}

fn qa_mesh_is_watertight(boundary_e: i64, non_man_e: i64, deg_t: i64) -> bool
    requires boundary_e >= 0 && non_man_e >= 0 && deg_t >= 0
    ensures result == (boundary_e == 0 && non_man_e == 0 && deg_t == 0)
{
    return boundary_e == 0 && non_man_e == 0 && deg_t == 0;
}

fn clamp_uv_milli(u: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if u < 0 { return 0; }
    if u > 1000 { return 1000; }
    return u;
}

fn edge_use_non_manifold(uses: i64) -> bool
    requires uses >= 0
    ensures result == (uses > 2)
{
    return uses > 2;
}

fn edge_use_boundary(uses: i64) -> bool
    requires uses >= 0
    ensures result == (uses == 1)
{
    return uses == 1;
}

// Per-batch AI 3D asset QA triangle inspection budget [0..MAX_QA_TRIS].
fn qa_tri_budget(tri_cnt: i64, max_tris: i64) -> i64
    ensures result >= 0 && result <= MAX_QA_TRIS
{
    if tri_cnt <= 0 || max_tris <= 0 { return 0; }
    let t = if tri_cnt > MAX_QA_TRIS { MAX_QA_TRIS } else { tri_cnt };
    let m = if max_tris > MAX_QA_TRIS { MAX_QA_TRIS } else { max_tris };
    if t <= m { return t; }
    return m;
}

// Scalar-only struct (ClassDB / MCP reflection-ready!).
struct MeshQaReport {
    vert_count:         i64  = 0,
    tri_count:          i64  = 0,
    degenerate_tris:    i64  = 0,
    boundary_edges:     i64  = 0,
    non_manifold_edges: i64  = 0,
    watertight:         bool = false,
    uv_valid:           bool = false,
    passed:             bool = false,
}

struct QaMesh {
    pos:        float3[128] = [float3 { 0.0, 0.0, 0.0 }; 128],
    uv:         float2[128] = [float2 { 0.0, 0.0 }; 128],
    tangent:    float4[128] = [float4 { 1.0, 0.0, 0.0, 1.0 }; 128],
    vert_count: i64         = 0,
    i0:         i64[128]    = [0; 128],
    i1:         i64[128]    = [0; 128],
    i2:         i64[128]    = [0; 128],
    tri_count:  i64         = 0,
}

// Build a clean 8-vertex, 12-triangle closed watertight unit box for Geometry Script & QA verification.
fn build_closed_box_qa(m: QaMesh&, half_ext: float3) {
    m = QaMesh { .. };
    let hx = max(0.05, half_ext.x);
    let hy = max(0.05, half_ext.y);
    let hz = max(0.05, half_ext.z);
    m.pos[0] = float3 { -hx, -hy, -hz }; m.pos[1] = float3 {  hx, -hy, -hz };
    m.pos[2] = float3 {  hx,  hy, -hz }; m.pos[3] = float3 { -hx,  hy, -hz };
    m.pos[4] = float3 { -hx, -hy,  hz }; m.pos[5] = float3 {  hx, -hy,  hz };
    m.pos[6] = float3 {  hx,  hy,  hz }; m.pos[7] = float3 { -hx,  hy,  hz };
    m.vert_count = 8;
    let tris: i64[36] = [
        0, 2, 1,  0, 3, 2, // -Z
        4, 5, 6,  4, 6, 7, // +Z
        0, 1, 5,  0, 5, 4, // -Y
        3, 7, 6,  3, 6, 2, // +Y
        0, 4, 7,  0, 7, 3, // -X
        1, 2, 6,  1, 6, 5, // +X
    ];
    for t in 12 {
        m.i0[t] = tris[t * 3 + 0];
        m.i1[t] = tris[t * 3 + 1];
        m.i2[t] = tris[t * 3 + 2];
    }
    m.tri_count = 12;
}

// Box-projection UV auto-unwrap + Gram-Schmidt orthogonal tangent generation.
fn auto_unwrap_box_uv_and_tangents(m: QaMesh&) -> bool {
    let vc = min(m.vert_count, MAX_QA_VERTS);
    let tc = min(m.tri_count, MAX_QA_TRIS);
    if vc <= 0 || tc <= 0 { return false; }
    var bmin = m.pos[0];
    var bmax = m.pos[0];
    for i in 1..vc {
        let p = m.pos[i];
        bmin = float3 { min(bmin.x, p.x), min(bmin.y, p.y), min(bmin.z, p.z) };
        bmax = float3 { max(bmax.x, p.x), max(bmax.y, p.y), max(bmax.z, p.z) };
    }
    let ext = float3 { max(0.01, bmax.x - bmin.x), max(0.01, bmax.y - bmin.y), max(0.01, bmax.z - bmin.z) };
    for i in vc {
        let rel = (m.pos[i] - bmin);
        let um = clamp_uv_milli(round((rel.x / ext.x) * 1000.0) as i64);
        let vm = clamp_uv_milli(round((rel.y / ext.y) * 1000.0) as i64);
        let uf: f32 = um; let vf: f32 = vm;
        m.uv[i] = float2 { uf * 0.001, vf * 0.001 };
    }
    for t in tc {
        if !valid_qa_tri(t, tc) { break; }
        let a = m.i0[t]; let b = m.i1[t]; let c = m.i2[t];
        if !valid_qa_vert(a, vc) || !valid_qa_vert(b, vc) || !valid_qa_vert(c, vc) { continue; }
        let e1 = m.pos[b] - m.pos[a];
        let e2 = m.pos[c] - m.pos[a];
        let n = cross(e1, e2);
        if length(n) > 1.0e-6 {
            let nn = normalize(n);
            let ref_t = if abs(nn.x) < 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
            let tan_v = normalize(ref_t - nn * dot(ref_t, nn));
            let t4 = float4 { tan_v.x, tan_v.y, tan_v.z, 1.0 };
            m.tangent[a] = t4; m.tangent[b] = t4; m.tangent[c] = t4;
        }
    }
    return true;
}

// Full topology QA audit: counts degenerate triangles, boundary edges, and non-manifold edges!
fn audit_mesh_topology(m: const QaMesh&, rep: MeshQaReport&) -> bool {
    rep = MeshQaReport { vert_count: m.vert_count, tri_count: m.tri_count, .. };
    let vc = min(m.vert_count, MAX_QA_VERTS);
    let tc = min(m.tri_count, MAX_QA_TRIS);
    if vc <= 0 || tc <= 0 { return false; }

    var ek_lo: i64[384] = [0; 384];
    var ek_hi: i64[384] = [0; 384];
    var e_cnt: i64[384] = [0; 384];
    var unique_e: i64 = 0;

    for t in tc {
        let a = m.i0[t]; let b = m.i1[t]; let c = m.i2[t];
        if !valid_qa_vert(a, vc) || !valid_qa_vert(b, vc) || !valid_qa_vert(c, vc) {
            rep.degenerate_tris += 1;
            continue;
        }
        let area2 = length(cross(m.pos[b] - m.pos[a], m.pos[c] - m.pos[a]));
        if area2 < 1.0e-6 || a == b || b == c || c == a { rep.degenerate_tris += 1; }

        let ea: i64[3] = [a, b, c];
        let eb: i64[3] = [b, c, a];
        for ei in 3 {
            let lo = min(ea[ei], eb[ei]);
            let hi = max(ea[ei], eb[ei]);
            var found: i64 = -1;
            for k in unique_e {
                if ek_lo[k] == lo && ek_hi[k] == hi { found = k; break; }
            }
            if found >= 0 { e_cnt[found] += 1; }
            else if unique_e < 384 {
                ek_lo[unique_e] = lo; ek_hi[unique_e] = hi; e_cnt[unique_e] = 1;
                unique_e += 1;
            }
        }
    }
    for k in unique_e {
        if edge_use_boundary(e_cnt[k]) { rep.boundary_edges += 1; }
        else if edge_use_non_manifold(e_cnt[k]) { rep.non_manifold_edges += 1; }
    }
    var uvs_ok = true;
    for i in vc {
        let u = m.uv[i].x; let v = m.uv[i].y;
        if u < -0.001 || u > 1.001 || v < -0.001 || v > 1.001 { uvs_ok = false; }
    }
    rep.uv_valid = uvs_ok;
    rep.watertight = qa_mesh_is_watertight(rep.boundary_edges, rep.non_manifold_edges, rep.degenerate_tris);
    rep.passed = rep.watertight && rep.uv_valid;
    return rep.passed;
}
