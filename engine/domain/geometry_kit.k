// Voyager V2 High-Craft Procedural Geometry Kit (Pure-K, KRun-Safe Domain Layer):
// Fills the 1 cm - 30 cm spatial frequency band that separates UE5 / Blender cinema from prototype blocks:
//   - Porous Alpha-Cutout Foliage Cards: Pine Bough Fronds, Oak Leaf Sprays, Sword-Fern Clumps
//   - Hero Automotive Running Gear: Hollow-Center Treaded Tire, Concave 6-Spoke WRC Alloy Rim, Brake Rotor, Wing Mirrors & Mudflaps
//   - Classical Architectural Trim Grammar: Cornice/Plinth Townhouse, Recessed Shuttered Window, Keystone Voussoir Arch,
//     Raftered Terracotta Tile Roof + Chimney, Sculpted Classical Marble Fountain + Parabolic Gravity Water Arcs
//   - Urban & Roadside Storytelling Props: Café Bistro Table & Chairs, Flared Terracotta Planter, Steel W-Beam Guardrail
namespace geometry_kit;

import std;
import vec;
import math;
import engine.domain.geometry;

let PI:  f32 = 3.14159265359;
let TAU: f32 = 6.28318530718;

fn hash_u32(x: u32) -> u32 {
    var h = x;
    h = ((h >> 16) ^ h) * 73244475;
    h = ((h >> 16) ^ h) * 73244475;
    h = (h >> 16) ^ h;
    return h;
}

fn rand01(seed: u32&) -> f32 {
    seed = hash_u32(seed + 1013904223);
    return (seed & 16777215) as f32 / 16777215.0;
}

// Formal kit AO-byte clamp & quad triangle-index count bounds (native K compiler + SMT verified).
fn clamp_kit_ao(v: i64) -> i64
    ensures result >= 0 && result <= 255
{
    if v < 0 { return 0; }
    if v > 255 { return 255; }
    return v;
}

fn quad_index_count(quads: i64) -> i64
    requires quads >= 0 && quads <= 65536
    ensures result == quads * 6 && result >= 0 && result <= 393216
{
    return quads * 6;
}

fn ao_u8(v: f32) -> u8 {
    return clamp_kit_ao(round(v * 255.0) as i64) as u8;
}

fn safe_norm(v: float3, fb: float3) -> float3 {
    let l = length(v);
    if l < 0.00001 { return fb; }
    return v / float3 { l, l, l };
}

fn push_quad(out: geometry::MeshData&, a: u32, b: u32, c: u32, d: u32) {
    out.indices.append([a, b, c, a, c, d]);
}

fn qrot(q: float4, v: float3) -> float3 {
    let u = float3 { q.x, q.y, q.z };
    let t = cross(u, v) * float3 { 2.0, 2.0, 2.0 };
    return v + t * float3 { q.w, q.w, q.w } + cross(u, t);
}

// Append src mesh into dst with quaternion rotation + translation.
fn append_rotated(dst: geometry::MeshData&, src: const geometry::MeshData&, offset: float3, rot: float4) {
    let base = dst.verts.len as u32;
    for v in src.verts {
        let rp = qrot(rot, v.pos) + offset;
        let rn = safe_norm(qrot(rot, v.normal), float3 { 0.0, 1.0, 0.0 });
        let rt = safe_norm(qrot(rot, float3 { v.tangent.x, v.tangent.y, v.tangent.z }), float3 { 1.0, 0.0, 0.0 });
        dst.verts.push(geometry::MeshVertex {
            pos: rp,
            normal: rn,
            tangent: float4 { rt.x, rt.y, rt.z, v.tangent.w },
            uv: v.uv,
            color: v.color,
        });
    }
    for idx in src.indices {
        dst.indices.push(base + idx);
    }
    geometry::compute_bounds(dst);
}

// Helper: emit a gracefully curving 3-segment double-sided foliage frond card from `root` along `dir`!
// `up_v` is the initial card normal; `droop` curves tip downward organically; `uv` maps [0..1]x[0..1] to TEX_*_ALB cutout atlas.
fn push_curved_frond(out: geometry::MeshData&, root: float3, dir_in: float3, side_in: float3,
                     len: f32, half_w: f32, droop: f32, arch: f32,
                     crown_center: float3, crown_r: f32, crown_h: f32,
                     r_c: u8, g_c: u8, b_c: u8) {
    let dir = safe_norm(dir_in, float3 { 1.0, 0.0, 0.0 });
    let side = safe_norm(side_in, float3 { 0.0, 0.0, 1.0 });
    let up_n = safe_norm(cross(side, dir), float3 { 0.0, 1.0, 0.0 });
    let segs: i64 = 3;
    let base = out.verts.len as u32;
    for s in segs + 1 {
        let t = s as f32 / segs;
        let curve_y = arch * sin(t * PI) - droop * t * t;
        let center = root + dir * float3 { t * len, t * len, t * len }
                   + float3 { 0.0, curve_y, 0.0 };
        let w = half_w * (0.78 + 0.32 * sin(t * PI));
        for k in 2 {
            let sx: f32 = if k == 0 { -1.0 } else { 1.0 };
            let cup: f32 = -w * 0.14;
            let p = center + side * float3 { sx * w, sx * w, sx * w }
                  + up_n * float3 { cup, cup, cup };
            // True 3D Volumetric Canopy Self-Shadowing: deep shaded interior branch core -> vibrant sunlit outer needle/leaf tips!
            let cn = safe_norm(p - crown_center, float3 { 0.0, 1.0, 0.0 });
            let nrm = safe_norm(up_n * float3 { 0.42, 0.42, 0.42 } + cn * float3 { 0.58, 0.58, 0.58 }, float3 { 0.0, 1.0, 0.0 });
            let d_core = clamp(length(p - crown_center) / max(crown_r * 1.08, 0.4), 0.0, 1.0);
            let exp_ao: f32 = 1.25;
            let radial_ao = 0.16 + 0.84 * pow(d_core, exp_ao);
            let tip_ao = 0.40 + 0.60 * t;
            let h_ao = clamp(0.42 + 0.58 * (p.y / max(crown_h, 0.5)), 0.40, 1.0);
            let ao = clamp(radial_ao * tip_ao * h_ao * 1.22, 0.18, 1.0);
            out.verts.push(geometry::MeshVertex {
                pos: p,
                normal: nrm,
                uv: float2 { if k == 0 { 0.0 } else { 1.0 }, t },
                color: [r_c, g_c, b_c, ao_u8(ao)],
                ..
            });
        }
    }
    for s in segs {
        let a = base + (s as u32) * 2;
        let b = a + 1;
        let c = a + 3;
        let d = a + 2;
        push_quad(out, a, b, c, d);
    }
}

// 1. SpeedTree-Grade Multi-Tier Porous Conifer Spruce/Fir Canopy (14 natural branch whorls + 240 feathered micro-fronds!).
// Broken organic silhouette with narrow drooping lateral sub-shoots & irregular spire apex — ZERO flat cardboard fan cards!
fn build_pine_foliage_cards(out: geometry::MeshData&, radius: f32 = 2.6, height: f32 = 7.4, seed_in: u32 = 42) {
    geometry::clear(out);
    var seed = hash_u32(seed_in + 9973);
    let r_base = max(0.6, radius);
    let h_tot = max(1.5, height);
    let crown_c = float3 { 0.0, h_tot * 0.45, 0.0 };
    let whorls: i64 = 15;

    for wi in whorls {
        let t = wi as f32 / max(1, whorls - 1);
        let y_w = h_tot * (0.04 + t * 0.92);
        let env_in: f32 = max(0.03, 1.0 - t * 0.90);
        let env_exp: f32 = 0.84;
        let env = pow(env_in, env_exp) * (0.86 + rand01(seed) * 0.28);
        let limbs: i64 = if t < 0.72 { 11 } else { 7 };
        let phase = wi * 1.17 + rand01(seed) * 0.6;

        for li in limbs {
            let ang = phase + (li as f32 / limbs) * TAU + (rand01(seed) - 0.5) * 0.48;
            let radial = float3 { cos(ang), 0.0, sin(ang) };
            let tang = float3 { -sin(ang), 0.0, cos(ang) };
            let root_r = max(0.10, r_base * env * (0.06 + rand01(seed) * 0.16));
            let y_j = y_w + (rand01(seed) - 0.5) * (h_tot / whorls) * 0.65;
            let root = float3 { radial.x * root_r, y_j, radial.z * root_r };
            let b_len = r_base * (0.20 + 0.72 * env) * (0.62 + rand01(seed) * 0.64);
            // Compact bushy tiered spruce boughs (zero long drooping palm-frond strips!)
            let b_w = b_len * (0.24 + rand01(seed) * 0.10);
            let pitch = -0.40 + t * 0.84 + (rand01(seed) - 0.5) * 0.26;
            let dir = safe_norm(radial + float3 { 0.0, pitch, 0.0 }, float3 { 0.0, 1.0, 0.0 });
            let roll = (rand01(seed) - 0.5) * 1.25;
            let side = safe_norm(tang * float3 { cos(roll), cos(roll), cos(roll) }
                               + float3 { 0.0, sin(roll), 0.0 }, tang);
            let droop = b_len * (0.42 * (1.0 - t * 0.55));

            let hv = 0.68 + rand01(seed) * 0.48;
            let rc = ao_u8(clamp(hv * 0.90, 0.50, 1.0));
            let gc = ao_u8(clamp(hv * 1.04, 0.58, 1.0));
            let bc = ao_u8(clamp(hv * 0.86, 0.48, 1.0));

            push_curved_frond(out, root, dir, side, b_len, b_w, droop, b_len * 0.07, crown_c, r_base, h_tot, rc, gc, bc);
            // Secondary cross-angled lateral sub-shoot sprouting mid-bough for genuine 3D volumetric spruce depth!
            let mid_pt = root + dir * float3 { b_len * 0.34, b_len * 0.34, b_len * 0.34 } - float3 { 0.0, droop * 0.14, 0.0 };
            let sgn: f32 = if ((wi + li) % 2) == 0 { 1.0 } else { -1.0 };
            let dir2 = safe_norm(dir + tang * float3 { 0.42 * sgn, 0.42 * sgn, 0.42 * sgn } + float3 { 0.0, 0.12, 0.0 }, dir);
            let side2 = safe_norm(float3 { 0.0, 0.84, 0.0 } + tang * float3 { 0.54 * sgn, 0.54 * sgn, 0.54 * sgn }, float3 { 0.0, 1.0, 0.0 });
            push_curved_frond(out, mid_pt, dir2, side2, b_len * 0.74, b_w * 0.84, droop * 0.72, b_len * 0.05, crown_c, r_base, h_tot, rc, gc, bc);
        }
    }
    // Irregular organic spire leader needle shoots at crown apex (never a geometric cone tip!)
    for sp in 5 {
        let fsp: f32 = sp;
        let ang = (fsp / 5.0) * TAU + rand01(seed) * 0.5;
        let d = safe_norm(float3 { cos(ang) * 0.24, 1.0, sin(ang) * 0.24 }, float3 { 0.0, 1.0, 0.0 });
        let sd = float3 { -sin(ang), 0.0, cos(ang) };
        let slen = h_tot * (0.12 + rand01(seed) * 0.06);
        push_curved_frond(out, float3 { 0.0, h_tot * 0.90, 0.0 }, d, sd, slen, slen * 0.28, slen * 0.06, 0.02, crown_c, r_base, h_tot, 198, 224, 190);
    }
    geometry::compute_tangents(out);
}

// 2. Porous Alpha-Cutout Mediterranean Oak / Olive Leaf Canopy (112 airy crossed leaf-spray cards!).
fn build_oak_foliage_cards(out: geometry::MeshData&, radius: f32 = 2.5, height: f32 = 3.6, seed_in: u32 = 303) {
    geometry::clear(out);
    var seed = hash_u32(seed_in + 4421);
    let r_base = max(0.5, radius);
    let h_tot = max(1.0, height);
    let crown_c = float3 { 0.0, h_tot * 0.52, 0.0 };
    let sprays: i64 = 112;

    for i in sprays {
        let t = (i as f32 + 0.5) / sprays;
        let phi = acos(clamp(1.0 - 2.0 * (0.06 + t * 0.86), -1.0, 1.0));
        let th = i * 2.399963 + (rand01(seed) - 0.5) * 0.35;
        let sp = sin(phi);
        let cp = cos(phi);
        let out_dir = float3 { sp * cos(th), cp * 0.78 + 0.12, sp * sin(th) };
        let shell = r_base * (0.28 + rand01(seed) * 0.58);
        let root = crown_c + float3 { out_dir.x * shell * 0.72, out_dir.y * (h_tot * 0.36), out_dir.z * shell * 0.72 };
        let s_len = r_base * (0.42 + rand01(seed) * 0.28);
        let s_w = s_len * (0.46 + rand01(seed) * 0.14);
        let ref_u = if abs(out_dir.y) < 0.9 { float3 { 0.0, 1.0, 0.0 } } else { float3 { 1.0, 0.0, 0.0 } };
        let t1 = safe_norm(cross(ref_u, out_dir), float3 { 1.0, 0.0, 0.0 });
        let t2 = safe_norm(cross(out_dir, t1), float3 { 0.0, 0.0, 1.0 });

        let hv = 0.80 + rand01(seed) * 0.38;
        let rc = ao_u8(clamp(hv * 0.98, 0.66, 1.0));
        let gc = ao_u8(clamp(hv * 1.05, 0.72, 1.0));
        let bc = ao_u8(clamp(hv * 0.84, 0.56, 1.0));

        // Crossed orthogonal leaf-spray pair for 3D volumetric oak clusters with 45% sky porosity!
        push_curved_frond(out, root, out_dir, t1, s_len, s_w, s_len * 0.12, s_len * 0.14, crown_c, r_base, h_tot, rc, gc, bc);
        push_curved_frond(out, root, out_dir, t2, s_len * 0.94, s_w * 0.88, s_len * 0.10, s_len * 0.12, crown_c, r_base, h_tot, rc, gc, bc);
    }
    geometry::compute_tangents(out);
}

// 3. Pacific Northwest Sword-Fern Undergrowth Clump (18 gracefully arched curved fronds!).
fn build_fern_clump(out: geometry::MeshData&, radius: f32 = 0.95, height: f32 = 0.68, seed_in: u32 = 55) {
    geometry::clear(out);
    var seed = hash_u32(seed_in + 1231);
    let r = max(0.25, radius);
    let h = max(0.20, height);
    let crown_c = float3 { 0.0, h * 0.35, 0.0 };
    let fronds: i64 = 18;

    // Tall aspect (h > 1.25 * r) builds upright vase-shaped potted ferns that clear terracotta pot rims cleanly!
    let potted = h > r * 1.25;
    for i in fronds {
        let ang = (i as f32 / fronds) * TAU + (rand01(seed) - 0.5) * 0.32;
        let ring_t = (i % 3) as f32 / 2.0; // inner steep fronds -> outer sweeping fronds
        let radial = float3 { cos(ang), 0.0, sin(ang) };
        let tang = float3 { -sin(ang), 0.0, cos(ang) };
        let pitch = if potted { 1.85 - ring_t * 0.55 + (rand01(seed) - 0.5) * 0.14 }
                    else { 0.58 - ring_t * 0.32 + (rand01(seed) - 0.5) * 0.12 };
        let dir = safe_norm(radial + float3 { 0.0, pitch, 0.0 }, float3 { 0.0, 1.0, 0.0 });
        let f_len = (if potted { h } else { r }) * (0.72 + ring_t * 0.32) * (0.86 + rand01(seed) * 0.24);
        let f_w = f_len * (if potted { 0.22 } else { 0.26 });
        let root = float3 { radial.x * 0.03, if potted { 0.02 } else { -0.04 }, radial.z * 0.03 };
        let hv = 0.82 + rand01(seed) * 0.34;
        let droop_v = f_len * (if potted { 0.22 } else { 0.52 });
        let arch_v  = f_len * (if potted { 0.12 } else { 0.22 });
        let f_start = out.verts.len;
        push_curved_frond(out, root, dir, tang, f_len, f_w, droop_v, arch_v, crown_c, r, h,
                          ao_u8(clamp(hv * 0.95, 0.65, 1.0)), ao_u8(clamp(hv * 1.04, 0.72, 1.0)), ao_u8(clamp(hv * 0.86, 0.58, 1.0)));
        // Deep mossy soil-contact root occlusion (darkens BOTH albedo & AO so roadside ferns blend seamlessly into damp moss!)
        let r_exp: f32 = 0.72;
        for vi in f_start..out.verts.len {
            let t_root: f32 = clamp(out.verts[vi].uv.y, 0.0, 1.0);
            let root_ao = if potted { 0.56 + 0.44 * t_root } else { 0.18 + 0.82 * pow(t_root, r_exp) };
            let rgb_s: f32 = if potted { 0.78 + 0.22 * t_root } else { 0.26 + 0.74 * pow(t_root, r_exp) };
            out.verts[vi].color[0] = ao_u8((out.verts[vi].color[0] / 255.0) * rgb_s);
            out.verts[vi].color[1] = ao_u8((out.verts[vi].color[1] / 255.0) * rgb_s);
            out.verts[vi].color[2] = ao_u8((out.verts[vi].color[2] / 255.0) * rgb_s);
            out.verts[vi].color[3] = ao_u8(clamp(root_ao, 0.16, 1.0));
        }
    }
    geometry::compute_tangents(out);
}

