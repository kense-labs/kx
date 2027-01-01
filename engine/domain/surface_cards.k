// UE5 Lumen 6-Face Orthogonal Mesh Surface Cards Irradiance Cache (Wave 16 AB1).
namespace surface_cards;

import std;
import math;
import vec;

const CARD_FACES:     i64 = 6;  // 0:+X, 1:-X, 2:+Y, 3:-Y, 4:+Z, 5:-Z
const CARD_RES:       i64 = 4;  // 4x4 texels per face
const CARD_TEXELS:    i64 = 16; // 4 * 4
const MAX_CARD_MESHES: i64 = 32;

fn valid_card_face(f: i64) -> bool
    ensures result == (f >= 0 && f < CARD_FACES)
{
    return f >= 0 && f < CARD_FACES;
}

fn valid_card_mesh(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_CARD_MESHES
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_card_texel(u: i64, v: i64) -> bool
    ensures result == (u >= 0 && u < CARD_RES && v >= 0 && v < CARD_RES)
{
    return u >= 0 && u < CARD_RES && v >= 0 && v < CARD_RES;
}

fn card_texel_idx(face: i64, u: i64, v: i64) -> i64
    requires face >= 0 && face < CARD_FACES && u >= 0 && u < CARD_RES && v >= 0 && v < CARD_RES
    ensures result >= 0 && result < 96
{
    return face * CARD_TEXELS + v * CARD_RES + u;
}

fn clamp_card_bounce_milli(b: i64) -> i64
    ensures result >= 0 && result <= 1000
{
    if b < 0 { return 0; }
    if b > 1000 { return 1000; }
    return b;
}

fn dominant_axis_face(axis: i64, is_neg: i64) -> i64
    requires axis >= 0 && axis <= 2 && (is_neg == 0 || is_neg == 1)
    ensures result >= 0 && result < CARD_FACES
{
    return axis * 2 + is_neg;
}

struct MeshCardSet {
    bmin:            float3     = float3 { -1.0, -1.0, -1.0 },
    bmax:            float3     = float3 {  1.0,  1.0,  1.0 },
    albedo:          float3     = float3 { 0.75, 0.75, 0.75 },
    rad:             float3[96] = [float3 { 0.0, 0.0, 0.0 }; 96], // 6 faces * 16 texels
    dirty_face_mask: i64        = 63,
    version:         i64        = 0,
    baked:           bool       = false,
}

fn face_normal(face: i64) -> float3 {
    if face == 0 { return float3 {  1.0,  0.0,  0.0 }; }
    if face == 1 { return float3 { -1.0,  0.0,  0.0 }; }
    if face == 2 { return float3 {  0.0,  1.0,  0.0 }; }
    if face == 3 { return float3 {  0.0, -1.0,  0.0 }; }
    if face == 4 { return float3 {  0.0,  0.0,  1.0 }; }
    return float3 { 0.0, 0.0, -1.0 };
}

fn build_mesh_cards(cs: MeshCardSet&, bmin: float3, bmax: float3, albedo: float3) {
    cs = MeshCardSet { bmin: bmin, bmax: bmax, albedo: albedo, baked: false, .. };
}

// Inject direct directional + ambient sky irradiance into all 6 orthogonal Lumen Surface Cards!
fn inject_card_direct_light(cs: MeshCardSet&, sun_dir: float3, sun_rgb: float3, sky_rgb: float3) -> i64 {
    let sd = normalize(sun_dir);
    var lit_texels: i64 = 0;
    for f in CARD_FACES {
        if !valid_card_face(f) { continue; }
        let fn_v = face_normal(f);
        let ndl = max(0.0, dot(fn_v, sd));
        let sky_w = clamp(fn_v.y * 0.5 + 0.5, 0.15, 1.0);
        for v in CARD_RES {
            for u in CARD_RES {
                if !valid_card_texel(u, v) { continue; }
                let idx = card_texel_idx(f, u, v);
                let irr = sun_rgb * float3 { ndl, ndl, ndl } + sky_rgb * float3 { sky_w, sky_w, sky_w };
                cs.rad[idx] = cs.rad[idx] + cs.albedo * irr;
                if ndl > 0.05 { lit_texels += 1; }
            }
        }
    }
    cs.baked = true;
    return lit_texels;
}

// Sample cached surface card radiance for a world/local hit point and surface normal.
fn sample_surface_card(cs: const MeshCardSet&, pos: float3, normal_in: float3) -> float3 {
    if !cs.baked { return float3 { 0.0, 0.0, 0.0 }; }
    let n = normalize(normal_in);
    let ax = abs(n.x); let ay = abs(n.y); let az = abs(n.z);
    var axis: i64 = 2;
    var is_neg: i64 = if n.z < 0.0 { 1 } else { 0 };
    if ax >= ay && ax >= az { axis = 0; is_neg = if n.x < 0.0 { 1 } else { 0 }; }
    else if ay >= ax && ay >= az { axis = 1; is_neg = if n.y < 0.0 { 1 } else { 0 }; }
    let f = dominant_axis_face(axis, is_neg);
    let d = cs.bmax - cs.bmin;
    let ux = clamp((pos.x - cs.bmin.x) / max(0.01, d.x), 0.0, 0.999);
    let uy = clamp((pos.y - cs.bmin.y) / max(0.01, d.y), 0.0, 0.999);
    let uz = clamp((pos.z - cs.bmin.z) / max(0.01, d.z), 0.0, 0.999);
    var uu: f32 = ux;
    var vv: f32 = uy;
    if f == 0 || f == 1 { uu = uz; vv = uy; }
    else if f == 2 || f == 3 { uu = ux; vv = uz; }
    let ui = clamp(floor(uu * 4.0) as i64, 0, CARD_RES - 1);
    let vi = clamp(floor(vv * 4.0) as i64, 0, CARD_RES - 1);
    return cs.rad[card_texel_idx(f, ui, vi)];
}

// --- Dynamic Surface Cache Dirty-Face Incremental Update & History Reset ---

fn valid_dirty_face_mask(mask: i64) -> bool
    ensures result == (mask >= 0 && mask <= 63)
{
    return mask >= 0 && mask <= 63;
}

fn next_history_epoch(epoch: i64) -> i64
    requires epoch >= 0 && epoch < 1000000000
    ensures result == epoch + 1
{
    return epoch + 1;
}

fn mark_card_faces_dirty(cs: MeshCardSet&, face_mask: i64) {
    let m = clamp(face_mask, 0, 63);
    cs.dirty_face_mask = clamp(cs.dirty_face_mask | m, 0, 63);
}

// Re-inject direct irradiance only on dirty faces, clearing their mask bits and bumping version.
fn update_dirty_card_faces(cs: MeshCardSet&, sun_dir: float3, sun_rgb: float3, sky_rgb: float3) -> i64 {
    let mask = clamp(cs.dirty_face_mask, 0, 63);
    if mask == 0 { return 0; }
    let sd = normalize(sun_dir);
    var updated_faces: i64 = 0;
    for f in CARD_FACES {
        if !valid_card_face(f) { continue; }
        let bit: i64 = 1 << f;
        if (mask & bit) == 0 { continue; }
        let fn_v = face_normal(f);
        let ndl = max(0.0, dot(fn_v, sd));
        let sky_w = clamp(fn_v.y * 0.5 + 0.5, 0.15, 1.0);
        for v in CARD_RES {
            for u in CARD_RES {
                if !valid_card_texel(u, v) { continue; }
                let idx = card_texel_idx(f, u, v);
                let irr = sun_rgb * float3 { ndl, ndl, ndl } + sky_rgb * float3 { sky_w, sky_w, sky_w };
                cs.rad[idx] = cs.albedo * irr;
            }
        }
        updated_faces += 1;
    }
    cs.dirty_face_mask = 0;
    cs.version += 1;
    cs.baked = true;
    return updated_faces;
}

struct LumenHistoryState {
    history_epoch:       i64  = 0,
    reset_count:         i64  = 0,
    teleport_thresh_m:   f32  = 4.0,
    needs_history_reset: bool = false,
}

fn evaluate_history_reset(st: LumenHistoryState&, cam_delta_m: f32, material_changed: bool) -> bool {
    let trigger = material_changed || cam_delta_m >= st.teleport_thresh_m;
    st.needs_history_reset = trigger;
    if trigger && st.history_epoch >= 0 && st.history_epoch < 1000000000 {
        st.history_epoch = next_history_epoch(st.history_epoch);
        st.reset_count += 1;
    }
    return trigger;
}
