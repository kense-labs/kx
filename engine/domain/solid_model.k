// Pure-K Verified Solid-Modeling Kernel, BSP CSG, Watertight Topology Inspector
// and Native GLB / STL / OBJ Exporters (KRun-safe, zero native dependencies).
//
// Kernel contracts verified by CBMC (R14 & R15):
// - `check_closed_manifold_edges`: exact closed edge-manifold predicate (watertight check)
// - `validate_glb_layout`: 4-byte-aligned glTF 2.0 binary container layout & overflow safety
namespace solid_model;

import std;
import vec;
import math;
import engine.domain.geometry;
import engine.domain.subd;

let PI:  f32 = 3.14159265;
let TAU: f32 = 6.28318530;

let MAX_SOLID_VERTS: i64 = 1000000;
let GLB_MAX_BYTES:   i64 = 16777216; // Matches gltf::GLB_MAX_BYTES (16 MiB)
let GLB_MAGIC:       u32 = 1179937895; // "glTF"
let GLB_VER:         u32 = 2;
let GLB_CHUNK_JSON:  u32 = 1313821514; // "JSON"
let GLB_CHUNK_BIN:   u32 = 5130562;    // "BIN\0"

// Face selection masks for inset / bevel modifiers
let SEL_ALL:      i32 = 0;
let SEL_TOP:      i32 = 1;
let SEL_BOTTOM:   i32 = 2;
let SEL_LEFT:     i32 = 3;
let SEL_RIGHT:    i32 = 4;
let SEL_FRONT:    i32 = 5;
let SEL_BACK:     i32 = 6;
let SEL_SIDES:    i32 = 7;
let SEL_VERTICAL: i32 = 8;

// ============================================================================
// 1. Formally Verified Kernel Primitives (CBMC Rules R14 & R15)
// ============================================================================

struct GlbLayout {
    json_len:  u32  = 0,
    bin_len:   u32  = 0,
    total_len: u32  = 0,
    has_bin:   bool = false,
}

// Pack a directed half-edge (a -> b) into a sortable 64-bit integer key.
fn pack_directed_edge(a: u32, b: u32) -> u64 {
    return ((a as u64) << 32) | b;
}

// Reverse a packed directed half-edge (a -> b) to (b -> a).
fn flip_directed_edge(edge: u64) -> u64 {
    return ((edge & 4294967295) << 32) | (edge >> 32);
}

// Formal vertex/edge count & 4-byte GLB padding contracts (native K compiler + SMT verified).
fn checked_vertex_count(v: i64) -> i64
    ensures result == -1 || (result > 0 && result <= MAX_SOLID_VERTS)
{
    if v <= 0 || v > MAX_SOLID_VERTS { return -1; }
    return v;
}

fn checked_even_edge_count(n: i64) -> i64
    ensures result == -1 || (result > 0 && (result % 2) == 0)
{
    if n <= 0 || (n % 2) != 0 { return -1; }
    return n;
}

fn pad_align4(n: i64) -> i64
    requires n >= 0 && n <= GLB_MAX_BYTES
    ensures result >= n && result <= n + 3 && (result % 4) == 0
{
    let rem = n % 4;
    if rem == 0 { return n; }
    return n + (4 - rem);
}

fn glb_total_bytes(jpad: i64, bpad: i64) -> i64
    requires jpad >= 4 && jpad <= GLB_MAX_BYTES && bpad >= 0 && bpad <= GLB_MAX_BYTES && (jpad % 4) == 0 && (bpad % 4) == 0
    ensures result >= 24 && (result % 4) == 0
{
    if bpad > 0 { return 20 + jpad + 8 + bpad; }
    return 20 + jpad;
}

// Pure closed-solid edge-manifold predicate over sorted directed half-edges (CBMC Rule R14).
// Returns true iff:
//   - vertex_count in [1, MAX_SOLID_VERTS] and sorted_edges.len is a positive even count
//   - sorted_edges is strictly ascending (no duplicate directed edge)
//   - every directed edge (u -> v) has u != v and u, v < vertex_count
//   - every directed edge (u -> v) has its exact reverse (v -> u) present in sorted_edges
fn check_closed_manifold_edges(sorted_edges: const u64[:], vertex_count: i64) -> bool {
    let n = sorted_edges.len;
    if checked_vertex_count(vertex_count) < 0 { return false; }
    if checked_even_edge_count(n) < 0 { return false; }
    let vlim: u64 = vertex_count as u64;
    var i: i64 = 0;
    while i < n {
        let e = sorted_edges[i];
        let u = e >> 32;
        let v = e & 4294967295;
        if u >= vlim || v >= vlim || u == v { return false; }
        if i > 0 && sorted_edges[i - 1] >= e { return false; }
        i += 1;
    }
    var j: i64 = 0;
    while j < n {
        let target = flip_directed_edge(sorted_edges[j]);
        var lo: i64 = 0;
        var hi: i64 = n;
        var found = false;
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            let mv = sorted_edges[mid];
            if mv == target {
                found = true;
                break;
            }
            if mv < target {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if !found { return false; }
        j += 1;
    }
    return true;
}

// Pure 4-byte-aligned GLB 2.0 container layout & overflow validator (CBMC Rule R15).
// Guarantees padded JSON/BIN chunk lengths and total GLB size are 4-byte aligned,
// overflow-free, and accepted by gltf::parse_glb_header (<= GLB_MAX_BYTES).
fn validate_glb_layout(json_len: i64, bin_len: i64) -> GlbLayout, bool {
    var out = GlbLayout { .. };
    if json_len <= 0 || json_len > GLB_MAX_BYTES { return out, false; }
    if bin_len < 0 || bin_len > GLB_MAX_BYTES { return out, false; }
    let jpad = pad_align4(json_len);
    let bpad = if bin_len == 0 { 0 } else { pad_align4(bin_len) };
    let has_bin = bpad > 0;
    let total = glb_total_bytes(jpad, bpad);
    if total > GLB_MAX_BYTES { return out, false; }
    out = GlbLayout {
        json_len:  jpad as u32,
        bin_len:   bpad as u32,
        total_len: total as u32,
        has_bin:   has_bin,
    };
    return out, true;
}

// ============================================================================
// 2. Topology Report, Welding, Sorting & Multi-Part Gap Checks
// ============================================================================

struct TopologyReport {
    watertight:         bool   = false,
    raw_verts:          i64    = 0,
    welded_verts:       i64    = 0,
    tris:               i64    = 0,
    boundary_edges:     i64    = 0,
    non_manifold_edges: i64    = 0,
    degenerate_tris:    i64    = 0,
    shells:             i64    = 0,
    genus:              i64    = 0,
    volume:             f32    = 0.0,
    surface_area:       f32    = 0.0,
    aabb_min:           float3 = float3 { 0.0, 0.0, 0.0 },
    aabb_max:           float3 = float3 { 0.0, 0.0, 0.0 },
    has_leak:           bool   = false,
    leak_pos:           float3 = float3 { 0.0, 0.0, 0.0 },
}

struct PartMaterial {
    name:      u8[32] = [0; 32],
    name_len:  i64    = 0,
    color:     float3 = float3 { 0.78, 0.78, 0.80 },
    roughness: f32    = 0.45,
    metallic:  f32    = 0.0,
    emissive:  float3 = float3 { 0.0, 0.0, 0.0 },
    clearcoat: f32    = 0.0,
}

struct PartInfo {
    name:       u8[32]         = [0; 32],
    name_len:   i64            = 0,
    group:      u8[64]         = [0; 64],
    group_len:  i64            = 0,
    v_start:    i64            = 0,
    v_count:    i64            = 0,
    i_start:    i64            = 0,
    i_count:    i64            = 0,
    mat:        PartMaterial   = PartMaterial { .. },
    topo:       TopologyReport = TopologyReport { .. },
    hidden:     bool           = false,
}

root struct PartScene {
    parts:      PartInfo[>..]             = [],
    verts:      geometry::MeshVertex[>..] = [],
    indices:    u32[>..]                  = [],
    unit_scale: f32                       = 1.0,
}

fn scene_clear(sc: PartScene&) {
    sc.parts.clear();
    sc.verts.clear();
    sc.indices.clear();
    sc.unit_scale = 1.0;
}

fn scene_add_part(sc: PartScene&, name: const u8[:], mesh: const geometry::MeshData&,
                  mat: PartMaterial, hidden: bool = false, group: const u8[:] = "") -> i64 {
    var info = PartInfo { mat: mat, hidden: hidden, .. };
    let nlen = min(name.len, 32);
    for i in nlen { info.name[i] = name[i]; }
    info.name_len = nlen;
    let glen = min(group.len, 64);
    for i in glen { info.group[i] = group[i]; }
    info.group_len = glen;
    info.v_start = sc.verts.len;
    info.v_count = mesh.verts.len;
    info.i_start = sc.indices.len;
    info.i_count = mesh.indices.len;
    for v in mesh.verts { sc.verts.push(v); }
    for id in mesh.indices { sc.indices.push(id); }
    let _ = inspect_topology(mesh, info.topo);
    let idx = sc.parts.len;
    sc.parts.push(info);
    return idx;
}

fn scene_extract_mesh(sc: const PartScene&, part_idx: i64, out: geometry::MeshData&) -> bool {
    geometry::clear(out);
    if part_idx < 0 || part_idx >= sc.parts.len { return false; }
    let p = sc.parts[part_idx];
    for i in p.v_count { out.verts.push(sc.verts[p.v_start + i]); }
    for i in p.i_count { out.indices.push(sc.indices[p.i_start + i]); }
    geometry::compute_bounds(out);
    return out.indices.len >= 3;
}

struct GapWarning {
    part_a: i64 = 0,
    part_b: i64 = 0,
    gap:    f32 = 0.0,
}

// Iterative heapsort on u64 slice (O(N log N) worst case, zero recursion).
fn sort_u64(arr: u64[:]) {
    let n = arr.len;
    if n < 2 { return; }
    var start = n / 2 - 1;
    while start >= 0 {
        var root = start;
        while root * 2 + 1 < n {
            var child = root * 2 + 1;
            if child + 1 < n && arr[child] < arr[child + 1] { child += 1; }
            if arr[root] < arr[child] {
                let tmp = arr[root];
                arr[root] = arr[child];
                arr[child] = tmp;
                root = child;
            } else {
                break;
            }
        }
        start -= 1;
    }
    var end = n - 1;
    while end > 0 {
        let tmp = arr[end];
        arr[end] = arr[0];
        arr[0] = tmp;
        var root: i64 = 0;
        while root * 2 + 1 < end {
            var child = root * 2 + 1;
            if child + 1 < end && arr[child] < arr[child + 1] { child += 1; }
            if arr[root] < arr[child] {
                let t2 = arr[root];
                arr[root] = arr[child];
                arr[child] = t2;
                root = child;
            } else {
                break;
            }
        }
        end -= 1;
    }
}

fn bsearch_u64(sorted: const u64[:], key: u64) -> i64 {
    var lo: i64 = 0;
    var hi: i64 = sorted.len;
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        if sorted[mid] == key { return mid; }
        if sorted[mid] < key { lo = mid + 1; }
        else { hi = mid; }
    }
    return -1;
}

fn uf_find(parent: i64[:], x_in: i64) -> i64 {
    var x = x_in;
    while parent[x] != x {
        parent[x] = parent[parent[x]];
        x = parent[x];
    }
    return x;
}

fn uf_union(parent: i64[:], a: i64, b: i64) {
    let ra = uf_find(parent, a);
    let rb = uf_find(parent, b);
    if ra != rb { parent[rb] = ra; }
}

