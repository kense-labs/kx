// Pure-K bounds- & overflow-checked glTF 2.0 asset & embedded binary parser (KRun-safe).
// TRIANGLES, dense accessors, embedded data URIs or a caller-supplied BIN buffer.
// The domain layer never follows URIs. No implicit file or network access.
// Layout rules: https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#accessors
namespace gltf;

import std;
import vec;
import math;
import binary;
import json;
import engine.domain.skeleton;
import engine.domain.geometry;

let MAX_VERTS:     i64 = 262144;
let MAX_INDICES:   i64 = 1048576;
let MAX_JOINTS:    i64 = 64;
let MAX_BYTES:     i64 = 16777216;
let MAX_NODES:     i64 = 2048;
let MAX_PARTS:     i64 = 4096;
let MAX_KEYS:      i64 = 262144;
let MAX_U32_VAL:   i64 = 100000000;

let MAX_VIEWS:     i64 = MAX_PARTS * 8;
let MAX_ACCESSORS: i64 = MAX_PARTS * 8;

let COMP_U8:  i64 = 5121;
let COMP_U16: i64 = 5123;
let COMP_U32: i64 = 5125;
let COMP_F32: i64 = 5126;

struct BufferViewInfo {
    buffer:      i64 = 0,
    byte_offset: i64 = 0,
    byte_length: i64 = 0,
    byte_stride: i64 = 0,
    arena_start: i64 = 0, // original buffer's start in the concatenated byte arena
}

struct AccessorInfo {
    buffer_view:    i64 = -1,
    byte_offset:    i64 = 0,
    component_type: i64 = 0,
    count:          i64 = 0,
    components:     i64 = 1, // 1=SCALAR, 2=VEC2, 3=VEC3, 4=VEC4
}

struct MaterialInfo {
    base_color: float4 = float4 { 1.0, 1.0, 1.0, 1.0 },
    base_color_texture: i64 = -1,
    normal_texture: i64 = -1,
    roughness_texture: i64 = -1,
    metallic_texture: i64 = -1,
    occlusion_texture: i64 = -1,
    emissive_texture: i64 = -1,
    roughness:  f32    = 1.0,
    metallic:   f32    = 1.0,
    emissive:            float3 = float3 { 0.0, 0.0, 0.0 },
    clearcoat:           f32    = 0.0,
    clearcoat_roughness: f32    = 0.08,
    sheen:               f32    = 0.0,
    transmission:        f32    = 0.0,
    ior:                 f32    = 1.5,
}

struct ImageInfo {
    byte_offset: i64 = 0,
    byte_length: i64 = 0,
}

struct Primitive {
    mesh: i64, material: i64,
    first_vertex: i64, vertex_count: i64,
    first_index: i64, index_count: i64,
    skinned: bool, has_normals: bool,
}

struct Skin {
    first_joint: i64, count: i64,
}

let TRANSLATION: i64 = 0;
let ROTATION: i64 = 1;
let SCALE: i64 = 2;

struct Clip { first_channel: i64, count: i64, duration: f32 }
struct Channel { node: i64, path: i64, step: bool, first_key: i64, count: i64 }
struct Keyframe { time: f32, value: float4 }
struct Sampler { input: i64, output: i64, step: bool }

struct NodeInfo {
    mesh:        i64 = -1,
    skin:        i64 = -1,
    active:      bool = false,
    has_matrix:  bool = false,
    matrix:      skeleton::Mat4 = skeleton::Mat4 { .. },
    world:       skeleton::Mat4 = skeleton::Mat4 { .. },
    parent:      i64    = -1,
    translation: float3 = float3 { 0.0, 0.0, 0.0 },
    rotation:    float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale:       float3 = float3 { 1.0, 1.0, 1.0 },
}

// Bounds-checked joint index resolver (native K formal verification target).
fn clamp_joint_index(idx: i64, joint_count: i64) -> i64
    requires joint_count > 0 && joint_count <= 64
    ensures result >= 0 && result < joint_count
{
    if idx < 0 { return 0; }
    if idx >= joint_count { return joint_count - 1; }
    return idx;
}

struct AnimKey {
    time:  f32    = 0.0,
    value: float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
}

struct AnimChannel {
    target_node: i64 = -1,
    path_kind:   i64 = 0, // 0=translation, 1=rotation, 2=scale
    key_start:   i64 = 0,
    key_count:   i64 = 0,
}

root struct Asset {
    version_major: i64             = 0,
    version_minor: i64             = 0,
    positions:     float3[>..]     = [],
    normals:       float3[>..]     = [],
    texcoords:     float2[>..]     = [],
    uvs:           float2[>..]     = [], // Voyager's public spelling of TEXCOORD_0
    tangents:      float4[>..]     = [],
    buffer_views:  BufferViewInfo[>..] = [],
    accessors:     AccessorInfo[>..] = [],
    primitives:    Primitive[>..]  = [],
    skins:         Skin[>..]       = [],
    joint_nodes:   i64[>..]        = [],
    inverse_bind:  skeleton::Mat4[>..] = [],
    rest_pose:     skeleton::PoseTransform[>..] = [],
    animations:    Clip[>..]       = [],
    channels:      Channel[>..]    = [],
    keys:          Keyframe[>..]   = [],
    joints:        u8[4][>..]      = [],
    weights:       float4[>..]     = [],
    indices:       u32[>..]        = [],
    nodes:         NodeInfo[>..]   = [],
    materials:     MaterialInfo[>..] = [],
    texture_sources: i64[>..]      = [],
    images:        ImageInfo[>..]  = [],
    image_bytes:   u8[>..]        = [],
    buffer_bytes:  u8[>..]         = [],
    accessor_count: i64            = 0,
    mesh_count:    i64             = 0,
    skin_count:    i64             = 0,
    valid:         bool            = false,
}

// Bounds- and overflow-checked non-negative integer token parser for untrusted glTF JSON.
// Returns (value, true) if a valid unsigned decimal integer in [0, max_val] starts at pos,
// advancing pos past the digits; otherwise returns (-1, false) without OOB or overflow.
fn parse_u32_token(src: const u8[:], pos: i64&, max_val: i64) -> i64, bool {
    if pos < 0 || pos >= src.len || max_val < 0 || max_val > MAX_U32_VAL {
        return -1, false;
    }
    var i = pos;
    while i < src.len && (src[i] == ' ' || src[i] == '\t' || src[i] == '\r' || src[i] == '\n') {
        i += 1;
    }
    if i >= src.len || src[i] < '0' || src[i] > '9' {
        return -1, false;
    }
    var val: i64 = 0;
    var digits: i64 = 0;
    while i < src.len && src[i] >= '0' && src[i] <= '9' {
        let d = (src[i] - '0') as i64;
        if val > (max_val - d) / 10 {
            return -1, false;
        }
        val = val * 10 + d;
        digits += 1;
        i += 1;
    }
    if digits == 0 || val > max_val {
        return -1, false;
    }
    pos = i;
    return val, true;
}

fn b64_val(c: u8) -> i64 {
    if c >= 'A' && c <= 'Z' { return (c - 'A') as i64; }
    if c >= 'a' && c <= 'z' { return 26 + (c - 'a') as i64; }
    if c >= '0' && c <= '9' { return 52 + (c - '0') as i64; }
    if c == '+' { return 62; }
    if c == '/' { return 63; }
    return -1;
}

let GLB_MAGIC:      u32 = 1179937895; // "glTF" little-endian 0x46546C67
let GLB_VER:        u32 = 2;
let GLB_CHUNK_JSON: u32 = 1313821514; // "JSON" little-endian 0x4E4F534A
let GLB_CHUNK_BIN:  u32 = 5130562;    // "BIN\0" little-endian 0x004E4942
let GLB_MAX_BYTES:  i64 = 16777216;   // 16 MiB hard safety cap

