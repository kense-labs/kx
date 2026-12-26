// Pure-K Parametric & Organic High-Detail PBR Mesh Builder (KRun-safe).
// Generates UV-mapped, smooth-normal, Mikkt-tangent, baked-AO triangle meshes for
// arbitrary architectural, vehicle, foliage, terrain, and stylized Voyager scenes.
namespace geometry;

import std;
import vec;
import math;

let PI:  f32 = 3.14159265;
let TAU: f32 = 6.28318530;

// 52-byte tightly packed standard PBR vertex (matches render3d::MESH_VS layout).
// color[0..2] = linear-friendly RGB tint (255 = white), color[3] = baked crease/canopy AO (255 = 1.0).
struct MeshVertex {
    pos:     float3 = float3 { 0.0, 0.0, 0.0 },
    normal:  float3 = float3 { 0.0, 1.0, 0.0 },
    tangent: float4 = float4 { 1.0, 0.0, 0.0, 1.0 },
    uv:      float2 = float2 { 0.0, 0.0 },
    color:   u8[4]  = [255, 255, 255, 255],
}

root struct MeshData {
    verts:    MeshVertex[>..] = [],
    indices:  u32[>..]        = [],
    aabb_min: float3          = float3 { 0.0, 0.0, 0.0 },
    aabb_max: float3          = float3 { 0.0, 0.0, 0.0 },
}

fn clear(m: MeshData&) {
    m.verts.clear();
    m.indices.clear();
    m.aabb_min = float3 { 0.0, 0.0, 0.0 };
    m.aabb_max = float3 { 0.0, 0.0, 0.0 };
}

fn safe_norm(v: float3, fallback: float3) -> float3 {
    let l = length(v);
    if l > 0.00001 {
        return float3 { v.x / l, v.y / l, v.z / l };
    }
    return fallback;
}

fn hash_u32(x: u32) -> u32 {
    var v = x;
    v = v ^ (v >> 16);
    v = v * 2246822519;
    v = v ^ (v >> 13);
    v = v * 3266489917;
    v = v ^ (v >> 16);
    return v;
}

fn rand01(seed: u32&) -> f32 {
    seed = seed * 1664525 + 1013904223;
    return ((seed >> 8) & 16777215) as f32 / 16777216.0;
}

// Formal AO-byte clamp & triangle vertex-index guard (native K compiler + SMT verified).
fn clamp_ao_byte(v: i64) -> i64
    ensures result >= 0 && result <= 255
{
    if v < 0 { return 0; }
    if v > 255 { return 255; }
    return v;
}

fn checked_vertex_idx(idx: i64, vert_count: i64) -> i64
    requires vert_count >= 0
    ensures result == -1 || (result >= 0 && result < vert_count)
{
    if idx < 0 || idx >= vert_count { return -1; }
    return idx;
}

fn ao_u8(v: f32) -> u8 {
    return clamp_ao_byte(round(clamp(v, 0.0, 1.0) * 255.0) as i64) as u8;
}

fn compute_bounds(m: MeshData&) {
    if m.verts.len == 0 {
        m.aabb_min = float3 { 0.0, 0.0, 0.0 };
        m.aabb_max = float3 { 0.0, 0.0, 0.0 };
        return;
    }
    var mn = m.verts[0].pos;
    var mx = m.verts[0].pos;
    for v in m.verts {
        mn = float3 { min(mn.x, v.pos.x), min(mn.y, v.pos.y), min(mn.z, v.pos.z) };
        mx = float3 { max(mx.x, v.pos.x), max(mx.y, v.pos.y), max(mx.z, v.pos.z) };
    }
    m.aabb_min = mn;
    m.aabb_max = mx;
}

// Recompute smooth area-weighted vertex normals from triangle indices.
fn recompute_normals(m: MeshData&) {
    if m.verts.len == 0 || m.indices.len < 3 { return; }
    var acc: float3[>..] = [];
    acc.resize(m.verts.len, float3 { 0.0, 0.0, 0.0 });
    var i: i64 = 0;
    while i + 2 < m.indices.len {
        let i0 = checked_vertex_idx(m.indices[i], m.verts.len);
        let i1 = checked_vertex_idx(m.indices[i + 1], m.verts.len);
        let i2 = checked_vertex_idx(m.indices[i + 2], m.verts.len);
        if i0 >= 0 && i1 >= 0 && i2 >= 0 {
            let p0 = m.verts[i0].pos;
            let p1 = m.verts[i1].pos;
            let p2 = m.verts[i2].pos;
            let fnrm = cross(p1 - p0, p2 - p0);
            acc[i0] = acc[i0] + fnrm;
            acc[i1] = acc[i1] + fnrm;
            acc[i2] = acc[i2] + fnrm;
        }
        i += 3;
    }
    for vi in m.verts.len {
        m.verts[vi].normal = safe_norm(acc[vi], float3 { 0.0, 1.0, 0.0 });
    }
}

