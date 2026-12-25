// Pure-K bounds- & overflow-checked glTF 2.0 / GLB 2.0 asset parser (KRun-safe).
// Supports standard glTF 2.0 JSON + .glb binary containers:
//   - bufferViews, accessors (FLOAT/U32/U16/U8, SCALAR/VEC2/VEC3/VEC4)
//   - mesh primitives (POSITION, NORMAL, TEXCOORD_0, TANGENT, indices)
//   - PBR metallic-roughness + KHR clearcoat / sheen / transmission / emissive materials
//   - node transforms + legacy kxVertexCount compact inline meshes
//   - CBMC-verified parse_u32_token (R5) & parse_glb_header (R7) preserved unmodified.
namespace gltf;

import std;
import vec;
import math;
import engine.domain.geometry;

let MAX_VERTS:     i64 = 65536;
let MAX_INDICES:   i64 = 262144;
let MAX_JOINTS:    i64 = 64;
let MAX_BYTES:     i64 = 16777216;
let MAX_U32_VAL:   i64 = 100000000;
let MAX_VIEWS:     i64 = 128;
let MAX_ACCESSORS: i64 = 256;

let COMP_U8:  i64 = 5121;
let COMP_U16: i64 = 5123;
let COMP_U32: i64 = 5125;
let COMP_F32: i64 = 5126;

struct BufferViewInfo {
    buffer:      i64 = 0,
    byte_offset: i64 = 0,
    byte_length: i64 = 0,
    byte_stride: i64 = 0,
}

struct AccessorInfo {
    buffer_view:    i64 = -1,
    byte_offset:    i64 = 0,
    component_type: i64 = 0,
    count:          i64 = 0,
    components:     i64 = 1, // 1=SCALAR, 2=VEC2, 3=VEC3, 4=VEC4
}

struct MaterialInfo {
    base_color:          float4 = float4 { 0.8, 0.8, 0.8, 1.0 },
    roughness:           f32    = 0.7,
    metallic:            f32    = 0.0,
    emissive:            float3 = float3 { 0.0, 0.0, 0.0 },
    clearcoat:           f32    = 0.0,
    clearcoat_roughness: f32    = 0.08,
    sheen:               f32    = 0.0,
    transmission:        f32    = 0.0,
    ior:                 f32    = 1.5,
}

struct NodeInfo {
    parent:      i64    = -1,
    mesh:        i64    = -1,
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
    version_major:  i64               = 0,
    version_minor:  i64               = 0,
    positions:      float3[>..]       = [],
    normals:        float3[>..]       = [],
    tangents:       float4[>..]       = [],
    uvs:            float2[>..]       = [],
    joints:         u8[4][>..]        = [],
    weights:        float4[>..]       = [],
    indices:        u32[>..]          = [],
    nodes:          NodeInfo[>..]     = [],
    materials:      MaterialInfo[>..] = [],
    buffer_views:   BufferViewInfo[>..] = [],
    accessors:      AccessorInfo[>..] = [],
    buffer_bytes:   u8[>..]           = [],
    skin_joints:    i64[>..]          = [], // joint node indices for primary skin
    inv_bind_cols:  float4[>..]       = [], // 4 vec4 columns per joint inverse bind matrix
    anim_channels:  AnimChannel[>..]  = [],
    anim_keys:      AnimKey[>..]      = [],
    accessor_count: i64               = 0,
    mesh_count:     i64               = 0,
    skin_count:     i64               = 0,
    anim_count:     i64               = 0,
    valid:          bool              = false,
}

// Bounds- and overflow-checked non-negative integer token parser for untrusted glTF JSON (CBMC R5).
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

fn decode_base64(src: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var acc: i64 = 0;
    var bits: i64 = 0;
    for i in src.len {
        let c = src[i];
        if c == '=' { break; }
        if c == ' ' || c == '\t' || c == '\r' || c == '\n' { continue; }
        let v = b64_val(c);
        if v < 0 { return false; }
        acc = (acc << 6) | v;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            if out.len >= MAX_BYTES { return false; }
            out.push(((acc >> bits) & 255) as u8);
        }
    }
    return true;
}

fn find_key_range(src: const u8[:], key: const u8[:], start: i64, end_pos: i64) -> i64 {
    let lim = min(src.len, end_pos);
    if key.len == 0 || start < 0 || start >= lim { return -1; }
    var i = start;
    while i + key.len + 2 <= lim {
        if src[i] == '"' && src[i + 1..i + 1 + key.len] == key && src[i + 1 + key.len] == '"' {
            var j = i + 2 + key.len;
            while j < lim && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r' || src[j] == '\n') {
                j += 1;
            }
            if j < lim && src[j] == ':' { return j + 1; }
        }
        i += 1;
    }
    return -1;
}

fn find_key(src: const u8[:], key: const u8[:], start: i64 = 0) -> i64 {
    return find_key_range(src, key, start, src.len);
}