// 4. High-Craft Hollow-Center WRC Tarmac Rally Tire (64-seg sculpted rounded sidewall + 3 recessed circumferential rain grooves, ZERO sticking-out teeth!).
// Oriented along Y axis (rotate Z=90 to mount on car axle X, identical to cylinder wheels).
fn build_tire_tread(out: geometry::MeshData&, outer_r: f32 = 0.37, half_w: f32 = 0.155, segs: i64 = 48) {
    let sn = clamp(segs, 48, 64);
    let ro = max(0.12, outer_r);
    let ri = ro * 0.64;
    let rg = ro - 0.011; // Recessed rain-groove channels on the contact patch!
    let hw = max(0.04, half_w);
    let sb = hw * 1.06;
    let pr: f32[22] = [
        ri, ri + 0.012, ro * 0.82, ro - 0.020, ro - 0.005, ro,
        ro, rg, rg, ro, ro, rg, rg, ro, ro, ro - 0.005,
        ro - 0.020, ro * 0.82, ri + 0.012, ri, ri, ri,
    ];
    let py: f32[22] = [
        -hw * 0.84, -hw, -sb, -hw * 0.94, -hw * 0.80, -hw * 0.62,
        -hw * 0.32, -hw * 0.28, -hw * 0.18, -hw * 0.14,  hw * 0.14,  hw * 0.18,  hw * 0.28,  hw * 0.32,  hw * 0.62,  hw * 0.80,
         hw * 0.94,  sb,  hw,  hw * 0.84,  0.0, -hw * 0.84,
    ];
    geometry::build_lathe(out, pr[..], py[..], sn);
    geometry::compute_tangents(out);
}

// 5. High-Craft Concave Split-6 WRC Alloy Wheel Rim (outer dish lip + hub cap + 5 recessed lug nuts + twin spokes!).
fn build_spoke_rim(out: geometry::MeshData&, radius: f32 = 0.255, half_w: f32 = 0.145, spokes: i64 = 6) {
    geometry::clear(out);
    let r = max(0.08, radius);
    let hw = max(0.04, half_w);

    var barrel = geometry::MeshData { .. };
    let pr: f32[8] = [r * 0.87, r, r, r * 0.89, r * 0.87, r * 0.87, r * 0.87, r * 0.87];
    let py: f32[8] = [-hw, -hw, hw, hw, hw * 0.82, -hw * 0.82, -hw, -hw];
    geometry::build_lathe(barrel, pr[..], py[..], 32);
    geometry::append_transformed(out, barrel, float3 { 0.0, 0.0, 0.0 });

    // Central center-lock hub cap + 5 metallic motorsport lug nuts on both faces (L/R wheel symmetry!)
    var hub = geometry::MeshData { .. };
    geometry::build_cylinder(hub, r * 0.30, r * 0.26, hw * 0.62, 18, 0.02);
    geometry::append_transformed(out, hub, float3 { 0.0, hw * 0.10, 0.0 });
    var lug_n = geometry::MeshData { .. };
    geometry::build_cylinder(lug_n, r * 0.045, r * 0.045, hw * 0.18, 6, 0.004);
    for i in lug_n.verts.len { lug_n.verts[i].color = [225, 230, 240, 255]; }
    for ln in 5 {
        let la = (ln / 5.0) * TAU;
        let lr = r * 0.19;
        geometry::append_transformed(out, lug_n, float3 { cos(la) * lr,  hw * 0.56, sin(la) * lr });
        geometry::append_transformed(out, lug_n, float3 { cos(la) * lr, -hw * 0.56, sin(la) * lr });
    }

    // Split twin concave motorsport spokes (authentic Oz Racing / Speedline WRC look!)
    let sp_n = clamp(spokes, 5, 10);
    var sp_box = geometry::MeshData { .. };
    geometry::build_bevel_box(sp_box, float3 { r * 0.40, hw * 0.20, r * 0.050 }, 0.010, 1);
    for s in sp_n {
        let base_a = (s as f32 / sp_n) * TAU;
        for twin in 2 {
            let ang = base_a + (if twin == 0 { -0.11 } else { 0.11 });
            let q_y = float4 { 0.0, sin(ang * 0.5), 0.0, cos(ang * 0.5) };
            let mid_r = r * 0.54;
            append_rotated(out, sp_box, float3 { cos(ang) * mid_r,  hw * 0.52, -sin(ang) * mid_r }, q_y);
            append_rotated(out, sp_box, float3 { cos(ang) * mid_r, -hw * 0.52, -sin(ang) * mid_r }, q_y);
        }
    }
    geometry::compute_tangents(out);
}

// 6. Architectural Townhouse with Cut-Stone Wainscoting Plinth, Corner Quoins, Stringcourse, Cornice & Copper Downspouts!
fn build_cornice_house(out: geometry::MeshData&, half_w: f32, half_h: f32, half_d: f32) {
    geometry::clear(out);
    geometry::build_bevel_box(out, float3 { half_w, half_h, half_d }, 0.05, 2);

    // Tall stepped cut-limestone ground plinth wainscoting (grounds stucco walls solidly into cobbles, zero razor seam!)
    var plinth = geometry::MeshData { .. };
    geometry::build_bevel_box(plinth, float3 { half_w + 0.10, 0.36, half_d + 0.10 }, 0.030, 1);
    for i in plinth.verts.len { plinth.verts[i].color = [188, 182, 174, 215]; }
    geometry::append_transformed(out, plinth, float3 { 0.0, -half_h + 0.36, 0.0 });
    var plinth_cap = geometry::MeshData { .. };
    geometry::build_bevel_box(plinth_cap, float3 { half_w + 0.13, 0.045, half_d + 0.13 }, 0.015, 1);
    for i in plinth_cap.verts.len { plinth_cap.verts[i].color = [212, 206, 198, 240]; }
    geometry::append_transformed(out, plinth_cap, float3 { 0.0, -half_h + 0.74, 0.0 });

    var belt = geometry::MeshData { .. };
    geometry::build_bevel_box(belt, float3 { half_w + 0.08, 0.085, half_d + 0.08 }, 0.025, 1);
    for i in belt.verts.len { belt.verts[i].color = [226, 220, 212, 245]; }
    geometry::append_transformed(out, belt, float3 { 0.0, -half_h + 2.55, 0.0 });

    var cornice = geometry::MeshData { .. };
    geometry::build_bevel_box(cornice, float3 { half_w + 0.16, 0.11, half_d + 0.16 }, 0.03, 1);
    for i in cornice.verts.len { cornice.verts[i].color = [224, 218, 210, 245]; }
    geometry::append_transformed(out, cornice, float3 { 0.0, half_h - 0.10, 0.0 });

    // Alternating crisp chiseled limestone corner quoins
    var quoin = geometry::MeshData { .. };
    geometry::build_bevel_box(quoin, float3 { 0.12, 0.14, 0.12 }, 0.014, 1);
    for i in quoin.verts.len { quoin.verts[i].color = [218, 212, 204, 240]; }
    let levels = clamp(floor(half_h * 2.0 / 0.56) as i64, 4, 14);
    for lv in levels {
        let qy = -half_h + 0.96 + lv * 0.48;
        if qy > half_h - 0.28 { break; }
        let ext = if (lv % 2) == 0 { 0.035 } else { 0.014 };
        geometry::append_transformed(out, quoin, float3 {  half_w + ext - 0.05, qy,  half_d + ext - 0.05 });
        geometry::append_transformed(out, quoin, float3 { -half_w - ext + 0.05, qy,  half_d + ext - 0.05 });
        geometry::append_transformed(out, quoin, float3 {  half_w + ext - 0.05, qy, -half_d - ext + 0.05 });
        geometry::append_transformed(out, quoin, float3 { -half_w - ext + 0.05, qy, -half_d - ext + 0.05 });
    }

    // Aged dark-copper vertical corner rain downspout + wall mounting collars!
    var pipe = geometry::MeshData { .. };
    geometry::build_cylinder(pipe, 0.042, 0.042, half_h * 0.96, 10, 0.006);
    for i in pipe.verts.len { pipe.verts[i].color = [96, 82, 70, 230]; }
    geometry::append_transformed(out, pipe, float3 { half_w + 0.06, 0.0, half_d + 0.06 });
    var clamp_r = geometry::MeshData { .. };
    geometry::build_cylinder(clamp_r, 0.058, 0.058, 0.022, 10, 0.005);
    for i in clamp_r.verts.len { clamp_r.verts[i].color = [64, 56, 48, 230]; }
    for ci in 3 {
        let cy = -half_h + 1.2 + ci * (half_h * 0.65);
        if cy < half_h - 0.3 {
            geometry::append_transformed(out, clamp_r, float3 { half_w + 0.06, cy, half_d + 0.06 });
        }
    }
    geometry::compute_tangents(out);
}

// 7. Recessed Architectural Window Surround + Deep Molded Sill + Real 3D Louvered Wooden Shutters & Iron Hinges!
fn build_recessed_window(out: geometry::MeshData&, half_w: f32 = 0.48, half_h: f32 = 0.64, depth: f32 = 0.16) {
    geometry::clear(out);
    let hw = max(0.20, half_w);
    let hh = max(0.25, half_h);
    let hd = max(0.06, depth * 0.5);

    var lintel = geometry::MeshData { .. };
    geometry::build_bevel_box(lintel, float3 { hw + 0.16, 0.10, hd + 0.06 }, 0.020, 1);
    for i in lintel.verts.len { lintel.verts[i].color = [232, 224, 212, 245]; }
    geometry::append_transformed(out, lintel, float3 { 0.0, hh + 0.07, 0.04 });

    var sill = geometry::MeshData { .. };
    geometry::build_bevel_box(sill, float3 { hw + 0.20, 0.075, hd + 0.13 }, 0.018, 1);
    for i in sill.verts.len { sill.verts[i].color = [226, 218, 206, 245]; }
    geometry::append_transformed(out, sill, float3 { 0.0, -hh - 0.055, 0.09 });

    var jamb = geometry::MeshData { .. };
    geometry::build_bevel_box(jamb, float3 { 0.085, hh, hd + 0.03 }, 0.016, 1);
    for i in jamb.verts.len { jamb.verts[i].color = [228, 220, 208, 240]; }
    geometry::append_transformed(out, jamb, float3 { -hw - 0.04, 0.0, 0.02 });
    geometry::append_transformed(out, jamb, float3 {  hw + 0.04, 0.0, 0.02 });

    // Open wooden shutters WITH real 3D angled louver slats + black wrought-iron strap hinges!
    var sh_frame = geometry::MeshData { .. };
    geometry::build_bevel_box(sh_frame, float3 { hw * 0.50, hh * 0.96, 0.024 }, 0.010, 1);
    var slat = geometry::MeshData { .. };
    geometry::build_bevel_box(slat, float3 { hw * 0.40, 0.016, 0.026 }, 0.004, 1);
    for i in slat.verts.len { slat.verts[i].color = [215, 220, 225, 220]; }
    var hinge = geometry::MeshData { .. };
    geometry::build_bevel_box(hinge, float3 { hw * 0.22, 0.022, 0.012 }, 0.003, 1);
    for i in hinge.verts.len { hinge.verts[i].color = [32, 32, 36, 240]; }

    // Assemble one rich louvered shutter panel (frame + 9 horizontal louvers + 2 iron hinges!)
    var shutter = geometry::MeshData { .. };
    geometry::append_transformed(shutter, sh_frame, float3 { 0.0, 0.0, 0.0 });
    for si in 9 {
        let sy = -hh * 0.78 + (si / 8.0) * (hh * 1.56);
        geometry::append_transformed(shutter, slat, float3 { 0.0, sy, 0.016 });
    }
    geometry::append_transformed(shutter, hinge, float3 {  hw * 0.24,  hh * 0.65, 0.026 });
    geometry::append_transformed(shutter, hinge, float3 {  hw * 0.24, -hh * 0.65, 0.026 });

    let a_l: f32 = 0.24;
    let a_r: f32 = -0.24;
    append_rotated(out, shutter, float3 { -(hw + 0.12 + hw * 0.48), 0.0, 0.07 },
                   float4 { 0.0, sin(a_l * 0.5), 0.0, cos(a_l * 0.5) });
    append_rotated(out, shutter, float3 {  (hw + 0.12 + hw * 0.48), 0.0, 0.07 },
                   float4 { 0.0, sin(a_r * 0.5), 0.0, cos(a_r * 0.5) });

    var m_v = geometry::MeshData { .. };
    geometry::build_bevel_box(m_v, float3 { 0.026, hh * 0.95, 0.024 }, 0.007, 1);
    geometry::append_transformed(out, m_v, float3 { 0.0, 0.0, 0.04 });
    var m_h = geometry::MeshData { .. };
    geometry::build_bevel_box(m_h, float3 { hw * 0.95, 0.026, 0.024 }, 0.007, 1);
    geometry::append_transformed(out, m_h, float3 { 0.0, 0.04, 0.04 });
    geometry::compute_tangents(out);
}

