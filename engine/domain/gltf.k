// Pure-K bounds- & overflow-checked glTF 2.0 asset & embedded binary parser (KRun-safe).
// Parses glTF 2.0 JSON metadata (asset version, nodes, meshes, materials, skins, accessors)
// and base64-embedded binary buffers into deterministic vertex/index/skin data.
namespace gltf;

import std;
import vec;
import math;

let MAX_VERTS:     i64 = 16384;
let MAX_INDICES:   i64 = 65536;
let MAX_JOINTS:    i64 = 64;
let MAX_BYTES:     i64 = 262144;
let MAX_U32_VAL:   i64 = 100000000;

struct MaterialInfo {
    base_color: float4 = float4 { 0.8, 0.8, 0.8, 1.0 },
    roughness:  f32    = 0.7,
    metallic:   f32    = 0.0,
}

struct NodeInfo {
    parent:      i64    = -1,
    translation: float3 = float3 { 0.0, 0.0, 0.0 },
    rotation:    float4 = float4 { 0.0, 0.0, 0.0, 1.0 },
    scale:       float3 = float3 { 1.0, 1.0, 1.0 },
}

root struct Asset {
    version_major: i64             = 0,
    version_minor: i64             = 0,
    positions:     float3[>..]     = [],
    normals:       float3[>..]     = [],
    joints:        u8[4][>..]      = [],
    weights:       float4[>..]     = [],
    indices:       u32[>..]        = [],
    nodes:         NodeInfo[>..]   = [],
    materials:     MaterialInfo[>..] = [],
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

// Bounds-checked base64 decoder for glTF data:application/octet-stream;base64,... URIs.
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

fn find_key(src: const u8[:], key: const u8[:], start: i64 = 0) -> i64 {
    if key.len == 0 || start < 0 || start >= src.len { return -1; }
    var i = start;
    while i + key.len + 2 <= src.len {
        if src[i] == '"' && src[i + 1..i + 1 + key.len] == key && src[i + 1 + key.len] == '"' {
            var j = i + 2 + key.len;
            while j < src.len && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r' || src[j] == '\n') {
                j += 1;
            }
            if j < src.len && src[j] == ':' { return j + 1; }
        }
        i += 1;
    }
    return -1;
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
    let v: f32 = int_p + frac_p;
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

fn clear_asset(out: Asset&) {
    out.version_major = 0; out.version_minor = 0;
    out.positions.clear(); out.normals.clear();
    out.joints.clear(); out.weights.clear(); out.indices.clear();
    out.nodes.clear(); out.materials.clear(); out.buffer_bytes.clear();
    out.accessor_count = 0; out.mesh_count = 0; out.skin_count = 0;
    out.valid = false;
}

// Parse a glTF 2.0 JSON document (with optional base64 embedded buffer, materials, nodes & geometry).
fn parse_gltf(src: const u8[:], out: Asset&) -> bool {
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

    // 2. Count top-level meshes, accessors, skins & nodes
    let mk = find_key(src, "meshes", 0);
    if mk >= 0 { out.mesh_count = count_objects_in_array(src, mk); }
    let ak = find_key(src, "accessors", 0);
    if ak >= 0 { out.accessor_count = count_objects_in_array(src, ak); }
    let sk = find_key(src, "skins", 0);
    if sk >= 0 { out.skin_count = count_objects_in_array(src, sk); }

    // 3. Parse PBR metallic-roughness material factors if present
    var mat_scan: i64 = 0;
    let mats_k = find_key(src, "materials", 0);
    if mats_k >= 0 {
        mat_scan = mats_k;
        var m = MaterialInfo { .. };
        let bcf = find_key(src, "baseColorFactor", mat_scan);
        if bcf >= 0 {
            var p = bcf;
            while p < src.len && src[p] != '[' { p += 1; }
            if p < src.len { p += 1; }
            let r, ok0 = parse_f32_at(src, p);
            let g, ok1 = parse_f32_at(src, p);
            let b, ok2 = parse_f32_at(src, p);
            let a, ok3 = parse_f32_at(src, p);
            if ok0 && ok1 && ok2 && ok3 { m.base_color = float4 { r, g, b, a }; }
        }
        let rf = find_key(src, "roughnessFactor", mat_scan);
        if rf >= 0 {
            var p = rf;
            let rv, okr = parse_f32_at(src, p);
            if okr { m.roughness = clamp(rv, 0.04, 1.0); }
        }
        let mf = find_key(src, "metallicFactor", mat_scan);
        if mf >= 0 {
            var p = mf;
            let mv, okm = parse_f32_at(src, p);
            if okm { m.metallic = clamp(mv, 0.0, 1.0); }
        }
        out.materials.push(m);
    }

    // 4. Parse node translations if present
    var node_pos = find_key(src, "nodes", 0);
    if node_pos >= 0 {
        let n_nodes = min(count_objects_in_array(src, node_pos), MAX_JOINTS);
        var scan = node_pos;
        for ni in n_nodes {
            var nd = NodeInfo { parent: ni - 1, .. };
            let tk = find_key(src, "translation", scan);
            if tk >= 0 {
                var p = tk;
                while p < src.len && src[p] != '[' { p += 1; }
                if p < src.len { p += 1; }
                let x, ok0 = parse_f32_at(src, p);
                let y, ok1 = parse_f32_at(src, p);
                let z, ok2 = parse_f32_at(src, p);
                if ok0 && ok1 && ok2 { nd.translation = float3 { x, y, z }; }
                scan = p;
            }
            out.nodes.push(nd);
        }
    }

    // 5. Decode embedded base64 buffer URI if present (fixed-point int16 position triples + u16 indices)
    let uri_k = find_key(src, "uri", 0);
    if uri_k >= 0 {
        var u0 = uri_k;
        while u0 < src.len && src[u0] != '"' { u0 += 1; }
        if u0 + 1 < src.len {
            u0 += 1;
            var u1 = u0;
            while u1 < src.len && src[u1] != '"' { u1 += 1; }
            let uri = src[u0..u1];
            // Locate ";base64," marker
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

    // Optional inline vertex/index unpacking from embedded buffer when "kxVertexCount" is declared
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
        // Packed layout: vcount * 6 bytes (i16 x,y,z mm) + icount * 2 bytes (u16 idx)
        if ok_vc && vcount * 6 + icount * 2 <= out.buffer_bytes.len {
            for vi in vcount {
                let off = vi * 6;
                let px = read_i16_le_norm(out.buffer_bytes, off);
                let py = read_i16_le_norm(out.buffer_bytes, off + 2);
                let pz = read_i16_le_norm(out.buffer_bytes, off + 4);
                out.positions.push(float3 { px, py, pz });
                out.normals.push(float3 { 0.0, 1.0, 0.0 });
                out.joints.push([0, 0, 0, 0]);
                out.weights.push(float4 { 1.0, 0.0, 0.0, 0.0 });
            }
            let idx_base = vcount * 6;
            for ii in icount {
                let id = read_u16_le(out.buffer_bytes, idx_base + ii * 2);
                if id < vcount { out.indices.push(id); }
            }
        }
    }

    out.valid = true;
    return true;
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

fn parse_glb(buf: const u8[:], out: Asset&) -> bool {
    let hdr, ok = parse_glb_header(buf);
    if !ok { return false; }
    let jend: i64 = 20 + hdr.json_len;
    if !parse_gltf(buf[20..jend], out) { return false; }
    if hdr.bin_len > 0 {
        let b0: i64 = hdr.bin_off;
        let b1: i64 = b0 + hdr.bin_len;
        out.buffer_bytes.clear();
        out.buffer_bytes.append(buf[b0..b1]);
    }
    return true;
}