struct GlbHeader {
    magic:    u32 = 0,
    version:  u32 = 0,
    length:   u32 = 0,
    json_len: u32 = 0,
    bin_off:  u32 = 0,
    bin_len:  u32 = 0,
}

fn read_u32_le(buf: const u8[:], off: i64) -> u32 {
    let b0 = buf[off] as u32;
    let b1 = (buf[off + 1] as u32) << 8;
    let b2 = (buf[off + 2] as u32) << 16;
    let b3 = (buf[off + 3] as u32) << 24;
    return b0 | b1 | b2 | b3;
}

// Strictly bounds- and alignment-checked binary glTF 2.0 (.glb) header & chunk validator (CBMC Rule R7 target).
// Returns (GlbHeader, true) iff buf is a valid GLB v2 container with 4-byte aligned JSON chunk
// (and optional BIN chunk) fitting completely inside buf.len <= GLB_MAX_BYTES.
fn parse_glb_header(buf: const u8[:]) -> GlbHeader, bool {
    var h = GlbHeader { .. };
    if buf.len < 20 || buf.len > GLB_MAX_BYTES {
        return h, false;
    }
    let magic = read_u32_le(buf, 0);
    let ver = read_u32_le(buf, 4);
    let total = read_u32_le(buf, 8);
    if magic != GLB_MAGIC || ver != GLB_VER {
        return h, false;
    }
    if total != buf.len || (total & 3) != 0 {
        return h, false;
    }
    let jlen = read_u32_le(buf, 12);
    let jtype = read_u32_le(buf, 16);
    if jtype != GLB_CHUNK_JSON || jlen == 0 || (jlen & 3) != 0 {
        return h, false;
    }
    let jlen_i: i64 = jlen;
    let json_end: i64 = 20 + jlen_i;
    if json_end > buf.len {
        return h, false;
    }
    var bin_off: u32 = 0;
    var bin_len: u32 = 0;
    if json_end < buf.len {
        if json_end + 8 > buf.len {
            return h, false;
        }
        let blen = read_u32_le(buf, json_end);
        let btype = read_u32_le(buf, json_end + 4);
        if btype != GLB_CHUNK_BIN || (blen & 3) != 0 {
            return h, false;
        }
        let blen_i: i64 = blen;
        if json_end + 8 + blen_i != buf.len {
            return h, false;
        }
        bin_off = (json_end + 8) as u32;
        bin_len = blen;
    }
    h = GlbHeader {
        magic: magic, version: ver, length: total,
        json_len: jlen, bin_off: bin_off, bin_len: bin_len,
    };
    return h, true;
}

// Bounded base64 with canonical padding. Flush each quartet before shifting again.
fn decode_base64(src: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if src.len % 4 != 0 || src.len > (MAX_BYTES + 2) / 3 * 4 { return false; }
    for i in src.len / 4 {
        let p = i * 4;
        let a = b64_val(src[p]); let b = b64_val(src[p+1]);
        let c = b64_val(src[p+2]); let d = b64_val(src[p+3]);
        if a < 0 || b < 0 { return false; }
        out.push(((a << 2) | (b >> 4)) as u8);
        if c < 0 {
            return src[p+2] == '=' && src[p+3] == '=' && p+4 == src.len && (b & 15) == 0 && out.len <= MAX_BYTES;
        }
        out.push((((b & 15) << 4) | (c >> 2)) as u8);
        if d < 0 { return src[p+3] == '=' && p+4 == src.len && (c & 3) == 0 && out.len <= MAX_BYTES; }
        out.push((((c & 3) << 6) | d) as u8);
    }
    return out.len <= MAX_BYTES;
}

fn read_u16_le(buf: const u8[:], off: i64) -> u32 {
    if off < 0 || off > buf.len - 2 { return 0; }
    return binary::u16le(buf, off);
}

fn read_i16_le_norm(buf: const u8[:], off: i64) -> f32 {
    let raw = read_u16_le(buf, off) as i64;
    return (if raw >= 32768 { raw - 65536 } else { raw }) / 1000.0;
}

// For callers decoding a single component. The parser rejects non-finite
// components in unpack instead of replacing them with zeros.
fn read_f32_le(buf: const u8[:], off: i64) -> f32 {
    if off < 0 || off > buf.len - 4 { return 0.0; }
    let value = binary::f32_of_bits(read_u32_le(buf, off));
    return if finite(value) { value } else { 0.0 };
}

fn clear_asset(out: Asset&) {
    out.version_major = 0; out.version_minor = 0;
    out.positions.clear(); out.normals.clear(); out.texcoords.clear();
    out.uvs.clear(); out.tangents.clear(); out.buffer_views.clear(); out.accessors.clear();
    out.primitives.clear(); out.skins.clear(); out.joint_nodes.clear(); out.inverse_bind.clear();
    out.rest_pose.clear(); out.animations.clear(); out.channels.clear(); out.keys.clear();
    out.joints.clear(); out.weights.clear(); out.indices.clear();
    out.nodes.clear(); out.materials.clear(); out.buffer_bytes.clear();
    out.texture_sources.clear(); out.images.clear(); out.image_bytes.clear();
    out.accessor_count = 0; out.mesh_count = 0; out.skin_count = 0;
    out.valid = false;
}

// Missing optional members use defaults. An invalid value is never treated as missing.
fn count(n: json::Node?) -> i64 {
    guard n else { return 0; }
    return match n.val { Arr a => a.count, _ => -1 };
}

fn object(n: json::Node?) -> bool {
    guard n else { return false; }
    return match n.val { Obj => true, _ => false };
}

fn first(n: json::Node?) -> json::Node? {
    guard n else { return null; }
    return n.first;
}

fn uint(n: json::Node?, missing: i64 = -1) -> i64 {
    guard n else { return missing; }
    let f, ok = json::as_f64(n);
    if !ok || !(f >= 0.0 && f <= MAX_U32_VAL) || round(f) != f { return -2; }
    return f as i64;
}

fn field(n: json::Node?, key: const u8[:], missing: i64 = -1) -> i64 {
    return uint(json::member(n, key), missing);
}

fn finite(v: f32) -> bool { return (binary::bits_of_f32(v) & 0x7f800000) != 0x7f800000; }

fn valid_image_range(offset: i64, length: i64, total: i64) -> bool
    requires offset >= 0 && length >= 0 && total >= 0
    ensures result == (offset <= total && length <= total - offset)
{
    return offset <= total && length <= total - offset;
}

fn vector(n: json::Node?, dst: f32[:]) -> bool {
    if count(n) != dst.len { return false; }
    var v = first(n);
    var i: i64 = 0;
    while v {
        let x, ok = json::as_f64(v);
        if !ok || !(x >= -3.40282346e38 && x <= 3.40282346e38) { return false; }
        dst[i] = x as f32;
        v .= v.next;
        i += 1;
    }
    return true;
}

fn from_array(a: const f32[:]) -> skeleton::Mat4 {
    return skeleton::Mat4 {
        c0: float4 { a[0], a[1], a[2], a[3] },
        c1: float4 { a[4], a[5], a[6], a[7] },
        c2: float4 { a[8], a[9], a[10], a[11] },
        c3: float4 { a[12], a[13], a[14], a[15] },
    };
}

fn factor(n: json::Node?, missing: f32 = 1.0) -> f32 {
    guard n else { return missing; }
    let x, ok = json::as_f64(n);
    if !ok || !(x >= 0.0 && x <= 1.0) { return -1.0; }
    return x as f32;
}

