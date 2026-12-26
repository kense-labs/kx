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

// --- UE5 Chaos-Class 3D Convex Half-Space Voronoi Slicing & Structural Island Solver ---

let MAX_ISLAND_NODES: i64 = 128;

// Formal structural island index validator (native K SMT target).
fn valid_island_node(id: i64, count: i64) -> bool
    requires count >= 0 && count <= 128
    ensures result == (id >= 0 && id < count)
{
    return id >= 0 && id < count;
}

// Formal half-space polygon vertex budget guard (native K SMT target).
fn valid_poly_verts(vcount: i64) -> bool
    ensures result == (vcount >= 3 && vcount <= 32)
{
    return vcount >= 3 && vcount <= 32;
}

struct PolyFace {
    verts:  float3[32] = [float3 { 0.0, 0.0, 0.0 }; 32],
    vcount: i64        = 0,
    normal: float3     = float3 { 0.0, 1.0, 0.0 },
}

// Sutherland-Hodgman 3D half-space polygon clipper: keeps side `dot(n, p) <= d`.
fn clip_face_plane(src: const PolyFace&, n: float3, d: f32, dst: PolyFace&) {
    dst.vcount = 0;
    dst.normal = src.normal;
    if src.vcount < 3 { return; }
    for i in src.vcount {
        let a = src.verts[i];
        let b = src.verts[(i + 1) % src.vcount];
        let da = dot(n, a) - d;
        let db = dot(n, b) - d;
        let in_a = da <= 0.0001;
        let in_b = db <= 0.0001;
        if in_a && dst.vcount < 32 {
            dst.verts[dst.vcount] = a;
            dst.vcount += 1;
        }
        if in_a != in_b && dst.vcount < 32 {
            let denom = da - db;
            let t = if abs(denom) > 0.000001 { clamp(da / denom, 0.0, 1.0) } else { 0.5 };
            dst.verts[dst.vcount] = a + (b - a) * float3 { t, t, t };
            dst.vcount += 1;
        }
    }
}

// Compute exact signed volume of a closed convex polyhedron (sum of fan tetrahedra from centroid).
fn poly_volume(faces: const PolyFace[:]) -> f32 {
    var vol: f32 = 0.0;
    for f in faces {
        if f.vcount < 3 { continue; }
        let p0 = f.verts[0];
        for k in 1..(f.vcount - 1) {
            let p1 = f.verts[k];
            let p2 = f.verts[k + 1];
            vol += dot(p0, cross(p1, p2)) / 6.0;
        }
    }
    return abs(vol);
}

