// Pure-K, KRun-safe Prototype-Chain Scene Inheritance & Sparse Delta Overrides (Godot Inherited Scene).
// Parent prototype edits propagate automatically to all derived scenes & instances while preserving local overrides.
namespace scene_inherit;

import std;
import vec;
import math;

let MAX_TEMPLATES:     i64 = 256;
let MAX_INHERIT_DEPTH: i64 = 8;

let OV_NONE:    u32 = 0;
let OV_POS:     u32 = 1 << 0;
let OV_ROT:     u32 = 1 << 1;
let OV_SCALE:   u32 = 1 << 2;
let OV_MESH:    u32 = 1 << 3;
let OV_MAT:     u32 = 1 << 4;
let OV_LAYER:   u32 = 1 << 5;
let OV_VISIBLE: u32 = 1 << 6;
let OV_TAG:     u32 = 1 << 7;

// Depth-bounded inheritance traversal guard (native K formal verification target).
fn valid_inherit_step(depth: i64, idx: i64, count: i64) -> bool
    requires count >= 0 && count <= 256
    ensures result == (depth >= 0 && depth < 8 && idx >= 0 && idx < count)
{
    return depth >= 0 && depth < 8 && idx >= 0 && idx < count;
}

struct NodeProps {
    pos:        float3 = float3 { 0.0, 0.0, 0.0 },
    rot:        float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale:      float3 = float3 { 1.0, 1.0, 1.0 },
    mesh_id:    i64    = -1,
    mat_id:     i64    = 0,
    layer_mask: u32    = 0xFFFFFFFF,
    visible:    bool   = true,
    custom_tag: i64    = 0,
}

struct DeltaOverride {
    mask:  u32       = OV_NONE,
    props: NodeProps = NodeProps { .. },
}

struct PrefabTemplate {
    name:        u8[48]        = [0; 48],
    name_len:    i64           = 0,
    parent_idx:  i64           = -1, // -1 = root prototype, >=0 = inherits from parent_idx
    base_props:  NodeProps     = NodeProps { .. },
    delta:       DeltaOverride = DeltaOverride { .. },
}

root struct Library {
    templates: PrefabTemplate[>..] = [],
}

fn copy48(src: const u8[:], dst: u8[48]&) -> i64 {
    let n = if src.len < 48 { src.len } else { 48 };
    for i in n { dst[i] = src[i]; }
    for i in n..48 { dst[i] = 0; }
    return n;
}

fn eq48(buf: const u8[48]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn find_template(lib: const Library&, name: const u8[:]) -> i64 {
    for i in lib.templates.len {
        if eq48(lib.templates[i].name, lib.templates[i].name_len, name) { return i; }
    }
    return -1;
}

fn apply_override(base: NodeProps, ov: DeltaOverride) -> NodeProps {
    var out = base;
    if (ov.mask & OV_POS)     != 0 { out.pos = ov.props.pos; }
    if (ov.mask & OV_ROT)     != 0 { out.rot = ov.props.rot; }
    if (ov.mask & OV_SCALE)   != 0 { out.scale = ov.props.scale; }
    if (ov.mask & OV_MESH)    != 0 { out.mesh_id = ov.props.mesh_id; }
    if (ov.mask & OV_MAT)     != 0 { out.mat_id = ov.props.mat_id; }
    if (ov.mask & OV_LAYER)   != 0 { out.layer_mask = ov.props.layer_mask; }
    if (ov.mask & OV_VISIBLE) != 0 { out.visible = ov.props.visible; }
    if (ov.mask & OV_TAG)     != 0 { out.custom_tag = ov.props.custom_tag; }
    return out;
}

// Compute minimal sparse DeltaOverride between a prototype and an edited node (for AI/editor diffs).
fn diff_override(base: NodeProps, edited: NodeProps) -> DeltaOverride {
    var d = DeltaOverride { props: edited, .. };
    if length(edited.pos - base.pos) > 0.0001 { d.mask |= OV_POS; }
    if length(edited.rot - base.rot) > 0.0001 { d.mask |= OV_ROT; }
    if length(edited.scale - base.scale) > 0.0001 { d.mask |= OV_SCALE; }
    if edited.mesh_id != base.mesh_id { d.mask |= OV_MESH; }
    if edited.mat_id != base.mat_id { d.mask |= OV_MAT; }
    if edited.layer_mask != base.layer_mask { d.mask |= OV_LAYER; }
    if edited.visible != base.visible { d.mask |= OV_VISIBLE; }
    if edited.custom_tag != base.custom_tag { d.mask |= OV_TAG; }
    return d;
}

fn define_root(lib: Library&, name: const u8[:], props: NodeProps) -> i64 {
    if name.len == 0 || lib.templates.len >= MAX_TEMPLATES || find_template(lib, name) >= 0 { return -1; }
    var t = PrefabTemplate { parent_idx: -1, base_props: props, .. };
    t.name_len = copy48(name, t.name);
    let idx = lib.templates.len;
    lib.templates.push(t);
    return idx;
}

// Create an inherited template derived from `parent_idx` storing only sparse `delta` overrides.
fn define_inherited(lib: Library&, name: const u8[:], parent_idx: i64, delta: DeltaOverride) -> i64 {
    if name.len == 0 || lib.templates.len >= MAX_TEMPLATES || find_template(lib, name) >= 0 { return -1; }
    if parent_idx < 0 || parent_idx >= lib.templates.len { return -1; }
    // Verify chain depth < MAX_INHERIT_DEPTH (guarantees acyclic finite chain).
    var cur = parent_idx;
    var depth: i64 = 1;
    while cur >= 0 {
        if depth >= MAX_INHERIT_DEPTH { return -1; }
        cur = lib.templates[cur].parent_idx;
        depth += 1;
    }
    var t = PrefabTemplate { parent_idx: parent_idx, delta: delta, .. };
    t.name_len = copy48(name, t.name);
    let idx = lib.templates.len;
    lib.templates.push(t);
    return idx;
}

// Resolve effective properties along the prototype inheritance chain + optional instance override.
fn resolve(lib: const Library&, template_idx: i64, inst_ov: DeltaOverride) -> NodeProps, bool {
    if !valid_inherit_step(0, template_idx, lib.templates.len) { return NodeProps { .. }, false; }
    var chain: i64[8] = [-1; 8];
    var len: i64 = 0;
    var cur = template_idx;
    while cur >= 0 && valid_inherit_step(len, cur, lib.templates.len) {
        chain[len] = cur;
        len += 1;
        cur = lib.templates[cur].parent_idx;
    }
    if len <= 0 { return NodeProps { .. }, false; }
    var acc = lib.templates[chain[len - 1]].base_props;
    var i = len - 2;
    while i >= 0 {
        acc = apply_override(acc, lib.templates[chain[i]].delta);
        i -= 1;
    }
    acc = apply_override(acc, inst_ov);
    return acc, true;
}