// 8. True 4-Sided Mediterranean Hipped Terracotta Barrel-Tile Roof (3D Stepped Clay Courses on ALL 4 Slopes + 4 Hip Ridges + Gutters + Chimney!).
fn build_detailed_roof(out: geometry::MeshData&, half_w: f32, height: f32, half_d: f32, overhang: f32 = 0.40) {
    geometry::clear(out);
    let hw = max(0.2, half_w) + overhang;
    let hd = max(0.2, half_d) + overhang;
    let h = max(0.2, height);
    let rx = clamp(hw - hd * 0.72, 0.22, hw * 0.65);
    let dx = max(0.25, hw - rx);
    let sl_z = sqrt(hd * hd + h * h);
    let sl_x = sqrt(dx * dx + h * h);

    // 1. Dark shadowed terracotta pan roof deck (4 outward-wound hipped slopes + soffit underside!)
    let nf = float3 { 0.0, hd / sl_z,  h / sl_z };
    let nb = float3 { 0.0, hd / sl_z, -h / sl_z };
    let nr = float3 {  h / sl_x, dx / sl_x, 0.0 };
    let nl = float3 { -h / sl_x, dx / sl_x, 0.0 };
    let v_col: u8[4] = [110, 56, 40, 128];
    let soff_col: u8[4] = [96, 68, 48, 150];

    let fl = float3 { -hw, 0.0,  hd }; let fr = float3 {  hw, 0.0,  hd };
    let br = float3 {  hw, 0.0, -hd }; let bl = float3 { -hw, 0.0, -hd };
    let rl = float3 { -rx,   h, 0.0 }; let rr = float3 {  rx,   h, 0.0 };

    // Front (+Z) & Back (-Z) trapezoid roof pans
    let b0 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: fl, normal: nf, uv: float2 { 0.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: fr, normal: nf, uv: float2 { 1.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rr, normal: nf, uv: float2 { 0.8, 1.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rl, normal: nf, uv: float2 { 0.2, 1.0 }, color: v_col, .. });
    push_quad(out, b0, b0 + 1, b0 + 2, b0 + 3);

    let b1 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: br, normal: nb, uv: float2 { 0.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: bl, normal: nb, uv: float2 { 1.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rl, normal: nb, uv: float2 { 0.8, 1.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rr, normal: nb, uv: float2 { 0.2, 1.0 }, color: v_col, .. });
    push_quad(out, b1, b1 + 1, b1 + 2, b1 + 3);

    // Right (+X) & Left (-X) triangle hip roof pans
    let b2 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: fr, normal: nr, uv: float2 { 0.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: br, normal: nr, uv: float2 { 1.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rr, normal: nr, uv: float2 { 0.5, 1.0 }, color: v_col, .. });
    out.indices.append([b2, b2 + 1, b2 + 2]);

    let b3 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: bl, normal: nl, uv: float2 { 0.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: fl, normal: nl, uv: float2 { 1.0, 0.0 }, color: v_col, .. });
    out.verts.push(geometry::MeshVertex { pos: rl, normal: nl, uv: float2 { 0.5, 1.0 }, color: v_col, .. });
    out.indices.append([b3, b3 + 1, b3 + 2]);

    // Underside eaves soffit (-Y)
    let b4 = out.verts.len as u32;
    let nd = float3 { 0.0, -1.0, 0.0 };
    out.verts.push(geometry::MeshVertex { pos: fl, normal: nd, uv: float2 { 0.0, 0.0 }, color: soff_col, .. });
    out.verts.push(geometry::MeshVertex { pos: bl, normal: nd, uv: float2 { 0.0, 1.0 }, color: soff_col, .. });
    out.verts.push(geometry::MeshVertex { pos: br, normal: nd, uv: float2 { 1.0, 1.0 }, color: soff_col, .. });
    out.verts.push(geometry::MeshVertex { pos: fr, normal: nd, uv: float2 { 1.0, 0.0 }, color: soff_col, .. });
    push_quad(out, b4, b4 + 1, b4 + 2, b4 + 3);

    // 2. Stepped overlapping 3D terracotta barrel-tile courses on FRONT (+Z) & BACK (-Z) slopes!
    let ang_z = atan2(h, hd);
    let af_x: f32 = -(PI * 0.5 - ang_z + 0.11);
    let ab_x: f32 =  (PI * 0.5 - ang_z + 0.11);
    let q_f = float4 { sin(af_x * 0.5), 0.0, 0.0, cos(af_x * 0.5) };
    let q_b = float4 { sin(ab_x * 0.5), 0.0, 0.0, cos(ab_x * 0.5) };
    let tiers_z: i64 = clamp(floor(sl_z / 0.44) as i64, 4, 8);
    let hl_z = (sl_z / tiers_z) * 0.58;
    var tile_z = geometry::MeshData { .. };
    geometry::build_cylinder(tile_z, 0.106, 0.082, hl_z, 8, 0.012);
    for ti in tiers_z {
        let f_t = (ti + 0.5) / tiers_z;
        let span_x = hw * (1.0 - f_t) + rx * f_t - 0.14;
        let cols_x = clamp(floor((span_x * 2.0) / 0.29) as i64 + 1, 2, 24);
        let yt = h * f_t + nf.y * 0.092;
        let zt = hd * (1.0 - f_t) + nf.z * 0.092;
        for ci in cols_x {
            let fx = if cols_x > 1 { -span_x + (ci as f32 / (cols_x - 1)) * (span_x * 2.0) } else { 0.0 };
            let pick = (ci * 7 + ti * 13) % 4;
            let cr: u8 = if pick == 0 { 255 } else if pick == 1 { 232 } else if pick == 2 { 196 } else { 246 };
            let cg: u8 = if pick == 0 { 222 } else if pick == 1 { 194 } else if pick == 2 { 164 } else { 208 };
            let cb: u8 = if pick == 0 { 196 } else if pick == 1 { 170 } else if pick == 2 { 146 } else { 178 };
            for vi in tile_z.verts.len {
                let is_lip = tile_z.verts[vi].pos.y < -hl_z * 0.55;
                let ao_v: u8 = if is_lip { 128 } else { 255 };
                let s_m: i64 = if is_lip { 140 } else { 255 };
                tile_z.verts[vi].color = [((cr * s_m) / 255) as u8, ((cg * s_m) / 255) as u8, ((cb * s_m) / 255) as u8, ao_v];
            }
            append_rotated(out, tile_z, float3 { fx, yt,  zt }, q_f);
            append_rotated(out, tile_z, float3 { fx, yt, -zt }, q_b);
        }
    }

    // 3. Stepped overlapping 3D terracotta barrel-tile courses on LEFT (-X) & RIGHT (+X) hip slopes!
    let ang_x = atan2(h, dx);
    let al_z: f32 = -(PI * 0.5 - ang_x + 0.11);
    let ar_z: f32 =  (PI * 0.5 - ang_x + 0.11);
    let q_l = float4 { 0.0, 0.0, sin(al_z * 0.5), cos(al_z * 0.5) };
    let q_r = float4 { 0.0, 0.0, sin(ar_z * 0.5), cos(ar_z * 0.5) };
    let tiers_x: i64 = clamp(floor(sl_x / 0.44) as i64, 4, 8);
    let hl_x = (sl_x / tiers_x) * 0.58;
    var tile_x = geometry::MeshData { .. };
    geometry::build_cylinder(tile_x, 0.106, 0.082, hl_x, 8, 0.012);
    for ti in tiers_x {
        let f_t = (ti + 0.5) / tiers_x;
        let span_z = hd * (1.0 - f_t) - 0.14;
        if span_z < 0.06 { continue; }
        let cols_z = clamp(floor((span_z * 2.0) / 0.29) as i64 + 1, 2, 24);
        let yt = h * f_t + nr.y * 0.092;
        let xt = hw * (1.0 - f_t) + rx * f_t + nr.x * 0.092;
        for ci in cols_z {
            let fz = if cols_z > 1 { -span_z + (ci as f32 / (cols_z - 1)) * (span_z * 2.0) } else { 0.0 };
            let pick = (ci * 11 + ti * 5) % 4;
            let cr: u8 = if pick == 0 { 252 } else if pick == 1 { 228 } else if pick == 2 { 198 } else { 244 };
            let cg: u8 = if pick == 0 { 220 } else if pick == 1 { 190 } else if pick == 2 { 162 } else { 206 };
            let cb: u8 = if pick == 0 { 194 } else if pick == 1 { 168 } else if pick == 2 { 144 } else { 176 };
            for vi in tile_x.verts.len {
                let is_lip = tile_x.verts[vi].pos.y < -hl_x * 0.55;
                let ao_v: u8 = if is_lip { 128 } else { 255 };
                let s_m: i64 = if is_lip { 140 } else { 255 };
                tile_x.verts[vi].color = [((cr * s_m) / 255) as u8, ((cg * s_m) / 255) as u8, ((cb * s_m) / 255) as u8, ao_v];
            }
            append_rotated(out, tile_x, float3 { -xt, yt, fz }, q_l);
            append_rotated(out, tile_x, float3 {  xt, yt, fz }, q_r);
        }
    }

    // 4. Sculpted 3D barrel-tile top ridge + 4 diagonal corner hip ridges!
    let rd_s = out.verts.len;
    geometry::push_branch_tube(out, float3 { -rx - 0.06, h + 0.09, 0.0 }, float3 { rx + 0.06, h + 0.09, 0.0 }, 0.115, 0.115, 10, 0.96, 0.96);
    geometry::push_branch_tube(out, float3 { -hw, 0.07,  hd }, float3 { -rx, h + 0.09, 0.0 }, 0.11, 0.10, 9, 0.92, 0.96);
    geometry::push_branch_tube(out, float3 {  hw, 0.07,  hd }, float3 {  rx, h + 0.09, 0.0 }, 0.11, 0.10, 9, 0.92, 0.96);
    geometry::push_branch_tube(out, float3 {  hw, 0.07, -hd }, float3 {  rx, h + 0.09, 0.0 }, 0.11, 0.10, 9, 0.92, 0.96);
    geometry::push_branch_tube(out, float3 { -hw, 0.07, -hd }, float3 { -rx, h + 0.09, 0.0 }, 0.11, 0.10, 9, 0.92, 0.96);
    for vi in rd_s..out.verts.len { out.verts[vi].color = [242, 206, 178, 255]; }

    // 5. Horizontal dark-copper eave rain gutters along ALL 4 overhangs + exposed wooden eaves rafter tails!
    var gutter_z = geometry::MeshData { .. };
    geometry::build_bevel_box(gutter_z, float3 { 0.055, 0.045, hd }, 0.015, 1);
    for i in gutter_z.verts.len { gutter_z.verts[i].color = [96, 82, 70, 230]; }
    geometry::append_transformed(out, gutter_z, float3 { -hw - 0.04, -0.04, 0.0 });
    geometry::append_transformed(out, gutter_z, float3 {  hw + 0.04, -0.04, 0.0 });
    var gutter_x = geometry::MeshData { .. };
    geometry::build_bevel_box(gutter_x, float3 { hw, 0.045, 0.055 }, 0.015, 1);
    for i in gutter_x.verts.len { gutter_x.verts[i].color = [96, 82, 70, 230]; }
    geometry::append_transformed(out, gutter_x, float3 { 0.0, -0.04,  hd + 0.04 });
    geometry::append_transformed(out, gutter_x, float3 { 0.0, -0.04, -hd - 0.04 });

    var rafter = geometry::MeshData { .. };
    geometry::build_bevel_box(rafter, float3 { 0.24, 0.052, 0.044 }, 0.012, 1);
    for i in rafter.verts.len { rafter.verts[i].color = [112, 78, 52, 220]; }
    let raf_n = clamp(floor(hd * 2.0 / 0.56) as i64, 4, 14);
    for k in raf_n {
        let z = -hd + 0.24 + (k as f32 / max(1, raf_n - 1)) * (hd * 2.0 - 0.48);
        geometry::append_transformed(out, rafter, float3 { -hw + 0.18, -0.10, z });
        geometry::append_transformed(out, rafter, float3 {  hw - 0.18, -0.10, z });
    }

    // 6. Traditional terracotta/masonry chimney stack with twin clay flue pots!
    var chim = geometry::MeshData { .. };
    geometry::build_bevel_box(chim, float3 { 0.27, 0.64, 0.27 }, 0.03, 1);
    geometry::append_transformed(out, chim, float3 { hw * 0.36, h * 0.54 + 0.16, -hd * 0.34 });
    var ccap = geometry::MeshData { .. };
    geometry::build_bevel_box(ccap, float3 { 0.35, 0.06, 0.35 }, 0.02, 1);
    geometry::append_transformed(out, ccap, float3 { hw * 0.36, h * 0.54 + 0.82, -hd * 0.34 });
    var pot = geometry::MeshData { .. };
    geometry::build_cylinder(pot, 0.075, 0.065, 0.15, 10, 0.015);
    geometry::append_transformed(out, pot, float3 { hw * 0.36 - 0.10, h * 0.54 + 0.99, -hd * 0.34 });
    geometry::append_transformed(out, pot, float3 { hw * 0.36 + 0.10, h * 0.54 + 0.99, -hd * 0.34 });
    geometry::compute_tangents(out);
}

// 9. Detailed Limestone Viaduct Arch with Carved Keystone, Voussoir Blocks, Pier Capitals & Stepped Plinths!
fn build_detailed_arch(out: geometry::MeshData&, span_w: f32, height: f32, depth: f32, thickness: f32, segs: i64 = 18) {
    geometry::build_arch(out, span_w, height, depth, thickness, segs);
    let inner_r = max(0.25, span_w * 0.5);
    let outer_r = inner_r + max(0.15, thickness);
    let leg_h = max(0.1, height - inner_r);
    let hz = max(0.1, depth * 0.5);
    let px = inner_r + thickness * 0.5;

    // Stepped stone pier plinth bases & molded impost capitals at the springline
    var plinth = geometry::MeshData { .. };
    geometry::build_bevel_box(plinth, float3 { thickness * 0.64, 0.26, hz + 0.12 }, 0.035, 1);
    geometry::append_transformed(out, plinth, float3 { -px, 0.24, 0.0 });
    geometry::append_transformed(out, plinth, float3 {  px, 0.24, 0.0 });

    var cap = geometry::MeshData { .. };
    geometry::build_bevel_box(cap, float3 { thickness * 0.66, 0.12, hz + 0.14 }, 0.03, 1);
    geometry::append_transformed(out, cap, float3 { -px, leg_h, 0.0 });
    geometry::append_transformed(out, cap, float3 {  px, leg_h, 0.0 });

    // Protruding carved central keystone at top of arch + alternating chamfered voussoir stones!
    var keystone = geometry::MeshData { .. };
    geometry::build_bevel_box(keystone, float3 { 0.24, thickness * 0.62, hz + 0.12 }, 0.03, 1);
    geometry::append_transformed(out, keystone, float3 { 0.0, leg_h + (inner_r + outer_r) * 0.5 + 0.06, 0.0 });

    var vous = geometry::MeshData { .. };
    geometry::build_bevel_box(vous, float3 { 0.14, thickness * 0.52, hz + 0.05 }, 0.025, 1);
    for k in 9 {
        if k == 4 { continue; }
        let ang = (0.14 + (k / 8.0) * 0.72) * PI;
        let mr = (inner_r + outer_r) * 0.5;
        let rz = ang - PI * 0.5;
        let qz = float4 { 0.0, 0.0, sin(rz * 0.5), cos(rz * 0.5) };
        append_rotated(out, vous, float3 { cos(ang) * mr, leg_h + sin(ang) * mr, 0.0 }, qz);
    }

    // Solid Roman stone spandrel walls filling 100% of BOTH triangular spaces between curved extrados & flat viaduct deck!
    let sn = clamp(segs, 6, 32);
    let top_y = leg_h + outer_r + 0.02;
    let shz = hz * 0.98;
    for k in sn {
        let a0 = (k as f32 / sn) * PI;
        let a1 = ((k + 1) as f32 / sn) * PI;
        let x0 = cos(a0) * outer_r;
        let y0 = leg_h + sin(a0) * outer_r;
        let x1 = cos(a1) * outer_r;
        let y1 = leg_h + sin(a1) * outer_r;
        // Front spandrel face (+Z, outward normal +Z)
        let bf = out.verts.len as u32;
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y0,    shz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { x0 * 0.4, y0 * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, top_y, shz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { x0 * 0.4, top_y * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, top_y, shz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { x1 * 0.4, top_y * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y1,    shz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { x1 * 0.4, y1 * 0.4 }, .. });
        push_quad(out, bf, bf + 1, bf + 2, bf + 3);
        // Back spandrel face (-Z, outward normal -Z)
        let bb = out.verts.len as u32;
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y1,    -shz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { x1 * 0.4, y1 * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, top_y, -shz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { x1 * 0.4, top_y * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, top_y, -shz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { x0 * 0.4, top_y * 0.4 }, .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y0,    -shz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { x0 * 0.4, y0 * 0.4 }, .. });
        push_quad(out, bb, bb + 1, bb + 2, bb + 3);
    }
    // Outer vertical side end-caps sealing the left & right edges of the spandrel walls!
    var spandrel = geometry::MeshData { .. };
    geometry::build_bevel_box(spandrel, float3 { thickness * 0.50, outer_r * 0.50, hz * 0.98 }, 0.025, 1);
    geometry::append_transformed(out, spandrel, float3 { -px, leg_h + outer_r * 0.50, 0.0 });
    geometry::append_transformed(out, spandrel, float3 {  px, leg_h + outer_r * 0.50, 0.0 });

    // Continuous spandrel coping parapet beam crowning the viaduct deck (100% solid stone underneath!)
    var deck = geometry::MeshData { .. };
    geometry::build_bevel_box(deck, float3 { outer_r + 0.02, 0.18, hz + 0.10 }, 0.035, 1);
    geometry::append_transformed(out, deck, float3 { 0.0, leg_h + outer_r + 0.14, 0.0 });
    geometry::compute_tangents(out);
}

// 10. Sculpted Classical Italian Marble Fountain (Carved Coping Blocks + Fluted Pedestal + 4 Bronze Spout Nozzles + Finial!)
fn build_classical_fountain(out: geometry::MeshData&, radius: f32 = 2.35) {
    geometry::clear(out);
    let r = max(1.0, radius);

    // Continuous multi-stepped classical beveled Carrara marble basin + overhanging molded coping lip (zero domino boxes!)
    let br: f32[17] = [
        0.0, r * 1.18, r * 1.18, r * 1.09, r * 1.09, r * 0.99, r * 1.04, r * 1.11,
        r * 1.12, r * 1.08, r * 0.91, r * 0.87, r * 0.85, r * 0.84, r * 0.84, r * 0.35, 0.0,
    ];
    let by: f32[17] = [
        0.0, 0.0, 0.14, 0.16, 0.27, 0.33, 0.56, 0.65,
        0.74, 0.78, 0.78, 0.74, 0.66, 0.56, 0.22, 0.20, 0.20,
    ];
    geometry::build_lathe(out, br[..], by[..], 48);

    // Sculpted classical baluster pedestal + scalloped upper tier dish
    var ped = geometry::MeshData { .. };
    let pr: f32[18] = [
        0.0, 0.48, 0.46, 0.34, 0.24, 0.32, 0.28, 0.20, 0.26,
        0.48, 0.86, 1.02, 0.96, 0.82, 0.26, 0.18, 0.10, 0.0,
    ];
    let py: f32[18] = [
        0.18, 0.18, 0.34, 0.44, 0.68, 0.95, 1.24, 1.56, 1.72,
        1.82, 1.94, 2.12, 2.20, 2.04, 1.96, 2.22, 2.48, 2.66,
    ];
    geometry::build_lathe(ped, pr[..], py[..], 36);
    geometry::append_transformed(out, ped, float3 { 0.0, 0.0, 0.0 });

    // 12 vertical fluted ribs around the marble column shaft + 8 dark patina bronze water spout nozzles + bronze finial!
    var flute = geometry::MeshData { .. };
    geometry::build_cylinder(flute, 0.032, 0.028, 0.48, 8, 0.008);
    for fi in 12 {
        let fa = (fi / 12.0) * TAU;
        geometry::append_transformed(out, flute, float3 { cos(fa) * 0.26, 1.18, sin(fa) * 0.26 });
    }
    var spout = geometry::MeshData { .. };
    geometry::build_cylinder(spout, 0.034, 0.022, 0.13, 10, 0.008);
    for vi in spout.verts.len { spout.verts[vi].color = [88, 104, 86, 240]; } // Aged verdigris bronze!
    for sp in 8 {
        let sa = (sp / 8.0) * TAU;
        let q_x = float4 { sin(PI * 0.25), 0.0, 0.0, cos(PI * 0.25) };
        let sp_ya: f32 = (PI * 0.5 - sa) * 0.5;
        let q_y = float4 { 0.0, sin(sp_ya), 0.0, cos(sp_ya) };
        let q = float4 {
            q_y.w * q_x.x + q_y.x * q_x.w + q_y.y * q_x.z - q_y.z * q_x.y,
            q_y.w * q_x.y - q_y.x * q_x.z + q_y.y * q_x.w + q_y.z * q_x.x,
            q_y.w * q_x.z + q_y.x * q_x.y - q_y.y * q_x.x + q_y.z * q_x.w,
            q_y.w * q_x.w - q_y.x * q_x.x - q_y.y * q_x.y - q_y.z * q_x.z,
        };
        append_rotated(out, spout, float3 { cos(sa) * 0.96, 2.08, sin(sa) * 0.96 }, q);
    }
    var b_fin = geometry::MeshData { .. };
    geometry::build_cylinder(b_fin, 0.048, 0.020, 0.22, 12, 0.01);
    for vi in b_fin.verts.len { b_fin.verts[vi].color = [82, 98, 78, 245]; }
    geometry::append_transformed(out, b_fin, float3 { 0.0, 2.70, 0.0 });
    geometry::compute_tangents(out);
}

// 11. Continuous Glistening Parabolic Fountain Water Jets + Aerated Impact Splash Crowns (ZERO sub-pixel dashed lines!)
fn build_water_arcs(out: geometry::MeshData&, upper_r: f32 = 0.94, upper_y: f32 = 2.10, lower_y: f32 = 0.58, strands: i64 = 8) {
    geometry::clear(out);
    let sn = clamp(strands, 4, 16);
    let segs: i64 = 20;
    let ring_n: i64 = 10;

    for s in sn {
        let ang = (s as f32 / sn) * TAU;
        let radial = float3 { cos(ang), 0.0, sin(ang) };
        let tang = float3 { -sin(ang), 0.0, cos(ang) };
        let base = out.verts.len as u32;
        for k in segs + 1 {
            let t = k as f32 / segs;
            let r_pos = upper_r + 0.04 + t * 0.36;
            let y_pos = upper_y + 0.07 * t - (upper_y - lower_y + 0.07) * t * t;
            let center = float3 { radial.x * r_pos, y_pos, radial.z * r_pos };
            let dr = 0.36;
            let dy = 0.07 - 2.0 * (upper_y - lower_y + 0.07) * t;
            let fwd = safe_norm(float3 { radial.x * dr, dy, radial.z * dr }, float3 { 0.0, -1.0, 0.0 });
            let n_out = safe_norm(cross(tang, fwd), radial);
            // Full-bodied continuous sunlit parabolic water stream widening into aerated spray toward impact!
            let ripple = 0.0045 * sin(t * 28.0 + s * 1.7) + 0.0025 * cos(t * 48.0 - s * 2.3);
            let tube_r = max(0.018, 0.024 + t * 0.022 + ripple);
            for j in ring_n + 1 {
                let u = j as f32 / ring_n;
                let th = u * TAU;
                let off = tang * float3 { cos(th) * tube_r, cos(th) * tube_r, cos(th) * tube_r }
                        + n_out * float3 { sin(th) * tube_r, sin(th) * tube_r, sin(th) * tube_r };
                out.verts.push(geometry::MeshVertex {
                    pos: center + off,
                    normal: safe_norm(off, n_out),
                    uv: float2 { u, t * 3.0 },
                    color: [248, 253, 255, 255],
                    ..
                });
            }
        }
        let stride = (ring_n + 1) as u32;
        for k in segs {
            for j in ring_n {
                let a = base + (k as u32) * stride + (j as u32);
                let b = a + 1;
                let c = a + stride + 1;
                let d = a + stride;
                push_quad(out, a, d, c, b);
            }
        }
        // Sculpted aerated white splash crown & spray skirt right where each stream impacts the basin!
        let ix = radial.x * (upper_r + 0.40);
        let iz = radial.z * (upper_r + 0.40);
        var crown = geometry::MeshData { .. };
        let cr: f32[5] = [0.028, 0.085, 0.145, 0.175, 0.060];
        let cy: f32[5] = [0.00,  0.03,  0.09,  0.04,  0.00];
        geometry::build_lathe(crown, cr[..], cy[..], 12);
        for vi in crown.verts.len { crown.verts[vi].color = [252, 255, 255, 255]; }
        geometry::append_transformed(out, crown, float3 { ix, lower_y - 0.01, iz });
    }

    // Full-bodied shimmering central top plume + 10 continuous arching upper streams!
    var plume_core = geometry::MeshData { .. };
    geometry::build_cylinder(plume_core, 0.038, 0.068, 0.34, 12, 0.012);
    geometry::append_transformed(out, plume_core, float3 { 0.0, 2.96, 0.0 });
    let top_sn: i64 = 10;
    for s in top_sn {
        let ang = (s as f32 / top_sn) * TAU + 0.35;
        let radial = float3 { cos(ang), 0.0, sin(ang) };
        let tang = float3 { -sin(ang), 0.0, cos(ang) };
        let base = out.verts.len as u32;
        for k in 14 + 1 {
            let t = k as f32 / 14.0;
            let r_pos = 0.02 + t * 0.56;
            let y_pos = 2.74 + 1.55 * t - 2.22 * t * t;
            let center = float3 { radial.x * r_pos, y_pos, radial.z * r_pos };
            let dr = 0.56;
            let dy = 1.55 - 4.44 * t;
            let fwd = safe_norm(float3 { radial.x * dr, dy, radial.z * dr }, float3 { 0.0, 1.0, 0.0 });
            let n_out = safe_norm(cross(tang, fwd), radial);
            let tube_r = 0.018 + 0.014 * t;
            for j in ring_n + 1 {
                let u = j as f32 / ring_n;
                let th = u * TAU;
                let off = tang * float3 { cos(th) * tube_r, cos(th) * tube_r, cos(th) * tube_r }
                        + n_out * float3 { sin(th) * tube_r, sin(th) * tube_r, sin(th) * tube_r };
                out.verts.push(geometry::MeshVertex {
                    pos: center + off,
                    normal: safe_norm(off, n_out),
                    uv: float2 { u, t * 2.5 },
                    color: [248, 253, 255, 255],
                    ..
                });
            }
        }
        let stride = (ring_n + 1) as u32;
        for k in 14 {
            for j in ring_n {
                let a = base + (k as u32) * stride + (j as u32);
                let b = a + 1;
                let c = a + stride + 1;
                let d = a + stride;
                push_quad(out, a, d, c, b);
            }
        }
    }
    geometry::compute_tangents(out);
}

// 12. Full-Scale European Café Bistro Set (Draped Linen Tablecloth + Espresso Cups/Saucers/Carafe + Bentwood Slatted Chairs!).
fn build_cafe_bistro(out: geometry::MeshData&) {
    geometry::clear(out);
    // Cast-iron pedestal base + flared feet
    var col = geometry::MeshData { .. };
    geometry::build_cylinder(col, 0.045, 0.036, 0.38, 12, 0.008);
    for i in col.verts.len { col.verts[i].color = [42, 42, 46, 235]; }
    geometry::append_transformed(out, col, float3 { 0.0, 0.39, 0.0 });
    var foot = geometry::MeshData { .. };
    geometry::build_cylinder(foot, 0.28, 0.12, 0.04, 16, 0.012);
    for i in foot.verts.len { foot.verts[i].color = [42, 42, 46, 235]; }
    geometry::append_transformed(out, foot, float3 { 0.0, 0.04, 0.0 });

    // Full human-scale round tabletop with draped ivory linen tablecloth overhang!
    var cloth = geometry::MeshData { .. };
    let cr: f32[7] = [0.0, 0.56, 0.58, 0.60, 0.59, 0.56, 0.0];
    let cy: f32[7] = [0.79, 0.79, 0.77, 0.58, 0.57, 0.74, 0.74];
    geometry::build_lathe(cloth, cr[..], cy[..], 28);
    for i in cloth.verts.len { cloth.verts[i].color = [245, 238, 224, 250]; }
    geometry::append_transformed(out, cloth, float3 { 0.0, 0.0, 0.0 });

    // Café tableware: 2 porcelain espresso cups + saucers + tall wine/water carafe!
    var saucer = geometry::MeshData { .. };
    geometry::build_cylinder(saucer, 0.085, 0.065, 0.012, 14, 0.004);
    for i in saucer.verts.len { saucer.verts[i].color = [252, 250, 246, 255]; }
    var cup = geometry::MeshData { .. };
    geometry::build_cylinder(cup, 0.044, 0.036, 0.042, 12, 0.006);
    for i in cup.verts.len { cup.verts[i].color = [248, 246, 242, 255]; }
    geometry::append_transformed(out, saucer, float3 { -0.26, 0.802,  0.08 });
    geometry::append_transformed(out, cup,    float3 { -0.26, 0.844,  0.08 });
    geometry::append_transformed(out, saucer, float3 {  0.25, 0.802, -0.10 });
    geometry::append_transformed(out, cup,    float3 {  0.25, 0.844, -0.10 });
    var carafe = geometry::MeshData { .. };
    let vr: f32[7] = [0.0, 0.058, 0.064, 0.034, 0.042, 0.036, 0.0];
    let vy: f32[7] = [0.79, 0.79, 0.88, 0.99, 1.05, 1.05, 1.04];
    geometry::build_lathe(carafe, vr[..], vy[..], 14);
    for i in carafe.verts.len { carafe.verts[i].color = [185, 215, 225, 245]; }
    geometry::append_transformed(out, carafe, float3 { 0.02, 0.0, -0.05 });

    // Two full-scale bentwood & wrought-iron bistro chairs with slatted curved backrests + warm cushions!
    var seat = geometry::MeshData { .. };
    geometry::build_cylinder(seat, 0.25, 0.25, 0.028, 18, 0.012);
    for i in seat.verts.len { seat.verts[i].color = [148, 86, 48, 240]; }
    var leg = geometry::MeshData { .. };
    geometry::build_cylinder(leg, 0.018, 0.015, 0.24, 8, 0.004);
    for i in leg.verts.len { leg.verts[i].color = [40, 40, 44, 235]; }
    var post = geometry::MeshData { .. };
    geometry::build_cylinder(post, 0.015, 0.014, 0.25, 8, 0.004);
    for i in post.verts.len { post.verts[i].color = [40, 40, 44, 235]; }
    var slat = geometry::MeshData { .. };
    geometry::build_bevel_box(slat, float3 { 0.016, 0.042, 0.22 }, 0.006, 1);
    for i in slat.verts.len { slat.verts[i].color = [148, 86, 48, 240]; }

    for side in 2 {
        let sx: f32 = if side == 0 { -0.92 } else { 0.92 };
        let b_off: f32 = if side == 0 { -0.22 } else { 0.22 };
        geometry::append_transformed(out, seat, float3 { sx, 0.48, 0.0 });
        geometry::append_transformed(out, post, float3 { sx + b_off, 0.72, -0.19 });
        geometry::append_transformed(out, post, float3 { sx + b_off, 0.72,  0.19 });
        geometry::append_transformed(out, slat, float3 { sx + b_off, 0.70,  0.0 });
        geometry::append_transformed(out, slat, float3 { sx + b_off, 0.86,  0.0 });
        geometry::append_transformed(out, leg, float3 { sx - 0.16, 0.24, -0.16 });
        geometry::append_transformed(out, leg, float3 { sx + 0.16, 0.24, -0.16 });
        geometry::append_transformed(out, leg, float3 { sx - 0.16, 0.24,  0.16 });
        geometry::append_transformed(out, leg, float3 { sx + 0.16, 0.24,  0.16 });
    }
    geometry::compute_tangents(out);
}

// 13. Sculpted Flared Terracotta Amphora Planter Pot with thick rolled collar rim & dark potting soil bed!
fn build_planter_pot(out: geometry::MeshData&, radius: f32 = 0.36, height: f32 = 0.52) {
    let r = max(0.12, radius);
    let h = max(0.18, height);
    let pr: f32[12] = [0.0, r * 0.60, r * 0.68, r * 0.90, r * 0.97, r * 1.04, r * 1.06, r * 1.01, r * 0.90, r * 0.86, r * 0.84, 0.0];
    let py: f32[12] = [0.0, 0.0, h * 0.14, h * 0.58, h * 0.80, h * 0.86, h * 0.95, h, h, h * 0.88, h * 0.86, h * 0.86];
    geometry::build_lathe(out, pr[..], py[..], 32);
    for i in out.verts.len {
        let p = out.verts[i].pos;
        if p.y > h * 0.82 && p.y < h * 0.92 && sqrt(p.x * p.x + p.z * p.z) < r * 0.87 {
            out.verts[i].color = [48, 34, 24, 210];
        }
    }
}

// 14. High-Craft Highway W-Beam Guardrail (Corrugated Rail + Offset Spacer Blocks + Splice Plates + Hex Bolts + Reflectors!).
fn build_guardrail(out: geometry::MeshData&, length: f32 = 4.5) {
    geometry::clear(out);
    let hl = max(1.0, length * 0.5);
    var rib = geometry::MeshData { .. };
    geometry::build_bevel_box(rib, float3 { 0.048, 0.072, hl }, 0.018, 1);
    geometry::append_transformed(out, rib, float3 { 0.05, 0.65, 0.0 });
    geometry::append_transformed(out, rib, float3 { 0.05, 0.47, 0.0 });
    var web = geometry::MeshData { .. };
    geometry::build_bevel_box(web, float3 { 0.022, 0.16, hl }, 0.01, 1);
    geometry::append_transformed(out, web, float3 { 0.018, 0.56, 0.0 });

    // Splice overlap plates & hex bolt heads at joints!
    var splice = geometry::MeshData { .. };
    geometry::build_bevel_box(splice, float3 { 0.056, 0.16, 0.11 }, 0.008, 1);
    geometry::append_transformed(out, splice, float3 { 0.045, 0.56, -hl + 0.12 });
    geometry::append_transformed(out, splice, float3 { 0.045, 0.56,  hl - 0.12 });
    var bolt = geometry::MeshData { .. };
    geometry::build_cylinder(bolt, 0.014, 0.014, 0.018, 6, 0.003);
    let q_z = float4 { 0.0, 0.0, sin(PI * 0.25), cos(PI * 0.25) };

    // 3 heavy I-beam steel posts + wooden/steel offset spacer blocks + orange retro-reflective tabs!
    var post = geometry::MeshData { .. };
    geometry::build_bevel_box(post, float3 { 0.048, 0.44, 0.058 }, 0.012, 1);
    for i in post.verts.len { post.verts[i].color = [148, 146, 142, 225]; }
    var spacer = geometry::MeshData { .. };
    geometry::build_bevel_box(spacer, float3 { 0.055, 0.14, 0.068 }, 0.010, 1);
    for i in spacer.verts.len { spacer.verts[i].color = [115, 110, 102, 210]; }
    var refl = geometry::MeshData { .. };
    geometry::build_bevel_box(refl, float3 { 0.012, 0.038, 0.026 }, 0.003, 1);
    for i in refl.verts.len { refl.verts[i].color = [245, 135, 32, 255]; }

    let pz: f32[3] = [-hl * 0.72, 0.0, hl * 0.72];
    for pi in 3 {
        let z = pz[pi];
        geometry::append_transformed(out, post,   float3 { -0.09, 0.36, z });
        geometry::append_transformed(out, spacer, float3 { -0.02, 0.56, z });
        append_rotated(out, bolt, float3 { 0.095, 0.64, z }, q_z);
        append_rotated(out, bolt, float3 { 0.095, 0.48, z }, q_z);
        geometry::append_transformed(out, refl,  float3 { 0.092, 0.56, z });
    }
    geometry::compute_tangents(out);
}

// 15. WRC Rally Car Interior: Tubular Roll Cage + Twin Bolstered Bucket Seats + Dashboard + 3-Spoke Steering Wheel!
fn build_car_interior(out: geometry::MeshData&) {
    geometry::clear(out);
    // Slim padded matte-anthracite FIA steel roll cage (subtly tucked inside tinted greenhouse — zero thick grey pipes!)
    let cg_start = out.verts.len;
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -1.0 } else { 1.0 };
        geometry::push_branch_tube(out, float3 { sx * 0.62, 0.44, -0.58 }, float3 { sx * 0.56, 1.225, -0.56 }, 0.015, 0.015, 8, 0.72, 0.80);
        geometry::push_branch_tube(out, float3 { sx * 0.56, 1.225, -0.56 }, float3 { sx * 0.56, 1.215,  0.54 }, 0.014, 0.014, 8, 0.72, 0.80);
        geometry::push_branch_tube(out, float3 { sx * 0.56, 1.215,  0.54 }, float3 { sx * 0.72, 0.78,   0.92 }, 0.014, 0.014, 8, 0.72, 0.80);
        geometry::push_branch_tube(out, float3 { sx * 0.56, 1.205, -0.58 }, float3 { sx * 0.50, 0.72,  -1.22 }, 0.014, 0.014, 8, 0.68, 0.76);
        geometry::push_branch_tube(out, float3 { sx * 0.68, 0.56,   0.46 }, float3 { sx * 0.62, 0.84,  -0.54 }, 0.014, 0.014, 8, 0.65, 0.72);
    }
    geometry::push_branch_tube(out, float3 { -0.56, 1.225, -0.56 }, float3 { 0.56, 1.225, -0.56 }, 0.015, 0.015, 8, 0.76, 0.76);
    geometry::push_branch_tube(out, float3 { -0.56, 1.215,  0.54 }, float3 { 0.56, 1.215,  0.54 }, 0.014, 0.014, 8, 0.76, 0.76);
    geometry::push_branch_tube(out, float3 { -0.56, 1.205, -0.56 }, float3 { 0.56, 0.56,  -0.56 }, 0.014, 0.014, 8, 0.72, 0.72);
    for vi in cg_start..out.verts.len { out.verts[vi].color = [46, 48, 54, 235]; }

    // Twin sculpted carbon bucket seats + realistic FIA dark-carbon racing helmets with chin-bar, iridium visor & HANS collar!
    var s_back = geometry::MeshData { .. };
    geometry::build_bevel_box(s_back, float3 { 0.18, 0.28, 0.055 }, 0.025, 2);
    for i in s_back.verts.len { s_back.verts[i].color = [22, 22, 26, 220]; }
    var s_head = geometry::MeshData { .. };
    geometry::build_bevel_box(s_head, float3 { 0.145, 0.095, 0.068 }, 0.028, 2);
    for i in s_head.verts.len { s_head.verts[i].color = [26, 26, 30, 225]; }
    var helm = geometry::MeshData { .. };
    geometry::build_uv_sphere(helm, float3 { 0.104, 0.112, 0.128 }, 14, 18);
    for i in helm.verts.len {
        let p = helm.verts[i].pos;
        if p.z > 0.055 && p.y > -0.022 && p.y < 0.044 {
            helm.verts[i].color = [14, 18, 26, 255]; // Dark iridium wrap-around visor!
        } else if p.y < -0.022 && p.z > 0.03 {
            helm.verts[i].color = [28, 30, 34, 245]; // Sculpted dark matte carbon chin bar & mic boom!
        } else if abs(p.x) < 0.022 && p.y > 0.02 {
            helm.verts[i].color = [176, 22, 18, 255]; // Crimson motorsport crown stripe!
        } else {
            helm.verts[i].color = [44, 46, 52, 250]; // Matte exposed carbon FIA helmet shell (no bald white balls!)
        }
    }
    var hans = geometry::MeshData { .. };
    geometry::build_torus(hans, 0.092, 0.020, 14, 8);
    for i in hans.verts.len { hans.verts[i].color = [24, 24, 28, 240]; }
    var torso = geometry::MeshData { .. };
    geometry::build_bevel_box(torso, float3 { 0.16, 0.20, 0.09 }, 0.055, 2);
    for i in torso.verts.len { torso.verts[i].color = [28, 30, 36, 235]; }
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -0.34 } else { 0.34 };
        geometry::append_transformed(out, s_back, float3 { sx, 0.75, -0.40 });
        geometry::append_transformed(out, s_head, float3 { sx, 1.02, -0.42 });
        geometry::append_transformed(out, torso,  float3 { sx, 0.76, -0.26 });
        geometry::append_transformed(out, hans,   float3 { sx, 0.92, -0.24 });
        let hy: f32 = if sgn_i == 1 { 1.035 } else { 1.010 };
        geometry::append_transformed(out, helm,   float3 { sx, hy,   -0.22 });
    }

    // Low-profile matte dashboard cowl + 3-spoke rally steering wheel + sequential shifter lever!
    var dash = geometry::MeshData { .. };
    geometry::build_bevel_box(dash, float3 { 0.64, 0.10, 0.22 }, 0.03, 1);
    for i in dash.verts.len { dash.verts[i].color = [22, 22, 26, 220]; }
    geometry::append_transformed(out, dash, float3 { 0.0, 0.76, 0.62 });
    var wheel = geometry::MeshData { .. };
    geometry::build_torus(wheel, 0.145, 0.016, 18, 8);
    for i in wheel.verts.len { wheel.verts[i].color = [36, 36, 40, 235]; }
    let sw_a: f32 = 0.61;
    let q_sw = float4 { sin(sw_a), 0.0, 0.0, cos(sw_a) };
    append_rotated(out, wheel, float3 { 0.32, 0.87, 0.30 }, q_sw);
    let sh_s = out.verts.len;
    geometry::push_branch_tube(out, float3 { 0.04, 0.56, 0.12 }, float3 { 0.08, 0.92, 0.18 }, 0.012, 0.010, 6, 0.90, 0.95);
    for vi in sh_s..out.verts.len { out.verts[vi].color = [185, 190, 198, 245]; }
    geometry::compute_tangents(out);
}