fn read_principled(node: json::Node?, m: MaterialInfo&) -> bool {
    let ext = json::member(node, "extensions");
    let coat = json::member(ext, "KHR_materials_clearcoat");
    let sheen = json::member(ext, "KHR_materials_sheen");
    let glass = json::member(ext, "KHR_materials_transmission");
    let optic = json::member(ext, "KHR_materials_ior");
    let emstr = json::member(ext, "KHR_materials_emissive_strength");
    if (ext && !object(ext)) || (coat && !object(coat)) || (sheen && !object(sheen))
       || (glass && !object(glass)) || (optic && !object(optic)) || (emstr && !object(emstr)) { return false; }
    m.clearcoat = factor(json::member(coat, "clearcoatFactor"), 0.0);
    m.clearcoat_roughness = factor(json::member(coat, "clearcoatRoughnessFactor"), m.clearcoat_roughness);
    m.transmission = factor(json::member(glass, "transmissionFactor"), 0.0);
    if m.clearcoat < 0.0 || m.clearcoat_roughness < 0.0 || m.transmission < 0.0 { return false; }
    let ior = json::member(optic, "ior");
    if ior {
        let value, ok = json::as_f64(ior);
        if !ok || !is_finite(value) || value < 1.0 { return false; }
        m.ior = min(value, 2.5) as f32;
    }
    var rgb: f32[3] = [0.0; 3];
    let light = json::member(node, "emissiveFactor");
    if light {
        if !vector(light, rgb[..]) { return false; }
        for x in rgb { if x < 0.0 || x > 1.0 { return false; } }
        var em_mult: f32 = 1.0;
        let es = json::member(emstr, "emissiveStrength");
        if es {
            let v, ok = json::as_f64(es);
            if !ok || !is_finite(v) || v < 0.0 { return false; }
            em_mult = min(v, 1000.0) as f32;
        }
        m.emissive = float3 { rgb[0] * em_mult, rgb[1] * em_mult, rgb[2] * em_mult };
    }
    let tint = json::member(sheen, "sheenColorFactor");
    if tint {
        if !vector(tint, rgb[..]) { return false; }
        for x in rgb {
            if x < 0.0 || x > 1.0 { return false; }
            m.sheen = max(m.sheen, x); // scalar sheen strength in the GPU material
        }
    }
    return true;
}

// Texture slots use -1 for an absent reference and a bounded unsigned index
// for a live glTF texture. Keeping this rule in one verified helper prevents
// malformed optional slots from reaching the native texture-array owner.
fn valid_material_texture_id(texture_id: i64) -> bool
    ensures result == (texture_id == -1 || (texture_id >= 0 && texture_id <= MAX_U32_VAL))
{
    return texture_id == -1 || (texture_id >= 0 && texture_id <= MAX_U32_VAL);
}

fn read_materials(arr: json::Node?, out: Asset&) -> bool {
    if count(arr) < 0 || count(arr) > MAX_PARTS { return false; }
    var cur = first(arr);
    while cur {
        if !object(cur) { return false; }
        let p = json::member(cur, "pbrMetallicRoughness");
        if p && !object(p) { return false; }
        var m = MaterialInfo { .. };
        let c = json::member(p, "baseColorFactor");
        if c {
            var a: f32[4] = [0.0; 4];
            if !vector(c, a[..]) { return false; }
            for x in a { if x < 0.0 || x > 1.0 { return false; } }
            m.base_color = float4 { a[0], a[1], a[2], a[3] };
        }
        let base_texture = json::member(p, "baseColorTexture");
        if base_texture && !object(base_texture) { return false; }
        m.base_color_texture = field(base_texture, "index");
        let mr_texture = json::member(p, "metallicRoughnessTexture");
        if mr_texture && !object(mr_texture) { return false; }
        m.roughness_texture = field(mr_texture, "index");
        m.metallic_texture = m.roughness_texture;
        let normal_texture = json::member(cur, "normalTexture");
        let occlusion_texture = json::member(cur, "occlusionTexture");
        let emissive_texture = json::member(cur, "emissiveTexture");
        if (normal_texture && !object(normal_texture)) ||
           (occlusion_texture && !object(occlusion_texture)) ||
           (emissive_texture && !object(emissive_texture)) { return false; }
        m.normal_texture = field(normal_texture, "index");
        m.occlusion_texture = field(occlusion_texture, "index");
        m.emissive_texture = field(emissive_texture, "index");
        if !valid_material_texture_id(m.base_color_texture) ||
           !valid_material_texture_id(m.normal_texture) ||
           !valid_material_texture_id(m.roughness_texture) ||
           !valid_material_texture_id(m.metallic_texture) ||
           !valid_material_texture_id(m.occlusion_texture) ||
           !valid_material_texture_id(m.emissive_texture) { return false; }
        m.metallic = factor(json::member(p, "metallicFactor"));
        m.roughness = factor(json::member(p, "roughnessFactor"));
        if m.metallic < 0.0 || m.roughness < 0.0 { return false; }
        if !read_principled(cur, m) { return false; }
        out.materials.push(m);
        cur .= cur.next;
    }
    return true;
}

fn local_matrix(n: NodeInfo) -> skeleton::Mat4 {
    if n.has_matrix { return n.matrix; }
    return skeleton::mat4_from_trs(n.translation, n.rotation, n.scale);
}

// Parents need not precede children in the source array. A bounded walk also rejects cycles.
fn update_world(out: Asset&) -> bool {
    for i in out.nodes.len {
        var mat = local_matrix(out.nodes[i]);
        var parent = out.nodes[i].parent;
        var depth: i64 = 0;
        while parent >= 0 {
            depth += 1;
            if parent >= out.nodes.len || depth >= out.nodes.len { return false; }
            mat = skeleton::mat4_mul(local_matrix(out.nodes[parent]), mat);
            parent = out.nodes[parent].parent;
        }
        out.nodes[i].world = mat;
    }
    return true;
}

fn read_nodes(doc: json::Node?, out: Asset&) -> bool {
    let arr = json::member(doc, "nodes");
    let len = count(arr);
    if len < 0 || len > MAX_NODES { return false; }
    out.nodes.resize(len, NodeInfo { .. });
    var cur = first(arr);
    var i: i64 = 0;
    while cur {
        if !object(cur) { return false; }
        var node = out.nodes[i];
        node.mesh = field(cur, "mesh");
        node.skin = field(cur, "skin");
        if node.mesh < -1 || node.mesh >= out.mesh_count || node.skin < -1 || node.skin >= out.skin_count { return false; }
        if node.skin >= 0 && node.mesh < 0 { return false; }
        let t = json::member(cur, "translation");
        let r = json::member(cur, "rotation");
        let s = json::member(cur, "scale");
        let m = json::member(cur, "matrix");
        var f: f32[16] = [0.0; 16];
        if m {
            if t || r || s || !vector(m, f[..]) { return false; }
            if f[3] != 0.0 || f[7] != 0.0 || f[11] != 0.0 || f[15] != 1.0 { return false; }
            node.has_matrix = true;
            node.matrix = from_array(f[..]);
        }
        if t {
            if !vector(t, f[..3]) { return false; }
            node.translation = float3 { f[0], f[1], f[2] };
        }
        if r {
            if !vector(r, f[..4]) { return false; }
            let q = float4 { f[0], f[1], f[2], f[3] };
            if abs(dot(q, q) - 1.0) > 0.002 { return false; }
            node.rotation = q;
        }
        if s {
            if !vector(s, f[..3]) { return false; }
            node.scale = float3 { f[0], f[1], f[2] };
        }
        out.nodes[i] = node;
        let children = json::member(cur, "children");
        if count(children) < 0 { return false; }
        var c = first(children);
        while c {
            let id = uint(c);
            if id < 0 || id >= len || out.nodes[id].parent != -1 { return false; }
            out.nodes[id].parent = i;
            c .= c.next;
        }
        cur .= cur.next;
        i += 1;
    }
    if !update_world(out) { return false; }
    let scenes = json::member(doc, "scenes");
    let selected = field(doc, "scene", if scenes { 0 } else { -1 });
    if count(scenes) < 0 || selected < -1 || selected >= count(scenes) { return false; }
    var scene = first(scenes);
    var si: i64 = 0;
    while scene {
        let roots = json::member(scene, "nodes");
        if !object(scene) || count(roots) < 0 { return false; }
        var root_node = first(roots);
        while root_node {
            let id = uint(root_node);
            if id < 0 || id >= len || out.nodes[id].parent >= 0 { return false; }
            if si == selected { out.nodes[id].active = true; }
            root_node .= root_node.next;
        }
        si += 1;
        scene .= scene.next;
    }
    for idx in len {
        var top = idx;
        while out.nodes[top].parent >= 0 { top = out.nodes[top].parent; }
        out.nodes[idx].active = selected < 0 || out.nodes[top].active;
    }
    return true;
}

