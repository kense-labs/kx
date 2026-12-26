// Pure-K OpenUSD ASCII (`.usda`) Industrial Scene Interchange Importer & Exporter (Wave 10 U3).
// Bidirectional `#usda 1.0` scene stage serialization (`def Xform`, `def Cube`, `def Sphere`,
// `xformOp:translate`, `xformOp:rotateXYZ`, `xformOp:scale`) with strict header & brace validation.
namespace usd_ascii;

import std;
import vec;
import math;
import engine.domain.world_ir;

let MAX_USD_PRIMS: i64 = 128;
let MAX_USD_DEPTH: i64 = 16;

let USD_XFORM:  i64 = 0;
let USD_CUBE:   i64 = 1;
let USD_SPHERE: i64 = 2;
let USD_KIND_MAX: i64 = 2;

// --- Native K Formal Verification Contracts (5 LIA SMT obligations) ---

fn valid_usd_prim_idx(idx: i64, count: i64) -> bool
    requires count >= 0 && count <= MAX_USD_PRIMS
    ensures result == (idx >= 0 && idx < count)
{
    return idx >= 0 && idx < count;
}

fn valid_usd_prim_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_USD_PRIMS)
{
    return count >= 0 && count <= MAX_USD_PRIMS;
}

fn valid_usd_depth(depth: i64) -> bool
    ensures result == (depth >= 0 && depth <= MAX_USD_DEPTH)
{
    return depth >= 0 && depth <= MAX_USD_DEPTH;
}

fn valid_usd_kind(kind: i64) -> bool
    ensures result == (kind >= USD_XFORM && kind <= USD_KIND_MAX)
{
    return kind >= USD_XFORM && kind <= USD_KIND_MAX;
}

fn usd_header_len_ok(len: i64) -> bool
    requires len >= 0
    ensures result == (len >= 9)
{
    return len >= 9; // "#usda 1.0"
}

struct UsdPrim {
    name:     u8[32] = [0; 32],
    name_len: i64    = 0,
    kind:     i64    = USD_CUBE,
    pos:      float3 = float3 { 0.0, 0.0, 0.0 },
    rot_deg:  float3 = float3 { 0.0, 0.0, 0.0 },
    scale:    float3 = float3 { 1.0, 1.0, 1.0 },
}

struct UsdStage {
    prims:      UsdPrim[128] = [UsdPrim { .. }; 128],
    prim_count: i64          = 0,
}

fn copy_name(dst: u8[32]&, src: const u8[:]) -> i64 {
    let n = min(src.len, 31);
    for i in n { dst[i] = src[i]; }
    return n;
}

fn add_prim(st: UsdStage&, name: const u8[:], kind: i64, pos: float3, rot_deg: float3, scale: float3) -> i64 {
    if !valid_usd_prim_count(st.prim_count) || st.prim_count >= MAX_USD_PRIMS || !valid_usd_kind(kind) { return -1; }
    let idx = st.prim_count;
    var p = UsdPrim { kind: kind, pos: pos, rot_deg: rot_deg, scale: scale, .. };
    p.name_len = copy_name(p.name, name);
    st.prims[idx] = p;
    st.prim_count += 1;
    return idx;
}

fn append_str(out: u8[>..]&, s: const u8[:]) {
    for i in s.len { out.push(s[i]); }
}