// Compute Mikkt-compatible orthonormal tangent + handedness (tangent.w = +1 or -1) for any mesh.
fn compute_tangents(m: MeshData&) {
    if m.verts.len == 0 || m.indices.len < 3 { return; }
    var tan1: float3[>..] = [];
    var tan2: float3[>..] = [];
    tan1.resize(m.verts.len, float3 { 0.0, 0.0, 0.0 });
    tan2.resize(m.verts.len, float3 { 0.0, 0.0, 0.0 });

    var i: i64 = 0;
    while i + 2 < m.indices.len {
        let i0 = checked_vertex_idx(m.indices[i], m.verts.len);
        let i1 = checked_vertex_idx(m.indices[i + 1], m.verts.len);
        let i2 = checked_vertex_idx(m.indices[i + 2], m.verts.len);
        if i0 >= 0 && i1 >= 0 && i2 >= 0 {
            let p0 = m.verts[i0].pos;
            let p1 = m.verts[i1].pos;
            let p2 = m.verts[i2].pos;
            let w0 = m.verts[i0].uv;
            let w1 = m.verts[i1].uv;
            let w2 = m.verts[i2].uv;
            let e1 = p1 - p0;
            let e2 = p2 - p0;
            let du1 = w1.x - w0.x;
            let dv1 = w1.y - w0.y;
            let du2 = w2.x - w0.x;
            let dv2 = w2.y - w0.y;
            let det = du1 * dv2 - du2 * dv1;
            if abs(det) > 0.000001 {
                let r = 1.0 / det;
                let sdir = float3 {
                    (dv2 * e1.x - dv1 * e2.x) * r,
                    (dv2 * e1.y - dv1 * e2.y) * r,
                    (dv2 * e1.z - dv1 * e2.z) * r,
                };
                let tdir = float3 {
                    (du1 * e2.x - du2 * e1.x) * r,
                    (du1 * e2.y - du2 * e1.y) * r,
                    (du1 * e2.z - du2 * e1.z) * r,
                };
                tan1[i0] = tan1[i0] + sdir;
                tan1[i1] = tan1[i1] + sdir;
                tan1[i2] = tan1[i2] + sdir;
                tan2[i0] = tan2[i0] + tdir;
                tan2[i1] = tan2[i1] + tdir;
                tan2[i2] = tan2[i2] + tdir;
            }
        }
        i += 3;
    }

    for vi in m.verts.len {
        let n = safe_norm(m.verts[vi].normal, float3 { 0.0, 1.0, 0.0 });
        let t = tan1[vi];
        let proj = t - n * float3 { dot(n, t), dot(n, t), dot(n, t) };
        var tn = safe_norm(proj, float3 { 0.0, 0.0, 0.0 });
        if length(tn) < 0.5 {
            let up = if abs(n.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
            tn = safe_norm(cross(up, n), float3 { 1.0, 0.0, 0.0 });
        }
        let w: f32 = if dot(cross(n, tn), tan2[vi]) < 0.0 { -1.0 } else { 1.0 };
        m.verts[vi].tangent = float4 { tn.x, tn.y, tn.z, w };
    }
    compute_bounds(m);
}

fn push_quad(m: MeshData&, a: u32, b: u32, c: u32, d: u32) {
    m.indices.append([a, b, c, a, c, d]);
}

// Append src mesh into dst with translation + non-uniform scale + optional RGB/AO tint.
fn append_transformed(dst: MeshData&, src: const MeshData&, offset: float3,
                      scale: float3 = float3 { 1.0, 1.0, 1.0 },
                      tint: u8[4] = [255, 255, 255, 255]) {
    let base = dst.verts.len as u32;
    let inv_s = float3 {
        if abs(scale.x) > 0.0001 { 1.0 / scale.x } else { 1.0 },
        if abs(scale.y) > 0.0001 { 1.0 / scale.y } else { 1.0 },
        if abs(scale.z) > 0.0001 { 1.0 / scale.z } else { 1.0 },
    };
    for v in src.verts {
        let np = float3 { v.pos.x * scale.x + offset.x, v.pos.y * scale.y + offset.y, v.pos.z * scale.z + offset.z };
        let nn = safe_norm(float3 { v.normal.x * inv_s.x, v.normal.y * inv_s.y, v.normal.z * inv_s.z }, v.normal);
        let nt = safe_norm(float3 { v.tangent.x * scale.x, v.tangent.y * scale.y, v.tangent.z * scale.z },
                           float3 { v.tangent.x, v.tangent.y, v.tangent.z });
        let col: u8[4] = [
            ((v.color[0] as i64 * tint[0]) / 255) as u8,
            ((v.color[1] as i64 * tint[1]) / 255) as u8,
            ((v.color[2] as i64 * tint[2]) / 255) as u8,
            ((v.color[3] as i64 * tint[3]) / 255) as u8,
        ];
        dst.verts.push(MeshVertex {
            pos: np, normal: nn, tangent: float4 { nt.x, nt.y, nt.z, v.tangent.w },
            uv: v.uv, color: col,
        });
    }
    for idx in src.indices {
        dst.indices.push(base + idx);
    }
    compute_bounds(dst);
}

// Chamfered / beveled hard-surface box: rounds all 12 edges & 8 corners cleanly so specular
// highlights kiss architectural & prop silhouettes like Blender Bevel / UE5 Nanite assets!
fn build_bevel_box(out: MeshData&, half: float3, bevel: f32 = 0.06, segs: i64 = 2) {
    clear(out);
    let hx = max(half.x, 0.01);
    let hy = max(half.y, 0.01);
    let hz = max(half.z, 0.01);
    let max_b = min(hx, min(hy, hz)) * 0.42;
    let r = clamp(bevel, 0.004, max_b);
    let ix = max(0.0, hx - r);
    let iy = max(0.0, hy - r);
    let iz = max(0.0, hz - r);
    let sub = clamp(segs, 1, 4);
    let n = sub * 2 + 1; // Grid points per axis on each cube-sphere face

    // Project a subdivided unit cube onto a rounded-box SDF (smooth analytical normals + clean UVs!)
    for face in 6 {
        let base = out.verts.len as u32;
        for j in n + 1 {
            let v = (j as f32 / n) * 2.0 - 1.0;
            for i in n + 1 {
                let u = (i as f32 / n) * 2.0 - 1.0;
                // Concentrate grid steps near the beveled edges while keeping flat centers clean!
                let au: f32 = abs(u);
                let av: f32 = abs(v);
                let exp_p: f32 = 0.72;
                let su = if u < 0.0 { -pow(au, exp_p) } else { pow(au, exp_p) };
                let sv = if v < 0.0 { -pow(av, exp_p) } else { pow(av, exp_p) };
                var c = float3 { 0.0, 0.0, 0.0 };
                if face == 0 { c = float3 {  1.0,  sv, -su }; }
                else if face == 1 { c = float3 { -1.0,  sv,  su }; }
                else if face == 2 { c = float3 {  su,  1.0, -sv }; }
                else if face == 3 { c = float3 {  su, -1.0,  sv }; }
                else if face == 4 { c = float3 {  su,  sv,  1.0 }; }
                else { c = float3 { -su,  sv, -1.0 }; }

                let raw = float3 { c.x * hx, c.y * hy, c.z * hz };
                let clamped = float3 {
                    clamp(raw.x, -ix, ix),
                    clamp(raw.y, -iy, iy),
                    clamp(raw.z, -iz, iz),
                };
                let delta = raw - clamped;
                let nrm = safe_norm(delta, safe_norm(c, float3 { 0.0, 1.0, 0.0 }));
                let pos = clamped + nrm * float3 { r, r, r };
                // Subtle AO darkening slightly on underside & tight corners
                let ao = clamp(0.88 + 0.12 * (nrm.y * 0.5 + 0.5), 0.78, 1.0);
                let u_coord = (i as f32 / n) * (if face < 2 { hz * 2.0 } else { hx * 2.0 });
                let v_coord = (j as f32 / n) * (if face == 2 || face == 3 { hz * 2.0 } else { hy * 2.0 });
                out.verts.push(MeshVertex {
                    pos: pos,
                    normal: nrm,
                    uv: float2 { u_coord, v_coord },
                    color: [255, 255, 255, ao_u8(ao)],
                    ..
                });
            }
        }
        let stride = (n + 1) as u32;
        for j in n {
            for i in n {
                let a = base + (j as u32) * stride + (i as u32);
                let b = a + 1;
                let c = a + stride + 1;
                let d = a + stride;
                push_quad(out, a, b, c, d);
            }
        }
    }
    compute_tangents(out);
}

// Smooth UV ellipsoid/sphere with outward normals and clean equirectangular UVs.
fn build_uv_sphere(out: MeshData&, radii: float3, rings: i64 = 16, slices: i64 = 24) {
    clear(out);
    let r_n = clamp(rings, 6, 48);
    let s_n = clamp(slices, 8, 64);
    for r in r_n + 1 {
        let v = r as f32 / r_n;
        let phi = v * PI;
        let sp = sin(phi);
        let cp = cos(phi);
        for s in s_n + 1 {
            let u = s as f32 / s_n;
            let th = u * TAU;
            let ct = cos(th);
            let st = sin(th);
            let dir = float3 { sp * ct, cp, sp * st };
            let pos = float3 { dir.x * radii.x, dir.y * radii.y, dir.z * radii.z };
            let nrm = safe_norm(float3 {
                dir.x / max(radii.x, 0.001),
                dir.y / max(radii.y, 0.001),
                dir.z / max(radii.z, 0.001),
            }, float3 { 0.0, 1.0, 0.0 });
            let ao = clamp(0.84 + 0.16 * (nrm.y * 0.5 + 0.5), 0.72, 1.0);
            out.verts.push(MeshVertex {
                pos: pos, normal: nrm, uv: float2 { u, v },
                color: [255, 255, 255, ao_u8(ao)], ..
            });
        }
    }
    let stride = (s_n + 1) as u32;
    for r in r_n {
        for s in s_n {
            let a = (r as u32) * stride + (s as u32);
            let b = a + stride;
            let c = b + 1;
            let d = a + 1;
            push_quad(out, a, d, c, b);
        }
    }
    compute_tangents(out);
}

// General lathe (surface of revolution around Y axis): lets LLMs craft smooth barrels, columns,
// lampposts, chimneys, domes, wheels, pottery, trees, and stylized characters!
fn build_lathe(out: MeshData&, prof_r: const f32[:], prof_y: const f32[:], segs: i64 = 24) {
    clear(out);
    let m = min(prof_r.len, prof_y.len);
    if m < 2 { return; }
    let s_n = clamp(segs, 8, 64);

    // Compute profile smooth normals in (r, y) plane
    var nr: f32[>..] = [];
    var ny: f32[>..] = [];
    nr.resize(m, 1.0);
    ny.resize(m, 0.0);
    for k in m {
        let k0 = max(0, k - 1);
        let k1 = min(m - 1, k + 1);
        let dr = prof_r[k1] - prof_r[k0];
        let dy = prof_y[k1] - prof_y[k0];
        let l = sqrt(dr * dr + dy * dy);
        if l > 0.00001 {
            // Outward normal for bottom-to-top profile: (+dy, -dr)
            nr[k] = dy / l;
            ny[k] = -dr / l;
        }
    }

    var arc: f32[>..] = [];
    arc.resize(m, 0.0);
    for k in 1..m {
        let dr = prof_r[k] - prof_r[k - 1];
        let dy = prof_y[k] - prof_y[k - 1];
        arc[k] = arc[k - 1] + sqrt(dr * dr + dy * dy);
    }
    let total_arc = max(arc[m - 1], 0.001);

    for k in m {
        let r = max(0.0, prof_r[k]);
        let y = prof_y[k];
        let v = arc[k] / total_arc;
        for s in s_n + 1 {
            let u = s as f32 / s_n;
            let th = u * TAU;
            let ct = cos(th);
            let st = sin(th);
            let pos = float3 { ct * r, y, st * r };
            let nrm = safe_norm(float3 { ct * nr[k], ny[k], st * nr[k] }, float3 { 0.0, 1.0, 0.0 });
            let ao = clamp(0.86 + 0.14 * (nrm.y * 0.5 + 0.5), 0.72, 1.0);
            out.verts.push(MeshVertex {
                pos: pos, normal: nrm, uv: float2 { u, v },
                color: [255, 255, 255, ao_u8(ao)], ..
            });
        }
    }
    let stride = (s_n + 1) as u32;
    for k in m - 1 {
        for s in s_n {
            let a = (k as u32) * stride + (s as u32);
            let b = a + 1;
            let c = a + stride + 1;
            let d = a + stride;
            push_quad(out, a, d, c, b);
        }
    }
    compute_tangents(out);
}

// Smooth beveled cylinder / frustum (barrels, wheels, columns, pipes — zero sharp faceted rims!).
fn build_cylinder(out: MeshData&, r_bot: f32, r_top: f32, half_h: f32, segs: i64 = 24, bevel: f32 = 0.04) {
    let rb = max(0.005, r_bot);
    let rt = max(0.005, r_top);
    let hh = max(0.01, half_h);
    let bv = clamp(bevel, 0.002, min(hh * 0.35, min(rb, rt) * 0.35));
    let pr: f32[8] = [0.0, rb - bv, rb - bv * 0.25, rb, rt, rt - bv * 0.25, rt - bv, 0.0];
    let py: f32[8] = [-hh, -hh, -hh + bv * 0.25, -hh + bv, hh - bv, hh - bv * 0.25, hh, hh];
    build_lathe(out, pr[..], py[..], segs);
}

// Smooth capsule along Y axis (total height = 2*(half_h + radius)).
fn build_capsule(out: MeshData&, radius: f32, half_h: f32, segs: i64 = 20) {
    let r = max(0.01, radius);
    let hh = max(0.0, half_h);
    var pr: f32[>..] = [];
    var py: f32[>..] = [];
    let cap_n: i64 = 6;
    for i in cap_n + 1 {
        let a = -PI * 0.5 + (i as f32 / cap_n) * (PI * 0.5);
        pr.push(cos(a) * r);
        py.push(-hh + sin(a) * r);
    }
    for i in cap_n + 1 {
        let a = (i as f32 / cap_n) * (PI * 0.5);
        pr.push(cos(a) * r);
        py.push(hh + sin(a) * r);
    }
    build_lathe(out, pr, py, segs);
}

// Smooth torus in XZ plane (tires, rims, rings, arch molding).
fn build_torus(out: MeshData&, major_r: f32, minor_r: f32, segs_u: i64 = 28, segs_v: i64 = 16) {
    clear(out);
    let su = clamp(segs_u, 8, 64);
    let sv = clamp(segs_v, 6, 32);
    for iu in su + 1 {
        let u = iu as f32 / su;
        let th = u * TAU;
        let ct = cos(th);
        let st = sin(th);
        for iv in sv + 1 {
            let v = iv as f32 / sv;
            let ph = v * TAU;
            let cp = cos(ph);
            let sp = sin(ph);
            let rad = major_r + minor_r * cp;
            let pos = float3 { rad * ct, minor_r * sp, rad * st };
            let nrm = safe_norm(float3 { cp * ct, sp, cp * st }, float3 { 0.0, 1.0, 0.0 });
            let ao = clamp(0.84 + 0.16 * (cp * 0.5 + 0.5), 0.68, 1.0);
            out.verts.push(MeshVertex {
                pos: pos, normal: nrm, uv: float2 { u * 4.0, v * 2.0 },
                color: [255, 255, 255, ao_u8(ao)], ..
            });
        }
    }
    let stride = (sv + 1) as u32;
    for iu in su {
        for iv in sv {
            let a = (iu as u32) * stride + (iv as u32);
            let b = a + stride;
            let c = b + 1;
            let d = a + 1;
            push_quad(out, a, d, c, b);
        }
    }
    compute_tangents(out);
}

// Architectural stone/concrete arch (bridges, viaducts, town arcades, recessed portals).
fn build_arch(out: MeshData&, span_w: f32, height: f32, depth: f32, thickness: f32, segs: i64 = 16) {
    clear(out);
    let sn = clamp(segs, 6, 32);
    let inner_r = max(0.25, span_w * 0.5);
    let outer_r = inner_r + max(0.15, thickness);
    let leg_h = max(0.1, height - inner_r);
    let hz = max(0.1, depth * 0.5);

    // Build curved arch ring along angles 0..PI in XY plane
    for k in sn {
        let a0 = (k as f32 / sn) * PI;
        let a1 = ((k + 1) as f32 / sn) * PI;
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);

        let p_in0 = float2 { c0 * inner_r, leg_h + s0 * inner_r };
        let p_in1 = float2 { c1 * inner_r, leg_h + s1 * inner_r };
        let p_out0 = float2 { c0 * outer_r, leg_h + s0 * outer_r };
        let p_out1 = float2 { c1 * outer_r, leg_h + s1 * outer_r };

        let b = out.verts.len as u32;
        // Front face (+Z)
        out.verts.push(MeshVertex { pos: float3 { p_in0.x, p_in0.y, hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { a0, 0.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out0.x, p_out0.y, hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { a0, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out1.x, p_out1.y, hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { a1, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_in1.x, p_in1.y, hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { a1, 0.0 }, .. });
        push_quad(out, b, b + 1, b + 2, b + 3);

        // Back face (-Z)
        let bb = out.verts.len as u32;
        out.verts.push(MeshVertex { pos: float3 { p_in1.x, p_in1.y, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { a1, 0.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out1.x, p_out1.y, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { a1, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out0.x, p_out0.y, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { a0, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_in0.x, p_in0.y, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { a0, 0.0 }, .. });
        push_quad(out, bb, bb + 1, bb + 2, bb + 3);

        // Outer extrados
        let bo = out.verts.len as u32;
        let no0 = float3 { c0, s0, 0.0 };
        let no1 = float3 { c1, s1, 0.0 };
        out.verts.push(MeshVertex { pos: float3 { p_out0.x, p_out0.y,  hz }, normal: no0, uv: float2 { a0, 0.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out0.x, p_out0.y, -hz }, normal: no0, uv: float2 { a0, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out1.x, p_out1.y, -hz }, normal: no1, uv: float2 { a1, 1.0 }, .. });
        out.verts.push(MeshVertex { pos: float3 { p_out1.x, p_out1.y,  hz }, normal: no1, uv: float2 { a1, 0.0 }, .. });
        push_quad(out, bo, bo + 1, bo + 2, bo + 3);

        // Inner intrados (darker recessed AO!)
        let bi = out.verts.len as u32;
        let ni0 = float3 { -c0, -s0, 0.0 };
        let ni1 = float3 { -c1, -s1, 0.0 };
        out.verts.push(MeshVertex { pos: float3 { p_in0.x, p_in0.y, -hz }, normal: ni0, uv: float2 { a0, 0.0 }, color: [255, 255, 255, 195], .. });
        out.verts.push(MeshVertex { pos: float3 { p_in0.x, p_in0.y,  hz }, normal: ni0, uv: float2 { a0, 1.0 }, color: [255, 255, 255, 195], .. });
        out.verts.push(MeshVertex { pos: float3 { p_in1.x, p_in1.y,  hz }, normal: ni1, uv: float2 { a1, 1.0 }, color: [255, 255, 255, 195], .. });
        out.verts.push(MeshVertex { pos: float3 { p_in1.x, p_in1.y, -hz }, normal: ni1, uv: float2 { a1, 0.0 }, color: [255, 255, 255, 195], .. });
        push_quad(out, bi, bi + 1, bi + 2, bi + 3);
    }

    // Add two beveled support piers below the springline
    var leg = MeshData { .. };
    build_bevel_box(leg, float3 { thickness * 0.5, leg_h * 0.5, hz }, min(thickness * 0.14, 0.06), 1);
    append_transformed(out, leg, float3 { -(inner_r + thickness * 0.5), leg_h * 0.5, 0.0 });
    append_transformed(out, leg, float3 {   inner_r + thickness * 0.5,  leg_h * 0.5, 0.0 });
    compute_tangents(out);
}

// Gabled pitched roof with realistic overhanging eaves & ridge beam (for architectural towns!).
fn build_pitched_roof(out: MeshData&, half_w: f32, height: f32, half_d: f32, overhang: f32 = 0.28) {
    clear(out);
    let hw = max(0.2, half_w) + overhang;
    let hd = max(0.2, half_d) + overhang;
    let h = max(0.2, height);
    let t: f32 = 0.14; // Roof slab thickness

    let sl = sqrt(hw * hw + h * h);
    let n_l = float3 { -h / sl, hw / sl, 0.0 };
    let n_r = float3 {  h / sl, hw / sl, 0.0 };

    // Left roof slope (top + underside + eaves edges)
    let b0 = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 { -hw, 0.0,  hd }, normal: n_l, uv: float2 { 0.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 { 0.0,   h,  hd }, normal: n_l, uv: float2 { 0.0, sl }, .. });
    out.verts.push(MeshVertex { pos: float3 { 0.0,   h, -hd }, normal: n_l, uv: float2 { hd * 2.0, sl }, .. });
    out.verts.push(MeshVertex { pos: float3 { -hw, 0.0, -hd }, normal: n_l, uv: float2 { hd * 2.0, 0.0 }, .. });
    push_quad(out, b0, b0 + 1, b0 + 2, b0 + 3);

    // Right roof slope
    let b1 = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 { 0.0,   h,  hd }, normal: n_r, uv: float2 { 0.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 {  hw, 0.0,  hd }, normal: n_r, uv: float2 { 0.0, sl }, .. });
    out.verts.push(MeshVertex { pos: float3 {  hw, 0.0, -hd }, normal: n_r, uv: float2 { hd * 2.0, sl }, .. });
    out.verts.push(MeshVertex { pos: float3 { 0.0,   h, -hd }, normal: n_r, uv: float2 { hd * 2.0, 0.0 }, .. });
    push_quad(out, b1, b1 + 1, b1 + 2, b1 + 3);

    // Dark recessed eaves underside + front/back gable triangles
    let b2 = out.verts.len as u32;
    let nd = float3 { 0.0, -1.0, 0.0 };
    out.verts.push(MeshVertex { pos: float3 { -hw, -t, -hd }, normal: nd, uv: float2 { 0.0, 0.0 }, color: [255, 255, 255, 160], .. });
    out.verts.push(MeshVertex { pos: float3 {  hw, -t, -hd }, normal: nd, uv: float2 { 1.0, 0.0 }, color: [255, 255, 255, 160], .. });
    out.verts.push(MeshVertex { pos: float3 {  hw, -t,  hd }, normal: nd, uv: float2 { 1.0, 1.0 }, color: [255, 255, 255, 160], .. });
    out.verts.push(MeshVertex { pos: float3 { -hw, -t,  hd }, normal: nd, uv: float2 { 0.0, 1.0 }, color: [255, 255, 255, 160], .. });
    push_quad(out, b2, b2 + 1, b2 + 2, b2 + 3);

    // Front gable (+Z) & Back gable (-Z)
    let bf = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 { -hw, -t, hd }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 {  hw, -t, hd }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { hw * 2.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 { 0.0,  h, hd }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { hw, h }, .. });
    out.indices.append([bf, bf + 1, bf + 2]);

    let bb = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 {  hw, -t, -hd }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 { -hw, -t, -hd }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { hw * 2.0, 0.0 }, .. });
    out.verts.push(MeshVertex { pos: float3 { 0.0,  h, -hd }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { hw, h }, .. });
    out.indices.append([bb, bb + 1, bb + 2]);

    // Ridge cap beam along top peak (sleek flush terracotta ridge)
    var ridge = MeshData { .. };
    build_bevel_box(ridge, float3 { 0.11, 0.075, hd - 0.02 }, 0.035, 2);
    append_transformed(out, ridge, float3 { 0.0, h + 0.01, 0.0 });
    compute_tangents(out);
}

// Helper: append one tapered curved branch tube between p0 -> p1 with outward normals and UVs.
fn push_branch_tube(out: MeshData&, p0: float3, p1: float3, r0: f32, r1: f32, segs: i64, ao_bot: f32, ao_top: f32) {
    let dir = safe_norm(p1 - p0, float3 { 0.0, 1.0, 0.0 });
    let ref_v = if abs(dir.y) < 0.92 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
    let t_u = safe_norm(cross(ref_v, dir), float3 { 1.0, 0.0, 0.0 });
    let t_v = cross(dir, t_u);
    let len = length(p1 - p0);
    let base = out.verts.len as u32;
    for ring in 2 {
        let p = if ring == 0 { p0 } else { p1 };
        let r = if ring == 0 { r0 } else { r1 };
        let ao = if ring == 0 { ao_bot } else { ao_top };
        let v_uv = if ring == 0 { 0.0 } else { len };
        for s in segs + 1 {
            let u = s as f32 / segs;
            let th = u * TAU;
            let ct = cos(th);
            let st = sin(th);
            let radial = t_u * float3 { ct, ct, ct } + t_v * float3 { st, st, st };
            let pos = p + radial * float3 { r, r, r };
            out.verts.push(MeshVertex {
                pos: pos, normal: safe_norm(radial, float3 { 0.0, 1.0, 0.0 }),
                uv: float2 { u * 2.0, v_uv },
                color: [255, 255, 255, ao_u8(ao)], ..
            });
        }
    }
    let stride = (segs + 1) as u32;
    for s in segs {
        let a = base + (s as u32);
        let b = a + 1;
        let c = a + stride + 1;
        let d = a + stride;
        push_quad(out, a, b, c, d);
    }
}

// Organic multi-branch tapering tree trunk with root flare + secondary boughs!
// Completely replaces low-poly cylinder sticks with natural organic silhouettes.
fn build_organic_tree_trunk(out: MeshData&, height: f32 = 6.5, base_r: f32 = 0.28, seed_in: u32 = 42) {
    clear(out);
    var seed = hash_u32(seed_in + 137);
    let h = max(1.5, height);
    let r0 = max(0.06, base_r);
    let levels: i64 = 6;
    var pts: float3[7] = [float3 { 0.0, 0.0, 0.0 }; 7];
    var rads: f32[7] = [r0; 7];
    var cx: f32 = 0.0;
    var cz: f32 = 0.0;
    for i in levels + 1 {
        let t = i as f32 / levels;
        if i > 0 {
            cx += (rand01(seed) - 0.5) * 0.28 * t;
            cz += (rand01(seed) - 0.5) * 0.28 * t;
        }
        pts[i] = float3 { cx, t * h, cz };
        let flare = if i == 0 { 1.48 } else { 1.0 };
        rads[i] = max(0.025, r0 * flare * (1.0 - t * 0.84));
    }
    // Continuous smooth 7-ring lofted trunk (zero segment collar overlaps or horizontal seams!)
    let trunk_segs: i64 = 12;
    let trunk_base = out.verts.len as u32;
    for i in levels + 1 {
        let t = i as f32 / levels;
        let p = pts[i];
        let r = rads[i];
        let ao = 0.65 + t * 0.30;
        let v_uv = t * h;
        let prev_i = if i > 0 { i - 1 } else { 0 };
        let next_i = if i < levels { i + 1 } else { levels };
        let dir = safe_norm(pts[next_i] - pts[prev_i], float3 { 0.0, 1.0, 0.0 });
        let t_u = safe_norm(cross(float3 { 0.0, 0.0, 1.0 }, dir), float3 { 1.0, 0.0, 0.0 });
        let t_v = cross(dir, t_u);
        for s in trunk_segs + 1 {
            let u = s as f32 / trunk_segs;
            let th = u * TAU;
            let ct = cos(th);
            let st = sin(th);
            let radial = t_u * float3 { ct, ct, ct } + t_v * float3 { st, st, st };
            out.verts.push(MeshVertex {
                pos: p + radial * float3 { r, r, r },
                normal: safe_norm(radial, float3 { 1.0, 0.0, 0.0 }),
                uv: float2 { u * 2.0, v_uv },
                color: [255, 255, 255, ao_u8(ao)], ..
            });
        }
    }
    let t_stride = (trunk_segs + 1) as u32;
    for i in levels {
        for s in trunk_segs {
            let a = trunk_base + (i as u32) * t_stride + (s as u32);
            let b = a + 1;
            let c = a + t_stride + 1;
            let d = a + t_stride;
            push_quad(out, a, b, c, d);
        }
    }
    // 5 root buttresses flaring smoothly into the soil
    for k in 5 {
        let ang = (k / 5.0) * TAU + (rand01(seed) - 0.5) * 0.4;
        let dir = float3 { cos(ang), 0.0, sin(ang) };
        let p_top = float3 { dir.x * r0 * 0.5, h * 0.09, dir.z * r0 * 0.5 };
        let p_bot = float3 { dir.x * r0 * 2.1, -0.08, dir.z * r0 * 2.1 };
        push_branch_tube(out, p_top, p_bot, r0 * 0.48, r0 * 0.14, 6, 0.72, 0.55);
    }
    // 6 dead lower spruce stub limbs protruding cleanly below the main canopy (authentic old-growth Douglas fir!)
    for dl in 6 {
        let dt = 0.22 + (dl as f32 / 6.0) * 0.26;
        let seg_f = dt * levels;
        let si = clamp(floor(seg_f) as i64, 0, levels - 1);
        let frac = seg_f - si;
        let orig = pts[si] + (pts[si + 1] - pts[si]) * float3 { frac, frac, frac };
        let ang = dl * 2.39996 + 1.15 + (rand01(seed) - 0.5) * 0.35;
        let blen = h * (0.07 + rand01(seed) * 0.05);
        let tip = orig + float3 { cos(ang) * blen, -0.22 * blen, sin(ang) * blen };
        let br = rads[si] * 0.24;
        push_branch_tube(out, orig, tip, br, br * 0.28, 5, 0.55, 0.65);
    }
    // 7 natural upward Y-fork boughs nestled inside the upper canopy (zero horizontal spikes!)
    for b in 7 {
        let bt = 0.50 + (b as f32 / 7.0) * 0.36;
        let seg_f = bt * levels;
        let si = clamp(floor(seg_f) as i64, 0, levels - 1);
        let frac = seg_f - si;
        let orig = pts[si] + (pts[si + 1] - pts[si]) * float3 { frac, frac, frac };
        let ang = b * 2.39996 + rand01(seed) * 0.35; // Golden angle phyllotaxis!
        let blen = h * (0.20 - (bt - 0.50) * 0.16) * (0.85 + rand01(seed) * 0.25);
        let rise = 0.55 + bt * 0.45;
        let tip = orig + float3 { cos(ang) * blen, rise * blen, sin(ang) * blen };
        let br = rads[si] * 0.52;
        push_branch_tube(out, orig, tip, br, br * 0.28, 6, 0.72, 0.88);
    }
    compute_tangents(out);
}

// Organic volumetric foliage canopy (conifer boughs OR deciduous leaf clusters) with outward
// spherical canopy normals & deep interior crown AO! Zero stacked-cone programmer-art silhouettes!
fn build_organic_foliage(out: MeshData&, radius: f32 = 2.4, height: f32 = 5.2, conifer: bool = true, seed_in: u32 = 101) {
    clear(out);
    var seed = hash_u32(seed_in + 7919);
    let r_base = max(0.5, radius);
    let h_tot = max(1.0, height);
    let cluster_n: i64 = if conifer { 44 } else { 32 };
    let crown_center = float3 { 0.0, h_tot * 0.50, 0.0 };

    // Build an irregular low-poly sculpted bough/leaf cluster and scatter along golden-angle phyllotaxis
    for ci in cluster_n {
        let t = ci as f32 / max(1, cluster_n - 1);
        let ang = ci * 2.39996 + (rand01(seed) - 0.5) * 0.35;
        var y: f32 = 0.0;
        var dist: f32 = 0.0;
        var cl_rx: f32 = 0.0;
        var cl_ry: f32 = 0.0;
        var cl_rz: f32 = 0.0;
        if conifer {
            // Layered irregular spruce/fir bough sprays tapering cleanly with natural gaps
            y = h_tot * (0.08 + t * 0.90);
            let base_env: f32 = max(0.01, 1.0 - t * 0.90);
            let env_exp: f32 = 0.85;
            let env = pow(base_env, env_exp);
            dist = r_base * env * (0.36 + rand01(seed) * 0.48);
            cl_rx = r_base * (0.26 + env * 0.30) * (0.82 + rand01(seed) * 0.34);
            cl_ry = cl_rx * (0.34 + rand01(seed) * 0.16);
            cl_rz = cl_rx * (0.78 + rand01(seed) * 0.34);
        } else {
            // Deciduous painterly cloud-like leaf clumps cradling the upper branches!
            let phi = acos(clamp(1.0 - 2.0 * (0.08 + t * 0.82), -1.0, 1.0));
            let sp = sin(phi);
            let cp = cos(phi);
            let shell = r_base * (0.32 + rand01(seed) * 0.54);
            dist = sp * shell;
            y = h_tot * 0.50 + cp * h_tot * 0.36;
            let sz = r_base * (0.34 + rand01(seed) * 0.22);
            cl_rx = sz;
            cl_ry = sz * (0.70 + rand01(seed) * 0.25);
            cl_rz = sz * (0.86 + rand01(seed) * 0.24);
        }
        let center = float3 { cos(ang) * dist, y, sin(ang) * dist };
        // Build a faceted organic cluster (5x7 perturbed icosahedron-like lobe) with outward canopy normals!
        let rings: i64 = 4;
        let slices: i64 = 7;
        let base = out.verts.len as u32;
        let hue_var = 0.84 + rand01(seed) * 0.32;
        let r_col = ao_u8(clamp(hue_var * 0.96, 0.65, 1.0));
        let g_col = ao_u8(clamp(hue_var * 1.04, 0.70, 1.0));
        let b_col = ao_u8(clamp(hue_var * 0.88, 0.60, 1.0));
        for ir in rings + 1 {
            let vr = ir as f32 / rings;
            let ph = vr * PI;
            let sp = sin(ph);
            let cp = cos(ph);
            for is in slices + 1 {
                let us = is as f32 / slices;
                let th = us * TAU;
                let dir = float3 { sp * cos(th), cp, sp * sin(th) };
                // Organic serrated needle/leaf silhouette ruffle
                let ruffle = 1.0 + 0.22 * sin(th * 3.0 + ci * 1.7) * sp + 0.14 * cos(ph * 4.0 - ci * 0.9);
                let droop_y = if conifer { -0.18 * (dir.x * dir.x + dir.z * dir.z) * cl_rx } else { 0.0 };
                let p = center + float3 {
                    dir.x * cl_rx * ruffle,
                    dir.y * cl_ry * ruffle + droop_y,
                    dir.z * cl_rz * ruffle,
                };
                // Blend local cluster normal with whole-canopy spherical normal -> soft AAA foliage shading!
                let canopy_n = safe_norm(p - crown_center, float3 { 0.0, 1.0, 0.0 });
                let nrm = safe_norm(dir * float3 { 0.45, 0.45, 0.45 } + canopy_n * float3 { 0.55, 0.55, 0.55 },
                                    float3 { 0.0, 1.0, 0.0 });
                // Deep rich interior canopy AO (outer sunlit tips = 1.0, inner trunk core = 0.26!)
                let d_core = length(p - crown_center) / max(r_base * 1.25, 0.5);
                let h_ao = clamp((p.y / h_tot) * 0.42 + 0.58, 0.38, 1.0);
                let ao = clamp((0.26 + 0.74 * clamp(d_core, 0.0, 1.0)) * h_ao, 0.24, 1.0);
                out.verts.push(MeshVertex {
                    pos: p, normal: nrm, uv: float2 { us * 2.0, vr * 2.0 },
                    color: [r_col, g_col, b_col, ao_u8(ao)], ..
                });
            }
        }
        let stride = (slices + 1) as u32;
        for ir in rings {
            for is in slices {
                let a = base + (ir as u32) * stride + (is as u32);
                let b = a + stride;
                let c = b + 1;
                let d = a + 1;
                push_quad(out, a, d, c, b);
            }
        }
    }
    compute_tangents(out);
}

// Chiseled weathered volcanic basalt/granite boulder:
// High-res 28x36 mesh with smooth-min polynomial bevelled cleavage planes + smooth vertex normals (ZERO low-poly facets & ZERO clay blobs!).
fn build_sculpted_rock(out: MeshData&, radii: float3, seed_in: u32 = 17) {
    clear(out);
    let seed = (hash_u32(seed_in + 313) & 65535) as f32 * 0.001;
    let pnx: f32[14] = [ 0.78, -0.74,  0.22, -0.34,  0.64, -0.58,  0.14,  0.86, -0.82,  0.18, -0.24,  0.48, -0.44,  0.04];
    let pny: f32[14] = [ 0.44,  0.48,  0.88,  0.38, -0.22,  0.66,  0.94, -0.18, -0.24,  0.56,  0.72,  0.12,  0.28,  0.78];
    let pnz: f32[14] = [ 0.44, -0.47, -0.42,  0.86, -0.74,  0.48,  0.31,  0.48,  0.52, -0.81, -0.65, -0.86,  0.85, -0.62];
    let pds: f32[14] = [ 0.88,  0.92,  0.84,  0.94,  0.86,  0.90,  0.82,  0.95,  0.92,  0.88,  0.90,  0.94,  0.89,  0.87];

    var rnx: f32[14] = [0.0; 14];
    var rny: f32[14] = [0.0; 14];
    var rnz: f32[14] = [0.0; 14];
    var rpd: f32[14] = [0.0; 14];
    for k in 14 {
        let ang_k = seed * 3.1 + k * 0.83;
        let ca = cos(ang_k);
        let sa = sin(ang_k);
        let vn = normalize(float3 { pnx[k] * ca - pnz[k] * sa, pny[k], pnx[k] * sa + pnz[k] * ca });
        rnx[k] = vn.x;
        rny[k] = vn.y;
        rnz[k] = vn.z;
        rpd[k] = pds[k] * (0.88 + 0.22 * sin(seed * 4.7 + k * 2.1));
    }

    let rings: i64 = 32;
    let slices: i64 = 42;
    let stride = (slices + 1) as u32;
    let k_smin: f32 = 0.032; // Crisp fractured volcanic basalt cleavage planes (zero blobby clay spheres!)
    for ir in rings + 1 {
        let v = ir as f32 / rings;
        let phi = v * PI;
        let sp = sin(phi);
        let cp = cos(phi);
        for is in slices + 1 {
            let u = is as f32 / slices;
            let th = u * TAU;
            let dir = float3 { sp * cos(th), cp, sp * sin(th) };
            // Polynomial smooth-min planar cleavage gives weathered natural basalt edges without flat-triangle faceting!
            var s: f32 = 1.24 + sin(dir.x * 2.9 + seed) * cos(dir.z * 2.6 - seed * 0.7) * 0.08;
            for k in 14 {
                let dp = dir.x * rnx[k] + dir.y * rny[k] + dir.z * rnz[k];
                if dp > 0.14 {
                    let s_cut = rpd[k] / dp;
                    let h = max(k_smin - abs(s - s_cut), 0.0) / k_smin;
                    s = min(s, s_cut) - h * h * k_smin * 0.25;
                }
            }
            if dir.y < -0.24 {
                let s_bot = 0.68 / (-dir.y);
                let h = max(k_smin - abs(s - s_bot), 0.0) / k_smin;
                s = min(s, s_bot) - h * h * k_smin * 0.25;
            }
            // Multi-frequency weathered basalt surface crags, stepped fractures & bedding strata
            let r1 = abs(sin(dir.x * 5.8 + dir.z * 4.8 + seed * 1.9));
            let r2 = abs(cos(dir.y * 8.6 - dir.x * 4.2 + seed * 3.1));
            let r3 = sin(dir.x * 16.0 + dir.y * 14.0 - dir.z * 15.0 + seed) * 0.024;
            let ridge = (1.0 - r1) * 0.072 - (1.0 - r2) * 0.052 + r3;
            s = clamp(s + ridge, 0.42, 1.24);
            let pos = float3 { dir.x * radii.x * s, dir.y * radii.y * s, dir.z * radii.z * s };
            let crevice = clamp(0.48 + 0.52 * min(r1, r2), 0.36, 1.0);
            let ao = clamp((0.28 + clamp(dir.y * 0.5 + 0.5, 0.0, 1.0) * 0.72) * crevice, 0.24, 1.0);
            let cv = ao_u8(clamp(0.60 + 0.40 * ao, 0.46, 1.0));
            out.verts.push(MeshVertex {
                pos: pos, normal: dir, uv: float2 { u * 3.0, v * 2.0 },
                color: [cv, cv, cv, ao_u8(ao)], ..
            });
        }
    }
    for ir in rings {
        for is in slices {
            let a = (ir as u32) * stride + (is as u32);
            let b = a + stride;
            let c = b + 1;
            let d = a + 1;
            push_quad(out, a, d, c, b);
        }
    }
    recompute_normals(out);
    compute_bounds(out);
    compute_tangents(out);
}

// High-Craft WRC Group-B Widebody Rally Car Shell:
// Smooth 21-station lower body tub + sculpted recessed wheel-arch wells + flared box-fenders + HOLLOW open cabin
// with real A/B/C pillars & roof so semi-transparent glass reveals the interior roll cage & bucket seats!
fn build_rally_car_body(out: MeshData&) {
    clear(out);
    // High-resolution Class-A 33-station x 21-ring sculpted widebody WRC rally monocoque!
    // Smooth compound hood crown, blistered box-flare fenders, recessed front intake bevel,
    // sculpted lower rocker character line, and clean rear ducktail haunches.
    let n_st: i64 = 33;
    let zs: f32[33] = [
        -2.16, -2.11, -2.02, -1.90, -1.76, -1.62, -1.48, -1.34, -1.20, -1.04,
        -0.84, -0.60, -0.34, -0.06,  0.22,  0.48,  0.72,  0.90,  1.04,  1.16,
         1.28,  1.40,  1.52,  1.64,  1.76,  1.86,  1.95,  2.02,  2.07,  2.11,
         2.13,  2.14,  2.15,
    ];
    let ybot: f32[33] = [
         0.34,  0.29,  0.25,  0.24,  0.23,  0.23,  0.23,  0.23,  0.22,  0.22,
         0.22,  0.22,  0.22,  0.22,  0.22,  0.22,  0.22,  0.23,  0.23,  0.23,
         0.23,  0.23,  0.24,  0.24,  0.24,  0.25,  0.26,  0.27,  0.29,  0.32,
         0.35,  0.38,  0.42,
    ];
    let ybel: f32[33] = [
         0.76,  0.82,  0.87,  0.90,  0.92,  0.92,  0.92,  0.91,  0.90,  0.89,
         0.89,  0.88,  0.88,  0.87,  0.86,  0.86,  0.85,  0.84,  0.83,  0.81,
         0.79,  0.77,  0.74,  0.71,  0.67,  0.64,  0.60,  0.56,  0.53,  0.50,
         0.48,  0.46,  0.45,
    ];
    let ydeck: f32[33] = [
         0.78,  0.84,  0.90,  0.94,  0.95,  0.95,  0.94,  0.92,  0.89,  0.86,
         0.85,  0.85,  0.85,  0.85,  0.85,  0.84,  0.84,  0.83,  0.83,  0.82,
         0.81,  0.79,  0.77,  0.74,  0.70,  0.66,  0.62,  0.58,  0.55,  0.52,
         0.49,  0.47,  0.46,
    ];
    let wbot: f32[33] = [
         0.74,  0.82,  0.89,  0.93,  0.95,  0.96,  0.96,  0.96,  0.95,  0.94,
         0.93,  0.93,  0.93,  0.93,  0.93,  0.93,  0.94,  0.95,  0.96,  0.96,
         0.96,  0.96,  0.95,  0.93,  0.90,  0.86,  0.82,  0.78,  0.73,  0.67,
         0.60,  0.53,  0.45,
    ];
    let wbel: f32[33] = [
         0.72,  0.80,  0.87,  0.91,  0.93,  0.94,  0.94,  0.93,  0.92,  0.90,
         0.89,  0.88,  0.88,  0.88,  0.88,  0.89,  0.90,  0.91,  0.92,  0.93,
         0.93,  0.92,  0.91,  0.89,  0.86,  0.83,  0.79,  0.75,  0.70,  0.64,
         0.57,  0.50,  0.42,
    ];
    let wtop: f32[33] = [
         0.62,  0.70,  0.76,  0.79,  0.80,  0.80,  0.79,  0.78,  0.77,  0.76,
         0.76,  0.76,  0.76,  0.76,  0.76,  0.76,  0.76,  0.76,  0.76,  0.76,
         0.75,  0.74,  0.72,  0.70,  0.67,  0.64,  0.60,  0.56,  0.51,  0.46,
         0.41,  0.36,  0.30,
    ];

    let ring_pts: i64 = 21;
    for st in n_st {
        let z = zs[st];
        let yb = ybot[st];
        let ym = ybel[st];
        let yd = ydeck[st];
        // Wide, planted Group-B / Rally1 widebody track (+9% wider stance — zero narrow toy proportions!)
        let wb = wbot[st] * 1.09;
        let wm = wbel[st] * 1.09;
        let wt = wtop[st] * 1.09;
        let v_uv = (z + 2.16) / 4.34;

        let df = (z - 1.28) / 0.44;
        let dr = (z + 1.34) / 0.44;
        let wf_well = max(0.0, 1.0 - df * df);
        let wr_well = max(0.0, 1.0 - dr * dr);
        let well = max(wf_well, wr_well);
        // Smooth Class-A widebody blistered WRC wheel-arch flare + clean front fender crown!
        let arch_lip = (exp(-(df * df * 0.56)) + exp(-(dr * dr * 0.62))) * 0.110;
        let well_in = well * 0.140;
        let y_span = max(0.05, ym - yb);
        let y1 = yb + y_span * (0.14 + well * 0.24);
        let y2 = yb + y_span * (0.34 + well * 0.34);
        let y3 = yb + y_span * (0.62 + well * 0.18);
        let y4 = yb + y_span * (0.86 + well * 0.04);
        // Sculpted hood power-dome crown across front bonnet (z in [0.95..1.98])!
        let hood_t = clamp((z - 0.90) / 1.05, 0.0, 1.0) * clamp((2.06 - z) / 0.32, 0.0, 1.0);
        let hood_dome = hood_t * 0.032;

        let in_cab = z > -1.06 && z < 0.80;
        let cab_dip: f32 = if in_cab { 0.39 } else { 0.0 };

        let x_sh = wt + 0.052 + arch_lip * 0.35;
        let x_up = wm + arch_lip * 0.92;
        let x_md = wb + arch_lip * 1.04;
        let x_lo = wb - well_in + arch_lip * 0.42;
        let x_rk = wb * 0.84 - well_in * 0.45;
        let x_hd = wt * 0.68;
        let x_dm = wt * 0.34;

        let px: f32[21] = [
             0.0,    wb * 0.56,  x_rk,   x_lo,   x_md,   x_up,   x_sh,   x_hd,   x_dm,   0.0,
            -x_dm,  -x_hd,      -x_sh,  -x_up,  -x_md,  -x_lo,  -x_rk,  -wb * 0.56, 0.0, 0.0, 0.0,
        ];
        // Build clean symmetric 21-point cross-section (index 0 & 20 close at bottom centerline)
        let rpx: f32[21] = [
             0.0,        wb * 0.52,  x_rk,  x_lo,  x_md,  x_up,  x_sh,  x_hd,  x_dm,  wt * 0.14,
             0.0,
            -wt * 0.14, -x_dm,      -x_hd, -x_sh, -x_up, -x_md, -x_lo, -x_rk, -wb * 0.52, 0.0,
        ];
        let rpy: f32[21] = [
            yb,  yb,  y1,  y2,  y3,  y4,  ym,
            yd - cab_dip * 0.18 + hood_dome * 0.30,
            yd + 0.016 - cab_dip + hood_dome * 0.85,
            yd + 0.025 - cab_dip + hood_dome,
            yd + 0.028 - cab_dip + hood_dome,
            yd + 0.025 - cab_dip + hood_dome,
            yd + 0.016 - cab_dip + hood_dome * 0.85,
            yd - cab_dip * 0.18 + hood_dome * 0.30,
            ym,  y4,  y3,  y2,  y1,  yb,  yb,
        ];
        let _unused = px[0];

        for k in ring_pts {
            let u_uv = k as f32 / (ring_pts - 1);
            let is_under = k <= 1 || k >= 19;
            let is_well  = (k == 2 || k == 3 || k == 17 || k == 18) && well > 0.18;
            let is_cab_in = in_cab && k >= 8 && k <= 12;
            let ao = if is_under || is_well || is_cab_in { 0.26 } else if k == 2 || k == 18 { 0.78 } else { 1.0 };
            let cr: u8 = if is_under || is_well || is_cab_in { 20 } else { 255 };
            let cg: u8 = if is_under || is_well || is_cab_in { 20 } else { 255 };
            let cb: u8 = if is_under || is_well || is_cab_in { 24 } else { 255 };
            out.verts.push(MeshVertex {
                pos: float3 { rpx[k], rpy[k], z },
                normal: float3 { 0.0, 1.0, 0.0 },
                uv: float2 { u_uv * 2.0, v_uv * 2.0 },
                color: [cr, cg, cb, ao_u8(ao)], ..
            });
        }
    }
    let stride = ring_pts as u32;
    for st in n_st - 1 {
        for k in ring_pts - 1 {
            let a = (st as u32) * stride + (k as u32);
            let b = a + 1;
            let c = a + stride + 1;
            let d = a + stride;
            push_quad(out, a, b, c, d);
        }
    }
    recompute_normals(out);
    // Dedicated hard-crease rear & front end-caps (separate ring vertices prevent normal-smoothing pinching on bumper/quarter panels!)
    let r_cap_base = out.verts.len as u32;
    for k in ring_pts {
        let p = out.verts[k].pos;
        out.verts.push(MeshVertex {
            pos: p, normal: float3 { 0.0, 0.0, -1.0 },
            uv: float2 { p.x * 0.5 + 0.5, p.y }, color: out.verts[k].color, ..
        });
    }
    let r_center = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 { 0.0, 0.56, -2.18 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.5, 0.5 }, .. });
    for k in ring_pts - 1 {
        out.indices.append([r_center, r_cap_base + (k + 1) as u32, r_cap_base + k as u32]);
    }
    let f_base = ((n_st - 1) * ring_pts) as u32;
    let f_cap_base = out.verts.len as u32;
    for k in ring_pts {
        let p = out.verts[f_base + k].pos;
        out.verts.push(MeshVertex {
            pos: p, normal: float3 { 0.0, 0.0, 1.0 },
            uv: float2 { p.x * 0.5 + 0.5, p.y }, color: out.verts[f_base + k].color, ..
        });
    }
    let f_center = out.verts.len as u32;
    out.verts.push(MeshVertex { pos: float3 { 0.0, 0.43, 2.160 }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.5, 0.5 }, .. });
    for k in ring_pts - 1 {
        out.indices.append([f_center, f_cap_base + k as u32, f_cap_base + (k + 1) as u32]);
    }

    // --- HOLLOW GREENHOUSE: Low, Wide Squat WRC Aerodynamic Roof Dome + Wide Sealed A/B/C Pillars + Rubber Gaskets! ---
    var roof = MeshData { .. };
    let r_nz: i64 = 9;
    let r_nx: i64 = 9;
    for iz in r_nz {
        let tz = (iz as f32 / (r_nz - 1)) * 2.0 - 1.0; // -1 (rear) .. +1 (front)
        let z_r = -0.20 + tz * 0.88;
        let crown_z = (1.0 - tz * tz) * 0.042;
        let hw_z = 0.705 - abs(tz) * 0.022;
        for ix in r_nx {
            let tx = (ix as f32 / (r_nx - 1)) * 2.0 - 1.0;
            let x_r = tx * hw_z;
            let crown_x = (1.0 - tx * tx) * 0.048;
            let y_top = 1.292 + crown_z + crown_x;
            roof.verts.push(MeshVertex {
                pos: float3 { x_r, y_top, z_r },
                normal: normalize(float3 { tx * 0.18, 1.0, tz * 0.14 }),
                uv: float2 { tx * 0.5 + 0.5, tz * 0.5 + 0.5 },
                color: [255, 255, 255, 255], ..
            });
        }
    }
    let r_str = r_nx as u32;
    for iz in r_nz - 1 {
        for ix in r_nx - 1 {
            let a = (iz as u32) * r_str + (ix as u32);
            let b = a + 1;
            let c = a + r_str + 1;
            let d = a + r_str;
            push_quad(roof, a, d, c, b);
        }
    }
    // Thick molded headliner & perimeter drip-rail lip so ZERO sky can EVER leak between roof and curved glass!
    var roof_in = MeshData { .. };
    build_bevel_box(roof_in, float3 { 0.685, 0.036, 0.86 }, 0.024, 2);
    for vi in roof_in.verts.len { roof_in.verts[vi].color = [22, 22, 26, 230]; }
    append_transformed(roof, roof_in, float3 { 0.0, 1.288, -0.20 });
    append_transformed(out, roof, float3 { 0.0, 0.0, 0.0 });

    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -1.0 } else { 1.0 };
        // Full-bodied sculpted red A-pillars + C-pillars seamlessly meeting low wide roof & cowl!
        push_branch_tube(out, float3 { sx * 0.845, 0.81, 1.18 }, float3 { sx * 0.665, 1.302, 0.64 }, 0.056, 0.046, 10, 0.85, 0.95);
        let b_start = out.verts.len;
        push_branch_tube(out, float3 { sx * 0.915, 0.84, -0.18 }, float3 { sx * 0.685, 1.295, -0.18 }, 0.044, 0.038, 8, 0.65, 0.75);
        for vi in b_start..out.verts.len { out.verts[vi].color = [20, 20, 24, 235]; }
        push_branch_tube(out, float3 { sx * 0.855, 0.87, -1.55 }, float3 { sx * 0.665, 1.302, -1.03 }, 0.086, 0.062, 10, 0.85, 0.95);
        // Heavy black rubber/frit window gaskets sealing every glass edge with generous overlap!
        let t_start = out.verts.len;
        push_branch_tube(out, float3 { sx * 0.675, 1.296, 0.65 }, float3 { sx * 0.675, 1.296, -1.04 }, 0.036, 0.036, 8, 0.55, 0.55);
        push_branch_tube(out, float3 { sx * 0.925, 0.855, 0.96 }, float3 { sx * 0.925, 0.875, -1.32 }, 0.032, 0.032, 8, 0.55, 0.55);
        push_branch_tube(out, float3 { sx * 0.810, 0.835, 1.15 }, float3 { sx * 0.645, 1.296, 0.64 }, 0.036, 0.032, 8, 0.55, 0.55);
        push_branch_tube(out, float3 { sx * 0.820, 0.885, -1.52 }, float3 { sx * 0.645, 1.296, -1.03 }, 0.040, 0.034, 8, 0.55, 0.55);
        for vi in t_start..out.verts.len { out.verts[vi].color = [18, 18, 22, 245]; }
    }
    let g_start = out.verts.len;
    push_branch_tube(out, float3 { -0.68, 1.298, 0.65 }, float3 { 0.68, 1.298, 0.65 }, 0.038, 0.038, 8, 0.55, 0.55);
    push_branch_tube(out, float3 { -0.68, 1.298, -1.04 }, float3 { 0.68, 1.298, -1.04 }, 0.038, 0.038, 8, 0.55, 0.55);
    push_branch_tube(out, float3 { -0.84, 0.835, 1.16 }, float3 { 0.84, 0.835, 1.16 }, 0.038, 0.038, 8, 0.55, 0.55);
    push_branch_tube(out, float3 { -0.84, 0.885, -1.53 }, float3 { 0.84, 0.885, -1.53 }, 0.036, 0.036, 8, 0.55, 0.55);
    // Twin articulated black windshield wiper blades resting cleanly on the lower cowl!
    push_branch_tube(out, float3 { -0.54, 0.88, 1.12 }, float3 { -0.02, 0.94, 1.06 }, 0.013, 0.010, 6, 0.50, 0.50);
    push_branch_tube(out, float3 {  0.06, 0.88, 1.12 }, float3 {  0.58, 0.94, 1.06 }, 0.013, 0.010, 6, 0.50, 0.50);
    // Slanted WRC whip roof antenna!
    push_branch_tube(out, float3 { 0.0, 1.36, -0.72 }, float3 { 0.0, 1.68, -0.96 }, 0.008, 0.003, 5, 0.60, 0.60);
    for vi in g_start..out.verts.len { out.verts[vi].color = [18, 18, 22, 245]; }

    // --- WRC MECHANICAL HARDWARE: Carbon Skirts, Canards, Light Pod Housing, Hood Scoop + Louvers, Door Handles, Mirrors, Sleek Carbon Wing! ---
    var skirt = MeshData { .. };
    build_bevel_box(skirt, float3 { 0.072, 0.070, 0.86 }, 0.022, 2);
    for i in skirt.verts.len { skirt.verts[i].color = [24, 24, 28, 200]; }
    append_transformed(out, skirt, float3 { -1.045, 0.245, -0.03 });
    append_transformed(out, skirt, float3 {  1.045, 0.245, -0.03 });
    // Sculpted carbon front bumper dive-plane canards + deeply recessed carbon rally headlamp fascia buckets!
    var canard = MeshData { .. };
    build_bevel_box(canard, float3 { 0.072, 0.013, 0.14 }, 0.006, 1);
    for i in canard.verts.len { canard.verts[i].color = [22, 22, 26, 220]; }
    append_transformed(out, canard, float3 { -0.91, 0.34, 1.92 });
    append_transformed(out, canard, float3 {  0.91, 0.34, 1.92 });
    // Twin stainless front splitter support turnbuckle rods tying the aero lip cleanly to the lower bumper!
    let rod_s = out.verts.len;
    push_branch_tube(out, float3 { -0.44, 0.24, 2.09 }, float3 { -0.42, 0.36, 2.02 }, 0.006, 0.006, 6, 0.90, 0.95);
    push_branch_tube(out, float3 {  0.44, 0.24, 2.09 }, float3 {  0.42, 0.36, 2.02 }, 0.006, 0.006, 6, 0.90, 0.95);
    for vi in rod_s..out.verts.len { out.verts[vi].color = [180, 185, 194, 250]; }
    var lpod = MeshData { .. };
    build_bevel_box(lpod, float3 { 0.39, 0.082, 0.080 }, 0.026, 2);
    for i in lpod.verts.len { lpod.verts[i].color = [18, 18, 22, 240]; }
    append_transformed(out, lpod, float3 { 0.0, 0.565, 1.98 });
    var hl_house = MeshData { .. };
    build_bevel_box(hl_house, float3 { 0.145, 0.082, 0.070 }, 0.022, 2);
    for i in hl_house.verts.len { hl_house.verts[i].color = [18, 18, 22, 240]; }
    append_transformed(out, hl_house, float3 { -0.70, 0.56, 1.93 });
    append_transformed(out, hl_house, float3 {  0.70, 0.56, 1.93 });

    // Sculpted tapered aerodynamic rally hood intake fairing (blends smoothly into hood crown instead of flat brick!)
    var scoop_s = MeshData { .. };
    let sc_st: i64 = 5;
    let sc_z: f32[5] = [1.14, 1.28, 1.46, 1.62, 1.72];
    let sc_h: f32[5] = [0.006, 0.032, 0.056, 0.064, 0.054];
    let sc_w: f32[5] = [0.22, 0.27, 0.29, 0.27, 0.25];
    let sc_base_y: f32[5] = [0.855, 0.842, 0.818, 0.785, 0.760];
    for i in sc_st {
        let z = sc_z[i];
        let yb = sc_base_y[i];
        let yt = yb + sc_h[i];
        let w = sc_w[i];
        let w_top = w * 0.72;
        let pts_x: f32[5] = [-w, -w_top, 0.0, w_top, w];
        let pts_y: f32[5] = [yb, yt - 0.006, yt + 0.006, yt - 0.006, yb];
        for k in 5 {
            let nx = if k == 0 { -0.85 } else if k == 4 { 0.85 } else if k == 1 { -0.35 } else if k == 3 { 0.35 } else { 0.0 };
            let ny = if k == 0 || k == 4 { 0.52 } else { 0.94 };
            let kf: f32 = k;
            let ifl: f32 = i;
            scoop_s.verts.push(MeshVertex {
                pos: float3 { pts_x[k], pts_y[k], z },
                normal: normalize(float3 { nx, ny, 0.08 }),
                uv: float2 { kf / 4.0, ifl / 4.0 },
                color: [255, 255, 255, 255], ..
            });
        }
    }
    for i in sc_st - 1 {
        for k in 4 {
            let a = (i as u32) * 5 + (k as u32);
            let b = a + 1;
            let c = a + 6;
            let d = a + 5;
            push_quad(scoop_s, a, d, c, b);
        }
    }
    append_transformed(out, scoop_s, float3 { 0.0, 0.0, 0.0 });
    var scoop_in = MeshData { .. };
    build_bevel_box(scoop_in, float3 { 0.22, 0.026, 0.032 }, 0.008, 1);
    for i in scoop_in.verts.len { scoop_in.verts[i].color = [14, 14, 18, 185]; }
    append_transformed(out, scoop_in, float3 { 0.0, 0.788, 1.72 });

    var louver = MeshData { .. };
    build_bevel_box(louver, float3 { 0.145, 0.014, 0.035 }, 0.005, 1);
    for i in louver.verts.len { louver.verts[i].color = [22, 22, 26, 200]; }
    for li in 3 {
        let lz = 1.24 + li * 0.11;
        append_transformed(out, louver, float3 { -0.49, 0.83 - li * 0.015, lz });
        append_transformed(out, louver, float3 {  0.49, 0.83 - li * 0.015, lz });
    }

    var roof_scoop = MeshData { .. };
    build_bevel_box(roof_scoop, float3 { 0.125, 0.030, 0.20 }, 0.014, 2);
    append_transformed(out, roof_scoop, float3 { 0.0, 1.385, 0.22 });

    var handle = MeshData { .. };
    build_bevel_box(handle, float3 { 0.022, 0.020, 0.095 }, 0.008, 1);
    for i in handle.verts.len { handle.verts[i].color = [24, 24, 28, 230]; }
    append_transformed(out, handle, float3 { -0.995, 0.80, -0.34 });
    append_transformed(out, handle, float3 {  0.995, 0.80, -0.34 });

    var mirror_cap = MeshData { .. };
    build_uv_sphere(mirror_cap, float3 { 0.088, 0.044, 0.074 }, 12, 16);
    append_transformed(out, mirror_cap, float3 { -1.07, 0.92, 0.52 });
    append_transformed(out, mirror_cap, float3 {  1.07, 0.92, 0.52 });
    var m_stalk = MeshData { .. };
    build_bevel_box(m_stalk, float3 { 0.13, 0.017, 0.022 }, 0.007, 1);
    for i in m_stalk.verts.len { m_stalk.verts[i].color = [24, 24, 28, 220]; }
    append_transformed(out, m_stalk, float3 { -0.94, 0.89, 0.52 });
    append_transformed(out, m_stalk, float3 {  0.94, 0.89, 0.52 });

    // Razor-sleek low-slung carbon-fiber WRC swan-neck aero rear wing (thin <=18mm airfoil & compact sculpted endplates!)
    var wing_blade = MeshData { .. };
    build_bevel_box(wing_blade, float3 { 0.88, 0.009, 0.165 }, 0.005, 2);
    for i in wing_blade.verts.len { wing_blade.verts[i].color = [26, 26, 30, 242]; }
    append_transformed(out, wing_blade, float3 { 0.0, 1.185, -1.98 });
    var wing_flap = MeshData { .. };
    build_bevel_box(wing_flap, float3 { 0.85, 0.007, 0.065 }, 0.004, 1);
    append_transformed(out, wing_flap, float3 { 0.0, 1.202, -2.09 });
    var strut = MeshData { .. };
    build_bevel_box(strut, float3 { 0.010, 0.140, 0.090 }, 0.004, 1);
    for i in strut.verts.len { strut.verts[i].color = [22, 22, 26, 235]; }
    append_transformed(out, strut, float3 { -0.46, 1.055, -1.95 });
    append_transformed(out, strut, float3 {  0.46, 1.055, -1.95 });
    var wing_end = MeshData { .. };
    build_bevel_box(wing_end, float3 { 0.008, 0.068, 0.185 }, 0.004, 1);
    append_transformed(out, wing_end, float3 { -0.884, 1.170, -1.98 });
    append_transformed(out, wing_end, float3 {  0.884, 1.170, -1.98 });

    var dfin = MeshData { .. };
    build_bevel_box(dfin, float3 { 0.014, 0.075, 0.095 }, 0.005, 1);
    for i in dfin.verts.len { dfin.verts[i].color = [22, 22, 26, 220]; }
    for fi in 4 {
        let fx = -0.36 + fi * 0.24;
        append_transformed(out, dfin, float3 { fx, 0.26, -2.14 });
    }

    compute_tangents(out);
}

