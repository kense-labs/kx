// Pure-K Loop Subdivision Surface, Parametric Loft & Lathe Modeling Engine (KRun-safe).
// Breaks the faceted box/cylinder geometry ceiling so both KX hero assets (Class-A widebody
// rally cars, expressive sculpted critters, ceramics, helmets) AND arbitrary LLM `.kxworld`
// meshes get genuine smooth G2 subdivision surfaces with sharp crease edge preservation.
namespace subd;

import std;
import vec;
import math;
import engine.domain.geometry;

struct EdgeEntry {
    a:         i64    = 0,  // canonical min welded vertex id
    b:         i64    = 0,  // canonical max welded vertex id
    opp0:      i64    = -1, // opposite welded vertex of first incident tri
    opp1:      i64    = -1, // opposite welded vertex of second incident tri
    n0:        float3 = float3 { 0.0, 1.0, 0.0 },
    n1:        float3 = float3 { 0.0, 1.0, 0.0 },
    count:     i32    = 0,
    crease:    bool   = false,
    mid_vid:   i64    = -1, // newly created midpoint vertex index
    uv_mid:    float2 = float2 { 0.0, 0.0 },
    col_mid:   u8[4]  = [255, 255, 255, 255],
    orig_va:   i64    = 0,
    orig_vb:   i64    = 0,
}

fn tri_face_normal(a: float3, b: float3, c: float3) -> float3 {
    let n = cross(b - a, c - a);
    let l = length(n);
    return if l > 1e-7 { n / float3 { l, l, l } } else { float3 { 0.0, 1.0, 0.0 } };
}

// Formal channel midpoint & canonical half-edge ordering contracts (native K compiler + SMT verified).
fn lerp_u8_i64(a: i64, b: i64) -> i64
    requires a >= 0 && a <= 255 && b >= 0 && b <= 255
    ensures result >= 0 && result <= 255
{
    return (a + b + 1) / 2;
}

fn edge_min_vid(a: i64, b: i64) -> i64
    ensures result <= a && result <= b
{
    if a <= b { return a; }
    return b;
}

fn edge_max_vid(a: i64, b: i64) -> i64
    ensures result >= a && result >= b
{
    if a >= b { return a; }
    return b;
}

fn lerp_u8(a: u8, b: u8) -> u8 {
    let ai: i64 = a;
    let bi: i64 = b;
    return lerp_u8_i64(ai, bi) as u8;
}

fn lerp_col4(a: u8[4], b: u8[4]) -> u8[4] {
    return [lerp_u8(a[0], b[0]), lerp_u8(a[1], b[1]), lerp_u8(a[2], b[2]), lerp_u8(a[3], b[3])];
}

// Quantized spatial-grid vertex welding (O(V) average) so flat-shaded / UV-split meshes subdivide seamlessly!
fn weld_positions(verts: const geometry::MeshVertex[:], eps: f32,
                  weld_id: i64[>..]&, uniq_pos: float3[>..]&,
                  uniq_uv: float2[>..]&, uniq_col: u8[4][>..]&) {
    weld_id.clear();
    uniq_pos.clear();
    uniq_uv.clear();
    uniq_col.clear();
    let n = verts.len;
    if n == 0 { return; }
    let inv = 1.0 / max(eps, 1e-5);
    let bucket_n: i64 = 4096;
    var heads: i64[>..] = [];
    heads.resize(bucket_n, -1);
    var next_v: i64[>..] = [];

    for i in n {
        let p = verts[i].pos;
        let gx = floor(p.x * inv + 0.5) as i64;
        let gy = floor(p.y * inv + 0.5) as i64;
        let gz = floor(p.z * inv + 0.5) as i64;
        var found: i64 = -1;
        // Check 3x3x3 neighborhood buckets so boundary rounding never misses a matching vertex
        var dx: i64 = -1;
        while dx <= 1 && found < 0 {
            var dy: i64 = -1;
            while dy <= 1 && found < 0 {
                var dz: i64 = -1;
                while dz <= 1 && found < 0 {
                    let h = (((gx + dx) * 73856093) ^ ((gy + dy) * 19349663) ^ ((gz + dz) * 83492791)) & 4095;
                    var cur = heads[h];
                    while cur >= 0 {
                        let d = uniq_pos[cur] - p;
                        if dot(d, d) <= eps * eps {
                            found = cur;
                            break;
                        }
                        cur = next_v[cur];
                    }
                    dz += 1;
                }
                dy += 1;
            }
            dx += 1;
        }
        if found >= 0 {
            weld_id.push(found);
        } else {
            let uid = uniq_pos.len;
            uniq_pos.push(p);
            uniq_uv.push(verts[i].uv);
            uniq_col.push(verts[i].color);
            let h = ((gx * 73856093) ^ (gy * 19349663) ^ (gz * 83492791)) & 4095;
            next_v.push(heads[h]);
            heads[h] = uid;
            weld_id.push(uid);
        }
    }
}