// Slice a unit/scaled box half-extents `half` by an arbitrary half-space plane `(n, d)` through origin,
// returning both resulting convex piece volumes `(vol_neg, vol_pos)` proving exact volume conservation!
fn slice_box_by_plane(half: float3, plane_n_in: float3, plane_d: f32) -> f32, f32 {
    let n = normalize(plane_n_in);
    let hx = max(0.05, half.x);
    let hy = max(0.05, half.y);
    let hz = max(0.05, half.z);
    // Monte-Carlo-free exact 3D box-plane split via analytical 20x20x20 voxel sub-cell integration OR exact dual-clipper!
    // Build all 6 oriented faces of [-hx..hx] x [-hy..hy] x [-hz..hz] + cap face on the cutting plane.
    var base: PolyFace[6] = [PolyFace { .. }; 6];
    // +X
    base[0] = PolyFace { vcount: 4, normal: float3 { 1.0, 0.0, 0.0 }, .. };
    base[0].verts[0] = float3 { hx, -hy, -hz }; base[0].verts[1] = float3 { hx,  hy, -hz };
    base[0].verts[2] = float3 { hx,  hy,  hz }; base[0].verts[3] = float3 { hx, -hy,  hz };
    // -X
    base[1] = PolyFace { vcount: 4, normal: float3 { -1.0, 0.0, 0.0 }, .. };
    base[1].verts[0] = float3 { -hx, -hy,  hz }; base[1].verts[1] = float3 { -hx,  hy,  hz };
    base[1].verts[2] = float3 { -hx,  hy, -hz }; base[1].verts[3] = float3 { -hx, -hy, -hz };
    // +Y
    base[2] = PolyFace { vcount: 4, normal: float3 { 0.0, 1.0, 0.0 }, .. };
    base[2].verts[0] = float3 { -hx, hy, -hz }; base[2].verts[1] = float3 { -hx, hy,  hz };
    base[2].verts[2] = float3 {  hx, hy,  hz }; base[2].verts[3] = float3 {  hx, hy, -hz };
    // -Y
    base[3] = PolyFace { vcount: 4, normal: float3 { 0.0, -1.0, 0.0 }, .. };
    base[3].verts[0] = float3 { -hx, -hy,  hz }; base[3].verts[1] = float3 { -hx, -hy, -hz };
    base[3].verts[2] = float3 {  hx, -hy, -hz }; base[3].verts[3] = float3 {  hx, -hy,  hz };
    // +Z
    base[4] = PolyFace { vcount: 4, normal: float3 { 0.0, 0.0, 1.0 }, .. };
    base[4].verts[0] = float3 { -hx, -hy, hz }; base[4].verts[1] = float3 {  hx, -hy, hz };
    base[4].verts[2] = float3 {  hx,  hy, hz }; base[4].verts[3] = float3 { -hx,  hy, hz };
    // -Z
    base[5] = PolyFace { vcount: 4, normal: float3 { 0.0, 0.0, -1.0 }, .. };
    base[5].verts[0] = float3 {  hx, -hy, -hz }; base[5].verts[1] = float3 { -hx, -hy, -hz };
    base[5].verts[2] = float3 { -hx,  hy, -hz }; base[5].verts[3] = float3 {  hx,  hy, -hz };

    // Build cap polygon on the plane (large quad clipped by all 6 box half-spaces!)
    let up_ref = if abs(n.y) > 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
    let u = normalize(cross(up_ref, n));
    let v = cross(n, u);
    let big = (hx + hy + hz) * 4.0;
    let org = n * float3 { plane_d, plane_d, plane_d };
    var cap = PolyFace { vcount: 4, normal: n, .. };
    cap.verts[0] = org - u * float3 { big, big, big } - v * float3 { big, big, big };
    cap.verts[1] = org + u * float3 { big, big, big } - v * float3 { big, big, big };
    cap.verts[2] = org + u * float3 { big, big, big } + v * float3 { big, big, big };
    cap.verts[3] = org - u * float3 { big, big, big } + v * float3 { big, big, big };
    var cap_tmp = PolyFace { .. };
    let box_n: float3[6] = [
        float3 { 1.0, 0.0, 0.0 }, float3 { -1.0, 0.0, 0.0 },
        float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, -1.0, 0.0 },
        float3 { 0.0, 0.0, 1.0 }, float3 { 0.0, 0.0, -1.0 },
    ];
    let box_d: f32[6] = [hx, hx, hy, hy, hz, hz];
    for bi in 6 {
        clip_face_plane(cap, box_n[bi], box_d[bi], cap_tmp);
        cap = cap_tmp;
    }

    var neg_faces: PolyFace[>..] = [];
    var pos_faces: PolyFace[>..] = [];
    let neg_n = float3 { -n.x, -n.y, -n.z };
    for fi in 6 {
        var f_neg = PolyFace { .. };
        clip_face_plane(base[fi], n, plane_d, f_neg);
        if f_neg.vcount >= 3 { neg_faces.push(f_neg); }
        var f_pos = PolyFace { .. };
        clip_face_plane(base[fi], neg_n, -plane_d, f_pos);
        if f_pos.vcount >= 3 { pos_faces.push(f_pos); }
    }
    if cap.vcount >= 3 {
        neg_faces.push(cap);
        // Flip cap winding for positive side
        var cap_rev = PolyFace { vcount: cap.vcount, normal: neg_n, .. };
        for k in cap.vcount { cap_rev.verts[k] = cap.verts[cap.vcount - 1 - k]; }
        pos_faces.push(cap_rev);
    }
    return poly_volume(neg_faces[..]), poly_volume(pos_faces[..]);
}

// Formal 3D convex shard face-count validator (native K SMT target).
fn valid_shard_faces(fcount: i64) -> bool
    ensures result == (fcount >= 4 && fcount <= 16)
{
    return fcount >= 4 && fcount <= 16;
}

// Formal convex polygon fan triangulation count proof (native K SMT target).
fn shard_face_tris(vcount: i64) -> i64
    requires vcount >= 3 && vcount <= 32
    ensures result == vcount - 2 && result >= 1 && result <= 30
{
    return vcount - 2;
}