// 16. WRC Rally Corner Chevron Arrow Sign & Steel Mounting Post (authentic motorsport stage storytelling!).
fn build_rally_sign(out: geometry::MeshData&) {
    geometry::clear(out);
    var post = geometry::MeshData { .. };
    geometry::build_cylinder(post, 0.032, 0.032, 0.72, 10, 0.005);
    for i in post.verts.len { post.verts[i].color = [155, 158, 164, 235]; }
    geometry::append_transformed(out, post, float3 { 0.0, 0.68, -0.03 });

    // Bright yellow reflective backing board
    var board = geometry::MeshData { .. };
    geometry::build_bevel_box(board, float3 { 0.34, 0.26, 0.014 }, 0.008, 1);
    for i in board.verts.len { board.verts[i].color = [248, 202, 24, 255]; }
    geometry::append_transformed(out, board, float3 { 0.0, 1.24, 0.0 });

    // Bold black raised chevron arrow bars pointing right/left along the curve!
    var bar = geometry::MeshData { .. };
    geometry::build_bevel_box(bar, float3 { 0.16, 0.048, 0.008 }, 0.003, 1);
    for i in bar.verts.len { bar.verts[i].color = [20, 20, 22, 255]; }
    let qa_u: f32 = -0.36;
    let qa_d: f32 = 0.36;
    let q_u = float4 { 0.0, 0.0, sin(qa_u), cos(qa_u) };
    let q_d = float4 { 0.0, 0.0, sin(qa_d), cos(qa_d) };
    append_rotated(out, bar, float3 { -0.02, 1.32, 0.015 }, q_u);
    append_rotated(out, bar, float3 { -0.02, 1.16, 0.015 }, q_d);
    append_rotated(out, bar, float3 {  0.14, 1.32, 0.015 }, q_u);
    append_rotated(out, bar, float3 {  0.14, 1.16, 0.015 }, q_d);
    geometry::compute_tangents(out);
}