fn find_or_add_edge(edges: EdgeEntry[>..]&, e_heads: i64[>..]&, e_next: i64[>..]&,
                    va: i64, vb: i64, opp: i64, fnrm: float3,
                    uv_a: float2, uv_b: float2, col_a: u8[4], col_b: u8[4]) -> i64 {
    let lo = edge_min_vid(va, vb);
    let hi = edge_max_vid(va, vb);
    let h = ((lo * 73856093) ^ (hi * 19349663)) & 8191;
    var cur = e_heads[h];
    while cur >= 0 {
        if edges[cur].a == lo && edges[cur].b == hi {
            if edges[cur].count == 1 {
                edges[cur].opp1 = opp;
                edges[cur].n1 = fnrm;
            }
            edges[cur].count += 1;
            return cur;
        }
        cur = e_next[cur];
    }
    let id = edges.len;
    edges.push(EdgeEntry {
        a: lo, b: hi, opp0: opp, opp1: -1,
        n0: fnrm, n1: fnrm, count: 1, crease: false, mid_vid: -1,
        uv_mid: (uv_a + uv_b) * float2 { 0.5, 0.5 },
        col_mid: lerp_col4(col_a, col_b),
        orig_va: va, orig_vb: vb,
    });
    e_next.push(e_heads[h]);
    e_heads[h] = id;
    return id;
}

