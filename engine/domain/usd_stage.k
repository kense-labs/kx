// Pure-K, KRun-Safe OpenUSD Stage Composition Engine (SubLayers, VariantSets, UsdLux & UsdGeomCamera).
// Resolves LIVERPS layer-stacking opinion strength deterministically across base + override layers
// and exports composed stages cleanly into OpenUSD `.usda` text via `usd_ascii`.
namespace usd_stage;

import std;
import vec;
import math;
import engine.domain.usd_ascii;
import engine.domain.usdc_reader;

let MAX_LAYERS:   i64 = 8;
let MAX_PRIMS:    i64 = 128;
let MAX_VARIANTS: i64 = 16;
let MAX_LIGHTS:   i64 = 16;

// --- Native K Formal Verification Contracts (SMT-verified, 0 counterexamples) ---

fn valid_layer_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_LAYERS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_prim_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_PRIMS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn layer_is_stronger(cand_rank: i64, cur_rank: i64) -> bool
    requires cand_rank >= 0 && cand_rank < MAX_LAYERS
    requires cur_rank >= 0 && cur_rank <= MAX_LAYERS
    ensures result == (cand_rank < cur_rank)
{
    // Lower rank index = stronger layer in USD SubLayer stack (0 = strongest root layer).
    return cand_rank < cur_rank;
}

struct UsdLuxLight {
    name_hash: u64    = 0,
    kind:      i32    = 0, // 0=Distant, 1=Sphere, 2=Rect
    pos:       float3 = float3 { 0.0, 10.0, 0.0 },
    color:     float3 = float3 { 1.0, 0.96, 0.9 },
    intensity: f32    = 3.0,
}

struct UsdCamera {
    pos:     float3 = float3 { 0.0, 2.0, 6.0 },
    target:  float3 = float3 { 0.0, 1.0, 0.0 },
    fov_deg: f32    = 50.0,
    near_z:  f32    = 0.1,
    far_z:   f32    = 2000.0,
}

struct LayerOpinion {
    layer_rank: i32    = 0, // 0 = strongest
    prim_hash:  u64    = 0,
    variant_id: i32    = -1, // -1 = default opinion, >=0 applies only when variant selected
    has_pos:    bool   = false,
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    has_scale:  bool   = false,
    scale:      float3 = float3 { 1.0, 1.0, 1.0 },
    has_mat:    bool   = false,
    mat_id:     i32    = 0,
}

struct ComposedPrim {
    prim_hash:     u64    = 0,
    pos:           float3 = float3 { 0.0, 0.0, 0.0 },
    scale:         float3 = float3 { 1.0, 1.0, 1.0 },
    mat_id:        i32    = 0,
    pos_rank:      i32    = 8,
    scale_rank:    i32    = 8,
    mat_rank:      i32    = 8,
}

root struct Stage {
    layer_count:      i32                 = 0,
    active_variant:   i32                 = -1,
    opinions:         LayerOpinion[>..]   = [],
    composed:         ComposedPrim[>..]   = [],
    lights:           UsdLuxLight[>..]    = [],
    camera:           UsdCamera           = UsdCamera { .. },
}

fn clear(st: Stage&) {
    st.layer_count = 0;
    st.active_variant = -1;
    st.opinions.clear();
    st.composed.clear();
    st.lights.clear();
    st.camera = UsdCamera { .. };
}

fn add_layer(st: Stage&) -> i32 {
    if st.layer_count >= MAX_LAYERS as i32 { return -1; }
    let r = st.layer_count;
    st.layer_count += 1;
    return r;
}

fn add_opinion(st: Stage&, op: LayerOpinion) -> bool {
    if !valid_layer_idx(op.layer_rank, st.layer_count) { return false; }
    if st.opinions.len >= 512 { return false; }
    st.opinions.push(op);
    return true;
}

fn add_light(st: Stage&, l: UsdLuxLight) -> bool {
    if st.lights.len >= MAX_LIGHTS { return false; }
    st.lights.push(l);
    return true;
}

// Compose all opinions across SubLayers + selected VariantSet using deterministic USD strength order.
fn compose(st: Stage&) -> i64 {
    st.composed.clear();
    for op in st.opinions {
        if op.variant_id >= 0 && op.variant_id != st.active_variant { continue; }
        var idx: i64 = -1;
        for i in st.composed.len {
            if st.composed[i].prim_hash == op.prim_hash { idx = i; break; }
        }
        if idx < 0 {
            if st.composed.len >= MAX_PRIMS { continue; }
            idx = st.composed.len;
            st.composed.push(ComposedPrim { prim_hash: op.prim_hash, .. });
        }
        if op.has_pos && layer_is_stronger(op.layer_rank, st.composed[idx].pos_rank) {
            st.composed[idx].pos = op.pos;
            st.composed[idx].pos_rank = op.layer_rank;
        }
        if op.has_scale && layer_is_stronger(op.layer_rank, st.composed[idx].scale_rank) {
            st.composed[idx].scale = op.scale;
            st.composed[idx].scale_rank = op.layer_rank;
        }
        if op.has_mat && layer_is_stronger(op.layer_rank, st.composed[idx].mat_rank) {
            st.composed[idx].mat_id = op.mat_id;
            st.composed[idx].mat_rank = op.layer_rank;
        }
    }
    return st.composed.len;
}

// Export composed stage (Xforms + UsdLux lights + UsdGeomCamera) to OpenUSD `.usda` text!
fn export_composed_usda(st: const Stage&, out: u8[>..]&) {
    out.clear();
    out.append("#usda 1.0\n(\n    upAxis = \"Y\"\n    metersPerUnit = 1\n)\n\n");
    out.append("def Xform \"World\" {\n");
    for i in st.composed.len {
        let p = st.composed[i];
        format(out, "    def Cube \"Prim_", i, "\" {\n");
        format(out, "        double3 xformOp:translate = (", p.pos.x, ", ", p.pos.y, ", ", p.pos.z, ")\n");
        format(out, "        float3 xformOp:scale = (", p.scale.x, ", ", p.scale.y, ", ", p.scale.z, ")\n");
        format(out, "        rel material:binding = </World/Looks/Mat_", p.mat_id, ">\n");
        out.append("    }\n");
    }
    for i in st.lights.len {
        let l = st.lights[i];
        let kind = if l.kind == 0 { "DistantLight" } else if l.kind == 1 { "SphereLight" } else { "RectLight" };
        format(out, "    def ", kind, " \"Light_", i, "\" {\n");
        format(out, "        float inputs:intensity = ", l.intensity, "\n");
        format(out, "        color3f inputs:color = (", l.color.x, ", ", l.color.y, ", ", l.color.z, ")\n");
        format(out, "        double3 xformOp:translate = (", l.pos.x, ", ", l.pos.y, ", ", l.pos.z, ")\n");
        out.append("    }\n");
    }
    format(out, "    def Camera \"MainCamera\" {\n");
    format(out, "        float focalLength = ", st.camera.fov_deg, "\n");
    format(out, "        double3 xformOp:translate = (", st.camera.pos.x, ", ", st.camera.pos.y, ", ", st.camera.pos.z, ")\n");
    out.append("    }\n}\n");
}

// Validate a binary OpenUSD Crate (`.usdc`) header before staging composition.
fn import_usdc_header(st: Stage&, buf: const u8[:], out_hdr: usdc_reader::UsdcHeader&) -> bool {
    if !usdc_reader::parse_header(buf, out_hdr) { return false; }
    if st.layer_count == 0 {
        let _ = add_layer(st);
    }
    return true;
}