// 17. Wild 3D Arching Roadside Forest Grass & Sedge Clump (28 tapering curved blades — kills bare dirt banks!).
fn build_grass_tuft(out: geometry::MeshData&, radius: f32 = 0.55, height: f32 = 0.48, seed_in: u32 = 77) {
    geometry::clear(out);
    var seed = hash_u32(seed_in + 4099);
    let r = max(0.15, radius);
    let h = max(0.15, height);
    let blades: i64 = 28;
    for b in blades {
        let ang = (b as f32 / blades) * TAU + (rand01(seed) - 0.5) * 0.45;
        let off_r = r * 0.42 * sqrt(rand01(seed));
        let root = float3 { cos(ang) * off_r, -0.03, sin(ang) * off_r };
        let radial = float3 { cos(ang), 0.0, sin(ang) };
        let tang = float3 { -sin(ang), 0.0, cos(ang) };
        let blen = h * (0.62 + rand01(seed) * 0.68);
        let bw = 0.022 + rand01(seed) * 0.016;
        let lean = 0.35 + rand01(seed) * 0.55;
        let droop = blen * (0.28 + rand01(seed) * 0.30);
        let segs: i64 = 3;
        let base = out.verts.len as u32;
        let hv = 0.78 + rand01(seed) * 0.38;
        for s in segs + 1 {
            let t = s as f32 / segs;
            let p_c = root + float3 {
                radial.x * blen * lean * t,
                blen * t - droop * t * t,
                radial.z * blen * lean * t,
            };
            let w = bw * (1.0 - t * 0.90);
            let nrm = safe_norm(float3 { radial.x * 0.35, 0.92, radial.z * 0.35 }, float3 { 0.0, 1.0, 0.0 });
            let rc = ao_u8(clamp(hv * (0.45 + 0.55 * t) * 0.88, 0.30, 1.0));
            let gc = ao_u8(clamp(hv * (0.50 + 0.55 * t) * 1.04, 0.38, 1.0));
            let bc = ao_u8(clamp(hv * (0.35 + 0.45 * t) * 0.68, 0.20, 1.0));
            let ao = clamp(0.32 + 0.68 * t, 0.28, 1.0);
            out.verts.push(geometry::MeshVertex {
                pos: p_c - tang * float3 { w, w, w }, normal: nrm, uv: float2 { 0.0, t },
                color: [rc, gc, bc, ao_u8(ao)], ..
            });
            out.verts.push(geometry::MeshVertex {
                pos: p_c + tang * float3 { w, w, w }, normal: nrm, uv: float2 { 1.0, t },
                color: [rc, gc, bc, ao_u8(ao)], ..
            });
        }
        for s in segs {
            let a = base + (s as u32) * 2;
            push_quad(out, a, a + 1, a + 3, a + 2);
            push_quad(out, a, a + 2, a + 3, a + 1); // Double-sided visible from every angle!
        }
    }
    geometry::compute_tangents(out);
}

// 18. Weathered Mossy Fallen Forest Timber Log with Root Flare & Snapped Branch Stubs!
fn build_fallen_log(out: geometry::MeshData&, length: f32 = 2.8, radius: f32 = 0.22, seed_in: u32 = 91) {
    geometry::clear(out);
    let hl = max(0.5, length * 0.5);
    let r = max(0.06, radius);
    geometry::push_branch_tube(out, float3 { -hl, r * 0.72, 0.0 }, float3 { -hl * 0.35, r * 0.78, 0.06 }, r * 1.18, r * 0.96, 14, 0.70, 0.80);
    geometry::push_branch_tube(out, float3 { -hl * 0.35, r * 0.78, 0.06 }, float3 { hl * 0.35, r * 0.76, 0.05 }, r * 0.96, r * 0.86, 14, 0.80, 0.80);
    geometry::push_branch_tube(out, float3 { hl * 0.35, r * 0.76, 0.05 }, float3 { hl, r * 0.62, -0.05 }, r * 0.86, r * 0.68, 14, 0.80, 0.70);
    geometry::push_branch_tube(out, float3 { -hl * 0.52, r * 0.82, 0.02 }, float3 { -hl * 0.30, r * 1.95, 0.34 }, r * 0.34, r * 0.14, 8, 0.75, 0.85);
    geometry::push_branch_tube(out, float3 {  hl * 0.18, r * 0.76, 0.04 }, float3 {  hl * 0.42, r * 1.65, -0.28 }, r * 0.28, r * 0.10, 8, 0.75, 0.85);
    geometry::push_branch_tube(out, float3 { -hl * 0.10, r * 0.78, 0.05 }, float3 {  hl * 0.04, r * 1.48, 0.26 }, r * 0.22, r * 0.09, 8, 0.75, 0.85);
    geometry::compute_tangents(out);
}

// 19. Sculpted Pixar-Grade Hero Plaza Critter Mascot (Muzzle, Cheeks, Glossy Eyes + Catchlights, Ears, 3-Toed Paws, Tail & Brass Bell!).
fn build_critter(out: geometry::MeshData&) {
    geometry::clear(out);
    // Plush warm chestnut-caramel teardrop body + cream soft belly patch!
    var body = geometry::MeshData { .. };
    geometry::build_uv_sphere(body, float3 { 0.34, 0.40, 0.31 }, 18, 24);
    for i in body.verts.len {
        let p = body.verts[i].pos;
        if p.z > 0.14 && abs(p.x) < 0.20 && p.y > -0.26 && p.y < 0.22 {
            body.verts[i].color = [248, 224, 186, 250]; // Warm cream plush belly!
        } else {
            body.verts[i].color = [212, 144, 92, 248];
        }
    }
    geometry::append_transformed(out, body, float3 { 0.0, 0.48, 0.0 });

    // Slightly tilted expressive round head with soft warm peach cheek blush baked organically into head fur + sculpted 3D fur-tuft ruffs!
    let tx: f32 = 0.06; let ty: f32 = -0.08; let tz: f32 = 0.05;
    let q_tilt = float4 { sin(tx), sin(ty), sin(tz), 0.994 };
    var head = geometry::MeshData { .. };
    geometry::build_uv_sphere(head, float3 { 0.31, 0.29, 0.29 }, 18, 24);
    for i in head.verts.len {
        let p = head.verts[i].pos;
        // Soft gradual rosy-peach cheek warmth blended organically into plush head fur (zero painted sticker discs!)
        let dl = length(p - float3 { -0.175, -0.05, 0.22 });
        let dr = length(p - float3 {  0.175, -0.05, 0.22 });
        let blush = clamp(1.0 - min(dl, dr) / 0.14, 0.0, 1.0);
        let br = ao_u8((218.0 + blush * 26.0) / 255.0);
        let bg = ao_u8((150.0 + blush * 10.0) / 255.0);
        let bb = ao_u8((98.0  + blush * 26.0) / 255.0);
        head.verts[i].color = [br, bg, bb, 252];
    }
    append_rotated(out, head, float3 { 0.0, 1.02, 0.04 }, q_tilt);

    // Sculpted 3D plush cheek fur-tuft ruffs breaking the sphere silhouette organically like Pixar CRITTERZ!
    var ruff = geometry::MeshData { .. };
    geometry::build_uv_sphere(ruff, float3 { 0.072, 0.046, 0.052 }, 8, 10);
    for i in ruff.verts.len { ruff.verts[i].color = [224, 156, 104, 250]; }
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -1.0 } else { 1.0 };
        let qr1 = float4 { 0.0, 0.0, sin(sx * -0.30), cos(sx * -0.30) };
        let qr2 = float4 { 0.0, 0.0, sin(sx *  0.12), cos(sx *  0.12) };
        let qr3 = float4 { 0.0, 0.0, sin(sx *  0.38), cos(sx *  0.38) };
        append_rotated(out, ruff, float3 { sx * 0.295, 0.99, 0.06 }, qr1);
        append_rotated(out, ruff, float3 { sx * 0.305, 0.93, 0.08 }, qr2);
        append_rotated(out, ruff, float3 { sx * 0.265, 0.87, 0.10 }, qr3);
    }

    var muzzle = geometry::MeshData { .. };
    geometry::build_uv_sphere(muzzle, float3 { 0.132, 0.092, 0.112 }, 12, 16);
    for i in muzzle.verts.len { muzzle.verts[i].color = [248, 228, 194, 255]; }
    geometry::append_transformed(out, muzzle, float3 { 0.0, 0.95, 0.27 });

    // Glossy button nose + Sculpted 3D Pixar Smile (plump twin upper lip pads + warm open mouth recess + cute pink tongue!)
    var nose = geometry::MeshData { .. };
    geometry::build_uv_sphere(nose, float3 { 0.044, 0.030, 0.036 }, 10, 14);
    for i in nose.verts.len { nose.verts[i].color = [32, 24, 22, 255]; }
    geometry::append_transformed(out, nose, float3 { 0.0, 0.996, 0.376 });
    var lip_pad = geometry::MeshData { .. };
    geometry::build_uv_sphere(lip_pad, float3 { 0.048, 0.034, 0.038 }, 10, 12);
    for i in lip_pad.verts.len { lip_pad.verts[i].color = [252, 234, 202, 255]; }
    geometry::append_transformed(out, lip_pad, float3 { -0.040, 0.946, 0.358 });
    geometry::append_transformed(out, lip_pad, float3 {  0.040, 0.946, 0.358 });
    var m_cav = geometry::MeshData { .. };
    geometry::build_uv_sphere(m_cav, float3 { 0.046, 0.034, 0.024 }, 10, 12);
    for i in m_cav.verts.len { m_cav.verts[i].color = [74, 24, 26, 255]; }
    geometry::append_transformed(out, m_cav, float3 { 0.0, 0.916, 0.352 });
    var tongue = geometry::MeshData { .. };
    geometry::build_uv_sphere(tongue, float3 { 0.030, 0.018, 0.024 }, 8, 10);
    for i in tongue.verts.len { tongue.verts[i].color = [238, 118, 128, 255]; }
    geometry::append_transformed(out, tongue, float3 { 0.0, 0.906, 0.366 });
    // Soft overlapping rounded Pixar plush head-fur curls nestled organically into crown!
    var tuft_c = geometry::MeshData { .. };
    geometry::build_uv_sphere(tuft_c, float3 { 0.046, 0.060, 0.048 }, 10, 12);
    for i in tuft_c.verts.len { tuft_c.verts[i].color = [226, 158, 106, 252]; }
    let t_q1 = float4 { 0.14, 0.0, 0.24, 0.960 };
    let t_q2 = float4 { 0.16, 0.0, -0.20, 0.966 };
    append_rotated(out, tuft_c, float3 { -0.038, 1.305, 0.065 }, t_q1);
    geometry::append_transformed(out, tuft_c, float3 {  0.006, 1.324, 0.058 });
    append_rotated(out, tuft_c, float3 {  0.050, 1.300, 0.062 }, t_q2);

    // Layered expressive glossy eyes (warm amber-hazel iris + deep glossy pupil + recessed plush upper eyelid rim!)
    var iris = geometry::MeshData { .. };
    geometry::build_uv_sphere(iris, float3 { 0.056, 0.064, 0.048 }, 12, 16);
    for i in iris.verts.len {
        let p = iris.verts[i].pos;
        let r_p = sqrt(p.x * p.x + p.y * p.y);
        if p.z > 0.015 && r_p < 0.036 {
            iris.verts[i].color = [12, 10, 14, 255]; // Deep obsidian pupil
        } else if p.z > 0.010 && r_p < 0.052 {
            iris.verts[i].color = [96, 52, 22, 255]; // Warm chestnut-amber iris ring
        } else {
            iris.verts[i].color = [242, 238, 230, 250];
        }
    }
    var glint = geometry::MeshData { .. };
    geometry::build_uv_sphere(glint, float3 { 0.011, 0.011, 0.008 }, 8, 10);
    for i in glint.verts.len { glint.verts[i].color = [255, 255, 255, 255]; }
    let br_s = out.verts.len;
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -1.0 } else { 1.0 };
        geometry::append_transformed(out, iris,   float3 { sx * 0.125, 1.07, 0.270 });
        geometry::append_transformed(out, glint,  float3 { sx * 0.125 + 0.014, 1.088, 0.314 });
        // Recessed upper eyelid brow crease grounding eyes organically into the plush head!
        let lid_a = out.verts.len;
        geometry::push_branch_tube(out, float3 { sx * 0.074, 1.108, 0.288 }, float3 { sx * 0.126, 1.132, 0.296 }, 0.015, 0.016, 7, 0.72, 0.76);
        geometry::push_branch_tube(out, float3 { sx * 0.126, 1.132, 0.296 }, float3 { sx * 0.178, 1.102, 0.278 }, 0.016, 0.013, 7, 0.76, 0.72);
        for vi in lid_a..out.verts.len { out.verts[vi].color = [178, 114, 68, 230]; }
        // Expressive cheerful arched eyebrows!
        let br_a = out.verts.len;
        geometry::push_branch_tube(out, float3 { sx * 0.072, 1.158, 0.285 }, float3 { sx * 0.130, 1.176, 0.280 }, 0.014, 0.013, 7, 0.96, 0.98);
        geometry::push_branch_tube(out, float3 { sx * 0.130, 1.176, 0.280 }, float3 { sx * 0.184, 1.148, 0.258 }, 0.013, 0.010, 7, 0.96, 0.98);
        for vi in br_a..out.verts.len { out.verts[vi].color = [132, 78, 44, 252]; }
        // Delicate 2-segment curved tapered whiskers (zero rigid straight wires!)
        let wh_a = out.verts.len;
        geometry::push_branch_tube(out, float3 { sx * 0.105, 0.964, 0.335 }, float3 { sx * 0.185, 0.974, 0.326 }, 0.0036, 0.0022, 5, 0.98, 0.98);
        geometry::push_branch_tube(out, float3 { sx * 0.185, 0.974, 0.326 }, float3 { sx * 0.248, 0.962, 0.305 }, 0.0022, 0.0010, 5, 0.98, 0.98);
        geometry::push_branch_tube(out, float3 { sx * 0.108, 0.942, 0.335 }, float3 { sx * 0.185, 0.938, 0.324 }, 0.0036, 0.0022, 5, 0.98, 0.98);
        geometry::push_branch_tube(out, float3 { sx * 0.185, 0.938, 0.324 }, float3 { sx * 0.244, 0.916, 0.302 }, 0.0022, 0.0010, 5, 0.98, 0.98);
        for vi in wh_a..out.verts.len { out.verts[vi].color = [88, 62, 48, 240]; }
    }
    let _br_keep = br_s;

    // Perky sculpted ears with warm soft pink inner hollows!
    var ear_out = geometry::MeshData { .. };
    geometry::build_uv_sphere(ear_out, float3 { 0.105, 0.175, 0.068 }, 12, 16);
    for i in ear_out.verts.len { ear_out.verts[i].color = [204, 136, 86, 248]; }
    var ear_in = geometry::MeshData { .. };
    geometry::build_uv_sphere(ear_in, float3 { 0.065, 0.12, 0.045 }, 10, 12);
    for i in ear_in.verts.len { ear_in.verts[i].color = [242, 168, 162, 250]; }
    let el_a: f32 = 0.14; let er_a: f32 = -0.16;
    let q_el = float4 { 0.0, 0.0, sin(el_a), cos(el_a) };
    let q_er = float4 { 0.0, 0.0, sin(er_a), cos(er_a) };
    append_rotated(out, ear_out, float3 { -0.22, 1.32, 0.02 }, q_el);
    append_rotated(out, ear_in,  float3 { -0.21, 1.31, 0.06 }, q_el);
    append_rotated(out, ear_out, float3 {  0.22, 1.31, 0.02 }, q_er);
    append_rotated(out, ear_in,  float3 {  0.21, 1.30, 0.06 }, q_er);

    // Seamless organic Pixar arms: matching rounded shoulder & elbow spheres bridge every bend with ZERO seam gaps!
    let arm_s = out.verts.len;
    geometry::push_branch_tube(out, float3 { -0.26, 0.66, 0.04 }, float3 { -0.35, 0.50, 0.10 }, 0.084, 0.072, 12, 0.94, 0.96);
    geometry::push_branch_tube(out, float3 { -0.35, 0.50, 0.10 }, float3 { -0.31, 0.36, 0.17 }, 0.072, 0.064, 12, 0.96, 0.98);
    geometry::push_branch_tube(out, float3 {  0.26, 0.66, 0.05 }, float3 {  0.39, 0.58, 0.12 }, 0.084, 0.072, 12, 0.94, 0.96);
    geometry::push_branch_tube(out, float3 {  0.39, 0.58, 0.12 }, float3 {  0.43, 0.74, 0.21 }, 0.072, 0.064, 12, 0.96, 0.98);
    for vi in arm_s..out.verts.len { out.verts[vi].color = [212, 144, 92, 248]; }
    var j_sh = geometry::MeshData { .. };
    geometry::build_uv_sphere(j_sh, float3 { 0.090, 0.090, 0.090 }, 10, 12);
    for i in j_sh.verts.len { j_sh.verts[i].color = [212, 144, 92, 248]; }
    geometry::append_transformed(out, j_sh, float3 { -0.26, 0.66, 0.04 });
    geometry::append_transformed(out, j_sh, float3 {  0.26, 0.66, 0.05 });
    var j_el = geometry::MeshData { .. };
    geometry::build_uv_sphere(j_el, float3 { 0.074, 0.074, 0.074 }, 10, 12);
    for i in j_el.verts.len { j_el.verts[i].color = [212, 144, 92, 248]; }
    geometry::append_transformed(out, j_el, float3 { -0.35, 0.50, 0.10 });
    geometry::append_transformed(out, j_el, float3 {  0.39, 0.58, 0.12 });
    var paw = geometry::MeshData { .. };
    geometry::build_uv_sphere(paw, float3 { 0.072, 0.066, 0.072 }, 10, 12);
    for i in paw.verts.len { paw.verts[i].color = [232, 174, 126, 252]; }
    geometry::append_transformed(out, paw, float3 { -0.31, 0.35, 0.18 });
    geometry::append_transformed(out, paw, float3 {  0.43, 0.76, 0.22 });

    // Smoothly sculpted plush flat-soled teardrop feet with strong grounded contact-shadow sole AO & integrated rounded toes!
    var foot = geometry::MeshData { .. };
    geometry::build_uv_sphere(foot, float3 { 0.146, 0.088, 0.215 }, 14, 18);
    for i in foot.verts.len {
        let fy = foot.verts[i].pos.y;
        if fy < -0.056 { foot.verts[i].pos.y = -0.056; }
        let sole_ao: u8 = if fy < -0.024 { 52 } else if fy < 0.01 { 148 } else { 242 };
        foot.verts[i].color = [196, 128, 80, sole_ao];
    }
    var toe = geometry::MeshData { .. };
    geometry::build_uv_sphere(toe, float3 { 0.048, 0.040, 0.058 }, 10, 12);
    for i in toe.verts.len {
        let ty = toe.verts[i].pos.y;
        if ty < -0.026 { toe.verts[i].pos.y = -0.026; }
        let t_ao: u8 = if ty < -0.010 { 64 } else { 246 };
        toe.verts[i].color = [214, 148, 100, t_ao];
    }
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -0.165 } else { 0.165 };
        geometry::append_transformed(out, foot, float3 { sx, 0.056, 0.065 });
        geometry::append_transformed(out, toe,  float3 { sx - 0.052, 0.028, 0.210 });
        geometry::append_transformed(out, toe,  float3 { sx,         0.030, 0.226 });
        geometry::append_transformed(out, toe,  float3 { sx + 0.052, 0.028, 0.210 });
    }
    var tail = geometry::MeshData { .. };
    geometry::build_uv_sphere(tail, float3 { 0.11, 0.11, 0.12 }, 10, 14);
    for i in tail.verts.len { tail.verts[i].color = [242, 214, 174, 248]; }
    geometry::append_transformed(out, tail, float3 { 0.0, 0.26, -0.32 });

    // Stitched crimson neckerchief collar + fluttering Mediterranean scarf tail + gleaming gold brass bell!
    var collar = geometry::MeshData { .. };
    geometry::build_torus(collar, 0.228, 0.040, 24, 12);
    for i in collar.verts.len { collar.verts[i].color = [196, 36, 40, 255]; }
    geometry::append_transformed(out, collar, float3 { 0.0, 0.79, 0.02 });
    let sc_s = out.verts.len;
    geometry::push_branch_tube(out, float3 { -0.05, 0.76, 0.23 }, float3 { -0.13, 0.61, 0.30 }, 0.036, 0.024, 8, 0.96, 0.98);
    geometry::push_branch_tube(out, float3 {  0.04, 0.76, 0.23 }, float3 {  0.11, 0.64, 0.29 }, 0.032, 0.022, 8, 0.96, 0.98);
    for vi in sc_s..out.verts.len { out.verts[vi].color = [208, 44, 46, 255]; }
    var bell = geometry::MeshData { .. };
    geometry::build_uv_sphere(bell, float3 { 0.052, 0.052, 0.052 }, 10, 14);
    for i in bell.verts.len { bell.verts[i].color = [248, 206, 72, 255]; }
    geometry::append_transformed(out, bell, float3 { 0.0, 0.74, 0.268 });
    // Soft pink paw pad on raised waving right paw!
    var ppad = geometry::MeshData { .. };
    geometry::build_uv_sphere(ppad, float3 { 0.032, 0.026, 0.016 }, 8, 10);
    for i in ppad.verts.len { ppad.verts[i].color = [242, 166, 162, 255]; }
    geometry::append_transformed(out, ppad, float3 { 0.43, 0.76, 0.285 });
    geometry::compute_tangents(out);
}