struct BufferRange { start: i64, size: i64 }
struct View { buffer: i64, start: i64, offset: i64, size: i64, stride: i64, target: i64 }
struct Accessor {
    start: i64 = 0, stride: i64 = 0, count: i64 = 0, components: i64 = 0,
    kind: i64 = 0, size: i64 = 0, target: i64 = 0, normalized: bool = false,
    explicit_stride: bool = false, offset: i64 = 0, view: i64 = -1,
}

// Multiple embedded buffers share a packed byte arena. Range checks always use the
// logical byteLength, never GLB padding or the length of the following buffer.
fn read_buffers(doc: json::Node?, bin: const u8[:], external: bool, legacy: bool,
                ranges: BufferRange[>..]&, out: Asset&) -> bool {
    let buffers = json::member(doc, "buffers");
    // KX Voyager also emits a compact GLB whose only buffer is the BIN
    // chunk. Retain all view/accessor bounds and reject non-zero buffer IDs.
    if !buffers && !external && bin.len > 0 && count(json::member(doc, "bufferViews")) > 0 {
        ranges.push(BufferRange { start: 0, size: bin.len });
        out.buffer_bytes.append(bin);
        return true;
    }
    if count(buffers) < 0 || count(buffers) > MAX_PARTS { return false; }
    var cur = first(buffers);
    var used = false;
    var decoded: u8[>..] = [];
    while cur {
        var size = field(cur, "byteLength");
        let base = out.buffer_bytes.len;
        let uri_node = json::member(cur, "uri");
        let uri, has_uri = json::as_string(uri_node);
        if uri_node && !has_uri { return false; }
        if has_uri && uri.len >= 5 && uri[..5] == "data:" {
            var pos: i64 = 5;
            while pos < uri.len && uri[pos] != ',' { pos += 1; }
            if pos >= uri.len || pos < 12 || uri[pos-7..pos] != ";base64" { return false; }
            if !decode_base64(uri[pos+1..], decoded) { return false; }
            if legacy && size == -1 { size = decoded.len; }
            if size < 1 || size > MAX_BYTES - base || size != decoded.len { return false; }
            out.buffer_bytes.append(decoded[..]);
        } else {
            // A GLB BIN belongs to buffer 0 with no URI. External bytes are supplied
            // explicitly through parse_gltf_external, and only for one non-data URI.
            if used || external != has_uri || (!external && ranges.len > 0) || (external && uri.len == 0) { return false; }
            if size < 1 || size > MAX_BYTES - base || size > bin.len || bin.len - size > (if external { 0 } else { 3 }) { return false; }
            out.buffer_bytes.append(bin[..size]);
            used = true;
        }
        ranges.push(BufferRange { start: base, size: size });
        cur .= cur.next;
    }
    return used || bin.len == 0;
}

fn read_views(arr: json::Node?, buffers: const BufferRange[:], views: View[>..]&) -> bool {
    if count(arr) < 0 || count(arr) > MAX_VIEWS { return false; }
    var cur = first(arr);
    while cur {
        let id = field(cur, "buffer");
        let start = field(cur, "byteOffset", 0);
        let size = field(cur, "byteLength");
        let stride = field(cur, "byteStride");
        let target = field(cur, "target");
        if id < 0 || id >= buffers.len || start < 0 || size < 1 || start + size > buffers[id].size { return false; }
        if stride != -1 && (stride < 4 || stride > 252 || stride % 4 != 0) { return false; }
        if target != -1 && target != 34962 && target != 34963 { return false; }
        views.push(View { buffer: id, start: buffers[id].start + start, offset: start, size: size, stride: stride, target: target });
        cur .= cur.next;
    }
    return true;
}

fn read_images(doc: json::Node?, views: const View[:], out: Asset&) -> bool {
    let arr = json::member(doc, "images");
    if count(arr) < 0 || count(arr) > MAX_PARTS { return false; }
    var cur = first(arr);
    var decoded: u8[>..] = [];
    while cur {
        if !object(cur) { return false; }
        let mime = json::member(cur, "mimeType");
        let mime_value, has_mime = json::as_string(mime);
        if mime && !has_mime { return false; }
        if has_mime && !(mime_value == "image/png" || mime_value == "image/jpeg" || mime_value == "image/jpg") {
            return false;
        }
        let view_id = field(cur, "bufferView");
        let uri_node = json::member(cur, "uri");
        let uri, has_uri = json::as_string(uri_node);
        if uri_node && !has_uri { return false; }
        if view_id >= 0 {
            if has_uri || view_id >= views.len { return false; }
            let view = views[view_id];
            if view.start < 0 || view.size <= 0 || !valid_image_range(view.start, view.size, out.buffer_bytes.len) {
                return false;
            }
            let offset = out.image_bytes.len;
            out.image_bytes.append(out.buffer_bytes[view.start..view.start + view.size]);
            out.images.push(ImageInfo { byte_offset: offset, byte_length: view.size });
        } else {
            if view_id < -1 || !has_uri || uri.len < 12 || uri[..5] != "data:" { return false; }
            var comma: i64 = 5;
            while comma < uri.len && uri[comma] != ',' { comma += 1; }
            if comma >= uri.len || comma < 12 || uri[comma - 7..comma] != ";base64" { return false; }
            if !decode_base64(uri[comma + 1..], decoded) || decoded.len <= 0 { return false; }
            let offset = out.image_bytes.len;
            out.image_bytes.append(decoded[..]);
            out.images.push(ImageInfo { byte_offset: offset, byte_length: decoded.len });
        }
        cur .= cur.next;
    }
    return true;
}

fn read_texture_sources(doc: json::Node?, out: Asset&) -> bool {
    let arr = json::member(doc, "textures");
    if count(arr) < 0 || count(arr) > MAX_PARTS { return false; }
    var cur = first(arr);
    while cur {
        if !object(cur) { return false; }
        let source = field(cur, "source");
        if source < -1 || source >= out.images.len { return false; }
        out.texture_sources.push(source);
        cur .= cur.next;
    }
    for material in out.materials {
        let texture_ids: i64[6] = [material.base_color_texture, material.normal_texture,
                                   material.roughness_texture, material.metallic_texture,
                                   material.occlusion_texture, material.emissive_texture];
        for texture_id in texture_ids {
            if texture_id >= 0 {
                if texture_id >= out.texture_sources.len { return false; }
                let image = out.texture_sources[texture_id];
                if image < 0 || image >= out.images.len { return false; }
            }
        }
    }
    return true;
}