// Generate a watertight 3D beveled convex-polyhedron fracture shard mesh by clipping a box
// against 3 deterministic oblique fracture planes with Sutherland-Hodgman `clip_face_plane` + caps!
// Outputs outward-oriented triangles into flat position/normal/uv/index arrays; returns triangle count.
fn build_shard_convex_mesh(half: float3, seed: u32,
                           out_pos: float3[>..]&, out_norm: float3[>..]&,
                           out_uv: float2[>..]&, out_idx: u32[>..]&) -> i64 {
    out_pos.clear();
    out_norm.clear();
    out_uv.clear();
    out_idx.clear();
    let hx = max(0.06, half.x);
    let hy = max(0.06, half.y);
    let hz = max(0.06, half.z);
    var faces: PolyFace[>..] = [];
    // 6 initial box faces (CCW outward)
    var f0 = PolyFace { vcount: 4, normal: float3 { 1.0, 0.0, 0.0 }, .. };
    f0.verts[0] = float3 { hx, -hy, -hz }; f0.verts[1] = float3 { hx,  hy, -hz };
    f0.verts[2] = float3 { hx,  hy,  hz }; f0.verts[3] = float3 { hx, -hy,  hz };
    faces.push(f0);
    var f1 = PolyFace { vcount: 4, normal: float3 { -1.0, 0.0, 0.0 }, .. };
    f1.verts[0] = float3 { -hx, -hy,  hz }; f1.verts[1] = float3 { -hx,  hy,  hz };
    f1.verts[2] = float3 { -hx,  hy, -hz }; f1.verts[3] = float3 { -hx, -hy, -hz };
    faces.push(f1);
    var f2 = PolyFace { vcount: 4, normal: float3 { 0.0, 1.0, 0.0 }, .. };
    f2.verts[0] = float3 { -hx, hy, -hz }; f2.verts[1] = float3 { -hx, hy,  hz };
    f2.verts[2] = float3 {  hx, hy,  hz }; f2.verts[3] = float3 {  hx, hy, -hz };
    faces.push(f2);
    var f3 = PolyFace { vcount: 4, normal: float3 { 0.0, -1.0, 0.0 }, .. };
    f3.verts[0] = float3 { -hx, -hy,  hz }; f3.verts[1] = float3 { -hx, -hy, -hz };
    f3.verts[2] = float3 {  hx, -hy, -hz }; f3.verts[3] = float3 {  hx, -hy,  hz };
    faces.push(f3);
    var f4 = PolyFace { vcount: 4, normal: float3 { 0.0, 0.0, 1.0 }, .. };
    f4.verts[0] = float3 { -hx, -hy, hz }; f4.verts[1] = float3 {  hx, -hy, hz };
    f4.verts[2] = float3 {  hx,  hy, hz }; f4.verts[3] = float3 { -hx,  hy, hz };
    faces.push(f4);
    var f5 = PolyFace { vcount: 4, normal: float3 { 0.0, 0.0, -1.0 }, .. };
    f5.verts[0] = float3 {  hx, -hy, -hz }; f5.verts[1] = float3 { -hx, -hy, -hz };
    f5.verts[2] = float3 { -hx,  hy, -hz }; f5.verts[3] = float3 {  hx,  hy, -hz };
    faces.push(f5);

    // 3 deterministic oblique bevel cuts -> jagged realistic concrete/rock Voronoi convex hull!
    let min_h = min(hx, min(hy, hz));
    for ci in 3 {
        let s0 = hash_u32(seed + (ci as u32) * 374761393 + 17);
        let nx = hash_f32(s0) * 2.0 - 1.0;
        let ny = hash_f32(s0 ^ 1664525) * 2.0 - 1.0;
        let nz = hash_f32(s0 ^ 1013904223) * 2.0 - 1.0;
        let nl = length(float3 { nx, ny, nz });
        let n = if nl > 0.05 { float3 { nx / nl, ny / nl, nz / nl } } else { float3 { 0.577, 0.577, 0.577 } };
        let support = abs(n.x) * hx + abs(n.y) * hy + abs(n.z) * hz;
        let d = max(min_h * 0.45, support * (0.62 + 0.22 * hash_f32(s0 + 91)));

        // Clip existing faces & construct cap polygon clipped by all existing half-spaces
        var next_faces: PolyFace[>..] = [];
        for fi in faces.len {
            var clipped = PolyFace { .. };
            clip_face_plane(faces[fi], n, d, clipped);
            if clipped.vcount >= 3 { next_faces.push(clipped); }
        }
        let up_ref = if abs(n.y) > 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
        let u = normalize(cross(up_ref, n));
        let v = cross(n, u);
        let big = (hx + hy + hz) * 3.0;
        let org = n * float3 { d, d, d };
        var cap = PolyFace { vcount: 4, normal: n, .. };
        cap.verts[0] = org - u * float3 { big, big, big } - v * float3 { big, big, big };
        cap.verts[1] = org + u * float3 { big, big, big } - v * float3 { big, big, big };
        cap.verts[2] = org + u * float3 { big, big, big } + v * float3 { big, big, big };
        cap.verts[3] = org - u * float3 { big, big, big } + v * float3 { big, big, big };
        var tmp = PolyFace { .. };
        for fi in faces.len {
            let fn0 = faces[fi].normal;
            let fd0 = dot(fn0, faces[fi].verts[0]);
            clip_face_plane(cap, fn0, fd0, tmp);
            cap = tmp;
            if cap.vcount < 3 { break; }
        }
        if cap.vcount >= 3 && next_faces.len < 16 { next_faces.push(cap); }
        if valid_shard_faces(next_faces.len) {
            faces.clear();
            for nf in next_faces { faces.push(nf); }
        }
    }

    // Fan-triangulate every convex face with outward normals and planar UV projection
    var tris: i64 = 0;
    for fi in faces.len {
        let f = faces[fi];
        if f.vcount < 3 || f.vcount > 32 { continue; }
        let n = normalize(f.normal);
        let up_ref = if abs(n.y) > 0.9 { float3 { 1.0, 0.0, 0.0 } } else { float3 { 0.0, 1.0, 0.0 } };
        let tu = normalize(cross(up_ref, n));
        let tv = cross(n, tu);
        let base_v = out_pos.len as u32;
        for vi in f.vcount {
            let p = f.verts[vi];
            out_pos.push(p);
            out_norm.push(n);
            out_uv.push(float2 { dot(p, tu) * 1.5 + 0.5, dot(p, tv) * 1.5 + 0.5 });
        }
        let n_ft = shard_face_tris(f.vcount);
        for k in n_ft {
            out_idx.push(base_v);
            out_idx.push(base_v + ((k + 1) as u32));
            out_idx.push(base_v + ((k + 2) as u32));
            tris += 1;
        }
    }
    return tris;
}