// Compute complete closed-solid topology report (watertightness, boundary/non-manifold counts,
// shells, genus, signed volume, surface area, bounding box, and leak location).
fn inspect_topology(mesh: const geometry::MeshData&, rep: TopologyReport&) -> bool {
    rep = TopologyReport { .. };
    rep.raw_verts = mesh.verts.len;
    let tri_count = mesh.indices.len / 3;
    if mesh.verts.len == 0 || tri_count == 0 { return false; }

    // Bounds
    var mn = mesh.verts[0].pos;
    var mx = mesh.verts[0].pos;
    for v in mesh.verts {
        mn = float3 { min(mn.x, v.pos.x), min(mn.y, v.pos.y), min(mn.z, v.pos.z) };
        mx = float3 { max(mx.x, v.pos.x), max(mx.y, v.pos.y), max(mx.z, v.pos.z) };
    }
    rep.aabb_min = mn;
    rep.aabb_max = mx;

    // Weld vertices spatially so flat-shaded / UV-split solids get exact manifold topology.
    var weld_id: i64[>..] = [];
    var uniq_pos: float3[>..] = [];
    var uniq_uv: float2[>..] = [];
    var uniq_col: u8[4][>..] = [];
    subd::weld_positions(mesh.verts, 0.00020, weld_id, uniq_pos, uniq_uv, uniq_col);
    let nv = uniq_pos.len;
    rep.welded_verts = nv;
    if nv < 3 { return false; }

    var parent: i64[>..] = [];
    parent.resize(nv, 0);
    var used: u8[>..] = [];
    used.resize(nv, 0);
    for vi in nv { parent[vi] = vi; }

    var edges: u64[>..] = [];
    var vol6: f64 = 0.0;
    var area2: f64 = 0.0;
    var valid_tris: i64 = 0;

    for t in tri_count {
        let i0 = mesh.indices[t * 3 + 0] as i64;
        let i1 = mesh.indices[t * 3 + 1] as i64;
        let i2 = mesh.indices[t * 3 + 2] as i64;
        if i0 >= mesh.verts.len || i1 >= mesh.verts.len || i2 >= mesh.verts.len {
            rep.degenerate_tris += 1;
            continue;
        }
        let w0 = weld_id[i0];
        let w1 = weld_id[i1];
        let w2 = weld_id[i2];
        if w0 == w1 || w1 == w2 || w2 == w0 {
            rep.degenerate_tris += 1;
            continue;
        }
        valid_tris += 1;
        used[w0] = 1; used[w1] = 1; used[w2] = 1;
        uf_union(parent[..], w0, w1);
        uf_union(parent[..], w1, w2);

        edges.push(pack_directed_edge(w0 as u32, w1 as u32));
        edges.push(pack_directed_edge(w1 as u32, w2 as u32));
        edges.push(pack_directed_edge(w2 as u32, w0 as u32));

        let p0 = uniq_pos[w0];
        let p1 = uniq_pos[w1];
        let p2 = uniq_pos[w2];
        let x0: f64 = p0.x; let y0: f64 = p0.y; let z0: f64 = p0.z;
        let x1: f64 = p1.x; let y1: f64 = p1.y; let z1: f64 = p1.z;
        let x2: f64 = p2.x; let y2: f64 = p2.y; let z2: f64 = p2.z;
        // Signed tetrahedron volume * 6 = dot(p0, cross(p1, p2))
        let cx = y1 * z2 - z1 * y2;
        let cy = z1 * x2 - x1 * z2;
        let cz = x1 * y2 - y1 * x2;
        vol6 += x0 * cx + y0 * cy + z0 * cz;
        // Triangle area * 2 = |cross(p1 - p0, p2 - p0)|
        let ex = x1 - x0; let ey = y1 - y0; let ez = z1 - z0;
        let fx = x2 - x0; let fy = y2 - y0; let fz = z2 - z0;
        let ax = ey * fz - ez * fy;
        let ay = ez * fx - ex * fz;
        let az = ex * fy - ey * fx;
        area2 += sqrt((ax * ax + ay * ay + az * az) as f32);
    }

    rep.tris = valid_tris;
    rep.volume = (vol6 / 6.0) as f32;
    rep.surface_area = (area2 * 0.5) as f32;
    if valid_tris == 0 { return false; }

    // Count connected shells & used welded vertices
    var used_v: i64 = 0;
    var shells: i64 = 0;
    for vi in nv {
        if used[vi] != 0 {
            used_v += 1;
            if uf_find(parent[..], vi) == vi { shells += 1; }
        }
    }
    rep.shells = shells;

    sort_u64(edges[..]);
    let wt = check_closed_manifold_edges(edges[..], nv);
    rep.watertight = wt;

    if wt {
        // Euler characteristic chi = V - E + F = 2 * (shells - genus)
        let e_undir = edges.len / 2;
        let chi = used_v - e_undir + valid_tris;
        rep.genus = shells - chi / 2;
        if rep.genus < 0 { rep.genus = 0; }
    } else {
        // Diagnose exact non-manifold duplicates and open boundary edges + first leak position
        var i: i64 = 0;
        while i < edges.len {
            let e = edges[i];
            if i + 1 < edges.len && edges[i + 1] == e {
                rep.non_manifold_edges += 1;
                if !rep.has_leak {
                    let u = (e >> 32) as i64;
                    let v = (e & 4294967295) as i64;
                    if u < nv && v < nv {
                        rep.has_leak = true;
                        rep.leak_pos = (uniq_pos[u] + uniq_pos[v]) * float3 { 0.5, 0.5, 0.5 };
                    }
                }
            } else {
                let rev = flip_directed_edge(e);
                if bsearch_u64(edges[..], rev) < 0 {
                    rep.boundary_edges += 1;
                    if !rep.has_leak {
                        let u = (e >> 32) as i64;
                        let v = (e & 4294967295) as i64;
                        if u < nv && v < nv {
                            rep.has_leak = true;
                            rep.leak_pos = (uniq_pos[u] + uniq_pos[v]) * float3 { 0.5, 0.5, 0.5 };
                        }
                    }
                }
            }
            i += 1;
        }
    }
    return wt;
}

// Compute minimum Euclidean gap between two AABBs (0 if overlapping/touching).
fn aabb_gap(amin: float3, amax: float3, bmin: float3, bmax: float3) -> f32 {
    let dx = max(0.0, max(amin.x - bmax.x, bmin.x - amax.x));
    let dy = max(0.0, max(amin.y - bmax.y, bmin.y - amax.y));
    let dz = max(0.0, max(amin.z - bmax.z, bmin.z - amax.z));
    return sqrt(dx * dx + dy * dy + dz * dz);
}

// Detect separate visible parts that almost touch (0 < gap < eps_gap), matching Bob's gap warning.
fn check_part_gaps(parts: const PartInfo[:], eps_gap: f32, out: GapWarning[>..]&) {
    out.clear();
    let n = parts.len;
    for i in n {
        if parts[i].hidden || parts[i].topo.tris == 0 { continue; }
        var j = i + 1;
        while j < n {
            if !parts[j].hidden && parts[j].topo.tris > 0 {
                let g = aabb_gap(parts[i].topo.aabb_min, parts[i].topo.aabb_max,
                                 parts[j].topo.aabb_min, parts[j].topo.aabb_max);
                if g > 0.0002 && g < eps_gap {
                    out.push(GapWarning { part_a: i, part_b: j, gap: g });
                }
            }
            j += 1;
        }
    }
}

// ============================================================================
// 3. Mesh Construction Helpers & Flat / Smooth Normal Finalizers
// ============================================================================

fn push_tri_flat(out: geometry::MeshData&, p0: float3, p1: float3, p2: float3) {
    let e1 = p1 - p0;
    let e2 = p2 - p0;
    let n = geometry::safe_norm(cross(e1, e2), float3 { 0.0, 1.0, 0.0 });
    // Box-projected UVs from dominant face normal
    let ax = abs(n.x); let ay = abs(n.y); let az = abs(n.z);
    let uv0 = if ay >= ax && ay >= az { float2 { p0.x, p0.z } }
              else if ax >= az { float2 { p0.z, p0.y } }
              else { float2 { p0.x, p0.y } };
    let uv1 = if ay >= ax && ay >= az { float2 { p1.x, p1.z } }
              else if ax >= az { float2 { p1.z, p1.y } }
              else { float2 { p1.x, p1.y } };
    let uv2 = if ay >= ax && ay >= az { float2 { p2.x, p2.z } }
              else if ax >= az { float2 { p2.z, p2.y } }
              else { float2 { p2.x, p2.y } };
    let base = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: p0, normal: n, uv: uv0, color: [255, 255, 255, 255], .. });
    out.verts.push(geometry::MeshVertex { pos: p1, normal: n, uv: uv1, color: [255, 255, 255, 255], .. });
    out.verts.push(geometry::MeshVertex { pos: p2, normal: n, uv: uv2, color: [255, 255, 255, 255], .. });
    out.indices.push(base);
    out.indices.push(base + 1);
    out.indices.push(base + 2);
}

fn push_quad_flat(out: geometry::MeshData&, p0: float3, p1: float3, p2: float3, p3: float3) {
    push_tri_flat(out, p0, p1, p2);
    push_tri_flat(out, p0, p2, p3);
}

fn copy_mesh(dst: geometry::MeshData&, src: const geometry::MeshData&) {
    dst.verts.clear();
    dst.indices.clear();
    for v in src.verts { dst.verts.push(v); }
    for id in src.indices { dst.indices.push(id); }
    dst.aabb_min = src.aabb_min;
    dst.aabb_max = src.aabb_max;
}

fn flat_normals(m: geometry::MeshData&) {
    var rebuilt = geometry::MeshData { .. };
    let tri_count = m.indices.len / 3;
    for t in tri_count {
        let i0 = m.indices[t * 3 + 0] as i64;
        let i1 = m.indices[t * 3 + 1] as i64;
        let i2 = m.indices[t * 3 + 2] as i64;
        if i0 < m.verts.len && i1 < m.verts.len && i2 < m.verts.len {
            push_tri_flat(rebuilt, m.verts[i0].pos, m.verts[i1].pos, m.verts[i2].pos);
        }
    }
    geometry::compute_tangents(rebuilt);
    copy_mesh(m, rebuilt);
}

// Recompute smooth vertex normals across spatially welded vertices while preserving sharp creases (> 48 deg).
fn smooth_normals(m: geometry::MeshData&) {
    if m.verts.len == 0 || m.indices.len < 3 { return; }
    var weld_id: i64[>..] = [];
    var uniq_pos: float3[>..] = [];
    var uniq_uv: float2[>..] = [];
    var uniq_col: u8[4][>..] = [];
    subd::weld_positions(m.verts, 0.00020, weld_id, uniq_pos, uniq_uv, uniq_col);
    let nv = uniq_pos.len;
    let tc = m.indices.len / 3;
    var face_n: float3[>..] = [];
    var tri_head: i64[>..] = [];
    tri_head.resize(nv, -1);
    var adj_tri: i64[>..] = [];
    var adj_next: i64[>..] = [];

    for t in tc {
        let i0 = m.indices[t * 3 + 0] as i64;
        let i1 = m.indices[t * 3 + 1] as i64;
        let i2 = m.indices[t * 3 + 2] as i64;
        var fnrm = float3 { 0.0, 1.0, 0.0 };
        if i0 < m.verts.len && i1 < m.verts.len && i2 < m.verts.len {
            fnrm = geometry::safe_norm(cross(m.verts[i1].pos - m.verts[i0].pos, m.verts[i2].pos - m.verts[i0].pos), fnrm);
            let ws: i64[3] = [weld_id[i0], weld_id[i1], weld_id[i2]];
            for k in 3 {
                let slot = adj_tri.len;
                adj_tri.push(t);
                adj_next.push(tri_head[ws[k]]);
                tri_head[ws[k]] = slot;
            }
        }
        face_n.push(fnrm);
    }

    let cos_crease: f32 = 0.67; // ~48 deg crease preservation
    for t in tc {
        let fn0 = face_n[t];
        for k in 3 {
            let vi = m.indices[t * 3 + k] as i64;
            if vi >= m.verts.len { continue; }
            let w = weld_id[vi];
            var acc = fn0;
            var cur = tri_head[w];
            while cur >= 0 {
                let ot = adj_tri[cur];
                if ot != t && dot(fn0, face_n[ot]) >= cos_crease {
                    acc = acc + face_n[ot];
                }
                cur = adj_next[cur];
            }
            m.verts[vi].normal = geometry::safe_norm(acc, fn0);
        }
    }
    geometry::compute_tangents(m);
}

// ============================================================================
// 4. Watertight Solid Primitives (Guaranteed WT=ok, Outward CCW Winding)
// ============================================================================

// Solid rectangular box of full dimensions (sx, sy, sz) centered at origin.
fn prim_box(out: geometry::MeshData&, size: float3) {
    geometry::clear(out);
    let hx = max(abs(size.x) * 0.5, 0.001);
    let hy = max(abs(size.y) * 0.5, 0.001);
    let hz = max(abs(size.z) * 0.5, 0.001);
    let p000 = float3 { -hx, -hy, -hz };
    let p100 = float3 {  hx, -hy, -hz };
    let p110 = float3 {  hx,  hy, -hz };
    let p010 = float3 { -hx,  hy, -hz };
    let p001 = float3 { -hx, -hy,  hz };
    let p101 = float3 {  hx, -hy,  hz };
    let p111 = float3 {  hx,  hy,  hz };
    let p011 = float3 { -hx,  hy,  hz };
    // +Z front, -Z back, +X right, -X left, +Y top, -Y bottom (outward CCW)
    push_quad_flat(out, p001, p101, p111, p011);
    push_quad_flat(out, p100, p000, p010, p110);
    push_quad_flat(out, p101, p100, p110, p111);
    push_quad_flat(out, p000, p001, p011, p010);
    push_quad_flat(out, p011, p111, p110, p010);
    push_quad_flat(out, p000, p100, p101, p001);
    geometry::compute_tangents(out);
}

// Watertight beveled solid box of full dimensions (sx, sy, sz).
fn prim_bevel_box(out: geometry::MeshData&, size: float3, radius: f32, segs: i64 = 2) {
    let half = float3 { max(abs(size.x) * 0.5, 0.002), max(abs(size.y) * 0.5, 0.002), max(abs(size.z) * 0.5, 0.002) };
    geometry::build_bevel_box(out, half, radius, clamp(segs, 1, 4));
}

// Watertight cylinder, frustum, or cone (when r_top <= 0.0001) along Y axis, centered at origin.
fn prim_cylinder(out: geometry::MeshData&, r_bot_in: f32, r_top_in: f32, height_in: f32, segs_in: i64 = 24) {
    geometry::clear(out);
    let segs = clamp(segs_in, 3, 96);
    let h = max(abs(height_in), 0.001);
    let hy = h * 0.5;
    let rb = max(abs(r_bot_in), 0.0);
    let rt = max(abs(r_top_in), 0.0);
    if rb < 0.0001 && rt < 0.0001 { return; }

    var bot_ring: float3[>..] = [];
    var top_ring: float3[>..] = [];
    for s in segs {
        let th = (s as f32 / segs) * TAU;
        let c = cos(th);
        let sn = sin(th);
        bot_ring.push(float3 { c * rb, -hy, sn * rb });
        top_ring.push(float3 { c * rt,  hy, sn * rt });
    }
    let bot_c = float3 { 0.0, -hy, 0.0 };
    let top_c = float3 { 0.0,  hy, 0.0 };

    for s in segs {
        let ns = (s + 1) % segs;
        if rb > 0.0001 && rt > 0.0001 {
            // Side quad (outward CCW when viewed from +X/+Z looking toward origin)
            push_quad_flat(out, bot_ring[ns], bot_ring[s], top_ring[s], top_ring[ns]);
            // Bottom cap (-Y outward)
            push_tri_flat(out, bot_c, bot_ring[s], bot_ring[ns]);
            // Top cap (+Y outward)
            push_tri_flat(out, top_c, top_ring[ns], top_ring[s]);
        } else if rt <= 0.0001 {
            // Cone pointing up (+Y apex)
            push_tri_flat(out, bot_ring[ns], bot_ring[s], top_c);
            push_tri_flat(out, bot_c, bot_ring[s], bot_ring[ns]);
        } else {
            // Inverted cone pointing down (-Y apex)
            push_tri_flat(out, bot_c, top_ring[s], top_ring[ns]);
            push_tri_flat(out, top_c, top_ring[ns], top_ring[s]);
        }
    }
    geometry::compute_tangents(out);
}