// 20. Classical Wrought-Iron & Carved Stone Balcony (Slab + Scroll Brackets + 11 Balusters + Handrail!).
fn build_balcony(out: geometry::MeshData&, half_w: f32 = 1.10, depth: f32 = 0.65) {
    geometry::clear(out);
    let hw = max(0.45, half_w);
    let hd = max(0.25, depth * 0.5);
    var slab = geometry::MeshData { .. };
    geometry::build_bevel_box(slab, float3 { hw, 0.075, hd }, 0.020, 1);
    for i in slab.verts.len { slab.verts[i].color = [218, 212, 202, 240]; }
    geometry::append_transformed(out, slab, float3 { 0.0, 0.0, hd });

    var brk = geometry::MeshData { .. };
    geometry::build_bevel_box(brk, float3 { 0.075, 0.18, hd * 0.72 }, 0.018, 1);
    for i in brk.verts.len { brk.verts[i].color = [196, 190, 180, 230]; }
    geometry::append_transformed(out, brk, float3 { -hw * 0.72, -0.22, hd * 0.72 });
    geometry::append_transformed(out, brk, float3 {  hw * 0.72, -0.22, hd * 0.72 });

    // Wrought-iron top & bottom rails + 11 vertical forged iron balusters!
    var hrail = geometry::MeshData { .. };
    geometry::build_bevel_box(hrail, float3 { hw - 0.03, 0.022, 0.022 }, 0.006, 1);
    for i in hrail.verts.len { hrail.verts[i].color = [34, 36, 40, 245]; }
    geometry::append_transformed(out, hrail, float3 { 0.0, 0.94, depth - 0.04 });
    geometry::append_transformed(out, hrail, float3 { 0.0, 0.14, depth - 0.04 });
    var srail = geometry::MeshData { .. };
    geometry::build_bevel_box(srail, float3 { 0.022, 0.022, hd - 0.02 }, 0.006, 1);
    for i in srail.verts.len { srail.verts[i].color = [34, 36, 40, 245]; }
    geometry::append_transformed(out, srail, float3 { -hw + 0.04, 0.94, hd });
    geometry::append_transformed(out, srail, float3 {  hw - 0.04, 0.94, hd });

    var bar = geometry::MeshData { .. };
    geometry::build_cylinder(bar, 0.014, 0.014, 0.43, 6, 0.003);
    for i in bar.verts.len { bar.verts[i].color = [34, 36, 40, 245]; }
    for bi in 11 {
        let bx = -(hw - 0.06) + (bi / 10.0) * ((hw - 0.06) * 2.0);
        geometry::append_transformed(out, bar, float3 { bx, 0.51, depth - 0.04 });
    }
    for si in 3 {
        let sz = 0.14 + (si / 2.0) * (depth - 0.24);
        geometry::append_transformed(out, bar, float3 { -hw + 0.04, 0.51, sz });
        geometry::append_transformed(out, bar, float3 {  hw - 0.04, 0.51, sz });
    }
    geometry::compute_tangents(out);
}

// 21. Mediterranean Arched Café Shopfront (Timber Door + Brass Handle + Stone Step + Scalloped Striped Awning!).
fn build_shopfront(out: geometry::MeshData&, half_w: f32 = 1.45, height: f32 = 2.65) {
    geometry::clear(out);
    let hw = max(0.8, half_w);
    let h = max(1.8, height);

    // Molded stone threshold step + heavy timber surround frame + recessed dark walnut paneled double doors!
    var step = geometry::MeshData { .. };
    geometry::build_bevel_box(step, float3 { hw + 0.12, 0.085, 0.28 }, 0.02, 1);
    for i in step.verts.len { step.verts[i].color = [212, 206, 196, 235]; }
    geometry::append_transformed(out, step, float3 { 0.0, 0.085, 0.18 });

    var frame_v = geometry::MeshData { .. };
    geometry::build_bevel_box(frame_v, float3 { 0.12, h * 0.5, 0.14 }, 0.02, 1);
    for i in frame_v.verts.len { frame_v.verts[i].color = [82, 52, 34, 240]; }
    geometry::append_transformed(out, frame_v, float3 { -hw + 0.06, h * 0.5, 0.05 });
    geometry::append_transformed(out, frame_v, float3 {  hw - 0.06, h * 0.5, 0.05 });
    var frame_h = geometry::MeshData { .. };
    geometry::build_bevel_box(frame_h, float3 { hw, 0.14, 0.16 }, 0.02, 1);
    for i in frame_h.verts.len { frame_h.verts[i].color = [82, 52, 34, 240]; }
    geometry::append_transformed(out, frame_h, float3 { 0.0, h - 0.08, 0.06 });

    // Lower espresso walnut paneled wainscoting + recessed glazed café display windows + crisp cream mullions + framed café signboard!
    var kick = geometry::MeshData { .. };
    geometry::build_bevel_box(kick, float3 { hw * 0.88, 0.48, 0.045 }, 0.012, 1);
    for i in kick.verts.len { kick.verts[i].color = [78, 48, 30, 235]; }
    geometry::append_transformed(out, kick, float3 { 0.0, 0.56, -0.01 });
    var glass_bg = geometry::MeshData { .. };
    geometry::build_bevel_box(glass_bg, float3 { hw * 0.86, (h - 1.16) * 0.5, 0.02 }, 0.006, 1);
    for i in glass_bg.verts.len {
        glass_bg.verts[i].color = [14, 18, 26, 235]; // Deep dark reflective backing behind glazed shopfront panes!
    }
    geometry::append_transformed(out, glass_bg, float3 { 0.0, 1.04 + (h - 1.16) * 0.5, -0.04 });
    // Center walnut door stile + flanking vertical & horizontal cream-painted wooden window mullions!
    var stile = geometry::MeshData { .. };
    geometry::build_bevel_box(stile, float3 { 0.055, h * 0.45, 0.05 }, 0.01, 1);
    for i in stile.verts.len { stile.verts[i].color = [74, 46, 28, 240]; }
    geometry::append_transformed(out, stile, float3 { -0.44, h * 0.48, 0.02 });
    geometry::append_transformed(out, stile, float3 {  0.44, h * 0.48, 0.02 });
    var mull_h = geometry::MeshData { .. };
    geometry::build_bevel_box(mull_h, float3 { hw * 0.86, 0.028, 0.036 }, 0.006, 1);
    for i in mull_h.verts.len { mull_h.verts[i].color = [238, 226, 202, 250]; }
    geometry::append_transformed(out, mull_h, float3 { 0.0, 1.04, 0.02 });
    geometry::append_transformed(out, mull_h, float3 { 0.0, 1.62, 0.02 });
    geometry::append_transformed(out, mull_h, float3 { 0.0, 2.12, 0.02 });
    var mull_v = geometry::MeshData { .. };
    geometry::build_bevel_box(mull_v, float3 { 0.024, (h - 1.12) * 0.5, 0.034 }, 0.006, 1);
    for i in mull_v.verts.len { mull_v.verts[i].color = [238, 226, 202, 250]; }
    geometry::append_transformed(out, mull_v, float3 {  0.00, 1.04 + (h - 1.12) * 0.5, 0.02 });
    geometry::append_transformed(out, mull_v, float3 { -0.92, 1.04 + (h - 1.12) * 0.5, 0.02 });
    geometry::append_transformed(out, mull_v, float3 {  0.92, 1.04 + (h - 1.12) * 0.5, 0.02 });
    // Carved artisanal dark-walnut wooden signboard frame mounted cleanly ABOVE the striped awning
    // (accepts crisp typographic `sign_board` plaques from `tex_canvas` flush inside the molded gold-trimmed surround!)
    var sframe = geometry::MeshData { .. };
    geometry::build_bevel_box(sframe, float3 { hw * 0.78, 0.31, 0.046 }, 0.016, 1);
    for i in sframe.verts.len { sframe.verts[i].color = [68, 36, 22, 255]; }
    geometry::append_transformed(out, sframe, float3 { 0.0, h + 0.30, 0.14 });
    var strim = geometry::MeshData { .. };
    geometry::build_bevel_box(strim, float3 { hw * 0.73, 0.26, 0.028 }, 0.010, 1);
    for i in strim.verts.len { strim.verts[i].color = [208, 168, 72, 255]; }
    geometry::append_transformed(out, strim, float3 { 0.0, h + 0.30, 0.172 });
    var splaque = geometry::MeshData { .. };
    geometry::build_bevel_box(splaque, float3 { hw * 0.69, 0.225, 0.018 }, 0.008, 1);
    for i in splaque.verts.len { splaque.verts[i].color = [52, 30, 20, 255]; }
    geometry::append_transformed(out, splaque, float3 { 0.0, h + 0.30, 0.192 });
    // Twin polished brass door handles!
    var hdl = geometry::MeshData { .. };
    geometry::build_cylinder(hdl, 0.016, 0.016, 0.14, 8, 0.004);
    for i in hdl.verts.len { hdl.verts[i].color = [235, 192, 74, 255]; }
    geometry::append_transformed(out, hdl, float3 { -0.09, 1.08, 0.06 });
    geometry::append_transformed(out, hdl, float3 {  0.09, 1.08, 0.06 });

    // Gracefully catenary-draped scalloped striped canvas café awning (real fabric sag between stripes + scalloped valance!)
    let stripes: i64 = 9;
    let sw = (hw * 1.04) / stripes;
    let z_segs: i64 = 6;
    for si in stripes {
        let x0 = -(hw * 1.04) + si * (sw * 2.0);
        let x1 = x0 + sw * 2.0;
        let is_red = (si % 2) == 0;
        let rc: u8 = if is_red { 176 } else { 240 };
        let gc: u8 = if is_red {  44 } else { 228 };
        let bc: u8 = if is_red {  36 } else { 206 };
        let rc_in: u8 = if is_red { 112 } else { 164 };
        let gc_in: u8 = if is_red {  28 } else { 154 };
        let bc_in: u8 = if is_red {  24 } else { 138 };
        let base_t = out.verts.len as u32;
        for kz in z_segs + 1 {
            let tz = kz as f32 / z_segs;
            let z_p = 0.04 + tz * 1.18;
            // Subtle realistic cloth catenary droop along slope + micro-ripple between fabric panels!
            let sag = sin(tz * PI) * 0.048;
            let y_p = (h - 0.04) - tz * 0.44 - sag;
            let n_top = safe_norm(float3 { 0.0, 0.92, 0.38 }, float3 { 0.0, 1.0, 0.0 });
            let n_bot = float3 { 0.0, -0.92, -0.38 };
            let ao_z: u8 = ao_u8(0.76 + 0.24 * tz);
            // Left seam, sagged center, right seam for natural horizontal cloth pillowing across every stripe!
            let xm = 0.5 * (x0 + x1);
            let mid_sag = 0.014 * sin(tz * PI);
            out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_p, z_p }, normal: n_top, uv: float2 { 0.0, tz }, color: [rc, gc, bc, ao_z], .. });
            out.verts.push(geometry::MeshVertex { pos: float3 { xm, y_p - mid_sag, z_p }, normal: n_top, uv: float2 { 0.5, tz }, color: [rc, gc, bc, ao_z], .. });
            out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_p, z_p }, normal: n_top, uv: float2 { 1.0, tz }, color: [rc, gc, bc, ao_z], .. });
            out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_p - 0.012, z_p }, normal: n_bot, uv: float2 { 0.0, tz }, color: [rc_in, gc_in, bc_in, 190], .. });
            out.verts.push(geometry::MeshVertex { pos: float3 { xm, y_p - mid_sag - 0.012, z_p }, normal: n_bot, uv: float2 { 0.5, tz }, color: [rc_in, gc_in, bc_in, 190], .. });
            out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_p - 0.012, z_p }, normal: n_bot, uv: float2 { 1.0, tz }, color: [rc_in, gc_in, bc_in, 190], .. });
        }
        for kz in z_segs {
            let a = base_t + (kz as u32) * 6;
            let b = a + 6;
            push_quad(out, a + 0, b + 0, b + 1, a + 1);
            push_quad(out, a + 1, b + 1, b + 2, a + 2);
            push_quad(out, a + 3, a + 4, b + 4, b + 3);
            push_quad(out, a + 4, a + 5, b + 5, b + 4);
        }
        // Rounded scalloped hanging canvas valance tab along front awning lip (front + separate -Z back face)!
        let vb = out.verts.len as u32;
        let y_top = h - 0.48;
        let y_bot = h - 0.68;
        let y_mid = h - 0.62;
        let xm = 0.5 * (x0 + x1);
        let z_f = 1.22;
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_top, z_f }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.0, 0.0 }, color: [rc, gc, bc, 248], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_top, z_f }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 1.0, 0.0 }, color: [rc, gc, bc, 248], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_mid, z_f }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 1.0, 0.7 }, color: [rc, gc, bc, 242], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { xm, y_bot, z_f }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.5, 1.0 }, color: [rc, gc, bc, 238], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_mid, z_f }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.0, 0.7 }, color: [rc, gc, bc, 242], .. });
        out.indices.append([vb, vb + 4, vb + 3, vb, vb + 3, vb + 2, vb, vb + 2, vb + 1]);
        let vbk = out.verts.len as u32;
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_top, z_f - 0.008 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.0, 0.0 }, color: [rc_in, gc_in, bc_in, 210], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_top, z_f - 0.008 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 1.0, 0.0 }, color: [rc_in, gc_in, bc_in, 210], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x1, y_mid, z_f - 0.008 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 1.0, 0.7 }, color: [rc_in, gc_in, bc_in, 200], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { xm, y_bot, z_f - 0.008 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.5, 1.0 }, color: [rc_in, gc_in, bc_in, 195], .. });
        out.verts.push(geometry::MeshVertex { pos: float3 { x0, y_mid, z_f - 0.008 }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.0, 0.7 }, color: [rc_in, gc_in, bc_in, 200], .. });
        out.indices.append([vbk, vbk + 3, vbk + 4, vbk, vbk + 2, vbk + 3, vbk, vbk + 1, vbk + 2]);
    }
    let strut_s = out.verts.len;
    geometry::push_branch_tube(out, float3 { -hw + 0.08, h - 0.86, 0.06 }, float3 { -hw + 0.08, h - 0.42, 1.14 }, 0.016, 0.016, 6, 0.70, 0.70);
    geometry::push_branch_tube(out, float3 {  hw - 0.08, h - 0.86, 0.06 }, float3 {  hw - 0.08, h - 0.42, 1.14 }, 0.016, 0.016, 6, 0.70, 0.70);
    for vi in strut_s..out.verts.len { out.verts[vi].color = [34, 34, 38, 240]; }
    geometry::compute_tangents(out);
}