// Single pass of Loop Subdivision Surface with sharp dihedral crease preservation.
fn subdivide_loop_once(mesh: geometry::MeshData&, crease_deg: f32) {
    let tri_count = mesh.indices.len / 3;
    if tri_count <= 0 || mesh.verts.len < 3 { return; }
    // Guard against runaway memory blowup from excessive user subdivision requests
    if tri_count > 32768 { return; }

    var weld_id: i64[>..] = [];
    var uniq_pos: float3[>..] = [];
    var uniq_uv: float2[>..] = [];
    var uniq_col: u8[4][>..] = [];
    weld_positions(mesh.verts, 0.0004, weld_id, uniq_pos, uniq_uv, uniq_col);
    let nv = uniq_pos.len;
    if nv < 3 { return; }

    let crease_cos = cos(clamp(crease_deg, 10.0, 179.0) * 0.0174532925);

    var edges: EdgeEntry[>..] = [];
    var e_heads: i64[>..] = [];
    e_heads.resize(8192, -1);
    var e_next: i64[>..] = [];

    // Record triangle edge indices so second pass builds the 4 child triangles in O(T)
    var tri_e0: i64[>..] = [];
    var tri_e1: i64[>..] = [];
    var tri_e2: i64[>..] = [];
    var tri_va: i64[>..] = [];
    var tri_vb: i64[>..] = [];
    var tri_vc: i64[>..] = [];

    for t in tri_count {
        let ia = mesh.indices[t * 3 + 0] as i64;
        let ib = mesh.indices[t * 3 + 1] as i64;
        let ic = mesh.indices[t * 3 + 2] as i64;
        if ia >= mesh.verts.len || ib >= mesh.verts.len || ic >= mesh.verts.len { continue; }
        let wa = weld_id[ia];
        let wb = weld_id[ib];
        let wc = weld_id[ic];
        if wa == wb || wb == wc || wc == wa { continue; }
        let fnrm = tri_face_normal(uniq_pos[wa], uniq_pos[wb], uniq_pos[wc]);
        let e0 = find_or_add_edge(edges, e_heads, e_next, wa, wb, wc, fnrm, uniq_uv[wa], uniq_uv[wb], uniq_col[wa], uniq_col[wb]);
        let e1 = find_or_add_edge(edges, e_heads, e_next, wb, wc, wa, fnrm, uniq_uv[wb], uniq_uv[wc], uniq_col[wb], uniq_col[wc]);
        let e2 = find_or_add_edge(edges, e_heads, e_next, wc, wa, wb, fnrm, uniq_uv[wc], uniq_uv[wa], uniq_col[wc], uniq_col[wa]);
        tri_e0.push(e0); tri_e1.push(e1); tri_e2.push(e2);
        tri_va.push(wa); tri_vb.push(wb); tri_vc.push(wc);
    }

    // Classify boundary / sharp-crease edges and accumulate 1-ring neighbor sums per welded vertex
    var smooth_sum: float3[>..] = [];
    var smooth_deg: i32[>..]    = [];
    var crease_sum: float3[>..] = [];
    var crease_deg_v: i32[>..]  = [];
    smooth_sum.resize(nv, float3 { 0.0, 0.0, 0.0 });
    smooth_deg.resize(nv, 0);
    crease_sum.resize(nv, float3 { 0.0, 0.0, 0.0 });
    crease_deg_v.resize(nv, 0);

    for ei in edges.len {
        let is_bd = edges[ei].count != 2;
        let is_sharp = !is_bd && dot(edges[ei].n0, edges[ei].n1) < crease_cos;
        let is_c = is_bd || is_sharp;
        edges[ei].crease = is_c;
        let a = edges[ei].a;
        let b = edges[ei].b;
        smooth_sum[a] = smooth_sum[a] + uniq_pos[b];
        smooth_deg[a] += 1;
        smooth_sum[b] = smooth_sum[b] + uniq_pos[a];
        smooth_deg[b] += 1;
        if is_c {
            crease_sum[a] = crease_sum[a] + uniq_pos[b];
            crease_deg_v[a] += 1;
            crease_sum[b] = crease_sum[b] + uniq_pos[a];
            crease_deg_v[b] += 1;
        }
    }

    // 1. Even (original) vertex positions using Warren/Loop rules (+ crease corner preservation!)
    var new_pos: float3[>..] = [];
    var new_uv:  float2[>..] = [];
    var new_col: u8[4][>..]  = [];
    for vi in nv {
        let p = uniq_pos[vi];
        let cd = crease_deg_v[vi];
        var np = p;
        if cd >= 3 {
            // Dart/corner vertex where >=3 sharp creases meet: pin exact corner!
            np = p;
        } else if cd == 2 {
            // Smooth crease curve: 3/4 * v + 1/8 * (c0 + c1)
            np = p * float3 { 0.75, 0.75, 0.75 } + crease_sum[vi] * float3 { 0.125, 0.125, 0.125 };
        } else {
            let deg = smooth_deg[vi];
            if deg >= 3 {
                let fd: f32 = deg;
                let beta: f32 = if deg == 3 { 0.1875 } else { 3.0 / (8.0 * fd) };
                let self_w = 1.0 - fd * beta;
                np = p * float3 { self_w, self_w, self_w } + smooth_sum[vi] * float3 { beta, beta, beta };
            }
        }
        new_pos.push(np);
        new_uv.push(uniq_uv[vi]);
        new_col.push(uniq_col[vi]);
    }

    // 2. Odd (edge midpoint) vertex positions using Loop 3/8-1/8 smooth rule or 1/2 crease rule
    for ei in edges.len {
        let pa = uniq_pos[edges[ei].a];
        let pb = uniq_pos[edges[ei].b];
        var mp = (pa + pb) * float3 { 0.5, 0.5, 0.5 };
        if !edges[ei].crease && edges[ei].opp0 >= 0 && edges[ei].opp1 >= 0 {
            let o0 = uniq_pos[edges[ei].opp0];
            let o1 = uniq_pos[edges[ei].opp1];
            mp = (pa + pb) * float3 { 0.375, 0.375, 0.375 } + (o0 + o1) * float3 { 0.125, 0.125, 0.125 };
        }
        edges[ei].mid_vid = new_pos.len;
        new_pos.push(mp);
        new_uv.push(edges[ei].uv_mid);
        new_col.push(edges[ei].col_mid);
    }

    // 3. Rebuild clean 1-to-4 triangles preserving exact outward winding!
    let total_v = new_pos.len;
    var acc_n: float3[>..] = [];
    acc_n.resize(total_v, float3 { 0.0, 0.0, 0.0 });
    var new_idx: u32[>..] = [];
    let vt_count = tri_va.len;
    for t in vt_count {
        let a = tri_va[t];
        let b = tri_vb[t];
        let c = tri_vc[t];
        let m0 = edges[tri_e0[t]].mid_vid;
        let m1 = edges[tri_e1[t]].mid_vid;
        let m2 = edges[tri_e2[t]].mid_vid;
        // 4 sub-triangles with identical CCW winding to (a, b, c)
        let tris: i64[12] = [a, m0, m2,  m0, b, m1,  m2, m1, c,  m0, m1, m2];
        for s in 4 {
            let i0 = tris[s * 3 + 0];
            let i1 = tris[s * 3 + 1];
            let i2 = tris[s * 3 + 2];
            new_idx.push(i0 as u32);
            new_idx.push(i1 as u32);
            new_idx.push(i2 as u32);
            let fn0 = cross(new_pos[i1] - new_pos[i0], new_pos[i2] - new_pos[i0]);
            acc_n[i0] = acc_n[i0] + fn0;
            acc_n[i1] = acc_n[i1] + fn0;
            acc_n[i2] = acc_n[i2] + fn0;
        }
    }

    geometry::clear(mesh);
    for vi in total_v {
        let nl = length(acc_n[vi]);
        let nrm = if nl > 1e-7 { acc_n[vi] / float3 { nl, nl, nl } } else { float3 { 0.0, 1.0, 0.0 } };
        mesh.verts.push(geometry::MeshVertex {
            pos: new_pos[vi], normal: nrm, tangent: float4 { 1.0, 0.0, 0.0, 1.0 },
            uv: new_uv[vi], color: new_col[vi],
        });
    }
    for idx in new_idx { mesh.indices.push(idx); }
    geometry::compute_tangents(mesh);
}