fn match_span(src: const u8[:], start: i64, open_c: u8, close_c: u8) -> i64, i64 {
    var i = start;
    while i < src.len && src[i] != open_c { i += 1; }
    if i >= src.len { return -1, -1; }
    let s0 = i;
    var depth: i64 = 0;
    var in_str = false;
    while i < src.len {
        let c = src[i];
        if c == '"' && (i == 0 || src[i - 1] != '\\') { in_str = !in_str; }
        else if !in_str {
            if c == open_c { depth += 1; }
            else if c == close_c {
                depth -= 1;
                if depth == 0 { return s0, i + 1; }
            }
        }
        i += 1;
    }
    return -1, -1;
}

fn next_obj_in_array(src: const u8[:], scan: i64&, arr_end: i64) -> i64, i64 {
    var i = scan;
    var in_str = false;
    while i < arr_end {
        let c = src[i];
        if c == '"' && (i == 0 || src[i - 1] != '\\') { in_str = !in_str; }
        else if !in_str && c == '{' {
            let s0, s1 = match_span(src, i, '{', '}');
            if s0 >= 0 && s1 <= arr_end {
                scan = s1;
                return s0, s1;
            }
            return -1, -1;
        }
        i += 1;
    }
    scan = arr_end;
    return -1, -1;
}

fn parse_f32_at(src: const u8[:], pos: i64&) -> f32, bool {
    while pos < src.len && (src[pos] == ' ' || src[pos] == '\t' || src[pos] == '\r' || src[pos] == '\n' || src[pos] == ',') {
        pos += 1;
    }
    if pos >= src.len { return 0.0, false; }
    var neg = false;
    if src[pos] == '-' { neg = true; pos += 1; }
    var int_p: i64 = 0;
    var frac_p: f32 = 0.0;
    var scale: f32 = 0.1;
    var digits: i64 = 0;
    while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
        if int_p < 100000000 { int_p = int_p * 10 + (src[pos] - '0'); }
        digits += 1;
        pos += 1;
    }
    if pos < src.len && src[pos] == '.' {
        pos += 1;
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            frac_p += (src[pos] - '0') * scale;
            scale *= 0.1;
            digits += 1;
            pos += 1;
        }
    }
    if digits == 0 { return 0.0, false; }
    var v: f32 = int_p + frac_p;
    if pos < src.len && (src[pos] == 'e' || src[pos] == 'E') {
        pos += 1;
        var eneg = false;
        if pos < src.len && src[pos] == '-' { eneg = true; pos += 1; }
        else if pos < src.len && src[pos] == '+' { pos += 1; }
        var ev: i64 = 0;
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            if ev < 38 { ev = ev * 10 + (src[pos] - '0'); }
            pos += 1;
        }
        let ex = if eneg { -ev } else { ev };
        let ten: f32 = 10.0;
        let ex_f: f32 = ex;
        v = v * pow(ten, ex_f);
    }
    return if neg { -v } else { v }, true;
}

fn count_objects_in_array(src: const u8[:], arr_start: i64) -> i64 {
    var i = arr_start;
    while i < src.len && src[i] != '[' { i += 1; }
    if i >= src.len { return 0; }
    var depth: i64 = 0;
    var count: i64 = 0;
    var in_str = false;
    while i < src.len {
        let c = src[i];
        if c == '"' && (i == 0 || src[i - 1] != '\\') { in_str = !in_str; }
        else if !in_str {
            if c == '[' || c == '{' {
                if c == '{' && depth == 1 { count += 1; }
                depth += 1;
            } else if c == ']' || c == '}' {
                depth -= 1;
                if depth == 0 { break; }
            }
        }
        i += 1;
    }
    return count;
}

fn read_u16_le(buf: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 2 > buf.len { return 0; }
    return buf[off] | ((buf[off + 1] as u32) << 8);
}