// Pole-free watertight icosphere (subdiv in 0..3).
fn prim_icosphere(out: geometry::MeshData&, radius_in: f32, subdiv_in: i64 = 2) {
    geometry::clear(out);
    let r = max(abs(radius_in), 0.001);
    let subdiv = clamp(subdiv_in, 0, 3);
    let t: f32 = ((1.0 + sqrt(5.0)) * 0.5) as f32;
    let raw_v: float3[12] = [
        float3 { -1.0,  t,  0.0 }, float3 {  1.0,  t,  0.0 }, float3 { -1.0, -t,  0.0 }, float3 {  1.0, -t,  0.0 },
        float3 {  0.0, -1.0,  t }, float3 {  0.0,  1.0,  t }, float3 {  0.0, -1.0, -t }, float3 {  0.0,  1.0, -t },
        float3 {  t,  0.0, -1.0 }, float3 {  t,  0.0,  1.0 }, float3 { -t,  0.0, -1.0 }, float3 { -t,  0.0,  1.0 },
    ];
    let faces: i64[60] = [
        0, 11, 5,   0, 5, 1,    0, 1, 7,    0, 7, 10,   0, 10, 11,
        1, 5, 9,    5, 11, 4,   11, 10, 2,  10, 7, 6,   7, 1, 8,
        3, 9, 4,    3, 4, 2,    3, 2, 6,    3, 6, 8,    3, 8, 9,
        4, 9, 5,    2, 4, 11,   6, 2, 10,   8, 6, 7,    9, 8, 1,
    ];
    var verts: float3[>..] = [];
    for v in raw_v {
        verts.push(geometry::safe_norm(v, float3 { 0.0, 1.0, 0.0 }) * float3 { r, r, r });
    }
    var tris: i64[>..] = [];
    for f in faces { tris.push(f); }

    for _lvl in subdiv {
        var next_tris: i64[>..] = [];
        var edge_a: i64[>..] = [];
        var edge_b: i64[>..] = [];
        var edge_m: i64[>..] = [];
        var edge_next: i64[>..] = [];
        var edge_heads: i64[>..] = [];
        edge_heads.resize(4096, -1);
        var ti: i64 = 0;
        while ti + 2 < tris.len {
            let a = tris[ti]; let b = tris[ti + 1]; let c = tris[ti + 2];
            var mids: i64[3] = [0, 0, 0];
            let pairs_u: i64[3] = [a, b, c];
            let pairs_v: i64[3] = [b, c, a];
            for k in 3 {
                let lo = min(pairs_u[k], pairs_v[k]);
                let hi = max(pairs_u[k], pairs_v[k]);
                let eh = ((lo * 73856093) ^ (hi * 19349663)) & 4095;
                var found: i64 = -1;
                var cur_e = edge_heads[eh];
                while cur_e >= 0 {
                    if edge_a[cur_e] == lo && edge_b[cur_e] == hi { found = edge_m[cur_e]; break; }
                    cur_e = edge_next[cur_e];
                }
                if found < 0 {
                    let mp = geometry::safe_norm((verts[lo] + verts[hi]) * float3 { 0.5, 0.5, 0.5 }, float3 { 0.0, 1.0, 0.0 }) * float3 { r, r, r };
                    found = verts.len;
                    verts.push(mp);
                    let slot = edge_a.len;
                    edge_a.push(lo); edge_b.push(hi); edge_m.push(found);
                    edge_next.push(edge_heads[eh]);
                    edge_heads[eh] = slot;
                }
                mids[k] = found;
            }
            next_tris.append([a, mids[0], mids[2]]);
            next_tris.append([b, mids[1], mids[0]]);
            next_tris.append([c, mids[2], mids[1]]);
            next_tris.append([mids[0], mids[1], mids[2]]);
            ti += 3;
        }
        tris = copy(next_tris);
    }

    for v in verts {
        let n = geometry::safe_norm(v, float3 { 0.0, 1.0, 0.0 });
        let u = atan2(n.z, n.x) / TAU + 0.5;
        let vv = acos(clamp(n.y, -1.0, 1.0)) / PI;
        out.verts.push(geometry::MeshVertex {
            pos: v, normal: n, uv: float2 { u, vv }, color: [255, 255, 255, 255], ..
        });
    }
    for idx in tris { out.indices.push(idx as u32); }
    geometry::compute_tangents(out);
}

// Watertight torus in XZ plane around Y axis (genus = 1).
fn prim_torus(out: geometry::MeshData&, major_r_in: f32, minor_r_in: f32, segs_in: i64 = 24, rings_in: i64 = 12) {
    geometry::clear(out);
    let maj = max(abs(major_r_in), 0.01);
    let mnr = clamp(abs(minor_r_in), 0.002, maj * 0.92);
    let su = clamp(segs_in, 6, 72);
    let sv = clamp(rings_in, 4, 48);

    for i in su {
        let th = (i as f32 / su) * TAU;
        let ct = cos(th); let st = sin(th);
        for j in sv {
            let ph = (j as f32 / sv) * TAU;
            let cp = cos(ph); let sp = sin(ph);
            let rr = maj + mnr * cp;
            let pos = float3 { rr * ct, mnr * sp, rr * st };
            let nrm = geometry::safe_norm(float3 { cp * ct, sp, cp * st }, float3 { 0.0, 1.0, 0.0 });
            out.verts.push(geometry::MeshVertex {
                pos: pos, normal: nrm,
                uv: float2 { i as f32 / su, j as f32 / sv },
                color: [255, 255, 255, 255], ..
            });
        }
    }
    for i in su {
        let ni = (i + 1) % su;
        for j in sv {
            let nj = (j + 1) % sv;
            let a = (i * sv + j) as u32;
            let b = (ni * sv + j) as u32;
            let c = (ni * sv + nj) as u32;
            let d = (i * sv + nj) as u32;
            // Outward CCW winding around torus tube
            out.indices.append([a, c, b, a, d, c]);
        }
    }
    geometry::compute_tangents(out);
}

// Watertight solid of revolution around Y axis from 2D profile (r, y).
// Auto-closes start/end caps to axis r=0 if profile does not start/end on the axis.
fn prim_revolve(out: geometry::MeshData&, prof_r: const f32[:], prof_y: const f32[:], segs_in: i64 = 24) {
    geometry::clear(out);
    let n0 = min(prof_r.len, prof_y.len);
    if n0 < 2 { return; }
    let segs = clamp(segs_in, 3, 96);

    var pr: f32[>..] = [];
    var py: f32[>..] = [];
    let closed_loop = n0 >= 4
        && abs(prof_r[0] - prof_r[n0 - 1]) < 0.0005
        && abs(prof_y[0] - prof_y[n0 - 1]) < 0.0005;
    if closed_loop {
        for i in n0 {
            pr.push(max(0.0, prof_r[i]));
            py.push(prof_y[i]);
        }
        // Normalize closed (r, y) loop to CCW (positive signed area) so normals always face outward
        var area2: f32 = 0.0;
        for i in pr.len - 1 {
            area2 += pr[i] * py[i + 1] - pr[i + 1] * py[i];
        }
        if area2 < 0.0 {
            var lo: i64 = 0;
            var hi: i64 = pr.len - 1;
            while lo < hi {
                let tr = pr[lo]; pr[lo] = pr[hi]; pr[hi] = tr;
                let ty = py[lo]; py[lo] = py[hi]; py[hi] = ty;
                lo += 1; hi -= 1;
            }
        }
    } else {
        if prof_r[0] > 0.0005 {
            pr.push(0.0);
            py.push(prof_y[0]);
        }
        for i in n0 {
            pr.push(max(0.0, prof_r[i]));
            py.push(prof_y[i]);
        }
        if pr[pr.len - 1] > 0.0005 {
            pr.push(0.0);
            py.push(py[py.len - 1]);
        }

        // Ensure open profile runs bottom-to-top so outward normals point away from the axis
        if py[0] > py[py.len - 1] {
            var lo: i64 = 0;
            var hi: i64 = pr.len - 1;
            while lo < hi {
                let tr = pr[lo]; pr[lo] = pr[hi]; pr[hi] = tr;
                let ty = py[lo]; py[lo] = py[hi]; py[hi] = ty;
                lo += 1; hi -= 1;
            }
        }
    }

    for k in pr.len - 1 {
        let r0 = pr[k]; let y0 = py[k];
        let r1 = pr[k + 1]; let y1 = py[k + 1];
        if abs(r0 - r1) < 0.00005 && abs(y0 - y1) < 0.00005 { continue; }
        for s in segs {
            let ns = (s + 1) % segs;
            let th0 = (s as f32 / segs) * TAU;
            let th1 = (ns as f32 / segs) * TAU;
            let c0 = cos(th0); let s0 = sin(th0);
            let c1 = cos(th1); let s1 = sin(th1);
            let a0 = float3 { c0 * r0, y0, s0 * r0 };
            let a1 = float3 { c1 * r0, y0, s1 * r0 };
            let b0 = float3 { c0 * r1, y1, s0 * r1 };
            let b1 = float3 { c1 * r1, y1, s1 * r1 };
            if r0 <= 0.0002 && r1 > 0.0002 {
                push_tri_flat(out, float3 { 0.0, y0, 0.0 }, b0, b1);
            } else if r1 <= 0.0002 && r0 > 0.0002 {
                push_tri_flat(out, float3 { 0.0, y1, 0.0 }, a1, a0);
            } else if r0 > 0.0002 && r1 > 0.0002 {
                push_quad_flat(out, a1, a0, b0, b1);
            }
        }
    }
    geometry::compute_tangents(out);
}

fn cross2d(ax: f32, az: f32, bx: f32, bz: f32, cx: f32, cz: f32) -> f32 {
    return (bx - ax) * (cz - az) - (bz - az) * (cx - ax);
}

fn point_in_tri2d(px: f32, pz: f32, ax: f32, az: f32, bx: f32, bz: f32, cx: f32, cz: f32) -> bool {
    let c1 = cross2d(ax, az, bx, bz, px, pz);
    let c2 = cross2d(bx, bz, cx, cz, px, pz);
    let c3 = cross2d(cx, cz, ax, az, px, pz);
    return c1 >= -0.00001 && c2 >= -0.00001 && c3 >= -0.00001;
}

// Watertight 2D polygon extrusion along Y by height `h`, centered at y=0 (ear-clipping caps).
fn prim_extrude(out: geometry::MeshData&, xs_in: const f32[:], zs_in: const f32[:], height_in: f32) {
    geometry::clear(out);
    let n = min(xs_in.len, zs_in.len);
    if n < 3 { return; }
    let hy = max(abs(height_in) * 0.5, 0.001);

    // Copy and normalize to CCW in (x, z) so signed area > 0
    var xs: f32[>..] = [];
    var zs: f32[>..] = [];
    var area2: f32 = 0.0;
    for i in n {
        let ni = (i + 1) % n;
        area2 += xs_in[i] * zs_in[ni] - xs_in[ni] * zs_in[i];
    }
    if abs(area2) < 0.000001 { return; }
    if area2 > 0.0 {
        for i in n { xs.push(xs_in[i]); zs.push(zs_in[i]); }
    } else {
        var i = n - 1;
        while i >= 0 { xs.push(xs_in[i]); zs.push(zs_in[i]); i -= 1; }
    }

    // Side walls (for CCW in (x,z), outward normal points right of edge p[i]->p[ni])
    for i in n {
        let ni = (i + 1) % n;
        let b0 = float3 { xs[i],  -hy, zs[i]  };
        let b1 = float3 { xs[ni], -hy, zs[ni] };
        let t0 = float3 { xs[i],   hy, zs[i]  };
        let t1 = float3 { xs[ni],  hy, zs[ni] };
        push_quad_flat(out, b1, b0, t0, t1);
    }

    // Ear-clipping triangulation for top (+Y) and bottom (-Y) caps
    var idx: i64[>..] = [];
    for i in n { idx.push(i); }
    var guard_iters: i64 = 0;
    while idx.len > 3 && guard_iters < n * n + 8 {
        guard_iters += 1;
        var clipped = false;
        let m = idx.len;
        for k in m {
            let i0 = idx[(k + m - 1) % m];
            let i1 = idx[k];
            let i2 = idx[(k + 1) % m];
            if cross2d(xs[i0], zs[i0], xs[i1], zs[i1], xs[i2], zs[i2]) <= 0.000001 { continue; }
            var inside = false;
            for j in m {
                let ij = idx[j];
                if ij == i0 || ij == i1 || ij == i2 { continue; }
                if point_in_tri2d(xs[ij], zs[ij], xs[i0], zs[i0], xs[i1], zs[i1], xs[i2], zs[i2]) {
                    inside = true;
                    break;
                }
            }
            if !inside {
                // Top cap (+Y outward: reverse (x,z) CCW -> CW in x,z gives +Y cross!)
                push_tri_flat(out,
                    float3 { xs[i0], hy, zs[i0] },
                    float3 { xs[i2], hy, zs[i2] },
                    float3 { xs[i1], hy, zs[i1] });
                // Bottom cap (-Y outward)
                push_tri_flat(out,
                    float3 { xs[i0], -hy, zs[i0] },
                    float3 { xs[i1], -hy, zs[i1] },
                    float3 { xs[i2], -hy, zs[i2] });
                // Remove k from idx
                var next_idx: i64[>..] = [];
                for j in m { if j != k { next_idx.push(idx[j]); } }
                idx = copy(next_idx);
                clipped = true;
                break;
            }
        }
        if !clipped { break; }
    }
    if idx.len == 3 {
        let i0 = idx[0]; let i1 = idx[1]; let i2 = idx[2];
        push_tri_flat(out,
            float3 { xs[i0], hy, zs[i0] },
            float3 { xs[i2], hy, zs[i2] },
            float3 { xs[i1], hy, zs[i1] });
        push_tri_flat(out,
            float3 { xs[i0], -hy, zs[i0] },
            float3 { xs[i1], -hy, zs[i1] },
            float3 { xs[i2], -hy, zs[i2] });
    }
    geometry::compute_tangents(out);
}