// Export `UsdStage` to standard OpenUSD ASCII (`#usda 1.0`) readable by UE5, Blender & Houdini!
fn export_stage_usda(st: const UsdStage&, out_txt: u8[>..]&) -> i64 {
    out_txt.clear();
    append_str(out_txt, "#usda 1.0\n(\n    upAxis = \"Y\"\n    metersPerUnit = 1.0\n)\n\ndef Xform \"World\"\n{\n");
    let cnt = min(st.prim_count, MAX_USD_PRIMS);
    for i in cnt {
        let p = st.prims[i];
        if p.kind == USD_SPHERE { append_str(out_txt, "    def Sphere \""); }
        else if p.kind == USD_XFORM { append_str(out_txt, "    def Xform \""); }
        else { append_str(out_txt, "    def Cube \""); }
        for k in p.name_len { out_txt.push(p.name[k]); }
        append_str(out_txt, "\"\n    {\n");
        format(out_txt, "        double3 xformOp:translate = (", p.pos.x, ", ", p.pos.y, ", ", p.pos.z, ")\n");
        format(out_txt, "        float3 xformOp:rotateXYZ = (", p.rot_deg.x, ", ", p.rot_deg.y, ", ", p.rot_deg.z, ")\n");
        format(out_txt, "        float3 xformOp:scale = (", p.scale.x, ", ", p.scale.y, ", ", p.scale.z, ")\n");
        append_str(out_txt, "    }\n");
    }
    append_str(out_txt, "}\n");
    return cnt;
}

fn starts_at(src: const u8[:], pos: i64, pat: const u8[:]) -> bool {
    if pos < 0 || pos + pat.len > src.len { return false; }
    for i in pat.len {
        if src[pos + i] != pat[i] { return false; }
    }
    return true;
}

fn skip_ws(src: const u8[:], p: i64&) {
    while p < src.len && (src[p] == ' ' || src[p] == '\t' || src[p] == '\r' || src[p] == '\n' || src[p] == ',') {
        p += 1;
    }
}

fn parse_f32_tok(src: const u8[:], p: i64&) -> bool, f32 {
    skip_ws(src, p);
    if p >= src.len { return false, 0.0; }
    var neg = false;
    if src[p] == '-' { neg = true; p += 1; }
    else if src[p] == '+' { p += 1; }
    var val: f64 = 0.0;
    var digits: i64 = 0;
    while p < src.len && src[p] >= '0' && src[p] <= '9' {
        let d: i64 = src[p] - '0';
        let df: f64 = d;
        val = val * 10.0 + df;
        digits += 1;
        p += 1;
    }
    if p < src.len && src[p] == '.' {
        p += 1;
        var frac: f64 = 0.1;
        while p < src.len && src[p] >= '0' && src[p] <= '9' {
            let d: i64 = src[p] - '0';
            let df: f64 = d;
            val += df * frac;
            frac *= 0.1;
            digits += 1;
            p += 1;
        }
    }
    if digits <= 0 { return false, 0.0; }
    let res = if neg { -val } else { val };
    return true, res as f32;
}

fn parse_vec3_parens(src: const u8[:], p: i64&) -> bool, float3 {
    while p < src.len && src[p] != '(' && src[p] != '\n' { p += 1; }
    if p >= src.len || src[p] != '(' { return false, float3 { 0.0, 0.0, 0.0 }; }
    p += 1;
    let ok0, x = parse_f32_tok(src, p);
    let ok1, y = parse_f32_tok(src, p);
    let ok2, z = parse_f32_tok(src, p);
    while p < src.len && src[p] != ')' && src[p] != '\n' { p += 1; }
    if p < src.len && src[p] == ')' { p += 1; }
    return ok0 && ok1 && ok2, float3 { x, y, z };
}