fn read_accessors(arr: json::Node?, views: const View[:], accessors: Accessor[>..]&) -> bool {
    var cur = first(arr);
    while cur {
        let view_id = field(cur, "bufferView");
        if view_id < 0 || view_id >= views.len || json::member(cur, "sparse") { return false; }
        let view = views[view_id];
        let off = field(cur, "byteOffset", 0);
        let n = field(cur, "count");
        let kind = field(cur, "componentType");
        let typ, ok = json::as_string(json::member(cur, "type"));
        let norm = json::member(cur, "normalized");
        let normalized, norm_ok = json::as_bool(norm);
        if !ok || (norm && !norm_ok) || n <= 0 || off < 0 || (normalized && kind >= 5125) { return false; }
        let size: i64 = if kind == 5120 || kind == 5121 { 1 } else if kind == 5122 || kind == 5123 { 2 }
                        else if kind == 5125 || kind == 5126 { 4 } else { 0 };
        let dim: i64 = if typ == "SCALAR" { 1 } else if typ == "VEC2" { 2 } else if typ == "VEC3" { 3 }
                       else if typ == "VEC4" { 4 } else if typ == "MAT4" && kind == 5126 { 16 } else { 0 };
        // Alignment is relative to the original buffer, not the packed arena.
        if size == 0 || dim == 0 || off % size != 0 || (view.offset + off) % size != 0 { return false; }
        let row = size * dim;
        let stride = if view.stride < 0 { row } else { view.stride };
        // All JSON integers are bounded by MAX_U32_VAL and stride <= 252.
        if stride < row || stride % size != 0 || off + stride * (n-1) + row > view.size { return false; }
        accessors.push(Accessor {
            start: view.start + off, stride: stride, count: n, components: dim,
            kind: kind, size: size, target: view.target, normalized: normalized,
            explicit_stride: view.stride >= 0, offset: off, view: view_id,
        });
        cur .= cur.next;
    }
    return true;
}

fn raw_unsigned(bytes: const u8[:], a: Accessor, row: i64, column: i64) -> i64 {
    let at = a.start + row * a.stride + column * a.size;
    if a.size == 1 { return bytes[at]; }
    if a.size == 2 { return binary::u16le(bytes, at); }
    return binary::u32le(bytes, at);
}

fn unpack(bytes: const u8[:], a: Accessor, row: i64, dst: f32[:]) -> bool {
    if row >= a.count || dst.len != a.components { return false; }
    for j in dst.len {
        let v = raw_unsigned(bytes, a, row, j);
        if a.kind == 5126 {
            let x = binary::f32_of_bits(v as u32);
            if !finite(x) { return false; }
            dst[j] = x;
        } else if a.normalized && (a.kind == 5120 || a.kind == 5122) {
            let high: i64 = if a.kind == 5120 { 128 } else { 32768 };
            let signed = if v >= high { v - 2*high } else { v };
            dst[j] = max(-1.0, signed / ((high - 1) as f32));
        } else if a.normalized {
            dst[j] = v / (if a.kind == 5121 { 255.0 } else { 65535.0 });
        } else { dst[j] = v; }
    }
    return true;
}

fn read_skins(arr: json::Node?, accessors: const Accessor[:], out: Asset&) -> bool {
    var cur = first(arr);
    while cur {
        let joints = json::member(cur, "joints");
        let n = count(joints);
        let root_idx = field(cur, "skeleton");
        let inv = field(cur, "inverseBindMatrices");
        if n <= 0 || n > MAX_JOINTS || root_idx < -1 || root_idx >= out.nodes.len { return false; }
        if inv < -1 || inv >= accessors.len { return false; }
        if inv >= 0 {
            let a = accessors[inv];
            if a.components != 16 || a.count < n || a.explicit_stride || a.target >= 0 { return false; }
        }
        let base = out.joint_nodes.len;
        out.skins.push(Skin { first_joint: base, count: n });
        var j = first(joints);
        while j {
            let node = uint(j);
            if node < 0 || node >= out.nodes.len { return false; }
            for k in base..out.joint_nodes.len { if out.joint_nodes[k] == node { return false; } }
            var mat = skeleton::mat4_identity();
            if inv >= 0 {
                var data: f32[16] = [0.0; 16];
                if !unpack(out.buffer_bytes[..], accessors[inv], out.joint_nodes.len - base, data[..]) { return false; }
                if data[3] != 0.0 || data[7] != 0.0 || data[11] != 0.0 || data[15] != 1.0 { return false; }
                mat = from_array(data[..]);
            }
            out.joint_nodes.push(node);
            out.inverse_bind.push(mat);
            j .= j.next;
        }
        cur .= cur.next;
    }
    return true;
}

fn attribute(acc: const Accessor[:], id: i64, dim: i64, n: i64, integer: bool, normalized: bool) -> bool {
    if id == -1 { return true; }
    if id < 0 || id >= acc.len { return false; }
    let a = acc[id];
    if a.components != dim || a.count != n || a.target == 34963 || a.offset % 4 != 0 || a.stride % 4 != 0 { return false; }
    if a.kind == 5126 { return !integer; }
    return (a.kind == 5121 || a.kind == 5123) && (if integer { !a.normalized } else { normalized && a.normalized });
}

fn read_primitive(p: json::Node?, mesh: i64, acc: const Accessor[:], out: Asset&) -> bool {
    if out.primitives.len >= MAX_PARTS || field(p, "mode", 4) != 4 { return false; }
    let attrs = json::member(p, "attributes");
    let tangent = field(attrs, "TANGENT");
    let pos = field(attrs, "POSITION"); let norm = field(attrs, "NORMAL");
    let uv = field(attrs, "TEXCOORD_0"); let joint = field(attrs, "JOINTS_0");
    let weight = field(attrs, "WEIGHTS_0"); let idx = field(p, "indices"); let mat = field(p, "material");
    if pos < 0 || pos >= acc.len || idx < -1 || idx >= acc.len || mat < -1 || mat >= out.materials.len { return false; }
    let n = acc[pos].count;
    let base = out.positions.len;
    if n > MAX_VERTS - base || (joint == -1) != (weight == -1) { return false; }
    if !attribute(acc, pos, 3, n, false, false) || !attribute(acc, norm, 3, n, false, false)
       || !attribute(acc, uv, 2, n, false, true) || !attribute(acc, joint, 4, n, true, false)
       || !attribute(acc, tangent, 4, n, false, false)
       || !attribute(acc, weight, 4, n, false, true) { return false; }
    let ids: i64[6] = [pos, norm, uv, joint, weight, tangent];
    for id, i in ids {
        if id < 0 { continue; }
        if idx >= 0 && acc[id].view == acc[idx].view { return false; }
        if !acc[id].explicit_stride {
            for j in i {
                if ids[j] >= 0 && ids[j] != id && acc[ids[j]].view == acc[id].view { return false; }
            }
        }
    }
    let start_idx = out.indices.len;
    let num_idx = if idx >= 0 { acc[idx].count } else { n };
    if num_idx % 3 != 0 || num_idx > MAX_INDICES - start_idx { return false; }
    if idx >= 0 {
        let index = acc[idx];
        if index.components != 1 || index.normalized || index.explicit_stride || index.target == 34962 ||
            (index.kind != 5121 && index.kind != 5123 && index.kind != 5125) { return false; }
    }
    for i in num_idx {
        var id = i;
        if idx >= 0 {
            id = raw_unsigned(out.buffer_bytes[..], acc[idx], i, 0);
            if (acc[idx].size == 1 && id == 255) || (acc[idx].size == 2 && id == 65535) { return false; }
        }
        if id >= n { return false; }
        out.indices.push((base + id) as u32);
    }
    for i in n {
        var f: f32[4] = [0.0; 4];
        if !unpack(out.buffer_bytes[..], acc[pos], i, f[..3]) { return false; }
        out.positions.push(float3 { f[0], f[1], f[2] });
        var normal = float3 { 0.0, 0.0, 0.0 };
        if norm >= 0 {
            if !unpack(out.buffer_bytes[..], acc[norm], i, f[..3]) { return false; }
            normal = float3 { f[0], f[1], f[2] };
            if !(length(normal) > 0.00001 && length(normal) < 2.0) { return false; }
            normal = normalize(normal);
        }
        out.normals.push(normal);
        var coords = float2 { 0.0, 0.0 };
        if uv >= 0 {
            if !unpack(out.buffer_bytes[..], acc[uv], i, f[..2]) { return false; }
            coords = float2 { f[0], f[1] };
        }
        out.texcoords.push(coords);
        var tan = float4 { 1.0, 0.0, 0.0, 1.0 };
        if tangent >= 0 {
            if !unpack(out.buffer_bytes[..], acc[tangent], i, f[..]) || abs(f[3]) != 1.0 { return false; }
            let t = float3 { f[0], f[1], f[2] };
            if !(length(t) > 0.00001 && length(t) < 2.0) { return false; }
            tan = float4 { t.x, t.y, t.z, f[3] };
        }
        out.tangents.push(tan);
        var joints: u8[4] = [0; 4];
        var weights = float4 { 1.0, 0.0, 0.0, 0.0 };
        if joint >= 0 {
            for j in 4 {
                let val = raw_unsigned(out.buffer_bytes[..], acc[joint], i, j);
                if val >= MAX_JOINTS { return false; }
                joints[j] = val as u8;
            }
            if !unpack(out.buffer_bytes[..], acc[weight], i, f[..]) { return false; }
            for x in f { if x < 0.0 || x > 1.0 { return false; } }
            let sum = f[0] + f[1] + f[2] + f[3];
            if sum <= 0.0 { return false; }
            weights = float4 { f[0] / sum, f[1] / sum, f[2] / sum, f[3] / sum };
        }
        out.joints.push(joints);
        out.weights.push(weights);
    }
    out.primitives.push(Primitive {
        mesh: mesh, material: mat, first_vertex: base, vertex_count: n,
        first_index: start_idx, index_count: num_idx, skinned: joint >= 0, has_normals: norm >= 0,
    });
    return true;
}