// Watertight swept circular tube along 3D polyline with parallel-transport frames and end caps.
fn prim_tube(out: geometry::MeshData&, path: const float3[:], radii: const f32[:], segs_in: i64 = 14) {
    geometry::clear(out);
    if path.len < 2 { return; }
    let segs = clamp(segs_in, 4, 48);
    let np = path.len;

    var rings: float3[>..] = [];
    var prev_t = geometry::safe_norm(path[1] - path[0], float3 { 0.0, 1.0, 0.0 });
    let ref_up = if abs(prev_t.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
    var cur_n = geometry::safe_norm(cross(ref_up, prev_t), float3 { 1.0, 0.0, 0.0 });
    var cur_b = geometry::safe_norm(cross(prev_t, cur_n), float3 { 0.0, 0.0, 1.0 });

    for pi in np {
        let tang = if pi == 0 {
            geometry::safe_norm(path[1] - path[0], prev_t)
        } else if pi == np - 1 {
            geometry::safe_norm(path[np - 1] - path[np - 2], prev_t)
        } else {
            geometry::safe_norm(path[pi + 1] - path[pi - 1], prev_t)
        };
        if pi > 0 {
            // Project previous normal onto plane perpendicular to new tangent (Bishop frame)
            let proj = cur_n - tang * float3 { dot(cur_n, tang), dot(cur_n, tang), dot(cur_n, tang) };
            cur_n = geometry::safe_norm(proj, cur_n);
            cur_b = geometry::safe_norm(cross(tang, cur_n), cur_b);
        }
        prev_t = tang;
        let rad = if radii.len == 0 { 0.05 }
                  else if pi < radii.len { max(abs(radii[pi]), 0.002) }
                  else { max(abs(radii[radii.len - 1]), 0.002) };
        for s in segs {
            let th = (s as f32 / segs) * TAU;
            let c = cos(th) * rad;
            let sn = sin(th) * rad;
            rings.push(path[pi] + cur_n * float3 { c, c, c } + cur_b * float3 { sn, sn, sn });
        }
    }

    for pi in np - 1 {
        let b0 = pi * segs;
        let b1 = (pi + 1) * segs;
        for s in segs {
            let ns = (s + 1) % segs;
            push_quad_flat(out, rings[b0 + s], rings[b0 + ns], rings[b1 + ns], rings[b1 + s]);
        }
    }
    // Start and end caps
    let last_b = (np - 1) * segs;
    for s in segs {
        let ns = (s + 1) % segs;
        push_tri_flat(out, path[0], rings[ns], rings[s]);
        push_tri_flat(out, path[np - 1], rings[last_b + s], rings[last_b + ns]);
    }
    geometry::compute_tangents(out);
}

// Watertight capsule solid along Y axis (total height = cyl_h + 2*r, centered at origin).
fn prim_capsule(out: geometry::MeshData&, radius_in: f32, height_in: f32, segs_in: i64 = 24) {
    let r = max(abs(radius_in), 0.005);
    let cyl_h = max(0.0, abs(height_in) - r * 2.0);
    let half_c = cyl_h * 0.5;
    let rings: i64 = 6;
    var pr: f32[>..] = [];
    var py: f32[>..] = [];
    // Bottom hemisphere (-PI/2 .. 0)
    for k in rings + 1 {
        let ang = -PI * 0.5 + (k as f32 / rings) * (PI * 0.5);
        pr.push(max(0.0, cos(ang) * r));
        py.push(-half_c + sin(ang) * r);
    }
    // Top hemisphere (0 .. +PI/2)
    for k in rings + 1 {
        let ang = (k as f32 / rings) * (PI * 0.5);
        pr.push(max(0.0, cos(ang) * r));
        py.push(half_c + sin(ang) * r);
    }
    prim_revolve(out, pr[..], py[..], clamp(segs_in, 8, 64));
}

// Watertight spur gear solid (star-convex radial cap fan around origin, pitch_r = module * teeth / 2).
fn prim_gear(out: geometry::MeshData&, teeth_in: i64, mod_in: f32, height_in: f32) {
    geometry::clear(out);
    let z = clamp(teeth_in, 5, 72);
    let m = max(abs(mod_in), 0.005);
    let hy = max(abs(height_in) * 0.5, 0.0025);
    let pitch_r = m * z * 0.5;
    let add_r = pitch_r + m;
    let ded_r = max(m * 0.5, pitch_r - 1.25 * m);
    let step = TAU / z;

    var xs: f32[>..] = [];
    var zs: f32[>..] = [];
    for i in z {
        let base = i * step;
        let a0 = base + step * 0.08;
        let a1 = base + step * 0.22;
        let a2 = base + step * 0.48;
        let a3 = base + step * 0.62;
        xs.push(cos(a0) * ded_r); zs.push(sin(a0) * ded_r);
        xs.push(cos(a1) * add_r); zs.push(sin(a1) * add_r);
        xs.push(cos(a2) * add_r); zs.push(sin(a2) * add_r);
        xs.push(cos(a3) * ded_r); zs.push(sin(a3) * ded_r);
    }
    let n = xs.len;
    let top_c = float3 { 0.0,  hy, 0.0 };
    let bot_c = float3 { 0.0, -hy, 0.0 };
    for i in n {
        let ni = (i + 1) % n;
        let b0 = float3 { xs[i],  -hy, zs[i]  };
        let b1 = float3 { xs[ni], -hy, zs[ni] };
        let t0 = float3 { xs[i],   hy, zs[i]  };
        let t1 = float3 { xs[ni],  hy, zs[ni] };
        push_quad_flat(out, b1, b0, t0, t1);
        push_tri_flat(out, top_c, t1, t0);
        push_tri_flat(out, bot_c, b0, b1);
    }
    geometry::compute_tangents(out);
}

// Catmull-Rom smooth spline resampling for 2D/3D point lists (used by spline(...) in `.pipe`).
fn resample_catmull_rom(pts: const float3[:], steps_per_seg: i64, out: float3[>..]&) {
    out.clear();
    let n = pts.len;
    if n < 2 {
        for p in pts { out.push(p); }
        return;
    }
    let st = clamp(steps_per_seg, 1, 32);
    for i in n - 1 {
        let p0 = pts[if i > 0 { i - 1 } else { 0 }];
        let p1 = pts[i];
        let p2 = pts[i + 1];
        let p3 = pts[if i + 2 < n { i + 2 } else { n - 1 }];
        for s in st {
            let t = (s as f32) / st;
            let t2 = t * t;
            let t3 = t2 * t;
            let x = 0.5 * ((2.0 * p1.x) + (-p0.x + p2.x) * t + (2.0 * p0.x - 5.0 * p1.x + 4.0 * p2.x - p3.x) * t2 + (-p0.x + 3.0 * p1.x - 3.0 * p2.x + p3.x) * t3);
            let y = 0.5 * ((2.0 * p1.y) + (-p0.y + p2.y) * t + (2.0 * p0.y - 5.0 * p1.y + 4.0 * p2.y - p3.y) * t2 + (-p0.y + 3.0 * p1.y - 3.0 * p2.y + p3.y) * t3);
            let z = 0.5 * ((2.0 * p1.z) + (-p0.z + p2.z) * t + (2.0 * p0.z - 5.0 * p1.z + 4.0 * p2.z - p3.z) * t2 + (-p0.z + 3.0 * p1.z - 3.0 * p2.z + p3.z) * t3);
            out.push(float3 { x, y, z });
        }
    }
    out.push(pts[n - 1]);
}

// ============================================================================
// 5. High-Precision f64 BSP Solid Boolean CSG + T-Junction Watertight Repair
// ============================================================================

struct Vec3d {
    x: f64 = 0.0,
    y: f64 = 0.0,
    z: f64 = 0.0,
}

fn v3d_add(a: Vec3d, b: Vec3d) -> Vec3d { return Vec3d { x: a.x + b.x, y: a.y + b.y, z: a.z + b.z }; }
fn v3d_sub(a: Vec3d, b: Vec3d) -> Vec3d { return Vec3d { x: a.x - b.x, y: a.y - b.y, z: a.z - b.z }; }
fn v3d_scale(a: Vec3d, s: f64) -> Vec3d { return Vec3d { x: a.x * s, y: a.y * s, z: a.z * s }; }
fn v3d_dot(a: Vec3d, b: Vec3d) -> f64 { return a.x * b.x + a.y * b.y + a.z * b.z; }
fn v3d_cross(a: Vec3d, b: Vec3d) -> Vec3d {
    return Vec3d { x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x };
}
fn v3d_lerp(a: Vec3d, b: Vec3d, t: f64) -> Vec3d {
    return Vec3d { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, z: a.z + (b.z - a.z) * t };
}
fn v3d_norm(a: Vec3d) -> Vec3d, bool {
    let l2 = v3d_dot(a, a);
    if l2 <= 1e-22 { return Vec3d { x: 0.0, y: 1.0, z: 0.0 }, false; }
    let l = sqrt(l2 as f32) as f64;
    if l <= 1e-11 { return Vec3d { x: 0.0, y: 1.0, z: 0.0 }, false; }
    // One Newton-Raphson step for full f64 precision from f32 sqrt
    let inv = 0.5 * (1.0 / l + 1.0 / (l2 / l));
    return v3d_scale(a, inv), true;
}

struct Plane64 {
    n: Vec3d = Vec3d { x: 0.0, y: 1.0, z: 0.0 },
    w: f64   = 0.0,
}

fn plane_from_pts(a: Vec3d, b: Vec3d, c: Vec3d) -> Plane64, bool {
    let n, ok = v3d_norm(v3d_cross(v3d_sub(b, a), v3d_sub(c, a)));
    if !ok { return Plane64 { .. }, false; }
    return Plane64 { n: n, w: v3d_dot(n, a) }, true;
}

fn plane_flip(p: Plane64) -> Plane64 {
    return Plane64 { n: Vec3d { x: -p.n.x, y: -p.n.y, z: -p.n.z }, w: -p.w };
}

// Flat polygon store: each poly is a slice [start..start+len) in a shared vertex pool.
struct PolySpan {
    start: i64     = 0,
    count: i64     = 0,
    plane: Plane64 = Plane64 { .. },
}

root struct PolyStore {
    verts: Vec3d[>..]    = [],
    polys: PolySpan[>..] = [],
}

fn store_push_poly(st: PolyStore&, pts: const Vec3d[:], pl: Plane64) -> i64 {
    let id = st.polys.len;
    let s = st.verts.len;
    for p in pts { st.verts.push(p); }
    st.polys.push(PolySpan { start: s, count: pts.len, plane: pl });
    return id;
}

fn store_flip_poly(st: PolyStore&, pid: i64) {
    let s = st.polys[pid].start;
    let n = st.polys[pid].count;
    var lo: i64 = 0;
    var hi: i64 = n - 1;
    while lo < hi {
        let tmp = st.verts[s + lo];
        st.verts[s + lo] = st.verts[s + hi];
        st.verts[s + hi] = tmp;
        lo += 1; hi -= 1;
    }
    st.polys[pid].plane = plane_flip(st.polys[pid].plane);
}

let BSP_EPS:       f64 = 1e-5;
let BSP_COPLANAR:  i32 = 0;
let BSP_FRONT:     i32 = 1;
let BSP_BACK:      i32 = 2;
let BSP_SPANNING:  i32 = 3;
let MAX_BSP_NODES: i64 = 256000;
let MAX_BSP_DEPTH: i64 = 1024;

// Split polygon `pid` against `plane`, pushing results into the 4 output ID lists.
fn split_polygon(st: PolyStore&, plane: Plane64, pid: i64,
                 coplanar_front: i64[>..]&, coplanar_back: i64[>..]&,
                 front: i64[>..]&, back: i64[>..]&) {
    let sp = st.polys[pid];
    let n = sp.count;
    if n < 3 { return; }
    var poly_type: i32 = 0;
    var types: i32[>..] = [];
    for i in n {
        let p = st.verts[sp.start + i];
        let t = v3d_dot(plane.n, p) - plane.w;
        let ty: i32 = if t < -BSP_EPS { BSP_BACK } else if t > BSP_EPS { BSP_FRONT } else { BSP_COPLANAR };
        poly_type = poly_type | ty;
        types.push(ty);
    }

    if poly_type == BSP_COPLANAR {
        if v3d_dot(plane.n, sp.plane.n) > 0.0 { coplanar_front.push(pid); }
        else { coplanar_back.push(pid); }
    } else if poly_type == BSP_FRONT {
        front.push(pid);
    } else if poly_type == BSP_BACK {
        back.push(pid);
    } else {
        var f_pts: Vec3d[>..] = [];
        var b_pts: Vec3d[>..] = [];
        for i in n {
            let j = (i + 1) % n;
            let ti = types[i];
            let tj = types[j];
            let vi = st.verts[sp.start + i];
            let vj = st.verts[sp.start + j];
            if ti != BSP_BACK { f_pts.push(vi); }
            if ti != BSP_FRONT { b_pts.push(vi); }
            if (ti | tj) == BSP_SPANNING {
                let denom = v3d_dot(plane.n, v3d_sub(vj, vi));
                if abs(denom as f32) > 1e-10 {
                    let frac = (plane.w - v3d_dot(plane.n, vi)) / denom;
                    let v = v3d_lerp(vi, vj, frac);
                    f_pts.push(v);
                    b_pts.push(v);
                }
            }
        }
        if f_pts.len >= 3 { front.push(store_push_poly(st, f_pts[..], sp.plane)); }
        if b_pts.len >= 3 { back.push(store_push_poly(st, b_pts[..], sp.plane)); }
    }
}

struct BspNode {
    has_plane: bool    = false,
    plane:     Plane64 = Plane64 { .. },
    front:     i64     = -1,
    back:      i64     = -1,
    poly_head: i64     = -1,
}

root struct BspTree {
    nodes:     BspNode[>..] = [],
    list_pid:  i64[>..]     = [],
    list_next: i64[>..]     = [],
    root_idx:  i64          = -1,
}

fn bsp_new_node(tree: BspTree&) -> i64 {
    let idx = tree.nodes.len;
    tree.nodes.push(BspNode { .. });
    return idx;
}

fn bsp_node_push_poly(tree: BspTree&, node_idx: i64, pid: i64) {
    let slot = tree.list_pid.len;
    tree.list_pid.push(pid);
    tree.list_next.push(tree.nodes[node_idx].poly_head);
    tree.nodes[node_idx].poly_head = slot;
}

fn bsp_node_read_polys(tree: const BspTree&, node_idx: i64, out: i64[>..]&) {
    out.clear();
    var cur = tree.nodes[node_idx].poly_head;
    while cur >= 0 {
        out.push(tree.list_pid[cur]);
        cur = tree.list_next[cur];
    }
}

struct BspWork {
    node_idx: i64 = 0,
    start:    i64 = 0,
    count:    i64 = 0,
    depth:    i64 = 0,
}

fn pick_balanced_plane(st: const PolyStore&, pool: const i64[:], start: i64, count: i64) -> Plane64 {
    if count <= 3 { return st.polys[pool[start]].plane; }
    let samples = min(count, 8);
    let step = max(1, count / samples);
    var best_idx = start;
    var best_score: i64 = 1000000000;
    var s: i64 = 0;
    while s < samples {
        let cand_pid = pool[start + (s * step) % count];
        let pl = st.polys[cand_pid].plane;
        var f_cnt: i64 = 0;
        var b_cnt: i64 = 0;
        var sp_cnt: i64 = 0;
        let check_step = max(1, count / 24);
        var k: i64 = 0;
        while k < count {
            let sp = st.polys[pool[start + k]];
            var ty: i32 = 0;
            for vi in sp.count {
                let d = v3d_dot(pl.n, st.verts[sp.start + vi]) - pl.w;
                if d < -BSP_EPS { ty = ty | BSP_BACK; }
                else if d > BSP_EPS { ty = ty | BSP_FRONT; }
            }
            if ty == BSP_FRONT { f_cnt += 1; }
            else if ty == BSP_BACK { b_cnt += 1; }
            else if ty == BSP_SPANNING { sp_cnt += 1; }
            k += check_step;
        }
        let score = abs(f_cnt - b_cnt) + sp_cnt * 4;
        if score < best_score {
            best_score = score;
            best_idx = start + (s * step) % count;
        }
        s += 1;
    }
    return st.polys[pool[best_idx]].plane;
}

fn bsp_build(tree: BspTree&, st: PolyStore&, root_node: i64, pids: const i64[:]) {
    if pids.len == 0 || root_node < 0 || root_node >= tree.nodes.len { return; }
    var pool: i64[>..] = [];
    for pid in pids { pool.push(pid); }
    var stack: BspWork[>..] = [];
    stack.push(BspWork { node_idx: root_node, start: 0, count: pids.len, depth: 0 });
    var cop: i64[>..] = [];
    var flist: i64[>..] = [];
    var blist: i64[>..] = [];

    while stack.len > 0 {
        let w = stack[stack.len - 1];
        stack.resize(stack.len - 1);
        if w.count <= 0 { continue; }
        if w.depth >= MAX_BSP_DEPTH || tree.nodes.len >= MAX_BSP_NODES {
            for k in w.count { bsp_node_push_poly(tree, w.node_idx, pool[w.start + k]); }
            continue;
        }
        if !tree.nodes[w.node_idx].has_plane {
            tree.nodes[w.node_idx].plane = pick_balanced_plane(st, pool[..], w.start, w.count);
            tree.nodes[w.node_idx].has_plane = true;
        }
        let pl = tree.nodes[w.node_idx].plane;
        cop.clear(); flist.clear(); blist.clear();
        for k in w.count {
            split_polygon(st, pl, pool[w.start + k], cop, cop, flist, blist);
        }
        for pid in cop { bsp_node_push_poly(tree, w.node_idx, pid); }
        if flist.len > 0 {
            if tree.nodes[w.node_idx].front < 0 {
                let fi = bsp_new_node(tree);
                tree.nodes[w.node_idx].front = fi;
            }
            let fs = pool.len;
            for pid in flist { pool.push(pid); }
            stack.push(BspWork { node_idx: tree.nodes[w.node_idx].front, start: fs, count: flist.len, depth: w.depth + 1 });
        }
        if blist.len > 0 {
            if tree.nodes[w.node_idx].back < 0 {
                let bi = bsp_new_node(tree);
                tree.nodes[w.node_idx].back = bi;
            }
            let bs = pool.len;
            for pid in blist { pool.push(pid); }
            stack.push(BspWork { node_idx: tree.nodes[w.node_idx].back, start: bs, count: blist.len, depth: w.depth + 1 });
        }
    }
}

// Clip polygons against a read-only BSP tree with exact front/back/coplanar selection.
// Unlike full tree-merging CSG, this NEVER self-splits A against A or B against B.
fn bsp_clip_select(tree: const BspTree&, st: PolyStore&, root_node: i64, pids: const i64[:],
                   keep_front: bool, keep_back: bool, keep_cop_same: bool, keep_cop_opp: bool,
                   out: i64[>..]&) {
    if pids.len == 0 { return; }
    var pool: i64[>..] = [];
    for pid in pids { pool.push(pid); }
    var stack: BspWork[>..] = [];
    stack.push(BspWork { node_idx: root_node, start: 0, count: pids.len, depth: 0 });
    var cf: i64[>..] = [];
    var cb: i64[>..] = [];
    var flist: i64[>..] = [];
    var blist: i64[>..] = [];

    while stack.len > 0 {
        let w = stack[stack.len - 1];
        stack.resize(stack.len - 1);
        if w.count <= 0 { continue; }
        if w.node_idx < 0 || w.node_idx >= tree.nodes.len || !tree.nodes[w.node_idx].has_plane {
            for k in w.count { out.push(pool[w.start + k]); }
            continue;
        }
        let pl = tree.nodes[w.node_idx].plane;
        cf.clear(); cb.clear(); flist.clear(); blist.clear();
        for k in w.count {
            split_polygon(st, pl, pool[w.start + k], cf, cb, flist, blist);
        }
        // Route coplanar faces according to caller's same/opposite normal retention policy
        for pid in cf {
            if keep_cop_same { flist.push(pid); }
            else { blist.push(pid); }
        }
        for pid in cb {
            if keep_cop_opp { flist.push(pid); }
            else { blist.push(pid); }
        }
        if flist.len > 0 {
            if tree.nodes[w.node_idx].front >= 0 {
                let fs = pool.len;
                for pid in flist { pool.push(pid); }
                stack.push(BspWork { node_idx: tree.nodes[w.node_idx].front, start: fs, count: flist.len, depth: w.depth + 1 });
            } else if keep_front {
                for pid in flist { out.push(pid); }
            }
        }
        if blist.len > 0 {
            if tree.nodes[w.node_idx].back >= 0 {
                let bs = pool.len;
                for pid in blist { pool.push(pid); }
                stack.push(BspWork { node_idx: tree.nodes[w.node_idx].back, start: bs, count: blist.len, depth: w.depth + 1 });
            } else if keep_back {
                for pid in blist { out.push(pid); }
            }
        }
    }
}

fn tri_overlaps_aabb(p0: float3, p1: float3, p2: float3, bmin: float3, bmax: float3, margin: f32) -> bool {
    let tmin_x = min(p0.x, min(p1.x, p2.x));
    let tmax_x = max(p0.x, max(p1.x, p2.x));
    if tmax_x < bmin.x - margin || tmin_x > bmax.x + margin { return false; }
    let tmin_y = min(p0.y, min(p1.y, p2.y));
    let tmax_y = max(p0.y, max(p1.y, p2.y));
    if tmax_y < bmin.y - margin || tmin_y > bmax.y + margin { return false; }
    let tmin_z = min(p0.z, min(p1.z, p2.z));
    let tmax_z = max(p0.z, max(p1.z, p2.z));
    if tmax_z < bmin.z - margin || tmin_z > bmax.z + margin { return false; }
    return true;
}

fn mesh_to_polys(m: const geometry::MeshData&, st: PolyStore&,
                 near_box_min: float3, near_box_max: float3,
                 near_out: i64[>..]&, far_out: i64[>..]&, all_out: i64[>..]&) {
    near_out.clear(); far_out.clear(); all_out.clear();
    let tc = m.indices.len / 3;
    for t in tc {
        let i0 = m.indices[t * 3 + 0] as i64;
        let i1 = m.indices[t * 3 + 1] as i64;
        let i2 = m.indices[t * 3 + 2] as i64;
        if i0 >= m.verts.len || i1 >= m.verts.len || i2 >= m.verts.len { continue; }
        let p0 = m.verts[i0].pos;
        let p1 = m.verts[i1].pos;
        let p2 = m.verts[i2].pos;
        let a = Vec3d { x: p0.x, y: p0.y, z: p0.z };
        let b = Vec3d { x: p1.x, y: p1.y, z: p1.z };
        let c = Vec3d { x: p2.x, y: p2.y, z: p2.z };
        let pl, ok = plane_from_pts(a, b, c);
        if !ok { continue; }
        let pts: Vec3d[3] = [a, b, c];
        let pid = store_push_poly(st, pts[..], pl);
        all_out.push(pid);
        if tri_overlaps_aabb(p0, p1, p2, near_box_min, near_box_max, 0.002) {
            near_out.push(pid);
        } else {
            far_out.push(pid);
        }
    }
}

// Resolve T-junctions strictly on unmatched boundary edges using boundary vertices only.
// Uses O(T) hashed triangle dedup and progressive tolerance so deep/curved intersections stay WT=ok.
fn resolve_tjunctions(uniq_pos: const float3[:], tris_in: const i64[:], tris_out: i64[>..]&) {
    tris_out.clear();
    let nv = uniq_pos.len;
    var cur: i64[>..] = [];
    for x in tris_in { cur.push(x); }
    let end_eps2: f32 = 0.00014 * 0.00014;
    var cur_eps: f32 = 0.00012;

    for _pass in 10 {
        // 1. O(T) hashed triangle deduplication & opposite-winding cancellation
        let tc0 = cur.len / 3;
        var alive: u8[>..] = [];
        alive.resize(tc0, 1);
        var h_heads: i64[>..] = [];
        h_heads.resize(8192, -1);
        var h_next: i64[>..] = [];
        h_next.resize(tc0, -1);

        for t in tc0 {
            let a = cur[t * 3 + 0]; let b = cur[t * 3 + 1]; let c = cur[t * 3 + 2];
            if a == b || b == c || c == a { alive[t] = 0; continue; }
            let amin = min(a, min(b, c));
            let amax = max(a, max(b, c));
            let asum = a + b + c;
            let hv = ((amin * 73856093) ^ (amax * 19349663) ^ (asum * 83492791)) & 8191;
            var prev_t = h_heads[hv];
            var matched = false;
            while prev_t >= 0 {
                if alive[prev_t] != 0 {
                    let b0 = cur[prev_t * 3 + 0]; let b1 = cur[prev_t * 3 + 1]; let b2 = cur[prev_t * 3 + 2];
                    if min(b0, min(b1, b2)) == amin && max(b0, max(b1, b2)) == amax && (b0 + b1 + b2) == asum {
                        let same_dir = (a == b0 && b == b1 && c == b2)
                                    || (a == b1 && b == b2 && c == b0)
                                    || (a == b2 && b == b0 && c == b1);
                        if same_dir {
                            alive[t] = 0;
                        } else {
                            alive[prev_t] = 0;
                            alive[t] = 0;
                        }
                        matched = true;
                        break;
                    }
                }
                prev_t = h_next[prev_t];
            }
            if !matched {
                h_next[t] = h_heads[hv];
                h_heads[hv] = t;
            }
        }
        var dedup: i64[>..] = [];
        for t in tc0 {
            if alive[t] != 0 {
                dedup.append([cur[t * 3 + 0], cur[t * 3 + 1], cur[t * 3 + 2]]);
            }
        }
        cur = copy(dedup);

        // 2. Find all unmatched boundary half-edges and boundary vertices
        let tc = cur.len / 3;
        var all_edges: u64[>..] = [];
        for t in tc {
            let a = cur[t * 3 + 0] as u32;
            let b = cur[t * 3 + 1] as u32;
            let c = cur[t * 3 + 2] as u32;
            all_edges.push(pack_directed_edge(a, b));
            all_edges.push(pack_directed_edge(b, c));
            all_edges.push(pack_directed_edge(c, a));
        }
        sort_u64(all_edges[..]);

        // 2a. Prune spurious overlapping sliver triangles whose 3 edges are all strictly excess (c > rev) with >=1 duplicate edge
        var ue: u64[>..] = [];
        var uc: i64[>..] = [];
        for ei in all_edges.len {
            let e = all_edges[ei];
            if ue.len > 0 && ue[ue.len - 1] == e {
                uc[uc.len - 1] += 1;
            } else {
                ue.push(e);
                uc.push(1);
            }
        }
        var has_dup_edge = false;
        for ci in uc.len { if uc[ci] >= 2 { has_dup_edge = true; break; } }
        if has_dup_edge {
            var pruned: i64 = 0;
            var kept: i64[>..] = [];
            for t in tc {
                let a = cur[t * 3 + 0]; let b = cur[t * 3 + 1]; let c = cur[t * 3 + 2];
                let e0 = pack_directed_edge(a as u32, b as u32);
                let e1 = pack_directed_edge(b as u32, c as u32);
                let e2 = pack_directed_edge(c as u32, a as u32);
                let i0 = bsearch_u64(ue[..], e0);
                let i1 = bsearch_u64(ue[..], e1);
                let i2 = bsearch_u64(ue[..], e2);
                let r0 = bsearch_u64(ue[..], flip_directed_edge(e0));
                let r1 = bsearch_u64(ue[..], flip_directed_edge(e1));
                let r2 = bsearch_u64(ue[..], flip_directed_edge(e2));
                let c0 = if i0 >= 0 { uc[i0] } else { 0 };
                let c1 = if i1 >= 0 { uc[i1] } else { 0 };
                let c2 = if i2 >= 0 { uc[i2] } else { 0 };
                let cr0 = if r0 >= 0 { uc[r0] } else { 0 };
                let cr1 = if r1 >= 0 { uc[r1] } else { 0 };
                let cr2 = if r2 >= 0 { uc[r2] } else { 0 };
                if c0 > cr0 && c1 > cr1 && c2 > cr2 && (c0 >= 2 || c1 >= 2 || c2 >= 2) {
                    if i0 >= 0 { uc[i0] -= 1; }
                    if i1 >= 0 { uc[i1] -= 1; }
                    if i2 >= 0 { uc[i2] -= 1; }
                    pruned += 1;
                } else {
                    kept.append([a, b, c]);
                }
            }
            if pruned > 0 {
                cur = copy(kept);
                continue;
            }
        }

        var is_bvert: u8[>..] = [];
        is_bvert.resize(nv, 0);
        var bverts: i64[>..] = [];
        var boundary_cnt: i64 = 0;
        for ei in all_edges.len {
            let e = all_edges[ei];
            let rev = flip_directed_edge(e);
            if bsearch_u64(all_edges[..], rev) < 0 {
                boundary_cnt += 1;
                let u = (e >> 32) as i64;
                let v = (e & 4294967295) as i64;
                if u < nv && is_bvert[u] == 0 { is_bvert[u] = 1; bverts.push(u); }
                if v < nv && is_bvert[v] == 0 { is_bvert[v] = 1; bverts.push(v); }
            }
        }
        if boundary_cnt == 0 { break; }

        // Sort boundary vertices by X coordinate (iterative heapsort) so edge lookup is O(log B + K)
        let bn = bverts.len;
        if bn >= 2 {
            var hs = bn / 2 - 1;
            while hs >= 0 {
                var root = hs;
                while root * 2 + 1 < bn {
                    var ch = root * 2 + 1;
                    if ch + 1 < bn && uniq_pos[bverts[ch]].x < uniq_pos[bverts[ch + 1]].x { ch += 1; }
                    if uniq_pos[bverts[root]].x < uniq_pos[bverts[ch]].x {
                        let tmp = bverts[root]; bverts[root] = bverts[ch]; bverts[ch] = tmp;
                        root = ch;
                    } else { break; }
                }
                hs -= 1;
            }
            var he = bn - 1;
            while he > 0 {
                let tmp = bverts[he]; bverts[he] = bverts[0]; bverts[0] = tmp;
                var root: i64 = 0;
                while root * 2 + 1 < he {
                    var ch = root * 2 + 1;
                    if ch + 1 < he && uniq_pos[bverts[ch]].x < uniq_pos[bverts[ch + 1]].x { ch += 1; }
                    if uniq_pos[bverts[root]].x < uniq_pos[bverts[ch]].x {
                        let t2 = bverts[root]; bverts[root] = bverts[ch]; bverts[ch] = t2;
                        root = ch;
                    } else { break; }
                }
                he -= 1;
            }
        }

        // 3. Split ONLY unmatched boundary edges at boundary vertices lying strictly on the segment
        let eps = cur_eps;
        let eps2 = eps * eps;
        var next: i64[>..] = [];
        var splits: i64 = 0;
        for t in tc {
            let v0 = cur[t * 3 + 0];
            let v1 = cur[t * 3 + 1];
            let v2 = cur[t * 3 + 2];
            let vs: i64[3] = [v0, v1, v2];
            var split_edge: i64 = -1;
            var hit_vs: i64[>..] = [];
            var hit_ts: f32[>..] = [];

            for ei in 3 {
                if split_edge >= 0 { break; }
                let ea = vs[ei];
                let eb = vs[(ei + 1) % 3];
                let ec = vs[(ei + 2) % 3];
                if bsearch_u64(all_edges[..], pack_directed_edge(eb as u32, ea as u32)) >= 0 { continue; }
                let pa = uniq_pos[ea];
                let pb = uniq_pos[eb];
                let pc = uniq_pos[ec];
                let ab = pb - pa;
                let ab2 = dot(ab, ab);
                if ab2 <= end_eps2 * 2.0 { continue; }
                let mn = float3 { min(pa.x, pb.x) - eps, min(pa.y, pb.y) - eps, min(pa.z, pb.z) - eps };
                let mx = float3 { max(pa.x, pb.x) + eps, max(pa.y, pb.y) + eps, max(pa.z, pb.z) + eps };
                // Binary search first boundary vertex with x >= mn.x
                var blo: i64 = 0;
                var bhi: i64 = bn;
                while blo < bhi {
                    let bmid = blo + (bhi - blo) / 2;
                    if uniq_pos[bverts[bmid]].x < mn.x { blo = bmid + 1; } else { bhi = bmid; }
                }
                var bi = blo;
                while bi < bn {
                    let vi = bverts[bi];
                    let p = uniq_pos[vi];
                    if p.x > mx.x { break; }
                    bi += 1;
                    if vi == v0 || vi == v1 || vi == v2 { continue; }
                    if p.y < mn.y || p.y > mx.y || p.z < mn.z || p.z > mx.z { continue; }
                    let ap = p - pa;
                    let proj = dot(ap, ab) / ab2;
                    if proj <= 0.0 || proj >= 1.0 { continue; }
                    let closest = pa + ab * float3 { proj, proj, proj };
                    let diff = p - closest;
                    if dot(diff, diff) <= eps2 {
                        let da = p - pa; let db = p - pb; let dc = p - pc;
                        if dot(da, da) > end_eps2 && dot(db, db) > end_eps2 && dot(dc, dc) > end_eps2 {
                            // Guard against creating an existing duplicate directed edge
                            if bsearch_u64(all_edges[..], pack_directed_edge(ea as u32, vi as u32)) < 0
                               && bsearch_u64(all_edges[..], pack_directed_edge(vi as u32, eb as u32)) < 0 {
                                hit_vs.push(vi);
                                hit_ts.push(proj);
                            }
                        }
                    }
                }
                if hit_vs.len > 0 { split_edge = ei; }
            }

            if split_edge >= 0 {
                for a_i in hit_vs.len {
                    var b_i = a_i + 1;
                    while b_i < hit_vs.len {
                        if hit_ts[b_i] < hit_ts[a_i] {
                            let tt = hit_ts[a_i]; hit_ts[a_i] = hit_ts[b_i]; hit_ts[b_i] = tt;
                            let tv = hit_vs[a_i]; hit_vs[a_i] = hit_vs[b_i]; hit_vs[b_i] = tv;
                        }
                        b_i += 1;
                    }
                }
                let ea = vs[split_edge];
                let eb = vs[(split_edge + 1) % 3];
                let ec = vs[(split_edge + 2) % 3];
                var prev_v = ea;
                for hi in hit_vs.len {
                    next.append([prev_v, hit_vs[hi], ec]);
                    prev_v = hit_vs[hi];
                }
                next.append([prev_v, eb, ec]);
                splits += 1;
            } else {
                next.append([v0, v1, v2]);
            }
        }
        cur = copy(next);
        if splits == 0 {
            if cur_eps < 0.00030 {
                // Progressive fallback only if unmatched boundary edges persist
                cur_eps = 0.00032;
            } else {
                break;
            }
        }
    }

    for x in cur { tris_out.push(x); }
}

fn polys_to_mesh(pids: const i64[:], st: const PolyStore&, out: geometry::MeshData&) {
    geometry::clear(out);
    var raw = geometry::MeshData { .. };
    for pid in pids {
        let sp = st.polys[pid];
        if sp.count < 3 { continue; }
        let v0d = st.verts[sp.start];
        let p0 = float3 { v0d.x as f32, v0d.y as f32, v0d.z as f32 };
        var k: i64 = 1;
        while k + 1 < sp.count {
            let v1d = st.verts[sp.start + k];
            let v2d = st.verts[sp.start + k + 1];
            let p1 = float3 { v1d.x as f32, v1d.y as f32, v1d.z as f32 };
            let p2 = float3 { v2d.x as f32, v2d.y as f32, v2d.z as f32 };
            if length(cross(p1 - p0, p2 - p0)) > 1e-11 {
                push_tri_flat(raw, p0, p1, p2);
            }
            k += 1;
        }
    }
    if raw.verts.len == 0 { return; }

    var weld_id: i64[>..] = [];
    var uniq_pos: float3[>..] = [];
    var uniq_uv: float2[>..] = [];
    var uniq_col: u8[4][>..] = [];
    subd::weld_positions(raw.verts, 0.00020, weld_id, uniq_pos, uniq_uv, uniq_col);

    var wtris: i64[>..] = [];
    let tc = raw.indices.len / 3;
    for t in tc {
        let w0 = weld_id[raw.indices[t * 3 + 0] as i64];
        let w1 = weld_id[raw.indices[t * 3 + 1] as i64];
        let w2 = weld_id[raw.indices[t * 3 + 2] as i64];
        if w0 != w1 && w1 != w2 && w2 != w0 {
            wtris.append([w0, w1, w2]);
        }
    }

    var clean_tris: i64[>..] = [];
    resolve_tjunctions(uniq_pos[..], wtris[..], clean_tris);

    let ctc = clean_tris.len / 3;
    for t in ctc {
        let p0 = uniq_pos[clean_tris[t * 3 + 0]];
        let p1 = uniq_pos[clean_tris[t * 3 + 1]];
        let p2 = uniq_pos[clean_tris[t * 3 + 2]];
        push_tri_flat(out, p0, p1, p2);
    }
    geometry::compute_tangents(out);
}

// Fast non-boolean mesh concatenation (like Bob's join()).
fn join_meshes(a: const geometry::MeshData&, b: const geometry::MeshData&, out: geometry::MeshData&) {
    geometry::clear(out);
    geometry::append_transformed(out, a, float3 { 0.0, 0.0, 0.0 });
    geometry::append_transformed(out, b, float3 { 0.0, 0.0, 0.0 });
    geometry::compute_tangents(out);
}

// Local Solid Boolean Union (A | add(B)): untouched far faces stay unsplit!
fn csg_union(a_in: const geometry::MeshData&, b_in: const geometry::MeshData&, out: geometry::MeshData&) {
    if a_in.indices.len == 0 { copy_mesh(out, b_in); return; }
    if b_in.indices.len == 0 { copy_mesh(out, a_in); return; }
    if aabb_gap(a_in.aabb_min, a_in.aabb_max, b_in.aabb_min, b_in.aabb_max) > 0.0005 {
        join_meshes(a_in, b_in, out);
        return;
    }
    var st = PolyStore { .. };
    var a_near: i64[>..] = []; var a_far: i64[>..] = []; var a_all: i64[>..] = [];
    var b_near: i64[>..] = []; var b_far: i64[>..] = []; var b_all: i64[>..] = [];
    mesh_to_polys(a_in, st, b_in.aabb_min, b_in.aabb_max, a_near, a_far, a_all);
    mesh_to_polys(b_in, st, a_in.aabb_min, a_in.aabb_max, b_near, b_far, b_all);

    var ta = BspTree { .. }; ta.root_idx = bsp_new_node(ta);
    var tb = BspTree { .. }; tb.root_idx = bsp_new_node(tb);
    bsp_build(ta, st, ta.root_idx, a_all[..]);
    bsp_build(tb, st, tb.root_idx, b_all[..]);

    var kept: i64[>..] = [];
    for pid in a_far { kept.push(pid); }
    for pid in b_far { kept.push(pid); }
    // A outside B (keep coplanar same-normal once, drop coplanar opposite-normal)
    bsp_clip_select(tb, st, tb.root_idx, a_near[..], true, false, true, false, kept);
    // B outside A (drop both coplanar same & opposite to avoid duplicates)
    bsp_clip_select(ta, st, ta.root_idx, b_near[..], true, false, false, false, kept);
    polys_to_mesh(kept[..], st, out);
}

// Local Solid Boolean Cut / Difference (A | cut(B) = A - B): untouched far faces of A stay unsplit!
fn csg_cut(a_in: const geometry::MeshData&, b_in: const geometry::MeshData&, out: geometry::MeshData&) -> bool {
    if a_in.indices.len == 0 { geometry::clear(out); return false; }
    if b_in.indices.len == 0 { copy_mesh(out, a_in); return false; }
    if aabb_gap(a_in.aabb_min, a_in.aabb_max, b_in.aabb_min, b_in.aabb_max) > 0.0005 {
        copy_mesh(out, a_in);
        return false;
    }
    var st = PolyStore { .. };
    var a_near: i64[>..] = []; var a_far: i64[>..] = []; var a_all: i64[>..] = [];
    var b_near: i64[>..] = []; var b_far: i64[>..] = []; var b_all: i64[>..] = [];
    mesh_to_polys(a_in, st, b_in.aabb_min, b_in.aabb_max, a_near, a_far, a_all);
    mesh_to_polys(b_in, st, a_in.aabb_min, a_in.aabb_max, b_near, b_far, b_all);

    var ta = BspTree { .. }; ta.root_idx = bsp_new_node(ta);
    var tb = BspTree { .. }; tb.root_idx = bsp_new_node(tb);
    bsp_build(ta, st, ta.root_idx, a_all[..]);
    bsp_build(tb, st, tb.root_idx, b_all[..]);

    var kept: i64[>..] = [];
    for pid in a_far { kept.push(pid); }
    // A outside B (drop coplanar same-normal, keep coplanar opposite-normal)
    bsp_clip_select(tb, st, tb.root_idx, a_near[..], true, false, false, true, kept);
    // B strictly inside A, then flipped outward into the carved cavity
    var b_in_a: i64[>..] = [];
    bsp_clip_select(ta, st, ta.root_idx, b_near[..], false, true, true, true, b_in_a);
    for pid in b_in_a {
        store_flip_poly(st, pid);
        kept.push(pid);
    }
    polys_to_mesh(kept[..], st, out);
    return true;
}

// Local Solid Boolean Intersection (A | intersect(B)).
fn csg_intersect(a_in: const geometry::MeshData&, b_in: const geometry::MeshData&, out: geometry::MeshData&) {
    if a_in.indices.len == 0 || b_in.indices.len == 0 { geometry::clear(out); return; }
    if aabb_gap(a_in.aabb_min, a_in.aabb_max, b_in.aabb_min, b_in.aabb_max) > 0.0005 {
        geometry::clear(out);
        return;
    }
    var st = PolyStore { .. };
    var a_near: i64[>..] = []; var a_far: i64[>..] = []; var a_all: i64[>..] = [];
    var b_near: i64[>..] = []; var b_far: i64[>..] = []; var b_all: i64[>..] = [];
    mesh_to_polys(a_in, st, b_in.aabb_min, b_in.aabb_max, a_near, a_far, a_all);
    mesh_to_polys(b_in, st, a_in.aabb_min, a_in.aabb_max, b_near, b_far, b_all);

    var ta = BspTree { .. }; ta.root_idx = bsp_new_node(ta);
    var tb = BspTree { .. }; tb.root_idx = bsp_new_node(tb);
    bsp_build(ta, st, ta.root_idx, a_all[..]);
    bsp_build(tb, st, tb.root_idx, b_all[..]);

    var kept: i64[>..] = [];
    // A inside B (keep coplanar same-normal once)
    bsp_clip_select(tb, st, tb.root_idx, a_near[..], false, true, false, true, kept);
    // B strictly inside A
    bsp_clip_select(ta, st, ta.root_idx, b_near[..], false, true, true, true, kept);
    polys_to_mesh(kept[..], st, out);
}

// ============================================================================
// 6. Transforms & Solid Modifiers (Preserving Outward Watertight Topology)
// ============================================================================

fn rot_euler_xyz(v: float3, deg: float3) -> float3 {
    let rad = deg * float3 { 0.0174532925, 0.0174532925, 0.0174532925 };
    var p = v;
    if abs(rad.x) > 1e-6 {
        let c = cos(rad.x); let s = sin(rad.x);
        p = float3 { p.x, p.y * c - p.z * s, p.y * s + p.z * c };
    }
    if abs(rad.y) > 1e-6 {
        let c = cos(rad.y); let s = sin(rad.y);
        p = float3 { p.x * c + p.z * s, p.y, -p.x * s + p.z * c };
    }
    if abs(rad.z) > 1e-6 {
        let c = cos(rad.z); let s = sin(rad.z);
        p = float3 { p.x * c - p.y * s, p.x * s + p.y * c, p.z };
    }
    return p;
}

fn transform_mesh(m: geometry::MeshData&, offset: float3, rot_deg: float3, scale: float3, origin: float3 = float3 { 0.0, 0.0, 0.0 }) {
    let flip = (scale.x * scale.y * scale.z) < 0.0;
    let inv_s = float3 {
        if abs(scale.x) > 0.0001 { 1.0 / scale.x } else { 1.0 },
        if abs(scale.y) > 0.0001 { 1.0 / scale.y } else { 1.0 },
        if abs(scale.z) > 0.0001 { 1.0 / scale.z } else { 1.0 },
    };
    for i in m.verts.len {
        var p = m.verts[i].pos - origin;
        p = float3 { p.x * scale.x, p.y * scale.y, p.z * scale.z };
        p = rot_euler_xyz(p, rot_deg) + origin + offset;
        m.verts[i].pos = p;
        var n = float3 { m.verts[i].normal.x * inv_s.x, m.verts[i].normal.y * inv_s.y, m.verts[i].normal.z * inv_s.z };
        n = rot_euler_xyz(n, rot_deg);
        if flip { n = float3 { -n.x, -n.y, -n.z }; }
        m.verts[i].normal = geometry::safe_norm(n, float3 { 0.0, 1.0, 0.0 });
    }
    if flip {
        var i: i64 = 0;
        while i + 2 < m.indices.len {
            let tmp = m.indices[i + 1];
            m.indices[i + 1] = m.indices[i + 2];
            m.indices[i + 2] = tmp;
            i += 3;
        }
    }
    geometry::compute_tangents(m);
}

fn align_y0(m: geometry::MeshData&, y0: f32) {
    geometry::compute_bounds(m);
    let dy = y0 - m.aabb_min.y;
    transform_mesh(m, float3 { 0.0, dy, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
}

fn align_z0(m: geometry::MeshData&, z0: f32) {
    geometry::compute_bounds(m);
    let dz = z0 - m.aabb_min.z;
    transform_mesh(m, float3 { 0.0, 0.0, dz }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
}

fn mirror_mesh(m: geometry::MeshData&, axis: i32) {
    let sc = if axis == 0 { float3 { -1.0, 1.0, 1.0 } }
             else if axis == 1 { float3 { 1.0, -1.0, 1.0 } }
             else { float3 { 1.0, 1.0, -1.0 } };
    transform_mesh(m, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, sc);
}

fn face_matches_sel(n: float3, sel: i32) -> bool {
    if sel == SEL_ALL { return true; }
    if sel == SEL_TOP { return n.y > 0.7; }
    if sel == SEL_BOTTOM { return n.y < -0.7; }
    if sel == SEL_RIGHT { return n.x > 0.7; }
    if sel == SEL_LEFT { return n.x < -0.7; }
    if sel == SEL_FRONT { return n.z > 0.7; }
    if sel == SEL_BACK { return n.z < -0.7; }
    if sel == SEL_SIDES || sel == SEL_VERTICAL { return abs(n.y) < 0.5; }
    return true;
}

// Watertight face inset & extrude (recess when depth < 0, raise when depth > 0).
fn inset_faces(m: geometry::MeshData&, sel: i32, width: f32, depth: f32) {
    let w = clamp(abs(width), 0.002, 0.45);
    var out = geometry::MeshData { .. };
    let tc = m.indices.len / 3;
    for t in tc {
        let i0 = m.indices[t * 3 + 0] as i64;
        let i1 = m.indices[t * 3 + 1] as i64;
        let i2 = m.indices[t * 3 + 2] as i64;
        let p0 = m.verts[i0].pos;
        let p1 = m.verts[i1].pos;
        let p2 = m.verts[i2].pos;
        let fnrm = geometry::safe_norm(cross(p1 - p0, p2 - p0), float3 { 0.0, 1.0, 0.0 });
        if !face_matches_sel(fnrm, sel) {
            push_tri_flat(out, p0, p1, p2);
            continue;
        }
        let ctr = (p0 + p1 + p2) * float3 { 0.3333333, 0.3333333, 0.3333333 };
        let f_in = clamp(w, 0.05, 0.85);
        let q0 = p0 + (ctr - p0) * float3 { f_in, f_in, f_in };
        let q1 = p1 + (ctr - p1) * float3 { f_in, f_in, f_in };
        let q2 = p2 + (ctr - p2) * float3 { f_in, f_in, f_in };
        let off = fnrm * float3 { depth, depth, depth };
        let r0 = q0 + off;
        let r1 = q1 + off;
        let r2 = q2 + off;
        // Outer inset rim (flush on original face)
        push_quad_flat(out, p0, p1, q1, q0);
        push_quad_flat(out, p1, p2, q2, q1);
        push_quad_flat(out, p2, p0, q0, q2);
        // Extrusion side walls (when depth != 0)
        if abs(depth) > 0.0001 {
            push_quad_flat(out, q0, q1, r1, r0);
            push_quad_flat(out, q1, q2, r2, r1);
            push_quad_flat(out, q2, q0, r0, r2);
            push_tri_flat(out, r0, r1, r2);
        } else {
            push_tri_flat(out, q0, q1, q2);
        }
    }
    geometry::compute_tangents(out);
    copy_mesh(m, out);
}

// Watertight bevel: replaces an axis-aligned box with an exact rounded bevel-box, or applies
// crease-preserving Loop subdivision rounding on arbitrary meshes.
fn bevel_mesh(m: geometry::MeshData&, radius: f32, segs: i64 = 2) {
    geometry::compute_bounds(m);
    let sz = m.aabb_max - m.aabb_min;
    let ctr = (m.aabb_min + m.aabb_max) * float3 { 0.5, 0.5, 0.5 };
    if m.indices.len == 36 {
        // Exact axis-aligned 12-triangle solid box -> exact watertight rounded bevel box!
        var bv = geometry::MeshData { .. };
        prim_bevel_box(bv, sz, radius, segs);
        transform_mesh(bv, ctr, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        copy_mesh(m, bv);
        return;
    }
    subd::subdivide_loop(m, clamp(segs, 1, 2) as i32, 55.0);
}

// Hollow out a solid by subtracting a shrunken inner core (leaves top open if open_top == true).
fn shell_mesh(m: geometry::MeshData&, thickness: f32, open_top: bool = true) {
    geometry::compute_bounds(m);
    let sz = m.aabb_max - m.aabb_min;
    let ctr = (m.aabb_min + m.aabb_max) * float3 { 0.5, 0.5, 0.5 };
    let th = clamp(abs(thickness), 0.002, min(sz.x, min(sz.y, sz.z)) * 0.42);
    let sx = max(0.05, (sz.x - th * 2.0) / max(sz.x, 0.001));
    let sy = max(0.05, (sz.y - th * (if open_top { 1.0 } else { 2.0 })) / max(sz.y, 0.001));
    let sz_s = max(0.05, (sz.z - th * 2.0) / max(sz.z, 0.001));
    var inner = geometry::MeshData { .. };
    copy_mesh(inner, m);
    let lift_y = if open_top { th * 1.15 } else { 0.0 };
    transform_mesh(inner, float3 { 0.0, lift_y, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { sx, sy, sz_s }, ctr);
    var res = geometry::MeshData { .. };
    let _ = csg_cut(m, inner, res);
    if res.indices.len >= 12 { copy_mesh(m, res); }
}

fn deform_taper(m: geometry::MeshData&, factor: f32) {
    geometry::compute_bounds(m);
    let h = max(m.aabb_max.y - m.aabb_min.y, 0.001);
    let cx = (m.aabb_min.x + m.aabb_max.x) * 0.5;
    let cz = (m.aabb_min.z + m.aabb_max.z) * 0.5;
    for i in m.verts.len {
        let t = clamp((m.verts[i].pos.y - m.aabb_min.y) / h, 0.0, 1.0);
        let s = max(0.05, 1.0 + (factor - 1.0) * t);
        m.verts[i].pos.x = cx + (m.verts[i].pos.x - cx) * s;
        m.verts[i].pos.z = cz + (m.verts[i].pos.z - cz) * s;
    }
    flat_normals(m);
}

fn deform_twist(m: geometry::MeshData&, deg: f32) {
    geometry::compute_bounds(m);
    let h = max(m.aabb_max.y - m.aabb_min.y, 0.001);
    let cx = (m.aabb_min.x + m.aabb_max.x) * 0.5;
    let cz = (m.aabb_min.z + m.aabb_max.z) * 0.5;
    let rad_tot = deg * 0.0174532925;
    for i in m.verts.len {
        let t = (m.verts[i].pos.y - m.aabb_min.y) / h - 0.5;
        let a = t * rad_tot;
        let c = cos(a); let s = sin(a);
        let dx = m.verts[i].pos.x - cx;
        let dz = m.verts[i].pos.z - cz;
        m.verts[i].pos.x = cx + dx * c - dz * s;
        m.verts[i].pos.z = cz + dx * s + dz * c;
    }
    flat_normals(m);
}

fn deform_bend(m: geometry::MeshData&, deg: f32) {
    if abs(deg) < 0.01 { return; }
    geometry::compute_bounds(m);
    let h = max(m.aabb_max.y - m.aabb_min.y, 0.001);
    let ang_tot = deg * 0.0174532925;
    let rad = h / ang_tot;
    for i in m.verts.len {
        let u = (m.verts[i].pos.y - m.aabb_min.y) / h;
        let th = (u - 0.5) * ang_tot;
        let r = rad - m.verts[i].pos.x;
        m.verts[i].pos.x = rad - r * cos(th);
        m.verts[i].pos.y = m.aabb_min.y + h * 0.5 + r * sin(th);
    }
    flat_normals(m);
}

fn array_mesh(m: geometry::MeshData&, count: i64, step: float3) {
    let n = clamp(count, 1, 64);
    if n <= 1 { return; }
    var base = geometry::MeshData { .. };
    copy_mesh(base, m);
    var acc = geometry::MeshData { .. };
    for i in n {
        let off = float3 { step.x * i, step.y * i, step.z * i };
        geometry::append_transformed(acc, base, off);
    }
    geometry::compute_tangents(acc);
    copy_mesh(m, acc);
}

fn radial_mesh(m: geometry::MeshData&, count: i64, radius: f32) {
    let n = clamp(count, 1, 64);
    if n <= 1 { return; }
    var base = geometry::MeshData { .. };
    copy_mesh(base, m);
    var acc = geometry::MeshData { .. };
    for i in n {
        let deg = (i as f32 / n) * 360.0;
        var copy_m = geometry::MeshData { .. };
        copy_mesh(copy_m, base);
        if abs(radius) > 0.0001 {
            transform_mesh(copy_m, float3 { radius, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        }
        transform_mesh(copy_m, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, deg, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        geometry::append_transformed(acc, copy_m, float3 { 0.0, 0.0, 0.0 });
    }
    geometry::compute_tangents(acc);
    copy_mesh(m, acc);
}

// ============================================================================
// 7. Native Multi-Format Exporters (Binary GLB 2.0, Binary STL, Wavefront OBJ)
// ============================================================================

fn push_u16_le(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
}

fn push_u32_le(dst: u8[>..]&, v: u32) {
    dst.push((v & 255) as u8);
    dst.push(((v >> 8) & 255) as u8);
    dst.push(((v >> 16) & 255) as u8);
    dst.push(((v >> 24) & 255) as u8);
}

fn push_f32_le(dst: u8[>..]&, v: f32) {
    let arr: f32[1] = [v];
    dst.append(bytes_of(arr[..]));
}

fn fmt_f4(out: u8[>..]&, v_in: f32) {
    var v = v_in;
    if v != v { v = 0.0; } // guard NaN
    if v < 0.0 { out.push('-'); v = -v; }
    let scaled = round(v * 10000.0) as i64;
    let whole = scaled / 10000;
    let frac = scaled % 10000;
    format(out, whole, ".");
    if frac < 1000 { out.push('0'); }
    if frac < 100  { out.push('0'); }
    if frac < 10   { out.push('0'); }
    format(out, frac);
}

fn append_json_str(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s {
        if c == '"' || c == '\\' { out.push('\\'); out.push(c); }
        else if c >= 32 && c < 127 { out.push(c); }
    }
    out.push('"');
}

// Deduplicate vertices sharing (pos, normal) within tolerance so exported GLB files are compact
// (matching Bob's compact GLB layout while preserving crisp hard-surface crease normals).
fn dedup_part_vertices(sc: const PartScene&, p: PartInfo,
                       out_v: geometry::MeshVertex[>..]&, out_idx: u32[>..]&) {
    out_v.clear();
    out_idx.clear();
    var vmap: u32[>..] = [];
    vmap.resize(p.v_count, 0);
    var heads: i64[>..] = [];
    heads.resize(8192, -1);
    var next_v: i64[>..] = [];

    for vi in p.v_count {
        let v = sc.verts[p.v_start + vi];
        let qx = floor(v.pos.x * 5000.0 + 0.5) as i64;
        let qy = floor(v.pos.y * 5000.0 + 0.5) as i64;
        let qz = floor(v.pos.z * 5000.0 + 0.5) as i64;
        let nx = floor(v.normal.x * 200.0 + 0.5) as i64;
        let ny = floor(v.normal.y * 200.0 + 0.5) as i64;
        let nz = floor(v.normal.z * 200.0 + 0.5) as i64;
        let hv = ((qx * 73856093) ^ (qy * 19349663) ^ (qz * 83492791) ^ (nx * 2654435) ^ (ny * 1597334) ^ (nz * 3812015)) & 8191;
        var found: i64 = -1;
        var cur = heads[hv];
        while cur >= 0 {
            let ov = out_v[cur];
            let dp = ov.pos - v.pos;
            if dot(dp, dp) <= 1e-8 && dot(ov.normal, v.normal) >= 0.9995 {
                let du = ov.uv - v.uv;
                if dot(du, du) <= 1e-4 {
                    found = cur;
                    break;
                }
            }
            cur = next_v[cur];
        }
        if found >= 0 {
            vmap[vi] = found as u32;
        } else {
            let uid = out_v.len;
            out_v.push(v);
            next_v.push(heads[hv]);
            heads[hv] = uid;
            vmap[vi] = uid as u32;
        }
    }
    for ii in p.i_count {
        let old_i = sc.indices[p.i_start + ii] as i64;
        if old_i >= 0 && old_i < p.v_count {
            out_idx.push(vmap[old_i]);
        }
    }
}

// Export one or more parts from PartScene to a strictly glTF 2.0 compliant binary `.glb` container.
// Deduplicates shared (pos, normal, uv) vertices, uses 16-bit indices when <= 65535 verts,
// preserves named group hierarchy nodes, and uses CBMC-verified `validate_glb_layout`.
fn export_glb(sc: const PartScene&, out: u8[>..]&, only_last: bool = false) -> bool {
    out.clear();
    var active: i64[>..] = [];
    for i in sc.parts.len {
        if !sc.parts[i].hidden && sc.parts[i].v_count > 0 && sc.parts[i].i_count >= 3 {
            active.push(i);
        }
    }
    if active.len == 0 { return false; }
    if only_last && active.len > 1 {
        let last_i = active[active.len - 1];
        active.clear();
        active.push(last_i);
    }

    var bin: u8[>..] = [];
    var bv_js: u8[>..] = [];
    var acc_js: u8[>..] = [];
    var mat_js: u8[>..] = [];
    var mesh_js: u8[>..] = [];
    var node_js: u8[>..] = [];
    var scene_nodes: u8[>..] = [];
    var dv: geometry::MeshVertex[>..] = [];
    var di: u32[>..] = [];

    var bv_idx: i64 = 0;
    var acc_idx: i64 = 0;

    for pi in active.len {
        let p = sc.parts[active[pi]];
        dedup_part_vertices(sc, p, dv, di);
        let nv = dv.len;
        let ni = di.len;
        let use_u16 = nv <= 65535;

        // POSITION bufferView + accessor (VEC3 f32, scaled by sc.unit_scale into glTF 2.0 meters)
        let us = if sc.unit_scale > 0.0 { sc.unit_scale } else { 1.0 };
        while bin.len % 4 != 0 { bin.push(0); }
        let pos_off = bin.len;
        var mn = dv[0].pos * float3 { us, us, us };
        var mx = mn;
        for v in dv {
            let vp = v.pos * float3 { us, us, us };
            push_f32_le(bin, vp.x);
            push_f32_le(bin, vp.y);
            push_f32_le(bin, vp.z);
            mn = float3 { min(mn.x, vp.x), min(mn.y, vp.y), min(mn.z, vp.z) };
            mx = float3 { max(mx.x, vp.x), max(mx.y, vp.y), max(mx.z, vp.z) };
        }
        let pos_len = bin.len - pos_off;
        if bv_idx > 0 { bv_js.push(','); }
        format(bv_js, "{\"buffer\":0,\"byteOffset\":", pos_off, ",\"byteLength\":", pos_len, ",\"target\":34962}");
        let pos_acc = acc_idx;
        if acc_idx > 0 { acc_js.push(','); }
        format(acc_js, "{\"bufferView\":", bv_idx, ",\"componentType\":5126,\"count\":", nv, ",\"type\":\"VEC3\",\"min\":[");
        fmt_f4(acc_js, mn.x); acc_js.push(','); fmt_f4(acc_js, mn.y); acc_js.push(','); fmt_f4(acc_js, mn.z);
        acc_js.append("],\"max\":[");
        fmt_f4(acc_js, mx.x); acc_js.push(','); fmt_f4(acc_js, mx.y); acc_js.push(','); fmt_f4(acc_js, mx.z);
        acc_js.append("]}");
        bv_idx += 1; acc_idx += 1;

        // NORMAL bufferView + accessor (VEC3 f32)
        while bin.len % 4 != 0 { bin.push(0); }
        let nrm_off = bin.len;
        for v in dv {
            push_f32_le(bin, v.normal.x);
            push_f32_le(bin, v.normal.y);
            push_f32_le(bin, v.normal.z);
        }
        let nrm_len = bin.len - nrm_off;
        bv_js.push(',');
        format(bv_js, "{\"buffer\":0,\"byteOffset\":", nrm_off, ",\"byteLength\":", nrm_len, ",\"target\":34962}");
        let nrm_acc = acc_idx;
        acc_js.push(',');
        format(acc_js, "{\"bufferView\":", bv_idx, ",\"componentType\":5126,\"count\":", nv, ",\"type\":\"VEC3\"}");
        bv_idx += 1; acc_idx += 1;

        // TEXCOORD_0 bufferView + accessor (VEC2 f32)
        while bin.len % 4 != 0 { bin.push(0); }
        let uv_off = bin.len;
        for v in dv {
            push_f32_le(bin, v.uv.x);
            push_f32_le(bin, v.uv.y);
        }
        let uv_len = bin.len - uv_off;
        bv_js.push(',');
        format(bv_js, "{\"buffer\":0,\"byteOffset\":", uv_off, ",\"byteLength\":", uv_len, ",\"target\":34962}");
        let uv_acc = acc_idx;
        acc_js.push(',');
        format(acc_js, "{\"bufferView\":", bv_idx, ",\"componentType\":5126,\"count\":", nv, ",\"type\":\"VEC2\"}");
        bv_idx += 1; acc_idx += 1;

        // INDICES bufferView + accessor (SCALAR u16 or u32)
        while bin.len % 4 != 0 { bin.push(0); }
        let idx_off = bin.len;
        if use_u16 {
            for id in di { push_u16_le(bin, id); }
        } else {
            for id in di { push_u32_le(bin, id); }
        }
        let idx_len = bin.len - idx_off;
        bv_js.push(',');
        format(bv_js, "{\"buffer\":0,\"byteOffset\":", idx_off, ",\"byteLength\":", idx_len, ",\"target\":34963}");
        let idx_acc = acc_idx;
        let comp_ty: i64 = if use_u16 { 5123 } else { 5125 };
        acc_js.push(',');
        format(acc_js, "{\"bufferView\":", bv_idx, ",\"componentType\":", comp_ty, ",\"count\":", ni, ",\"type\":\"SCALAR\"}");
        bv_idx += 1; acc_idx += 1;

        // PBR Material
        if pi > 0 { mat_js.push(','); mesh_js.push(','); node_js.push(','); }
        mat_js.append("{\"name\":");
        if p.mat.name_len > 0 { append_json_str(mat_js, p.mat.name[..p.mat.name_len]); }
        else { append_json_str(mat_js, "default"); }
        mat_js.append(",\"pbrMetallicRoughness\":{\"baseColorFactor\":[");
        fmt_f4(mat_js, clamp(p.mat.color.x, 0.0, 1.0)); mat_js.push(',');
        fmt_f4(mat_js, clamp(p.mat.color.y, 0.0, 1.0)); mat_js.push(',');
        fmt_f4(mat_js, clamp(p.mat.color.z, 0.0, 1.0));
        mat_js.append(",1.0],\"metallicFactor\":");
        fmt_f4(mat_js, clamp(p.mat.metallic, 0.0, 1.0));
        mat_js.append(",\"roughnessFactor\":");
        fmt_f4(mat_js, clamp(p.mat.roughness, 0.02, 1.0));
        mat_js.append("}");
        if p.mat.emissive.x + p.mat.emissive.y + p.mat.emissive.z > 0.001 {
            mat_js.append(",\"emissiveFactor\":[");
            fmt_f4(mat_js, clamp(p.mat.emissive.x, 0.0, 1.0)); mat_js.push(',');
            fmt_f4(mat_js, clamp(p.mat.emissive.y, 0.0, 1.0)); mat_js.push(',');
            fmt_f4(mat_js, clamp(p.mat.emissive.z, 0.0, 1.0));
            mat_js.push(']');
        }
        mat_js.push('}');

        // Mesh + Node
        mesh_js.append("{\"name\":");
        append_json_str(mesh_js, p.name[..p.name_len]);
        format(mesh_js, ",\"primitives\":[{\"attributes\":{\"POSITION\":", pos_acc,
               ",\"NORMAL\":", nrm_acc, ",\"TEXCOORD_0\":", uv_acc,
               "},\"indices\":", idx_acc, ",\"material\":", pi, "}]}");

        node_js.append("{\"name\":");
        append_json_str(node_js, p.name[..p.name_len]);
        format(node_js, ",\"mesh\":", pi, "}");
    }

    // Group hierarchy: emit parent group nodes for grouped parts, and place ungrouped parts at root
    var emitted_roots: i64 = 0;
    var grp_seen: i64[>..] = []; // first active index representing each unique group
    for pi in active.len {
        let p = sc.parts[active[pi]];
        if p.group_len == 0 {
            if emitted_roots > 0 { scene_nodes.push(','); }
            format(scene_nodes, pi);
            emitted_roots += 1;
        } else {
            let gn = p.group[..p.group_len];
            var found = false;
            for gs in grp_seen {
                let gp = sc.parts[active[gs]];
                if gp.group_len == gn.len && gp.group[..gp.group_len] == gn { found = true; break; }
            }
            if !found { grp_seen.push(pi); }
        }
    }
    for gi in grp_seen.len {
        let rep_p = sc.parts[active[grp_seen[gi]]];
        let gn = rep_p.group[..rep_p.group_len];
        let gnode_id = active.len + gi;
        node_js.push(',');
        node_js.append("{\"name\":");
        append_json_str(node_js, gn);
        node_js.append(",\"children\":[");
        var ch_cnt: i64 = 0;
        for pi in active.len {
            let p = sc.parts[active[pi]];
            if p.group_len == gn.len && p.group[..p.group_len] == gn {
                if ch_cnt > 0 { node_js.push(','); }
                format(node_js, pi);
                ch_cnt += 1;
            }
        }
        node_js.append("]}");
        if emitted_roots > 0 { scene_nodes.push(','); }
        format(scene_nodes, gnode_id);
        emitted_roots += 1;
    }

    while bin.len % 4 != 0 { bin.push(0); }

    var json: u8[>..] = [];
    format(json, "{\"asset\":{\"version\":\"2.0\",\"generator\":\"KX Solid Modeler\"},\"scene\":0,\"scenes\":[{\"nodes\":[",
           scene_nodes, "]}],\"nodes\":[", node_js, "],\"meshes\":[", mesh_js,
           "],\"materials\":[", mat_js, "],\"buffers\":[{\"byteLength\":", bin.len,
           "}],\"bufferViews\":[", bv_js, "],\"accessors\":[", acc_js, "]}");

    let lay, ok = validate_glb_layout(json.len, bin.len);
    if !ok { return false; }

    while json.len < lay.json_len { json.push(32); } // space-pad per glTF 2.0 spec
    while bin.len < lay.bin_len { bin.push(0); }

    push_u32_le(out, GLB_MAGIC);
    push_u32_le(out, GLB_VER);
    push_u32_le(out, lay.total_len);
    push_u32_le(out, lay.json_len);
    push_u32_le(out, GLB_CHUNK_JSON);
    out.append(json);
    if lay.has_bin {
        push_u32_le(out, lay.bin_len);
        push_u32_le(out, GLB_CHUNK_BIN);
        out.append(bin);
    }
    return out.len == lay.total_len;
}

// Export parts to binary STL (for 3D printing/slicers). When `require_watertight` is true,
// rejects export if any exported part is not a closed watertight manifold.
fn export_stl_binary(sc: const PartScene&, out: u8[>..]&, require_watertight: bool = false, only_last: bool = false) -> bool {
    out.clear();
    var active: i64[>..] = [];
    for i in sc.parts.len {
        if !sc.parts[i].hidden && sc.parts[i].i_count >= 3 { active.push(i); }
    }
    if active.len == 0 { return false; }
    if only_last && active.len > 1 {
        let last_i = active[active.len - 1];
        active.clear();
        active.push(last_i);
    }

    var total_tris: i64 = 0;
    for ai in active {
        let p = sc.parts[ai];
        if require_watertight && !p.topo.watertight { return false; }
        total_tris += p.i_count / 3;
    }
    if total_tris <= 0 { return false; }

    // 80-byte STL header
    let hdr = "KX Solid Modeler Binary STL";
    out.append(hdr);
    while out.len < 80 { out.push(0); }
    push_u32_le(out, total_tris as u32);

    for ai in active {
        let p = sc.parts[ai];
        let tc = p.i_count / 3;
        for t in tc {
            let p0 = sc.verts[p.v_start + sc.indices[p.i_start + t * 3 + 0]].pos;
            let p1 = sc.verts[p.v_start + sc.indices[p.i_start + t * 3 + 1]].pos;
            let p2 = sc.verts[p.v_start + sc.indices[p.i_start + t * 3 + 2]].pos;
            let n = geometry::safe_norm(cross(p1 - p0, p2 - p0), float3 { 0.0, 1.0, 0.0 });
            push_f32_le(out, n.x); push_f32_le(out, n.y); push_f32_le(out, n.z);
            push_f32_le(out, p0.x); push_f32_le(out, p0.y); push_f32_le(out, p0.z);
            push_f32_le(out, p1.x); push_f32_le(out, p1.y); push_f32_le(out, p1.z);
            push_f32_le(out, p2.x); push_f32_le(out, p2.y); push_f32_le(out, p2.z);
            out.push(0); out.push(0);
        }
    }
    return true;
}

// Export parts to Wavefront OBJ (round-trip compatible with mesh_obj::parse_obj).
fn export_obj(sc: const PartScene&, out: u8[>..]&, only_last: bool = false) -> bool {
    out.clear();
    var active: i64[>..] = [];
    for i in sc.parts.len {
        if !sc.parts[i].hidden && sc.parts[i].v_count > 0 && sc.parts[i].i_count >= 3 { active.push(i); }
    }
    if active.len == 0 { return false; }
    if only_last && active.len > 1 {
        let last_i = active[active.len - 1];
        active.clear();
        active.push(last_i);
    }
    out.append("# KX Solid Modeler Wavefront OBJ\n");
    var v_base: i64 = 1;
    for pi in active.len {
        let p = sc.parts[active[pi]];
        out.append("o ");
        if p.name_len > 0 { out.append(p.name[..p.name_len]); }
        else { format(out, "part_", pi + 1); }
        out.push('\n');
        for vi in p.v_count {
            let v = sc.verts[p.v_start + vi];
            out.append("v "); fmt_f4(out, v.pos.x); out.push(' ');
            fmt_f4(out, v.pos.y); out.push(' '); fmt_f4(out, v.pos.z); out.push('\n');
        }
        for vi in p.v_count {
            let v = sc.verts[p.v_start + vi];
            out.append("vn "); fmt_f4(out, v.normal.x); out.push(' ');
            fmt_f4(out, v.normal.y); out.push(' '); fmt_f4(out, v.normal.z); out.push('\n');
        }
        let tc = p.i_count / 3;
        for t in tc {
            let a = v_base + sc.indices[p.i_start + t * 3 + 0];
            let b = v_base + sc.indices[p.i_start + t * 3 + 1];
            let c = v_base + sc.indices[p.i_start + t * 3 + 2];
            format(out, "f ", a, "//", a, " ", b, "//", b, " ", c, "//", c, "\n");
        }
        v_base += p.v_count;
    }
    return true;
}