fn subdivide_loop(mesh: geometry::MeshData&, levels: i64, crease_deg: f32 = 62.0) {
    let lv = clamp(levels, 0, 3);
    for _i in lv {
        subdivide_loop_once(mesh, crease_deg);
    }
}

// Smooth 360-degree surface of revolution (Lathe) around Y axis from (radius, y) profile points!
// Guarantees consistent outward normals + watertight optional end caps + clean cylindrical UVs.
fn build_lathe(out: geometry::MeshData&, profile: const float2[:], segs: i64,
               col: u8[4] = [255, 255, 255, 255], cap_bottom: bool = true, cap_top: bool = true) {
    let pn = profile.len;
    let ns = clamp(segs, 8, 96);
    if pn < 2 { return; }
    let base_v = out.verts.len as u32;

    // Precompute smooth profile tangents (dr, dy) -> outward normal (dy, -dr)
    var prof_n: float2[>..] = [];
    for j in pn {
        let prev = max(0, j - 1);
        let next = min(pn - 1, j + 1);
        let dr = profile[next].x - profile[prev].x;
        let dy = profile[next].y - profile[prev].y;
        let nl = max(sqrt(dr * dr + dy * dy), 1e-5);
        prof_n.push(float2 { dy / nl, -dr / nl });
    }

    for j in pn {
        let r = max(0.0005, profile[j].x);
        let y = profile[j].y;
        let v_uv: f32 = (j as f32) / max(1, pn - 1);
        let nr = prof_n[j].x;
        let ny = prof_n[j].y;
        for i in ns + 1 {
            let u_uv: f32 = (i as f32) / ns;
            let a = u_uv * 6.2831853;
            let ca = cos(a);
            let sa = sin(a);
            // Right-handed CCW outward winding: angle +a goes from +X toward -Z so (i+1) x (j+1) points outward!
            let px = ca * r;
            let pz = -sa * r;
            let nrm = normalize(float3 { ca * nr, ny, -sa * nr });
            out.verts.push(geometry::MeshVertex {
                pos: float3 { px, y, pz }, normal: nrm, tangent: float4 { -sa, 0.0, -ca, 1.0 },
                uv: float2 { u_uv, v_uv }, color: col,
            });
        }
    }

    let stride = (ns + 1) as u32;
    for j in pn - 1 {
        for i in ns {
            let a = base_v + (j as u32) * stride + (i as u32);
            let b = a + 1;
            let c = a + stride;
            let d = c + 1;
            out.indices.push(a); out.indices.push(b); out.indices.push(d);
            out.indices.push(a); out.indices.push(d); out.indices.push(c);
        }
    }

    if cap_bottom && profile[0].x > 0.002 {
        let rb = profile[0].x;
        let yb = profile[0].y;
        let ctr = out.verts.len as u32;
        out.verts.push(geometry::MeshVertex {
            pos: float3 { 0.0, yb, 0.0 }, normal: float3 { 0.0, -1.0, 0.0 },
            tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5, 0.5 }, color: col,
        });
        for i in ns {
            let a0: f32 = (i as f32) / ns * 6.2831853;
            let a1: f32 = ((i + 1) as f32) / ns * 6.2831853;
            let v0 = out.verts.len as u32;
            out.verts.push(geometry::MeshVertex {
                pos: float3 { cos(a0) * rb, yb, -sin(a0) * rb }, normal: float3 { 0.0, -1.0, 0.0 },
                tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5 + cos(a0) * 0.5, 0.5 - sin(a0) * 0.5 }, color: col,
            });
            out.verts.push(geometry::MeshVertex {
                pos: float3 { cos(a1) * rb, yb, -sin(a1) * rb }, normal: float3 { 0.0, -1.0, 0.0 },
                tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5 + cos(a1) * 0.5, 0.5 - sin(a1) * 0.5 }, color: col,
            });
            out.indices.push(ctr); out.indices.push(v0 + 1); out.indices.push(v0);
        }
    }
    if cap_top && profile[pn - 1].x > 0.002 {
        let rt = profile[pn - 1].x;
        let yt = profile[pn - 1].y;
        let ctr = out.verts.len as u32;
        out.verts.push(geometry::MeshVertex {
            pos: float3 { 0.0, yt, 0.0 }, normal: float3 { 0.0, 1.0, 0.0 },
            tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5, 0.5 }, color: col,
        });
        for i in ns {
            let a0: f32 = (i as f32) / ns * 6.2831853;
            let a1: f32 = ((i + 1) as f32) / ns * 6.2831853;
            let v0 = out.verts.len as u32;
            out.verts.push(geometry::MeshVertex {
                pos: float3 { cos(a0) * rt, yt, -sin(a0) * rt }, normal: float3 { 0.0, 1.0, 0.0 },
                tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5 + cos(a0) * 0.5, 0.5 - sin(a0) * 0.5 }, color: col,
            });
            out.verts.push(geometry::MeshVertex {
                pos: float3 { cos(a1) * rt, yt, -sin(a1) * rt }, normal: float3 { 0.0, 1.0, 0.0 },
                tangent: float4 { 1.0, 0.0, 0.0, 1.0 }, uv: float2 { 0.5 + cos(a1) * 0.5, 0.5 - sin(a1) * 0.5 }, color: col,
            });
            out.indices.push(ctr); out.indices.push(v0); out.indices.push(v0 + 1);
        }
    }
    geometry::compute_tangents(out);
}