// Curved road / path ribbon with natural crown camber and gravel shoulder dropoff.
// points[i] = centerline (x, y, z), width = half road width.
fn build_road_ribbon(out: MeshData&, points: const float3[:], half_width: f32 = 3.2, uv_scale: f32 = 0.25) {
    clear(out);
    if points.len < 2 { return; }
    let cross_n: i64 = 7; // Left shoulder -> left edge -> left lane -> crown -> right lane -> right edge -> right shoulder
    let x_frac: f32[7] = [-1.28, -1.0, -0.55, 0.0, 0.55, 1.0, 1.28];
    let y_camber: f32[7] = [-0.14, -0.02, 0.04, 0.07, 0.04, -0.02, -0.14];
    var dist: f32 = 0.0;
    for i in points.len {
        let p = points[i];
        if i > 0 { dist += length(p - points[i - 1]); }
        let fwd = if i == 0 {
            safe_norm(points[1] - points[0], float3 { 0.0, 0.0, 1.0 })
        } else if i == points.len - 1 {
            safe_norm(points[i] - points[i - 1], float3 { 0.0, 0.0, 1.0 })
        } else {
            safe_norm(points[i + 1] - points[i - 1], float3 { 0.0, 0.0, 1.0 })
        };
        let right = safe_norm(cross(fwd, float3 { 0.0, 1.0, 0.0 }), float3 { 1.0, 0.0, 0.0 });
        for k in cross_n {
            // Organic eroded outer gravel shoulder contour (eliminates ruler-straight mesh cutoff line against forest floor!)
            let edge_jit: f32 = if k == 0 || k == 6 {
                (sin(dist * 0.92 + k * 1.7) * 0.24 + cos(dist * 2.35 - k * 0.9) * 0.14)
            } else { 0.0 };
            let off = x_frac[k] * half_width + edge_jit;
            let pos = float3 { p.x + right.x * off, p.y + y_camber[k], p.z + right.z * off };
            let u = (x_frac[k] + 1.28) / 2.56;
            let v = dist * uv_scale;
            // Encode asphalt-vs-shoulder blend into vertex color R (255 = asphalt, 180 = shoulder), AO in A
            let edge_dark = if k == 0 || k == 6 { 185 as u8 } else { 255 as u8 };
            out.verts.push(MeshVertex {
                pos: pos, normal: float3 { 0.0, 1.0, 0.0 },
                uv: float2 { u, v },
                color: [edge_dark, edge_dark, edge_dark, 255], ..
            });
        }
    }
    let stride = cross_n as u32;
    for i in points.len - 1 {
        for k in cross_n - 1 {
            let a = (i as u32) * stride + (k as u32);
            let b = a + 1;
            let c = a + stride + 1;
            let d = a + stride;
            push_quad(out, a, b, c, d);
        }
    }
    recompute_normals(out);
    compute_tangents(out);
}