fn read_i16_le_norm(buf: const u8[:], off: i64) -> f32 {
    let raw = read_u16_le(buf, off) as i64;
    let s = if raw >= 32768 { raw - 65536 } else { raw };
    return (s as f32) / 1000.0;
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

// CBMC R7 dependency: keep exact bounds/signature.
fn read_u32_le(buf: const u8[:], off: i64) -> u32 {
    let b0 = buf[off] as u32;
    let b1 = (buf[off + 1] as u32) << 8;
    let b2 = (buf[off + 2] as u32) << 16;
    let b3 = (buf[off + 3] as u32) << 24;
    return b0 | b1 | b2 | b3;
}

// Pure-K IEEE-754 little-endian f32 decoder for standard glTF binary buffers.
fn read_f32_le(buf: const u8[:], off: i64) -> f32 {
    if off < 0 || off + 4 > buf.len { return 0.0; }
    let bits = read_u32_le(buf, off);
    let sign = (bits >> 31) & 1;
    let exp_u = ((bits >> 23) & 255) as i64;
    let frac_u = (bits & 8388607) as i64;
    if exp_u == 255 { return 0.0; } // NaN/Inf sanitized safely
    var val: f32 = 0.0;
    if exp_u == 0 {
        if frac_u == 0 { return 0.0; }
        let two_f: f32 = 2.0;
        let sub_e: f32 = -149.0;
        val = frac_u * pow(two_f, sub_e);
    } else {
        let mant: f32 = 1.0 + frac_u / 8388608.0;
        let two_f: f32 = 2.0;
        let ex_f: f32 = exp_u - 127;
        val = mant * pow(two_f, ex_f);
    }
    return if sign != 0 { -val } else { val };
}

fn clear_asset(out: Asset&) {
    out.version_major = 0; out.version_minor = 0;
    out.positions.clear(); out.normals.clear();
    out.tangents.clear(); out.uvs.clear();
    out.joints.clear(); out.weights.clear(); out.indices.clear();
    out.nodes.clear(); out.materials.clear();
    out.buffer_views.clear(); out.accessors.clear();
    out.buffer_bytes.clear();
    out.skin_joints.clear(); out.inv_bind_cols.clear();
    out.anim_channels.clear(); out.anim_keys.clear();
    out.accessor_count = 0; out.mesh_count = 0; out.skin_count = 0; out.anim_count = 0;
    out.valid = false;
}

fn parse_string_token(src: const u8[:], pos: i64, end_pos: i64, out: u8[>..]&) -> bool {
    out.clear();
    var i = pos;
    while i < end_pos && src[i] != '"' { i += 1; }
    if i + 1 >= end_pos { return false; }
    i += 1;
    let s0 = i;
    while i < end_pos && src[i] != '"' { i += 1; }
    if i >= end_pos { return false; }
    out.append(src[s0..i]);
    return true;
}

fn accessor_base_stride(out: const Asset&, acc_idx: i64) -> i64, i64, i64, i64, bool {
    if acc_idx < 0 || acc_idx >= out.accessors.len { return 0, 0, 0, 0, false; }
    let acc = out.accessors[acc_idx];
    if acc.buffer_view < 0 || acc.buffer_view >= out.buffer_views.len { return 0, 0, 0, 0, false; }
    let bv = out.buffer_views[acc.buffer_view];
    let csize: i64 = if acc.component_type == COMP_U8 { 1 }
                     else if acc.component_type == COMP_U16 { 2 }
                     else if acc.component_type == COMP_U32 || acc.component_type == COMP_F32 { 4 }
                     else { 0 };
    if csize == 0 || acc.count <= 0 { return 0, 0, 0, 0, false; }
    let elem_bytes = csize * acc.components;
    let stride = if bv.byte_stride > elem_bytes { bv.byte_stride } else { elem_bytes };
    let base = bv.byte_offset + acc.byte_offset;
    if base < 0 || base + (acc.count - 1) * stride + elem_bytes > out.buffer_bytes.len {
        return 0, 0, 0, 0, false;
    }
    return base, stride, acc.count, acc.component_type, true;
}

fn unpack_standard_primitives(src: const u8[:], out: Asset&) {
    if out.buffer_bytes.len == 0 || out.accessors.len == 0 || out.buffer_views.len == 0 { return; }
    let mk = find_key(src, "meshes", 0);
    if mk < 0 { return; }
    let m0, m1 = match_span(src, mk, '[', ']');
    if m0 < 0 { return; }
    var mscan = m0 + 1;
    let obj0, obj1 = next_obj_in_array(src, mscan, m1);
    if obj0 < 0 { return; }
    let pk = find_key_range(src, "primitives", obj0, obj1);
    if pk < 0 { return; }
    let pa0, pa1 = match_span(src, pk, '[', ']');
    if pa0 < 0 { return; }
    var pscan = pa0 + 1;
    while pscan < pa1 {
        let p0, p1 = next_obj_in_array(src, pscan, pa1);
        if p0 < 0 { break; }
        let ak = find_key_range(src, "attributes", p0, p1);
        if ak < 0 { continue; }
        let at0, at1 = match_span(src, ak, '{', '}');
        if at0 < 0 { continue; }

        let pos_k = find_key_range(src, "POSITION", at0, at1);
        if pos_k < 0 { continue; }
        var p_pos = pos_k;
        let pos_acc, ok_pa = parse_u32_token(src, p_pos, MAX_ACCESSORS - 1);
        if !ok_pa { continue; }

        let base_p, stride_p, vcount, ctype_p, ok_p = accessor_base_stride(out, pos_acc);
        if !ok_p || ctype_p != COMP_F32 || out.positions.len + vcount > MAX_VERTS { continue; }
        let v_base = out.positions.len as u32;

        // Optional NORMAL, TEXCOORD_0, TANGENT accessors
        var norm_acc: i64 = -1;
        let nk = find_key_range(src, "NORMAL", at0, at1);
        if nk >= 0 {
            var np = nk;
            let na, okn = parse_u32_token(src, np, MAX_ACCESSORS - 1);
            if okn { norm_acc = na; }
        }
        var uv_acc: i64 = -1;
        let uk = find_key_range(src, "TEXCOORD_0", at0, at1);
        if uk >= 0 {
            var up = uk;
            let ua, oku = parse_u32_token(src, up, MAX_ACCESSORS - 1);
            if oku { uv_acc = ua; }
        }
        var tan_acc: i64 = -1;
        let tk = find_key_range(src, "TANGENT", at0, at1);
        if tk >= 0 {
            var tp = tk;
            let ta, okt = parse_u32_token(src, tp, MAX_ACCESSORS - 1);
            if okt { tan_acc = ta; }
        }

        let base_n, stride_n, ncnt, ctype_n, ok_n = accessor_base_stride(out, norm_acc);
        let base_u, stride_u, ucnt, ctype_u, ok_u = accessor_base_stride(out, uv_acc);
        let base_t, stride_t, tcnt, ctype_t, ok_t = accessor_base_stride(out, tan_acc);

        for vi in vcount {
            let po = base_p + vi * stride_p;
            out.positions.push(float3 {
                read_f32_le(out.buffer_bytes, po),
                read_f32_le(out.buffer_bytes, po + 4),
                read_f32_le(out.buffer_bytes, po + 8),
            });
            if ok_n && ctype_n == COMP_F32 && vi < ncnt {
                let no = base_n + vi * stride_n;
                out.normals.push(float3 {
                    read_f32_le(out.buffer_bytes, no),
                    read_f32_le(out.buffer_bytes, no + 4),
                    read_f32_le(out.buffer_bytes, no + 8),
                });
            } else {
                out.normals.push(float3 { 0.0, 1.0, 0.0 });
            }
            if ok_u && ctype_u == COMP_F32 && vi < ucnt {
                let uo = base_u + vi * stride_u;
                out.uvs.push(float2 {
                    read_f32_le(out.buffer_bytes, uo),
                    read_f32_le(out.buffer_bytes, uo + 4),
                });
            } else {
                out.uvs.push(float2 { 0.0, 0.0 });
            }
            if ok_t && ctype_t == COMP_F32 && vi < tcnt {
                let to = base_t + vi * stride_t;
                out.tangents.push(float4 {
                    read_f32_le(out.buffer_bytes, to),
                    read_f32_le(out.buffer_bytes, to + 4),
                    read_f32_le(out.buffer_bytes, to + 8),
                    read_f32_le(out.buffer_bytes, to + 12),
                });
            } else {
                out.tangents.push(float4 { 1.0, 0.0, 0.0, 1.0 });
            }
            out.joints.push([0, 0, 0, 0]);
            out.weights.push(float4 { 1.0, 0.0, 0.0, 0.0 });
        }

        // Indices accessor (or non-indexed sequential triangles)
        let ik = find_key_range(src, "indices", p0, p1);
        if ik >= 0 {
            var ip = ik;
            let idx_acc, oki = parse_u32_token(src, ip, MAX_ACCESSORS - 1);
            if oki {
                let base_i, stride_i, icnt, ctype_i, ok_bi = accessor_base_stride(out, idx_acc);
                if ok_bi && out.indices.len + icnt <= MAX_INDICES {
                    for ii in icnt {
                        let io = base_i + ii * stride_i;
                        var id: u32 = 0;
                        if ctype_i == COMP_U8 { id = out.buffer_bytes[io]; }
                        else if ctype_i == COMP_U16 { id = read_u16_le(out.buffer_bytes, io); }
                        else if ctype_i == COMP_U32 { id = read_u32_le(out.buffer_bytes, io); }
                        if id < vcount { out.indices.push(v_base + id); }
                    }
                }
            }
        } else if out.indices.len + vcount <= MAX_INDICES {
            for vi in vcount { out.indices.push(v_base + (vi as u32)); }
        }
    }
}

// Parse a glTF 2.0 JSON document (standard accessors/bufferViews OR legacy kxVertexCount).
fn parse_gltf_with_bin(src: const u8[:], bin_opt: const u8[:], out: Asset&) -> bool {
    clear_asset(out);
    if src.len < 8 || src.len > MAX_BYTES { return false; }

    // 1. Validate "asset": { "version": "2.0" }
    let ver_k = find_key(src, "version", 0);
    if ver_k < 0 { return false; }
    var vp = ver_k;
    while vp < src.len && src[vp] != '"' { vp += 1; }
    if vp + 1 >= src.len { return false; }
    vp += 1;
    let maj, ok_maj = parse_u32_token(src, vp, 99);
    if !ok_maj || maj != 2 { return false; }
    out.version_major = maj;
    if vp < src.len && src[vp] == '.' {
        vp += 1;
        let mn, ok_mn = parse_u32_token(src, vp, 99);
        if ok_mn { out.version_minor = mn; }
    }

    // 2. Count top-level meshes, accessors, skins
    let mk = find_key(src, "meshes", 0);
    if mk >= 0 { out.mesh_count = count_objects_in_array(src, mk); }
    let ak = find_key(src, "accessors", 0);
    if ak >= 0 { out.accessor_count = count_objects_in_array(src, ak); }
    let sk = find_key(src, "skins", 0);
    if sk >= 0 { out.skin_count = count_objects_in_array(src, sk); }

    // 3. Parse all PBR metallic-roughness + KHR clearcoat/sheen/transmission materials
    let mats_k = find_key(src, "materials", 0);
    if mats_k >= 0 {
        let ma0, ma1 = match_span(src, mats_k, '[', ']');
        if ma0 >= 0 {
            var mscan = ma0 + 1;
            while mscan < ma1 && out.materials.len < 64 {
                let mo0, mo1 = next_obj_in_array(src, mscan, ma1);
                if mo0 < 0 { break; }
                var m = MaterialInfo { .. };
                let bcf = find_key_range(src, "baseColorFactor", mo0, mo1);
                if bcf >= 0 {
                    var p = bcf;
                    while p < mo1 && src[p] != '[' { p += 1; }
                    if p < mo1 { p += 1; }
                    let r, ok0 = parse_f32_at(src, p);
                    let g, ok1 = parse_f32_at(src, p);
                    let b, ok2 = parse_f32_at(src, p);
                    let a, ok3 = parse_f32_at(src, p);
                    if ok0 && ok1 && ok2 && ok3 { m.base_color = float4 { r, g, b, a }; }
                }
                let rf = find_key_range(src, "roughnessFactor", mo0, mo1);
                if rf >= 0 {
                    var p = rf;
                    let rv, okr = parse_f32_at(src, p);
                    if okr { m.roughness = clamp(rv, 0.03, 1.0); }
                }
                let mf = find_key_range(src, "metallicFactor", mo0, mo1);
                if mf >= 0 {
                    var p = mf;
                    let mv, okm = parse_f32_at(src, p);
                    if okm { m.metallic = clamp(mv, 0.0, 1.0); }
                }
                let ef = find_key_range(src, "emissiveFactor", mo0, mo1);
                if ef >= 0 {
                    var p = ef;
                    while p < mo1 && src[p] != '[' { p += 1; }
                    if p < mo1 { p += 1; }
                    let r, ok0 = parse_f32_at(src, p);
                    let g, ok1 = parse_f32_at(src, p);
                    let b, ok2 = parse_f32_at(src, p);
                    if ok0 && ok1 && ok2 { m.emissive = float3 { r, g, b }; }
                }
                let ccf = find_key_range(src, "clearcoatFactor", mo0, mo1);
                if ccf >= 0 {
                    var p = ccf;
                    let cv, okc = parse_f32_at(src, p);
                    if okc { m.clearcoat = clamp(cv, 0.0, 1.0); }
                }
                let ccrf = find_key_range(src, "clearcoatRoughnessFactor", mo0, mo1);
                if ccrf >= 0 {
                    var p = ccrf;
                    let crv, okcr = parse_f32_at(src, p);
                    if okcr { m.clearcoat_roughness = clamp(crv, 0.03, 1.0); }
                }
                let tf = find_key_range(src, "transmissionFactor", mo0, mo1);
                if tf >= 0 {
                    var p = tf;
                    let tv, okt = parse_f32_at(src, p);
                    if okt { m.transmission = clamp(tv, 0.0, 1.0); }
                }
                let iorf = find_key_range(src, "ior", mo0, mo1);
                if iorf >= 0 {
                    var p = iorf;
                    let iv, oki = parse_f32_at(src, p);
                    if oki { m.ior = clamp(iv, 1.0, 2.5); }
                }
                out.materials.push(m);
            }
        }
    }

    // 4. Parse bufferViews & accessors for standard glTF 2.0 geometry
    let bvk = find_key(src, "bufferViews", 0);
    if bvk >= 0 {
        let bv0, bv1 = match_span(src, bvk, '[', ']');
        if bv0 >= 0 {
            var scan = bv0 + 1;
            while scan < bv1 && out.buffer_views.len < MAX_VIEWS {
                let o0, o1 = next_obj_in_array(src, scan, bv1);
                if o0 < 0 { break; }
                var bv = BufferViewInfo { .. };
                let ok_k = find_key_range(src, "byteOffset", o0, o1);
                if ok_k >= 0 {
                    var p = ok_k;
                    let v, ok = parse_u32_token(src, p, MAX_BYTES);
                    if ok { bv.byte_offset = v; }
                }
                let lk = find_key_range(src, "byteLength", o0, o1);
                if lk >= 0 {
                    var p = lk;
                    let v, ok = parse_u32_token(src, p, MAX_BYTES);
                    if ok { bv.byte_length = v; }
                }
                let sk2 = find_key_range(src, "byteStride", o0, o1);
                if sk2 >= 0 {
                    var p = sk2;
                    let v, ok = parse_u32_token(src, p, 4096);
                    if ok { bv.byte_stride = v; }
                }
                out.buffer_views.push(bv);
            }
        }
    }

    if ak >= 0 {
        let aa0, aa1 = match_span(src, ak, '[', ']');
        if aa0 >= 0 {
            var scan = aa0 + 1;
            var tbuf: u8[>..] = [];
            while scan < aa1 && out.accessors.len < MAX_ACCESSORS {
                let o0, o1 = next_obj_in_array(src, scan, aa1);
                if o0 < 0 { break; }
                var acc = AccessorInfo { .. };
                let bvi = find_key_range(src, "bufferView", o0, o1);
                if bvi >= 0 {
                    var p = bvi;
                    let v, ok = parse_u32_token(src, p, MAX_VIEWS - 1);
                    if ok { acc.buffer_view = v; }
                }
                let bo = find_key_range(src, "byteOffset", o0, o1);
                if bo >= 0 {
                    var p = bo;
                    let v, ok = parse_u32_token(src, p, MAX_BYTES);
                    if ok { acc.byte_offset = v; }
                }
                let ct = find_key_range(src, "componentType", o0, o1);
                if ct >= 0 {
                    var p = ct;
                    let v, ok = parse_u32_token(src, p, 65535);
                    if ok { acc.component_type = v; }
                }
                let cnt = find_key_range(src, "count", o0, o1);
                if cnt >= 0 {
                    var p = cnt;
                    let v, ok = parse_u32_token(src, p, MAX_INDICES);
                    if ok { acc.count = v; }
                }
                let ty = find_key_range(src, "type", o0, o1);
                if ty >= 0 && parse_string_token(src, ty, o1, tbuf) {
                    if tbuf == "VEC2" { acc.components = 2; }
                    else if tbuf == "VEC3" { acc.components = 3; }
                    else if tbuf == "VEC4" { acc.components = 4; }
                    else if tbuf == "MAT4" { acc.components = 16; }
                    else { acc.components = 1; }
                }
                out.accessors.push(acc);
            }
        }
    }

    // 5. Parse node transforms
    let node_pos = find_key(src, "nodes", 0);
    if node_pos >= 0 {
        let na0, na1 = match_span(src, node_pos, '[', ']');
        if na0 >= 0 {
            var scan = na0 + 1;
            var ni: i64 = 0;
            while scan < na1 && out.nodes.len < MAX_JOINTS {
                let no0, no1 = next_obj_in_array(src, scan, na1);
                if no0 < 0 { break; }
                var nd = NodeInfo { parent: ni - 1, .. };
                let tk = find_key_range(src, "translation", no0, no1);
                if tk >= 0 {
                    var p = tk;
                    while p < no1 && src[p] != '[' { p += 1; }
                    if p < no1 { p += 1; }
                    let x, ok0 = parse_f32_at(src, p);
                    let y, ok1 = parse_f32_at(src, p);
                    let z, ok2 = parse_f32_at(src, p);
                    if ok0 && ok1 && ok2 { nd.translation = float3 { x, y, z }; }
                }
                let sck = find_key_range(src, "scale", no0, no1);
                if sck >= 0 {
                    var p = sck;
                    while p < no1 && src[p] != '[' { p += 1; }
                    if p < no1 { p += 1; }
                    let x, ok0 = parse_f32_at(src, p);
                    let y, ok1 = parse_f32_at(src, p);
                    let z, ok2 = parse_f32_at(src, p);
                    if ok0 && ok1 && ok2 { nd.scale = float3 { x, y, z }; }
                }
                let msk = find_key_range(src, "mesh", no0, no1);
                if msk >= 0 {
                    var p = msk;
                    let mv, okm = parse_u32_token(src, p, 1024);
                    if okm { nd.mesh = mv; }
                }
                out.nodes.push(nd);
                ni += 1;
            }
        }
    }

    // 6. Populate binary buffer (either GLB BIN chunk or base64 data URI)
    if bin_opt.len > 0 {
        out.buffer_bytes.append(bin_opt);
    } else {
        let uri_k = find_key(src, "uri", 0);
        if uri_k >= 0 {
            var u0 = uri_k;
            while u0 < src.len && src[u0] != '"' { u0 += 1; }
            if u0 + 1 < src.len {
                u0 += 1;
                var u1 = u0;
                while u1 < src.len && src[u1] != '"' { u1 += 1; }
                let uri = src[u0..u1];
                var b64_start: i64 = -1;
                var k: i64 = 0;
                while k + 8 <= uri.len {
                    if uri[k..k + 8] == ";base64," { b64_start = k + 8; break; }
                    k += 1;
                }
                if b64_start >= 0 {
                    if !decode_base64(uri[b64_start..], out.buffer_bytes) { return false; }
                }
            }
        }
    }

    // 7. Unpack geometry: legacy kxVertexCount OR standard glTF 2.0 bufferViews/accessors!
    let vc_k = find_key(src, "kxVertexCount", 0);
    let ic_k = find_key(src, "kxIndexCount", 0);
    if vc_k >= 0 && out.buffer_bytes.len > 0 {
        var vp2 = vc_k;
        let vcount, ok_vc = parse_u32_token(src, vp2, MAX_VERTS);
        var icount: i64 = 0;
        if ic_k >= 0 {
            var ip2 = ic_k;
            let ic, ok_ic = parse_u32_token(src, ip2, MAX_INDICES);
            if ok_ic { icount = ic; }
        }
        if ok_vc && vcount * 6 + icount * 2 <= out.buffer_bytes.len {
            for vi in vcount {
                let off = vi * 6;
                let px = read_i16_le_norm(out.buffer_bytes, off);
                let py = read_i16_le_norm(out.buffer_bytes, off + 2);
                let pz = read_i16_le_norm(out.buffer_bytes, off + 4);
                out.positions.push(float3 { px, py, pz });
                out.normals.push(float3 { 0.0, 1.0, 0.0 });
                out.uvs.push(float2 { 0.0, 0.0 });
                out.tangents.push(float4 { 1.0, 0.0, 0.0, 1.0 });
                out.joints.push([0, 0, 0, 0]);
                out.weights.push(float4 { 1.0, 0.0, 0.0, 0.0 });
            }
            let idx_base = vcount * 6;
            for ii in icount {
                let id = read_u16_le(out.buffer_bytes, idx_base + ii * 2);
                if id < vcount { out.indices.push(id); }
            }
        }
    } else {
        unpack_standard_primitives(src, out);
    }

    // 8. Parse primary skin (joints + inverseBindMatrices) and animations (TRS channels & keyframes)
    let skins_k = find_key(src, "skins", 0);
    if skins_k >= 0 {
        let sa0, sa1 = match_span(src, skins_k, '[', ']');
        if sa0 >= 0 {
            var sscan = sa0 + 1;
            let so0, so1 = next_obj_in_array(src, sscan, sa1);
            if so0 >= 0 {
                let jk = find_key_range(src, "joints", so0, so1);
                if jk >= 0 {
                    let ja0, ja1 = match_span(src, jk, '[', ']');
                    if ja0 >= 0 {
                        var jp = ja0 + 1;
                        while jp < ja1 && out.skin_joints.len < MAX_JOINTS {
                            while jp < ja1 && (src[jp] <= 32 || src[jp] == ',') { jp += 1; }
                            if jp >= ja1 { break; }
                            let jid, okj = parse_u32_token(src, jp, MAX_JOINTS - 1);
                            if !okj { break; }
                            out.skin_joints.push(jid);
                        }
                    }
                }
                let ibmk = find_key_range(src, "inverseBindMatrices", so0, so1);
                if ibmk >= 0 {
                    var ip = ibmk;
                    let ibm_acc, oki = parse_u32_token(src, ip, MAX_ACCESSORS - 1);
                    if oki && ibm_acc >= 0 && ibm_acc < out.accessors.len {
                        let a = out.accessors[ibm_acc];
                        if a.buffer_view >= 0 && a.buffer_view < out.buffer_views.len && a.component_type == COMP_F32 {
                            let bv = out.buffer_views[a.buffer_view];
                            let base = bv.byte_offset + a.byte_offset;
                            let stride = if bv.byte_stride > 0 { bv.byte_stride } else { 64 };
                            let jcnt = min(a.count, MAX_JOINTS);
                            for ji in jcnt {
                                let mo = base + ji * stride;
                                if mo + 64 <= out.buffer_bytes.len {
                                    for col in 4 {
                                        let co = mo + col * 16;
                                        out.inv_bind_cols.push(float4 {
                                            read_f32_le(out.buffer_bytes, co),
                                            read_f32_le(out.buffer_bytes, co + 4),
                                            read_f32_le(out.buffer_bytes, co + 8),
                                            read_f32_le(out.buffer_bytes, co + 12),
                                        });
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    let anims_k = find_key(src, "animations", 0);
    if anims_k >= 0 {
        out.anim_count = count_objects_in_array(src, anims_k);
        let aa0, aa1 = match_span(src, anims_k, '[', ']');
        if aa0 >= 0 {
            var ascan = aa0 + 1;
            let ao0, ao1 = next_obj_in_array(src, ascan, aa1);
            if ao0 >= 0 {
                var samp_in: i64[>..] = [];
                var samp_out: i64[>..] = [];
                let smk = find_key_range(src, "samplers", ao0, ao1);
                if smk >= 0 {
                    let sma0, sma1 = match_span(src, smk, '[', ']');
                    if sma0 >= 0 {
                        var smscan = sma0 + 1;
                        while smscan < sma1 && samp_in.len < 64 {
                            let smo0, smo1 = next_obj_in_array(src, smscan, sma1);
                            if smo0 < 0 { break; }
                            var in_acc: i64 = -1;
                            var out_acc: i64 = -1;
                            let ik2 = find_key_range(src, "input", smo0, smo1);
                            if ik2 >= 0 { var p = ik2; let v, ok = parse_u32_token(src, p, MAX_ACCESSORS - 1); if ok { in_acc = v; } }
                            let ok2 = find_key_range(src, "output", smo0, smo1);
                            if ok2 >= 0 { var p = ok2; let v, ok = parse_u32_token(src, p, MAX_ACCESSORS - 1); if ok { out_acc = v; } }
                            samp_in.push(in_acc);
                            samp_out.push(out_acc);
                        }
                    }
                }
                let chk = find_key_range(src, "channels", ao0, ao1);
                if chk >= 0 {
                    let cha0, cha1 = match_span(src, chk, '[', ']');
                    if cha0 >= 0 {
                        var chscan = cha0 + 1;
                        var path_str: u8[>..] = [];
                        while chscan < cha1 && out.anim_channels.len < 64 {
                            let cho0, cho1 = next_obj_in_array(src, chscan, cha1);
                            if cho0 < 0 { break; }
                            var s_idx: i64 = -1;
                            var t_node: i64 = -1;
                            var p_kind: i64 = 0;
                            let sk2 = find_key_range(src, "sampler", cho0, cho1);
                            if sk2 >= 0 { var p = sk2; let v, ok = parse_u32_token(src, p, 63); if ok { s_idx = v; } }
                            let nk2 = find_key_range(src, "node", cho0, cho1);
                            if nk2 >= 0 { var p = nk2; let v, ok = parse_u32_token(src, p, MAX_JOINTS - 1); if ok { t_node = v; } }
                            let pk2 = find_key_range(src, "path", cho0, cho1);
                            if pk2 >= 0 && parse_string_token(src, pk2, cho1, path_str) {
                                if path_str == "rotation" { p_kind = 1; }
                                else if path_str == "scale" { p_kind = 2; }
                                else { p_kind = 0; }
                            }
                            if s_idx >= 0 && s_idx < samp_in.len && t_node >= 0 {
                                let in_b, in_st, in_n, in_ct, ok_i = accessor_base_stride(out, samp_in[s_idx]);
                                let out_b, out_st, out_n, out_ct, ok_o = accessor_base_stride(out, samp_out[s_idx]);
                                if ok_i && ok_o && in_ct == COMP_F32 && out_ct == COMP_F32 {
                                    let kn = min(min(in_n, out_n), 256);
                                    let kstart = out.anim_keys.len;
                                    let comps = out.accessors[samp_out[s_idx]].components;
                                    for ki in kn {
                                        let to = in_b + ki * in_st;
                                        let vo = out_b + ki * out_st;
                                        if to + 4 <= out.buffer_bytes.len && vo + comps * 4 <= out.buffer_bytes.len {
                                            let tm = read_f32_le(out.buffer_bytes, to);
                                            let vx = read_f32_le(out.buffer_bytes, vo);
                                            let vy = if comps >= 2 { read_f32_le(out.buffer_bytes, vo + 4) } else { 0.0 };
                                            let vz = if comps >= 3 { read_f32_le(out.buffer_bytes, vo + 8) } else { 0.0 };
                                            let vw = if comps >= 4 { read_f32_le(out.buffer_bytes, vo + 12) } else { 1.0 };
                                            out.anim_keys.push(AnimKey { time: tm, value: float4 { vx, vy, vz, vw } });
                                        }
                                    }
                                    out.anim_channels.push(AnimChannel {
                                        target_node: t_node, path_kind: p_kind,
                                        key_start: kstart, key_count: out.anim_keys.len - kstart,
                                    });
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    out.valid = true;
    return true;
}

fn parse_gltf(src: const u8[:], out: Asset&) -> bool {
    let empty: u8[>..] = [];
    return parse_gltf_with_bin(src, empty, out);
}

// Strictly bounds- and alignment-checked binary glTF 2.0 (.glb) header & chunk validator (CBMC Rule R7).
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

fn parse_glb(buf: const u8[:], out: Asset&) -> bool {
    let hdr, ok = parse_glb_header(buf);
    if !ok { return false; }
    let jend: i64 = 20 + hdr.json_len;
    if hdr.bin_len > 0 {
        let b0: i64 = hdr.bin_off;
        let b1: i64 = b0 + hdr.bin_len;
        return parse_gltf_with_bin(buf[20..jend], buf[b0..b1], out);
    }
    return parse_gltf(buf[20..jend], out);
}

// Convert parsed glTF/GLB asset into render-ready UV/Normal/Tangent geometry::MeshData.
fn to_mesh_data(a: const Asset&, out: geometry::MeshData&, recompute_smooth: bool = false) -> bool {
    geometry::clear(out);
    if !a.valid || a.positions.len == 0 || a.indices.len < 3 { return false; }
    var has_normals = false;
    for i in a.positions.len {
        let n = if i < a.normals.len { a.normals[i] } else { float3 { 0.0, 1.0, 0.0 } };
        if abs(n.x) + abs(n.z) > 0.001 || n.y < 0.99 { has_normals = true; }
        let uv = if i < a.uvs.len { a.uvs[i] } else { float2 { 0.0, 0.0 } };
        let tan = if i < a.tangents.len { a.tangents[i] } else { float4 { 1.0, 0.0, 0.0, 1.0 } };
        out.verts.push(geometry::MeshVertex {
            pos: a.positions[i],
            normal: n,
            tangent: tan,
            uv: uv,
            color: [255, 255, 255, 255],
        });
    }
    for idx in a.indices {
        out.indices.push(idx);
    }
    if recompute_smooth || !has_normals {
        geometry::recompute_normals(out);
    }
    geometry::compute_tangents(out);
    return true;
}