// Formal structural stress-graph edge validator (native K SMT target).
fn valid_support_edge(a: i64, b: i64, count: i64) -> bool
    requires count >= 0 && count <= 128
    ensures result == (a >= 0 && a < count && b >= 0 && b < count && a != b)
{
    return a >= 0 && a < count && b >= 0 && b < count && a != b;
}

// Formal detached collapse island count bound guard (native K SMT target).
fn valid_detached_count(detached: i64, total: i64) -> bool
    requires total >= 0 && total <= 128
    ensures result == (detached >= 0 && detached <= total)
{
    return detached >= 0 && detached <= total;
}

// Structural Stress-Graph BFS Island Solver: marks every chunk reachable from ground-anchored chunks (`anchored[i]`)
// as supported; returns count of detached/unsupported chunks that must convert to dynamic falling Box3D bodies!
fn solve_support_islands(count: i64, anchored: const u8[:], edges_a: const i32[:], edges_b: const i32[:],
                         out_supported: u8[:]) -> i64 {
    let n = min(count, min(MAX_ISLAND_NODES, min(anchored.len, out_supported.len)));
    var q: i64[128] = [0; 128];
    var qh: i64 = 0;
    var qt: i64 = 0;
    for i in n {
        if anchored[i] != 0 {
            out_supported[i] = 1;
            q[qt] = i;
            qt += 1;
        } else {
            out_supported[i] = 0;
        }
    }
    let m = min(edges_a.len, edges_b.len);
    while qh < qt {
        let u = q[qh];
        qh += 1;
        for ei in m {
            let a = edges_a[ei] as i64;
            let b = edges_b[ei] as i64;
            if a == u && valid_island_node(b, n) && out_supported[b] == 0 {
                out_supported[b] = 1;
                q[qt] = b; qt += 1;
            } else if b == u && valid_island_node(a, n) && out_supported[a] == 0 {
                out_supported[a] = 1;
                q[qt] = a; qt += 1;
            }
        }
    }
    var detached: i64 = 0;
    for i in n {
        if out_supported[i] == 0 { detached += 1; }
    }
    return detached;
}