// 22. Ornate Wrought-Iron European Street Lantern (Fluted Cast-Iron Plinth, Scroll Bracket & 6-Sided Glass Lantern Cage!).
fn build_street_lamp(out: geometry::MeshData&, height: f32 = 3.6) {
    geometry::clear(out);
    let h = max(2.2, height);
    let pr: f32[11] = [0.0, 0.26, 0.24, 0.18, 0.16, 0.11, 0.085, 0.068, 0.056, 0.088, 0.0];
    let py: f32[11] = [0.0, 0.0, 0.16, 0.22, 0.68, 0.82, 1.65, h - 0.65, h - 0.40, h - 0.36, h - 0.36];
    geometry::build_lathe(out, pr[..], py[..], 14);
    for i in out.verts.len { out.verts[i].color = [38, 42, 46, 240]; }

    // 6-sided wrought-iron hexagonal lantern cage + peaked pagoda roof cap + finial spike!
    var base_l = geometry::MeshData { .. };
    geometry::build_cylinder(base_l, 0.16, 0.10, 0.05, 6, 0.008);
    for i in base_l.verts.len { base_l.verts[i].color = [36, 40, 44, 245]; }
    geometry::append_transformed(out, base_l, float3 { 0.0, h - 0.34, 0.0 });
    var roof_l = geometry::MeshData { .. };
    geometry::build_cylinder(roof_l, 0.03, 0.24, 0.14, 6, 0.01);
    for i in roof_l.verts.len { roof_l.verts[i].color = [36, 40, 44, 245]; }
    geometry::append_transformed(out, roof_l, float3 { 0.0, h + 0.12, 0.0 });
    var fin = geometry::MeshData { .. };
    geometry::build_cylinder(fin, 0.010, 0.028, 0.09, 8, 0.004);
    for i in fin.verts.len { fin.verts[i].color = [36, 40, 44, 245]; }
    geometry::append_transformed(out, fin, float3 { 0.0, h + 0.28, 0.0 });

    let cg_s = out.verts.len;
    for k in 6 {
        let a = (k / 6.0) * TAU;
        geometry::push_branch_tube(out, float3 { cos(a) * 0.14, h - 0.32, sin(a) * 0.14 },
                                        float3 { cos(a) * 0.19, h + 0.04, sin(a) * 0.19 }, 0.011, 0.011, 5, 0.80, 0.80);
    }
    // 4 decorative iron scroll brackets beneath the lantern collar!
    for k in 4 {
        let a = (k / 4.0) * TAU;
        geometry::push_branch_tube(out, float3 { cos(a) * 0.06, h - 0.72, sin(a) * 0.06 },
                                        float3 { cos(a) * 0.18, h - 0.38, sin(a) * 0.18 }, 0.012, 0.010, 5, 0.75, 0.75);
    }
    for vi in cg_s..out.verts.len { out.verts[vi].color = [34, 38, 42, 245]; }
    geometry::compute_tangents(out);
}

// 23. Classical European Slatted Timber & Cast-Iron Plaza Park Bench!
fn build_bench(out: geometry::MeshData&, length: f32 = 1.65) {
    geometry::clear(out);
    let hl = max(0.55, length * 0.5);
    // 7 warm teak wooden seat & angled backrest slats
    var slat = geometry::MeshData { .. };
    geometry::build_bevel_box(slat, float3 { hl, 0.018, 0.048 }, 0.006, 1);
    for i in slat.verts.len { slat.verts[i].color = [156, 102, 62, 245]; }
    for si in 4 {
        geometry::append_transformed(out, slat, float3 { 0.0, 0.44, -0.16 + si * 0.115 });
    }
    let b_a: f32 = 0.65;
    let q_b = float4 { sin(b_a), 0.0, 0.0, cos(b_a) };
    for bi in 3 {
        append_rotated(out, slat, float3 { 0.0, 0.58 + bi * 0.12, -0.24 - bi * 0.032 }, q_b);
    }
    // Twin curved cast-iron end frames + legs + armrests!
    let ir_s = out.verts.len;
    for sgn_i in 2 {
        let sx: f32 = if sgn_i == 0 { -(hl - 0.12) } else { hl - 0.12 };
        geometry::push_branch_tube(out, float3 { sx, 0.0,  0.22 }, float3 { sx, 0.44,  0.20 }, 0.022, 0.020, 6, 0.70, 0.80);
        geometry::push_branch_tube(out, float3 { sx, 0.0, -0.22 }, float3 { sx, 0.44, -0.20 }, 0.022, 0.020, 6, 0.70, 0.80);
        geometry::push_branch_tube(out, float3 { sx, 0.44, -0.20 }, float3 { sx, 0.88, -0.32 }, 0.020, 0.018, 6, 0.80, 0.85);
        geometry::push_branch_tube(out, float3 { sx, 0.44,  0.20 }, float3 { sx, 0.64,  0.20 }, 0.018, 0.016, 6, 0.80, 0.85);
        geometry::push_branch_tube(out, float3 { sx, 0.64,  0.20 }, float3 { sx, 0.64, -0.24 }, 0.018, 0.018, 6, 0.85, 0.85);
        geometry::push_branch_tube(out, float3 { sx, 0.24, -0.20 }, float3 { sx, 0.24,  0.20 }, 0.016, 0.016, 6, 0.75, 0.75);
    }
    for vi in ir_s..out.verts.len { out.verts[vi].color = [38, 42, 46, 240]; }
    geometry::compute_tangents(out);
}

// 24. Blooming Mediterranean Window Flower Box OR Round Potted Geranium Shrub (when depth >= half_w*0.90)!
fn build_flower_box(out: geometry::MeshData&, half_w: f32 = 0.48, seed_in: u32 = 31, depth: f32 = 0.24) {
    geometry::clear(out);
    var seed = hash_u32(seed_in + 5021);
    let hw = max(0.18, half_w);
    let is_round = depth >= hw * 0.88;
    if is_round {
        // Botanical Mediterranean Potted Geranium & Rosemary Bush: radiating sculpted angled leaf blades + multi-petal blossom florets (zero sphere blobs!)
        var soil = geometry::MeshData { .. };
        geometry::build_cylinder(soil, hw * 0.94, hw * 0.90, 0.035, 16, 0.006);
        for i in soil.verts.len { soil.verts[i].color = [54, 38, 26, 225]; }
        geometry::append_transformed(out, soil, float3 { 0.0, 0.035, 0.0 });
        // 8 woody branching stems + 36 tilted pointed flat botanical leaf blades!
        let st_s = out.verts.len;
        for si in 8 {
            let fs: f32 = si;
            let sa: f32 = fs * 0.7854 + rand01(seed) * 0.30;
            let sr: f32 = hw * (0.28 + 0.42 * rand01(seed));
            let sh: f32 = 0.20 + 0.16 * rand01(seed);
            geometry::push_branch_tube(out, float3 { cos(sa) * 0.04, 0.04, sin(sa) * 0.04 },
                                            float3 { cos(sa) * sr, sh, sin(sa) * sr }, 0.012, 0.007, 5, 0.70, 0.85);
        }
        for vi in st_s..out.verts.len { out.verts[vi].color = [74, 58, 38, 235]; }
        var leaf_b = geometry::MeshData { .. };
        geometry::build_bevel_box(leaf_b, float3 { 0.056, 0.008, 0.115 }, 0.005, 1);
        var petal = geometry::MeshData { .. };
        geometry::build_bevel_box(petal, float3 { 0.018, 0.006, 0.034 }, 0.004, 1);
        var center_d = geometry::MeshData { .. };
        geometry::build_uv_sphere(center_d, float3 { 0.013, 0.010, 0.013 }, 5, 6);
        for i in center_d.verts.len { center_d.verts[i].color = [248, 212, 58, 255]; }
        for k in 36 {
            let fk: f32 = k;
            let ang: f32 = fk * 2.39996 + rand01(seed) * 0.30;
            let rad: f32 = hw * (0.14 + 0.82 * sqrt((fk + 0.5) / 36.0));
            let dome_h: f32 = 0.10 + 0.24 * (1.0 - (rad / max(hw, 0.1)) * 0.62) + rand01(seed) * 0.06;
            let pitch: f32 = 0.32 + (rad / max(hw, 0.1)) * 0.55;
            let q_x = float4 { sin(pitch * 0.5), 0.0, 0.0, cos(pitch * 0.5) };
            let ya: f32 = (PI * 0.5 - ang) * 0.5;
            let q_y = float4 { 0.0, sin(ya), 0.0, cos(ya) };
            let q_l = float4 {
                q_y.w * q_x.x + q_y.x * q_x.w + q_y.y * q_x.z - q_y.z * q_x.y,
                q_y.w * q_x.y - q_y.x * q_x.z + q_y.y * q_x.w + q_y.z * q_x.x,
                q_y.w * q_x.z + q_y.x * q_x.y - q_y.y * q_x.x + q_y.z * q_x.w,
                q_y.w * q_x.w - q_y.x * q_x.x - q_y.y * q_x.y - q_y.z * q_x.z,
            };
            let g_v: u8 = (86 + (k * 17) % 62) as u8;
            for vi in leaf_b.verts.len { leaf_b.verts[vi].color = [44, g_v, 36, 246]; }
            append_rotated(out, leaf_b, float3 { cos(ang) * rad, dome_h, sin(ang) * rad }, q_l);
            if (k % 3) == 0 {
                let pick = k % 9;
                let rc: u8 = if pick == 0 { 228 } else if pick == 3 { 244 } else { 252 };
                let gc: u8 = if pick == 0 {  44 } else if pick == 3 { 108 } else { 232 };
                let bc: u8 = if pick == 0 {  54 } else if pick == 3 {  84 } else { 206 };
                for vi in petal.verts.len { petal.verts[vi].color = [rc, gc, bc, 255]; }
                let fx = cos(ang) * rad * 0.94;
                let fy = dome_h + 0.068;
                let fz = sin(ang) * rad * 0.94;
                for pi in 4 {
                    let pa: f32 = (pi * 0.7854 + ang) * 0.5;
                    let q_p = float4 { 0.0, sin(pa), 0.0, cos(pa) };
                    append_rotated(out, petal, float3 { fx, fy, fz }, q_p);
                }
                geometry::append_transformed(out, center_d, float3 { fx, fy + 0.008, fz });
            }
        }
        geometry::compute_tangents(out);
        return;
    }
    var box_m = geometry::MeshData { .. };
    geometry::build_bevel_box(box_m, float3 { hw, 0.11, 0.11 }, 0.016, 1);
    for i in box_m.verts.len { box_m.verts[i].color = [196, 98, 62, 240]; }
    geometry::append_transformed(out, box_m, float3 { 0.0, 0.11, 0.0 });

    // Dense cascading green leaf tufts + colorful clustered scarlet, coral & golden geranium blooms!
    var leaf = geometry::MeshData { .. };
    geometry::build_uv_sphere(leaf, float3 { 0.075, 0.055, 0.075 }, 6, 8);
    var bloom = geometry::MeshData { .. };
    geometry::build_uv_sphere(bloom, float3 { 0.044, 0.042, 0.044 }, 6, 8);
    for k in 18 {
        let fx = -(hw - 0.05) + (k / 17.0) * ((hw - 0.05) * 2.0) + (rand01(seed) - 0.5) * 0.05;
        let fy = 0.22 + rand01(seed) * 0.12 - (if (k % 3) == 0 { 0.06 } else { 0.0 });
        let fz = (rand01(seed) - 0.42) * 0.18;
        let g_v: u8 = (95 + (k * 17) % 55) as u8;
        for vi in leaf.verts.len { leaf.verts[vi].color = [54, g_v, 42, 242]; }
        geometry::append_transformed(out, leaf, float3 { fx, fy, fz });
        if (k % 2) == 0 {
            let pick = k % 6;
            let rc: u8 = if pick == 0 { 232 } else if pick == 2 { 246 } else { 248 };
            let gc: u8 = if pick == 0 {  44 } else if pick == 2 { 112 } else { 196 };
            let bc: u8 = if pick == 0 {  52 } else if pick == 2 {  78 } else {  48 };
            for vi in bloom.verts.len { bloom.verts[vi].color = [rc, gc, bc, 255]; }
            geometry::append_transformed(out, bloom, float3 { fx + 0.01, fy + 0.065, fz + 0.04 });
        }
    }
    geometry::compute_tangents(out);
}