// High-resolution subdivided ground/water plane with clean UVs and optional procedural undulation.
fn build_plane(out: MeshData&, half_x: f32, half_z: f32, segs_x: i64 = 32, segs_z: i64 = 32,
               uv_repeat: f32 = 8.0, hill_amp: f32 = 0.0, hill_freq: f32 = 0.06, road_flat_x: f32 = 0.0) {
    clear(out);
    let sx = clamp(segs_x, 1, 128);
    let sz = clamp(segs_z, 1, 128);
    for iz in sz + 1 {
        let vz = iz as f32 / sz;
        let z = (vz * 2.0 - 1.0) * half_z;
        for ix in sx + 1 {
            let ux = ix as f32 / sx;
            let x = (ux * 2.0 - 1.0) * half_x;
            var y: f32 = 0.0;
            if hill_amp > 0.001 {
                let road_cx = sin(z * 0.045) * 4.5 + road_flat_x;
                let road_d = abs(x - road_cx);
                let flat_mask = clamp((road_d - 4.2) / 5.5, 0.0, 1.0);
                let sm = flat_mask * flat_mask * (3.0 - 2.0 * flat_mask);
                let h1 = sin(x * hill_freq + 0.4) * cos(z * hill_freq * 0.85 - 0.3) * hill_amp;
                let h2 = sin((x * 0.7 - z * 0.6) * hill_freq * 2.1) * hill_amp * 0.35;
                let bank = clamp((road_d - 5.2) * 0.14, 0.0, 6.5) * (0.45 + 0.55 * sin(z * 0.07 + x * 0.05));
                y = sm * (h1 + h2 + bank);
            }
            out.verts.push(MeshVertex {
                pos: float3 { x, y, z },
                normal: float3 { 0.0, 1.0, 0.0 },
                uv: float2 { ux * uv_repeat, vz * uv_repeat },
                color: [255, 255, 255, 255], ..
            });
        }
    }
    let stride = (sx + 1) as u32;
    for iz in sz {
        for ix in sx {
            let a = (iz as u32) * stride + (ix as u32);
            let b = a + stride;
            let c = b + 1;
            let d = a + 1;
            push_quad(out, a, b, c, d);
        }
    }
    recompute_normals(out);
    compute_tangents(out);
}