// Smooth parametric closed-ring Loft across `ring_count` cross-sections of `ring_pts` each (CCW outward).
// Optional `subdiv_levels` applies Loop Subdivision immediately for Class-A smooth automotive/organic forms!
fn build_loft(out: geometry::MeshData&, rings: const float3[:], ring_pts: i64, ring_count: i64,
              cap_ends: bool = true, col: u8[4] = [255, 255, 255, 255],
              subdiv_levels: i64 = 0, crease_deg: f32 = 58.0) {
    if ring_pts < 3 || ring_count < 2 || rings.len < ring_pts * ring_count { return; }
    var local = geometry::MeshData { .. };
    let stride = (ring_pts + 1) as u32;
    for r in ring_count {
        let v_uv: f32 = (r as f32) / max(1, ring_count - 1);
        for i in ring_pts + 1 {
            let ii = i % ring_pts;
            let p = rings[r * ring_pts + ii];
            let u_uv: f32 = (i as f32) / ring_pts;
            local.verts.push(geometry::MeshVertex {
                pos: p, normal: float3 { 0.0, 1.0, 0.0 }, tangent: float4 { 1.0, 0.0, 0.0, 1.0 },
                uv: float2 { u_uv, v_uv }, color: col,
            });
        }
    }
    for r in ring_count - 1 {
        for i in ring_pts {
            let a = (r as u32) * stride + (i as u32);
            let b = a + 1;
            let c = a + stride;
            let d = c + 1;
            local.indices.push(a); local.indices.push(c); local.indices.push(d);
            local.indices.push(a); local.indices.push(d); local.indices.push(b);
        }
    }
    if cap_ends {
        // Front cap (ring 0)
        var c0 = float3 { 0.0, 0.0, 0.0 };
        for i in ring_pts { c0 = c0 + rings[i]; }
        let rf: f32 = ring_pts;
        c0 = c0 / float3 { rf, rf, rf };
        let cv0 = local.verts.len as u32;
        local.verts.push(geometry::MeshVertex { pos: c0, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.5, 0.5 }, color: col, .. });
        for i in ring_pts {
            let a = i as u32;
            let b = (i + 1) as u32;
            local.indices.push(cv0); local.indices.push(a); local.indices.push(b);
        }
        // Rear cap (ring_count - 1)
        var c1 = float3 { 0.0, 0.0, 0.0 };
        let off = (ring_count - 1) * ring_pts;
        for i in ring_pts { c1 = c1 + rings[off + i]; }
        let rf2: f32 = ring_pts;
        c1 = c1 / float3 { rf2, rf2, rf2 };
        let cv1 = local.verts.len as u32;
        local.verts.push(geometry::MeshVertex { pos: c1, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.5, 0.5 }, color: col, .. });
        let ro = ((ring_count - 1) as u32) * stride;
        for i in ring_pts {
            let a = ro + (i as u32);
            let b = ro + ((i + 1) as u32);
            local.indices.push(cv1); local.indices.push(b); local.indices.push(a);
        }
    }

    // Verify signed volume; if inverted, flip all triangles so outward normals are guaranteed!
    var vol6: f32 = 0.0;
    let tc = local.indices.len / 3;
    for t in tc {
        let p0 = local.verts[local.indices[t * 3 + 0]].pos;
        let p1 = local.verts[local.indices[t * 3 + 1]].pos;
        let p2 = local.verts[local.indices[t * 3 + 2]].pos;
        vol6 += dot(p0, cross(p1, p2));
    }
    if cap_ends && vol6 < 0.0 {
        for t in tc {
            let tmp = local.indices[t * 3 + 1];
            local.indices[t * 3 + 1] = local.indices[t * 3 + 2];
            local.indices[t * 3 + 2] = tmp;
        }
    }

    // Compute smooth welded normals before optional Loop Subdivision
    var acc_n: float3[>..] = [];
    acc_n.resize(local.verts.len, float3 { 0.0, 0.0, 0.0 });
    for t in tc {
        let i0 = local.indices[t * 3 + 0];
        let i1 = local.indices[t * 3 + 1];
        let i2 = local.indices[t * 3 + 2];
        let fn0 = cross(local.verts[i1].pos - local.verts[i0].pos, local.verts[i2].pos - local.verts[i0].pos);
        acc_n[i0] = acc_n[i0] + fn0;
        acc_n[i1] = acc_n[i1] + fn0;
        acc_n[i2] = acc_n[i2] + fn0;
    }
    for i in local.verts.len {
        let l = length(acc_n[i]);
        local.verts[i].normal = if l > 1e-7 { acc_n[i] / float3 { l, l, l } } else { float3 { 0.0, 1.0, 0.0 } };
    }
    if subdiv_levels > 0 {
        subdivide_loop(local, subdiv_levels, crease_deg);
    } else {
        geometry::compute_tangents(local);
    }

    // Append into destination mesh
    let base = out.verts.len as u32;
    for v in local.verts { out.verts.push(v); }
    for idx in local.indices { out.indices.push(base + idx); }
    geometry::compute_tangents(out);
}