// Backward-compatible fixed-point KX fixture. This never applies to glTF primitives.
fn read_legacy(doc: json::Node?, out: Asset&) -> bool {
    let n = field(doc, "kxVertexCount");
    let k = field(doc, "kxIndexCount", 0);
    if n <= 0 || n > MAX_VERTS || k < 0 || k > MAX_INDICES || k % 3 != 0 || n * 6 + k * 2 > out.buffer_bytes.len { return false; }
    let buf = out.buffer_bytes[..];
    for i in n {
        var p: f32[3] = [0.0; 3];
        for j in 3 {
            p[j] = read_i16_le_norm(buf, i * 6 + j * 2);
        }
        out.positions.push(float3 { p[0], p[1], p[2] });
        out.normals.push(float3 { 0.0, 1.0, 0.0 });
        out.texcoords.push(float2 { 0.0, 0.0 });
        out.tangents.push(float4 { 1.0, 0.0, 0.0, 1.0 });
        out.joints.push([0, 0, 0, 0]);
        out.weights.push(float4 { 1.0, 0.0, 0.0, 0.0 });
    }
    for i in k {
        let id = binary::u16le(buf, n * 6 + i * 2);
        if id >= n { return false; }
        out.indices.push(id);
    }
    return true;
}

fn parse_document(src: const u8[:], bin: const u8[:], external: bool, out: Asset&) -> bool {
    if src.len < 8 || src.len > MAX_BYTES || bin.len > MAX_BYTES { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let doc, err = json::parse(src, nodes, decoded);
    if !doc || err.len != 0 { return false; }
    let version, ok = json::as_string(json::member(json::member(doc, "asset"), "version"));
    if !ok || version != "2.0" || count(json::member(doc, "extensionsRequired")) != 0 { return false; }
    let min_version = json::member(json::member(doc, "asset"), "minVersion");
    if min_version {
        let v, ok_v = json::as_string(min_version);
        if !ok_v || v != "2.0" { return false; }
    }
    out.version_major = 2;
    let meshes = json::member(doc, "meshes");
    let access = json::member(doc, "accessors");
    let skins = json::member(doc, "skins");
    out.mesh_count = count(meshes);
    out.accessor_count = count(access);
    out.skin_count = count(skins);
    if out.mesh_count < 0 || out.mesh_count > MAX_PARTS || out.accessor_count < 0 ||
        out.accessor_count > MAX_ACCESSORS || out.skin_count < 0 || out.skin_count > MAX_NODES { return false; }
    if !read_materials(json::member(doc, "materials"), out) || !read_nodes(doc, out) { return false; }
    var ranges: BufferRange[>..] = [];
    var views: View[>..] = [];
    var acc: Accessor[>..] = [];
    let legacy = json::member(doc, "kxVertexCount");
    if legacy {
        if json::member(doc, "bufferViews") || !read_buffers(doc, bin, external, true, ranges, out) { return false; }
        var legacy_mesh = first(meshes);
        while legacy_mesh {
            if json::member(legacy_mesh, "primitives") { return false; }
            legacy_mesh .= legacy_mesh.next;
        }
        return read_legacy(doc, out);
    }
    if !read_buffers(doc, bin, external, false, ranges, out)
       || !read_views(json::member(doc, "bufferViews"), ranges[..], views)
       || !read_images(doc, views[..], out)
       || !read_texture_sources(doc, out)
       || !read_accessors(access, views[..], acc) || !read_skins(skins, acc[..], out)
       || !read_animations(json::member(doc, "animations"), acc[..], out) { return false; }
    // Publish the same checked ranges used by the dense decoder to clients
    // that need the source layout (notably interleaved or multi-buffer data).
    for v in views {
        out.buffer_views.push(BufferViewInfo {
            buffer: v.buffer, byte_offset: v.offset, byte_length: v.size,
            byte_stride: max(v.stride, 0), arena_start: v.start-v.offset,
        });
    }
    for a in acc {
        out.accessors.push(AccessorInfo {
            buffer_view: a.view, byte_offset: a.offset, component_type: a.kind,
            count: a.count, components: a.components,
        });
    }
    var mesh = first(meshes);
    var id: i64 = 0;
    while mesh {
        let prims = json::member(mesh, "primitives");
        if !object(mesh) || count(prims) < 0 { return false; }
        // Preserve the old no-buffer metadata probe, but it cannot be rendered.
        if count(prims) == 0 && (prims || ranges.len > 0 || out.nodes.len > 0) { return false; }
        var p = first(prims);
        while p {
            if !read_primitive(p, id, acc[..], out) { return false; }
            p .= p.next;
        }
        id += 1;
        mesh .= mesh.next;
    }
    // Mesh data can be instantiated by multiple nodes with different skin palettes.
    var expanded: i64 = 0;
    for node in out.nodes {
        if node.mesh < 0 { continue; }
        for p in out.primitives {
            if p.mesh != node.mesh { continue; }
            expanded += p.vertex_count;
            if expanded > MAX_INDICES { return false; }
            if node.skin < 0 { continue; }
            if !p.skinned { return false; }
            let n = out.skins[node.skin].count;
            for i in p.vertex_count {
                for j in out.joints[p.first_vertex+i] { if j >= n { return false; } }
            }
        }
    }
    return true;
}

fn parse_payload(src: const u8[:], bin: const u8[:], external: bool, out: Asset&) -> bool {
    clear_asset(out);
    if !parse_document(src, bin, external, out) {
        clear_asset(out);
        return false;
    }
    out.uvs.append(out.texcoords[..]);
    out.valid = true;
    return true;
}

// Return a byte offset in the packed arena, respecting the logical view even
// if there is more data in the next buffer or padding at the end of a GLB.
fn accessor_base_stride(out: const Asset&, acc_idx: i64) -> i64, i64, i64, i64, bool {
    if acc_idx < 0 || acc_idx >= out.accessors.len { return 0, 0, 0, 0, false; }
    let a = out.accessors[acc_idx];
    if a.buffer_view < 0 || a.buffer_view >= out.buffer_views.len { return 0, 0, 0, 0, false; }
    let v = out.buffer_views[a.buffer_view];
    let c = a.component_type;
    let size: i64 = if c == COMP_U8 || c == 5120 { 1 } else if c == COMP_U16 || c == 5122 { 2 }
                    else if c == COMP_U32 || c == COMP_F32 { 4 } else { 0 };
    if size == 0 || a.count <= 0 || a.count > MAX_BYTES || a.components <= 0 || a.components > 16 ||
       v.arena_start < 0 || v.arena_start > MAX_BYTES || v.byte_offset < 0 || v.byte_offset > MAX_BYTES ||
       v.byte_length <= 0 || v.byte_length > MAX_BYTES || a.byte_offset < 0 || a.byte_offset >= v.byte_length {
        return 0, 0, 0, 0, false;
    }
    let row = a.components * size;
    let stride = if v.byte_stride == 0 { row } else { v.byte_stride };
    let base = v.arena_start + v.byte_offset;
    if stride < row || stride > 252 || a.byte_offset + (a.count-1)*stride + row > v.byte_length ||
       base + v.byte_length > out.buffer_bytes.len { return 0, 0, 0, 0, false; }
    return base + a.byte_offset, stride, a.count, c, true;
}

fn parse_gltf_with_bin(src: const u8[:], bin_opt: const u8[:], out: Asset&) -> bool {
    if parse_payload(src, bin_opt, false, out) { return true; }
    return bin_opt.len > 0 && parse_gltf_external(src, bin_opt, out);
}

fn parse_gltf(src: const u8[:], out: Asset&) -> bool {
    return parse_payload(src, "", false, out);
}

fn parse_gltf_external(src: const u8[:], bin: const u8[:], out: Asset&) -> bool {
    return parse_payload(src, bin, true, out);
}

fn parse_glb(buf: const u8[:], out: Asset&) -> bool {
    let hdr, ok = parse_glb_header(buf);
    if !ok { clear_asset(out); return false; }
    let jend: i64 = 20 + hdr.json_len;
    let b0: i64 = hdr.bin_off;
    let b1: i64 = b0 + hdr.bin_len;
    return parse_payload(buf[20..jend], buf[b0..b1], false, out);
}

fn parse_asset(bytes: const u8[:], out: Asset&) -> bool {
    if bytes.len >= 4 && bytes[..4] == "glTF" { return parse_glb(bytes, out); }
    return parse_gltf(bytes, out);
}

// Convert the selected scene to posed geometry without baking over the source.
// Call update_world after editing node TRS and bake again for an updated pose.
struct SurfaceVertex { pos: float3, normal: float3, uv: float2 }
struct DrawRange { start: i64, count: i64, material: i64 }

fn xyz(v: float4) -> float3 { return float3 { v.x, v.y, v.z }; }
fn finite3(v: float3) -> bool { return finite(v.x) && finite(v.y) && finite(v.z); }

fn skin_matrix(a: const Asset&, skin: i64, vi: i64) -> skeleton::Mat4 {
    let w = a.weights[vi];
    let weights: f32[4] = [w.x, w.y, w.z, w.w];
    let zero = float4 { 0.0, 0.0, 0.0, 0.0 };
    var sum = skeleton::Mat4 { zero, zero, zero, zero };
    for k in 4 {
        if weights[k] == 0.0 { continue; }
        let j = a.skins[skin].first_joint + a.joints[vi][k];
        let mat = skeleton::mat4_mul(a.nodes[a.joint_nodes[j]].world, a.inverse_bind[j]);
        let f = float4 { weights[k], weights[k], weights[k], weights[k] };
        sum.c0 += mat.c0 * f;
        sum.c1 += mat.c1 * f;
        sum.c2 += mat.c2 * f;
        sum.c3 += mat.c3 * f;
    }
    return sum;
}

fn determinant(m: skeleton::Mat4) -> f32 {
    return dot(xyz(m.c0), cross(xyz(m.c1), xyz(m.c2)));
}

// Inverse-transpose normals, including mirrored and non-uniform node scales.
fn pose_vertex(a: const Asset&, node: NodeInfo, vi: i64) -> SurfaceVertex {
    let mat = if node.skin >= 0 { skin_matrix(a, node.skin, vi) } else { node.world };
    let v = a.positions[vi];
    let pos = xyz(skeleton::mat4_mul_vec4(mat, float4 { v.x, v.y, v.z, 1.0 }));
    let x = xyz(mat.c0); let y = xyz(mat.c1); let z = xyz(mat.c2);
    let n = a.normals[vi];
    var normal = cross(y, z) * float3 { n.x, n.x, n.x }
               + cross(z, x) * float3 { n.y, n.y, n.y }
               + cross(x, y) * float3 { n.z, n.z, n.z };
    if determinant(mat) < 0.0 { normal = -normal; }
    if length(normal) > 0.0 { normal = normalize(normal); }
    return SurfaceVertex { pos: pos, normal: normal, uv: a.texcoords[vi] };
}

fn bake(a: const Asset&, vertices: SurfaceVertex[>..]&, indices: u32[>..]&, draws: DrawRange[>..]&,
        recompute_smooth: bool = false) -> bool {
    vertices.clear(); indices.clear(); draws.clear();
    if !a.valid || a.primitives.len == 0 { return false; }
    var posed: SurfaceVertex[>..] = [];
    for ni in (if a.nodes.len > 0 { a.nodes.len } else { a.mesh_count }) {
        let node = if a.nodes.len > 0 { a.nodes[ni] } else { NodeInfo { mesh: ni, active: true, .. } };
        if !node.active || node.mesh < 0 { continue; }
        if node.skin < -1 || node.skin >= a.skins.len { return false; }
        let mirrored = node.skin < 0 && determinant(node.world) < 0.0;
        for p in a.primitives {
            if p.mesh != node.mesh { continue; }
            if draws.len >= MAX_PARTS || indices.len + p.index_count > MAX_INDICES { return false; }
            let base = vertices.len;
            let shared = p.has_normals || recompute_smooth;
            if base + (if shared { p.vertex_count } else { p.index_count }) > MAX_INDICES { return false; }
            posed.clear();
            for i in p.vertex_count {
                let vi = p.first_vertex + i;
                if node.skin >= 0 {
                    if !p.skinned { return false; }
                    for j in a.joints[vi] { if j >= a.skins[node.skin].count { return false; } }
                }
                let v = pose_vertex(a, node, vi);
                if !finite3(v.pos) || !finite3(v.normal) { return false; }
                posed.push(v);
            }
            if shared { vertices.append(posed[..]); }
            draws.push(DrawRange { start: indices.len, count: p.index_count, material: p.material });
            for tri in p.index_count / 3 {
                let k = p.first_index + tri * 3;
                let v0 = a.indices[k] - p.first_vertex;
                let v1 = a.indices[k + (if mirrored { 2 } else { 1 })] - p.first_vertex;
                let v2 = a.indices[k + (if mirrored { 1 } else { 2 })] - p.first_vertex;
                if shared {
                    indices.push((base+v0) as u32); indices.push((base+v1) as u32); indices.push((base+v2) as u32);
                } else {
                    // glTF requires flat shading if NORMAL is absent, even at shared indices.
                    let p0 = posed[v0].pos; let p1 = posed[v1].pos; let p2 = posed[v2].pos;
                    let dir = cross(p1-p0, p2-p0);
                    let face = if length(dir) > 0.0 { normalize(dir) } else { float3 { 0.0, 1.0, 0.0 } };
                    if !finite3(face) { return false; }
                    let start = vertices.len;
                    vertices.push(SurfaceVertex { p0, face, posed[v0].uv });
                    vertices.push(SurfaceVertex { p1, face, posed[v1].uv });
                    vertices.push(SurfaceVertex { p2, face, posed[v2].uv });
                    indices.push(start as u32); indices.push((start+1) as u32); indices.push((start+2) as u32);
                }
            }
        }
    }
    return draws.len > 0;
}

// Convert the selected, posed scene for Voyager. UVs follow the actual
// remapped indices, including mirrored instances and flat-shaded triangles.
fn to_mesh_data(a: const Asset&, out: geometry::MeshData&, recompute_smooth: bool = false) -> bool {
    geometry::clear(out);
    if !a.valid || a.positions.len == 0 || a.indices.len < 3 { return false; }
    if a.primitives.len == 0 {
        // The compact fixed-point KX fixture has no primitive or scene tree.
        for i in a.positions.len {
            out.verts.push(geometry::MeshVertex { pos: a.positions[i], uv: a.uvs[i], .. });
        }
        out.indices.append(a.indices[..]);
        geometry::recompute_normals(out);
    } else {
        var vertices: SurfaceVertex[>..] = [];
        var indices: u32[>..] = [];
        var draws: DrawRange[>..] = [];
        if !bake(a, vertices, indices, draws, recompute_smooth) { return false; }
        for v in vertices {
            out.verts.push(geometry::MeshVertex { pos: v.pos, normal: v.normal, uv: v.uv, .. });
        }
        out.indices.append(indices[..]);
        if recompute_smooth { geometry::recompute_normals(out); }
    }
    geometry::compute_tangents(out);
    geometry::compute_bounds(out);
    return true;
}

// Each animation owns contiguous tracks. Flattening shared samplers here keeps
// sampling independent of JSON and accessor storage. Bound the expanded key count.
fn read_animations(arr: json::Node?, acc: const Accessor[:], out: Asset&) -> bool {
    if count(arr) < 0 || count(arr) > MAX_PARTS { return false; }
    if !arr { return true; }
    for n in out.nodes {
        out.rest_pose.push(skeleton::PoseTransform { pos: n.translation, rot: n.rotation, scale: n.scale });
    }
    var samplers: Sampler[>..] = [];
    var clip = first(arr);
    while clip {
        samplers.clear();
        let sources = json::member(clip, "samplers");
        let targets = json::member(clip, "channels");
        if count(sources) < 1 || count(sources) > MAX_PARTS || count(targets) < 1 ||
           count(targets) > MAX_PARTS - out.channels.len { return false; }
        var s = first(sources);
        while s {
            let input = field(s, "input");
            let output = field(s, "output");
            let mode = json::member(s, "interpolation");
            let interp, ok = json::as_string(mode);
            if mode && (!ok || (interp != "LINEAR" && interp != "STEP")) { return false; }
            if input < 0 || input >= acc.len || output < 0 || output >= acc.len { return false; }
            let times = acc[input]; let values = acc[output];
            if times.kind != 5126 || times.components != 1 || times.count != values.count ||
               times.explicit_stride || values.explicit_stride || times.target >= 0 || values.target >= 0 { return false; }
            samplers.push(Sampler { input: input, output: output, step: interp == "STEP" });
            s .= s.next;
        }
        let start = out.channels.len;
        var duration: f32 = 0.0;
        var c = first(targets);
        while c {
            let id = field(c, "sampler");
            let target = json::member(c, "target");
            let node = field(target, "node");
            let path, ok = json::as_string(json::member(target, "path"));
            if !ok || node < 0 || node >= out.nodes.len || out.nodes[node].has_matrix ||
               id < 0 || id >= samplers.len { return false; }
            let prop = if path == "translation" { TRANSLATION } else if path == "rotation" { ROTATION }
                       else if path == "scale" { SCALE } else { -1 };
            if prop < 0 { return false; }
            for i in start..out.channels.len {
                if out.channels[i].node == node && out.channels[i].path == prop { return false; }
            }
            let sampler = samplers[id];
            let times = acc[sampler.input]; let values = acc[sampler.output];
            let dim: i64 = if prop == ROTATION { 4 } else { 3 };
            if values.components != dim || times.count > MAX_KEYS - out.keys.len { return false; }
            if values.kind != 5126 && (prop != ROTATION || !values.normalized) { return false; }
            out.channels.push(Channel { node: node, path: prop, step: sampler.step, first_key: out.keys.len, count: times.count });
            var prev: f32 = -1.0;
            for i in times.count {
                var time: f32[1] = [0.0];
                var f: f32[4] = [0.0; 4];
                if !unpack(out.buffer_bytes[..], times, i, time[..]) || time[0] < 0.0 || time[0] <= prev ||
                   !unpack(out.buffer_bytes[..], values, i, f[..dim]) { return false; }
                var value = float4 { f[0], f[1], f[2], f[3] };
                if prop == ROTATION {
                    if abs(dot(value, value) - 1.0) > 0.02 { return false; }
                    value = skeleton::quat_norm(value);
                }
                out.keys.push(Keyframe { time: time[0], value: value });
                prev = time[0];
            }
            duration = max(duration, prev);
            c .= c.next;
        }
        out.animations.push(Clip { first_channel: start, count: out.channels.len - start, duration: duration });
        clip .= clip.next;
    }
    return true;
}

fn sample_channel(a: const Asset&, c: Channel, t: f32) -> float4 {
    var left = c.first_key;
    var right = left + c.count - 1;
    if t <= a.keys[left].time { return a.keys[left].value; }
    if t >= a.keys[right].time { return a.keys[right].value; }
    while right - left > 1 {
        let mid = (left + right) / 2;
        if a.keys[mid].time <= t { left = mid; } else { right = mid; }
    }
    let k0 = a.keys[left]; let k1 = a.keys[right];
    if c.step || t == k0.time { return k0.value; }
    let u = (t - k0.time) / (k1.time - k0.time);
    if c.path == ROTATION { return skeleton::quat_slerp(k0.value, k1.value, u); }
    return k0.value * float4 { 1.0-u, 1.0-u, 1.0-u, 1.0-u } + k1.value * float4 { u, u, u, u };
}

// Absolute time in seconds. Restore the imported pose before each sample so
// seeking backwards or changing clips cannot carry tracks over from a prior pose.
fn sample_animation(a: Asset&, clip_index: i64, seconds: f32, looping: bool = false) -> bool {
    if !a.valid || clip_index < 0 || clip_index >= a.animations.len || !finite(seconds) { return false; }
    let clip = a.animations[clip_index];
    var t = max(0.0, seconds);
    if looping && clip.duration > 0.0 && t >= clip.duration {
        let duration: f64 = clip.duration;
        let elapsed: f64 = t;
        t = (elapsed - floor(elapsed / duration) * duration) as f32;
    }
    for i in a.rest_pose.len {
        let rest = a.rest_pose[i];
        a.nodes[i].translation = rest.pos;
        a.nodes[i].rotation = rest.rot;
        a.nodes[i].scale = rest.scale;
    }
    for i in clip.count {
        let c = a.channels[clip.first_channel + i];
        let v = sample_channel(a, c, t);
        if c.path == TRANSLATION { a.nodes[c.node].translation = xyz(v); }
        else if c.path == SCALE { a.nodes[c.node].scale = xyz(v); }
        else { a.nodes[c.node].rotation = v; }
    }
    return update_world(a);
}