// Parse `#usda 1.0` text stage into `UsdStage` with fail-closed header & brace balance check!
fn parse_usda(src: const u8[:], out_st: UsdStage&) -> bool {
    out_st = UsdStage { .. };
    if !usd_header_len_ok(src.len) || !starts_at(src, 0, "#usda 1.0") { return false; }

    // Pass 1: Verify balanced `{}` depth never underflows or exceeds MAX_USD_DEPTH
    var depth: i64 = 0;
    for i in src.len {
        if src[i] == '{' {
            depth += 1;
            if !valid_usd_depth(depth) { return false; }
        } else if src[i] == '}' {
            depth -= 1;
            if !valid_usd_depth(depth) { return false; }
        }
    }
    if depth != 0 { return false; }

    // Pass 2: Extract `def Cube/Sphere/Xform "name"` blocks & xformOps
    var p: i64 = 0;
    var cur_idx: i64 = -1;
    var cur_depth: i64 = 0;
    while p < src.len {
        let ch = src[p];
        if ch == '{' { cur_depth += 1; p += 1; continue; }
        if ch == '}' {
            cur_depth -= 1;
            if cur_depth <= 1 { cur_idx = -1; }
            p += 1;
            continue;
        }
        if starts_at(src, p, "def ") {
            p += 4;
            var kind: i64 = -1;
            if starts_at(src, p, "Cube ")        { kind = USD_CUBE;   p += 5; }
            else if starts_at(src, p, "Sphere ") { kind = USD_SPHERE; p += 7; }
            else if starts_at(src, p, "Xform ")  { kind = USD_XFORM;  p += 6; }
            if kind >= 0 {
                while p < src.len && src[p] != '"' && src[p] != '\n' { p += 1; }
                if p < src.len && src[p] == '"' {
                    p += 1;
                    let n_start = p;
                    while p < src.len && src[p] != '"' && src[p] != '\n' { p += 1; }
                    let n_end = p;
                    if p < src.len && src[p] == '"' { p += 1; }
                    // Skip outer root "World" container Xform; record all child prims
                    let is_root = kind == USD_XFORM && cur_depth == 0;
                    if !is_root && n_end > n_start {
                        cur_idx = add_prim(out_st, src[n_start..n_end], kind,
                                           float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
                    }
                }
            }
            continue;
        }
        if cur_idx >= 0 && cur_idx < out_st.prim_count {
            if starts_at(src, p, "xformOp:translate") {
                p += 17;
                let ok, v = parse_vec3_parens(src, p);
                if ok { out_st.prims[cur_idx].pos = v; }
                continue;
            }
            if starts_at(src, p, "xformOp:rotateXYZ") {
                p += 17;
                let ok, v = parse_vec3_parens(src, p);
                if ok { out_st.prims[cur_idx].rot_deg = v; }
                continue;
            }
            if starts_at(src, p, "xformOp:scale") {
                p += 13;
                let ok, v = parse_vec3_parens(src, p);
                if ok { out_st.prims[cur_idx].scale = v; }
                continue;
            }
        }
        p += 1;
    }
    return true;
}

// Convert `world_ir::World` nodes -> `UsdStage`
fn world_to_usd_stage(w: const world_ir::World&, out_st: UsdStage&) -> i64 {
    out_st = UsdStage { .. };
    for ni in min(w.nodes.len, MAX_USD_PRIMS) {
        let nd = w.nodes[ni];
        let is_sph = nd.mesh_len == 6 && nd.mesh[0] == 's' && nd.mesh[1] == 'p';
        let kind = if is_sph { USD_SPHERE } else { USD_CUBE };
        let _ = add_prim(out_st, nd.id[..nd.id_len], kind, nd.pos, nd.rot_deg, nd.scale);
    }
    return out_st.prim_count;
}

// Convert `UsdStage` -> `world_ir::World` nodes
fn usd_stage_to_world(st: const UsdStage&, out_w: world_ir::World&) -> i64 {
    out_w.nodes.clear();
    let cnt = min(st.prim_count, MAX_USD_PRIMS);
    for i in cnt {
        let pr = st.prims[i];
        var nd = world_ir::NodeSpec { pos: pr.pos, rot_deg: pr.rot_deg, scale: pr.scale, .. };
        nd.id_len = copy_name(nd.id, pr.name[..pr.name_len]);
        let mname = if pr.kind == USD_SPHERE { "sphere" } else { "box" };
        nd.mesh_len = copy_name(nd.mesh, mname);
        out_w.nodes.push(nd);
    }
    return out_w.nodes.len;
}