// 25. Authentic Slatted Wooden Market Produce Crate brimming with Bright Mediterranean Oranges & Lemons!
fn build_produce_crate(out: geometry::MeshData&, half_w: f32 = 0.34) {
    geometry::clear(out);
    let hw = max(0.18, half_w);
    let hh = hw * 0.72;
    // 4 vertical corner battens
    var post = geometry::MeshData { .. };
    geometry::build_bevel_box(post, float3 { 0.026, hh, 0.026 }, 0.005, 1);
    for i in post.verts.len { post.verts[i].color = [154, 114, 72, 235]; }
    geometry::append_transformed(out, post, float3 { -hw + 0.026, hh, -hw + 0.026 });
    geometry::append_transformed(out, post, float3 {  hw - 0.026, hh, -hw + 0.026 });
    geometry::append_transformed(out, post, float3 { -hw + 0.026, hh,  hw - 0.026 });
    geometry::append_transformed(out, post, float3 {  hw - 0.026, hh,  hw - 0.026 });

    // 3 spaced horizontal side planks on all 4 sides (real air gaps between planks!) + bottom floor
    var plank_x = geometry::MeshData { .. };
    geometry::build_bevel_box(plank_x, float3 { hw, hh * 0.24, 0.014 }, 0.004, 1);
    for i in plank_x.verts.len { plank_x.verts[i].color = [176, 134, 86, 242]; }
    var plank_z = geometry::MeshData { .. };
    geometry::build_bevel_box(plank_z, float3 { 0.014, hh * 0.24, hw }, 0.004, 1);
    for i in plank_z.verts.len { plank_z.verts[i].color = [168, 126, 80, 240]; }
    for ri in 3 {
        let ry = hh * (0.28 + ri * 0.64);
        geometry::append_transformed(out, plank_x, float3 { 0.0, ry,  hw - 0.014 });
        geometry::append_transformed(out, plank_x, float3 { 0.0, ry, -hw + 0.014 });
        geometry::append_transformed(out, plank_z, float3 {  hw - 0.014, ry, 0.0 });
        geometry::append_transformed(out, plank_z, float3 { -hw + 0.014, ry, 0.0 });
    }
    var bot = geometry::MeshData { .. };
    geometry::build_bevel_box(bot, float3 { hw - 0.02, 0.018, hw - 0.02 }, 0.004, 1);
    for i in bot.verts.len { bot.verts[i].color = [128, 96, 62, 200]; }
    geometry::append_transformed(out, bot, float3 { 0.0, 0.03, 0.0 });

    // Organically jumbled Sicilian blood oranges, bright tangerines, Amalfi lemons & fresh green citrus leaves!
    var fruit = geometry::MeshData { .. };
    geometry::build_uv_sphere(fruit, float3 { 0.062, 0.056, 0.062 }, 8, 10);
    var leaf_c = geometry::MeshData { .. };
    geometry::build_bevel_box(leaf_c, float3 { 0.042, 0.005, 0.018 }, 0.003, 1);
    for i in leaf_c.verts.len { leaf_c.verts[i].color = [46, 118, 38, 245]; }
    var fseed = hash_u32(7321);
    for fi in 16 {
        let jx = (rand01(fseed) - 0.5) * 0.07;
        let jz = (rand01(fseed) - 0.5) * 0.07;
        let fx = clamp(-hw * 0.58 + ((fi % 4) / 3.0) * (hw * 1.16) + jx, -hw * 0.68, hw * 0.68);
        let fz = clamp(-hw * 0.54 + ((fi / 4) / 3.0) * (hw * 1.08) + jz, -hw * 0.64, hw * 0.64);
        let fy = hh * 1.38 + rand01(fseed) * 0.085;
        let sc = 0.84 + rand01(fseed) * 0.34;
        let kind = fi % 4;
        let rc: u8 = if kind == 0 { 226 } else if kind == 1 { 246 } else if kind == 2 { 242 } else { 196 };
        let gc: u8 = if kind == 0 {  88 } else if kind == 1 { 214 } else if kind == 2 { 134 } else {  56 };
        let bc: u8 = if kind == 0 {  22 } else if kind == 1 {  44 } else if kind == 2 {  24 } else {  26 };
        let sy = if kind == 1 { sc * 0.88 } else { sc * 0.96 };
        let sx = if kind == 1 { sc * 1.18 } else { sc };
        for vi in fruit.verts.len { fruit.verts[vi].color = [rc, gc, bc, 250]; }
        geometry::append_transformed(out, fruit, float3 { fx, fy, fz }, float3 { sx, sy, sc });
        if (fi % 3) == 0 {
            let la = rand01(fseed) * 3.14;
            append_rotated(out, leaf_c, float3 { fx + 0.025, fy + 0.048, fz }, float4 { 0.14, sin(la), 0.0, cos(la) });
        }
    }
    geometry::compute_tangents(out);
}

// 26. Mediterranean Café Market Umbrella / Parasol (Weighted Cast-Iron Base + Wood Pole + 8-Panel Scalloped Canopy!).
fn build_parasol(out: geometry::MeshData&, radius: f32 = 1.45, height: f32 = 2.55) {
    geometry::clear(out);
    let r = max(0.8, radius);
    let h = max(1.8, height);
    var base = geometry::MeshData { .. };
    geometry::build_cylinder(base, 0.28, 0.22, 0.06, 16, 0.015);
    for i in base.verts.len { base.verts[i].color = [42, 44, 48, 240]; }
    geometry::append_transformed(out, base, float3 { 0.0, 0.06, 0.0 });
    var pole = geometry::MeshData { .. };
    geometry::build_cylinder(pole, 0.026, 0.024, h * 0.49, 10, 0.004);
    for i in pole.verts.len { pole.verts[i].color = [144, 96, 56, 245]; }
    geometry::append_transformed(out, pole, float3 { 0.0, h * 0.50, 0.0 });

    // Octagonal 8-panel crisp alternating Tuscan terracotta & linen cream striped canvas canopy!
    // Unshared panel edges preserve razor-sharp stripe contrast + scalloped hanging valance flaps + timber ribs!
    let pr: f32[5] = [0.02, r * 0.36, r * 0.72, r, r * 0.99];
    let py: f32[5] = [h + 0.02, h - 0.13, h - 0.32, h - 0.54, h - 0.72];
    for seg_i in 8 {
        let a0 = (seg_i / 8.0) * TAU;
        let a1 = ((seg_i + 1) / 8.0) * TAU;
        let am = (a0 + a1) * 0.5;
        let c0 = cos(a0); let s0 = sin(a0);
        let c1 = cos(a1); let s1 = sin(a1);
        let cm = cos(am); let sm = sin(am);
        let col: u8[4] = if (seg_i & 1) == 0 { [234, 218, 188, 250] } else { [184, 68, 38, 250] };
        let col_in: u8[4] = if (seg_i & 1) == 0 { [186, 170, 144, 215] } else { [138, 48, 26, 215] };
        // Upper surface + hanging valance skirt (4 radial bands per wedge)
        for bi in 4 {
            let r0 = pr[bi]; let y0 = py[bi];
            let r1 = pr[bi + 1]; let y1 = py[bi + 1];
            let v0: f32 = bi * 0.25;
            let v1: f32 = (bi + 1) * 0.25;
            let p00 = float3 { c0 * r0, y0, s0 * r0 };
            let p10 = float3 { c1 * r0, y0, s1 * r0 };
            let p11 = float3 { c1 * r1, y1, s1 * r1 };
            let p01 = float3 { c0 * r1, y1, s0 * r1 };
            let is_val = bi == 3;
            let n_top = if is_val { safe_norm(float3 { cm, 0.05, sm }, float3 { 1.0, 0.0, 0.0 }) }
                        else { safe_norm(float3 { cm * 0.48, 0.88, sm * 0.48 }, float3 { 0.0, 1.0, 0.0 }) };
            let n_bot = float3 { -n_top.x, -n_top.y, -n_top.z };
            let b_top = out.verts.len as u32;
            out.verts.push(geometry::MeshVertex { pos: p00, normal: n_top, uv: float2 { 0.0, v0 }, color: col, .. });
            out.verts.push(geometry::MeshVertex { pos: p10, normal: n_top, uv: float2 { 1.0, v0 }, color: col, .. });
            out.verts.push(geometry::MeshVertex { pos: p11, normal: n_top, uv: float2 { 1.0, v1 }, color: col, .. });
            out.verts.push(geometry::MeshVertex { pos: p01, normal: n_top, uv: float2 { 0.0, v1 }, color: col, .. });
            push_quad(out, b_top, b_top + 1, b_top + 2, b_top + 3);
            // Underside canvas (tinted darker warm shade for solid light blocking)
            let b_bot = out.verts.len as u32;
            out.verts.push(geometry::MeshVertex { pos: p00 - float3 { 0.0, 0.008, 0.0 }, normal: n_bot, uv: float2 { 0.0, v0 }, color: col_in, .. });
            out.verts.push(geometry::MeshVertex { pos: p10 - float3 { 0.0, 0.008, 0.0 }, normal: n_bot, uv: float2 { 1.0, v0 }, color: col_in, .. });
            out.verts.push(geometry::MeshVertex { pos: p11 - float3 { 0.0, 0.008, 0.0 }, normal: n_bot, uv: float2 { 1.0, v1 }, color: col_in, .. });
            out.verts.push(geometry::MeshVertex { pos: p01 - float3 { 0.0, 0.008, 0.0 }, normal: n_bot, uv: float2 { 0.0, v1 }, color: col_in, .. });
            push_quad(out, b_bot, b_bot + 3, b_bot + 2, b_bot + 1);
        }
        // Dark timber radial rib under each canopy seam
        let rib_s = out.verts.len;
        geometry::push_branch_tube(out, float3 { 0.0, h - 0.06, 0.0 }, float3 { c0 * r * 0.96, h - 0.56, s0 * r * 0.96 }, 0.012, 0.009, 5, 0.65, 0.72);
        for vi in rib_s..out.verts.len { out.verts[vi].color = [96, 62, 36, 235]; }
    }
    var tip = geometry::MeshData { .. };
    geometry::build_uv_sphere(tip, float3 { 0.042, 0.055, 0.042 }, 8, 10);
    for i in tip.verts.len { tip.verts[i].color = [225, 185, 76, 255]; }
    geometry::append_transformed(out, tip, float3 { 0.0, h + 0.06, 0.0 });
    geometry::compute_tangents(out);
}

// 27. Crisp UV-Mapped Graphic Sign Board / License Plate / Motorsport Decal Panel!
// Front (+Z) and Back (-Z) faces map cleanly to [0..1] right-side-up for `tex_canvas` typography & graphics!
fn build_sign_board(out: geometry::MeshData&, half: float3) {
    geometry::clear(out);
    let hx = max(0.02, half.x);
    let hy = max(0.02, half.y);
    let hz = max(0.004, half.z);
    let white: u8[4] = [255, 255, 255, 255];
    let rim: u8[4] = [180, 180, 184, 240];

    // Front (+Z): (-hx,-hy) uv=(0,1) -> (+hx,-hy) uv=(1,1) -> (+hx,+hy) uv=(1,0) -> (-hx,+hy) uv=(0,0)
    let f0 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy,  hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.0, 1.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, -hy,  hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 1.0, 1.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx,  hy,  hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 1.0, 0.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx,  hy,  hz }, normal: float3 { 0.0, 0.0, 1.0 }, uv: float2 { 0.0, 0.0 }, color: white, .. });
    out.indices.push(f0); out.indices.push(f0 + 1); out.indices.push(f0 + 2);
    out.indices.push(f0); out.indices.push(f0 + 2); out.indices.push(f0 + 3);

    // Back (-Z): right-side-up when viewed from behind!
    let b0 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, -hy, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.0, 1.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 1.0, 1.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx,  hy, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 1.0, 0.0 }, color: white, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx,  hy, -hz }, normal: float3 { 0.0, 0.0, -1.0 }, uv: float2 { 0.0, 0.0 }, color: white, .. });
    out.indices.push(b0); out.indices.push(b0 + 1); out.indices.push(b0 + 2);
    out.indices.push(b0); out.indices.push(b0 + 2); out.indices.push(b0 + 3);

    // 4 thin perimeter edges sampled from border texel (0.03, 0.03)
    let eu = float2 { 0.03, 0.03 };
    // +X edge
    let e0 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 { hx, -hy,  hz }, normal: float3 { 1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { hx, -hy, -hz }, normal: float3 { 1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { hx,  hy, -hz }, normal: float3 { 1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { hx,  hy,  hz }, normal: float3 { 1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.indices.push(e0); out.indices.push(e0 + 1); out.indices.push(e0 + 2);
    out.indices.push(e0); out.indices.push(e0 + 2); out.indices.push(e0 + 3);
    // -X edge
    let e1 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy, -hz }, normal: float3 { -1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy,  hz }, normal: float3 { -1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx,  hy,  hz }, normal: float3 { -1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx,  hy, -hz }, normal: float3 { -1.0, 0.0, 0.0 }, uv: eu, color: rim, .. });
    out.indices.push(e1); out.indices.push(e1 + 1); out.indices.push(e1 + 2);
    out.indices.push(e1); out.indices.push(e1 + 2); out.indices.push(e1 + 3);
    // +Y edge
    let e2 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, hy,  hz }, normal: float3 { 0.0, 1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, hy,  hz }, normal: float3 { 0.0, 1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, hy, -hz }, normal: float3 { 0.0, 1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, hy, -hz }, normal: float3 { 0.0, 1.0, 0.0 }, uv: eu, color: rim, .. });
    out.indices.push(e2); out.indices.push(e2 + 1); out.indices.push(e2 + 2);
    out.indices.push(e2); out.indices.push(e2 + 2); out.indices.push(e2 + 3);
    // -Y edge
    let e3 = out.verts.len as u32;
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy, -hz }, normal: float3 { 0.0, -1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, -hy, -hz }, normal: float3 { 0.0, -1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 {  hx, -hy,  hz }, normal: float3 { 0.0, -1.0, 0.0 }, uv: eu, color: rim, .. });
    out.verts.push(geometry::MeshVertex { pos: float3 { -hx, -hy,  hz }, normal: float3 { 0.0, -1.0, 0.0 }, uv: eu, color: rim, .. });
    out.indices.push(e3); out.indices.push(e3 + 1); out.indices.push(e3 + 2);
    out.indices.push(e3); out.indices.push(e3 + 2); out.indices.push(e3 + 3);

    geometry::compute_tangents(out);
}

// 28. Compound-Curved Trapezoidal Laminated Automotive Windshield / Rear Glass!
// Matches A/C-pillar greenhouse taper seamlessly (ZERO corner sky leaks!) with smooth spherical reflection normals
// and exact [0..1] front-face UVs for flush top motorsport sunstrip banners!
fn build_curved_glass(out: geometry::MeshData&, w_bot: f32 = 0.77, w_top: f32 = 0.63, half_h: f32 = 0.39,
                      camber_x: f32 = 0.052, camber_y: f32 = 0.024) {
    geometry::clear(out);
    let nx: i64 = 12;
    let ny: i64 = 8;
    let wb = max(0.15, w_bot);
    let wt = max(0.12, w_top);
    let hh = max(0.10, half_h);
    let white: u8[4] = [255, 255, 255, 255];

    for iy in ny + 1 {
        let v_uv = iy as f32 / ny; // 0 = top header, 1 = bottom cowl
        let ty = 1.0 - 2.0 * v_uv; // +1 top .. -1 bottom
        let hw = wt + (wb - wt) * v_uv;
        let cy = (1.0 - ty * ty) * camber_y;
        let y = ty * hh;
        for ix in nx + 1 {
            let u_uv = ix as f32 / nx; // 0 = left (-x), 1 = right (+x)
            let tx = u_uv * 2.0 - 1.0;
            let cx = (1.0 - tx * tx) * camber_x;
            let x = tx * hw;
            let z = cx + cy;
            let dz_dx = -(2.0 * tx * camber_x) / max(hw, 0.05);
            let dz_dy = -(2.0 * ty * camber_y) / max(hh, 0.05);
            let nrm = safe_norm(float3 { -dz_dx, -dz_dy, 1.0 }, float3 { 0.0, 0.0, 1.0 });
            out.verts.push(geometry::MeshVertex {
                pos: float3 { x, y, z }, normal: nrm, uv: float2 { u_uv, v_uv }, color: white, ..
            });
        }
    }
    let stride = (nx + 1) as u32;
    for iy in ny {
        for ix in nx {
            let a = (iy as u32) * stride + (ix as u32);
            let b = a + 1;
            let c = a + stride + 1;
            let d = a + stride;
            push_quad(out, a, d, c, b);
        }
    }
    geometry::compute_tangents(out);
}

// 29. Exact Flush-Sealed Trapezoidal Curved Side-Window Glass Sheet (matches A-pillar -> roof -> C-pillar -> beltline!).
fn build_side_window_glass(out: geometry::MeshData&, side_sign: f32 = 1.0) {
    geometry::clear(out);
    let sx: f32 = if side_sign >= 0.0 { 1.0 } else { -1.0 };
    let nz: i64 = 12;
    let ny: i64 = 6;
    let white: u8[4] = [255, 255, 255, 255];

    for iy in ny + 1 {
        let v_uv = iy as f32 / ny; // 0 = roof rail, 1 = waist beltline
        let y_bot: f32 = 0.855;
        let y_top: f32 = 1.298;
        let y = y_top + (y_bot - y_top) * v_uv;
        let z_front = 0.64 + (1.15 - 0.64) * v_uv;
        let z_rear  = -1.03 + (-1.52 - (-1.03)) * v_uv;
        let x_lin = 0.672 + (0.918 - 0.672) * v_uv;
        let bulge_y = sin(v_uv * PI) * 0.042;
        for iz in nz + 1 {
            let u_uv = iz as f32 / nz;
            let z = z_rear + (z_front - z_rear) * u_uv;
            let bulge_z = sin(u_uv * PI) * 0.024;
            let x = sx * (x_lin + bulge_y + bulge_z);
            let nrm = safe_norm(float3 { sx * 0.88, 0.46 + (0.5 - v_uv) * 0.25, (u_uv - 0.5) * 0.18 }, float3 { sx, 0.0, 0.0 });
            out.verts.push(geometry::MeshVertex {
                pos: float3 { x, y, z }, normal: nrm, uv: float2 { u_uv, v_uv }, color: white, ..
            });
        }
    }
    let stride = (nz + 1) as u32;
    for iy in ny {
        for iz in nz {
            let a = (iy as u32) * stride + (iz as u32);
            let b = a + 1;
            let c = a + stride + 1;
            let d = a + stride;
            if sx > 0.0 {
                push_quad(out, a, b, c, d);
            } else {
                push_quad(out, a, d, c, b);
            }
        }
    }
    geometry::compute_tangents(out);
}
