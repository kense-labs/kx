// Pure-K bounds-checked Wavefront OBJ mesh loader for arbitrary 3D assets.
namespace mesh_obj;

import std;
import vec;
import math;

let MAX_INDEX_VAL: i64 = 1000000;

root struct MeshData {
    positions: float3[>..] = [],
    normals:   float3[>..] = [],
    indices:   u32[>..]    = [],
}

// Parse one OBJ face vertex token ("12", "12/3/4", "-1//2") into a 0-based
// vertex index bounded by [0, vertex_count - 1]. Returns -1 on invalid input.
// Pure integer arithmetic with strict overflow & bounds checks (CBMC-verified).
fn parse_face_index(token: const u8[:], vertex_count: i64) -> i64 {
    if token.len == 0 || vertex_count <= 0 || vertex_count > MAX_INDEX_VAL { return -1; }
    var i: i64 = 0;
    var neg = false;
    if token[0] == '-' {
        neg = true;
        i = 1;
    }
    var digits: i64 = 0;
    var val: i64 = 0;
    while i < token.len {
        let c = token[i];
        if c == '/' { break; }
        if c < '0' || c > '9' { return -1; }
        if val > MAX_INDEX_VAL { return -1; }
        val = val * 10 + (c - '0');
        digits += 1;
        i += 1;
    }
    if digits == 0 || val == 0 { return -1; }
    let idx = if neg { vertex_count - val } else { val - 1 };
    if idx < 0 || idx >= vertex_count { return -1; }
    return idx;
}

fn parse_f32_token(tok: const u8[:]) -> f32, bool {
    if tok.len == 0 { return 0.0, false; }
    var i: i64 = 0;
    var sign: f32 = 1.0;
    if tok[0] == '-' { sign = -1.0; i = 1; }
    else if tok[0] == '+' { i = 1; }
    var whole: f32 = 0.0;
    var frac: f32 = 0.0;
    var scale: f32 = 0.1;
    var seen_dot = false;
    var digits: i64 = 0;
    while i < tok.len {
        let c = tok[i];
        if c == '.' && !seen_dot {
            seen_dot = true;
            i += 1;
            continue;
        }
        if c < '0' || c > '9' { return 0.0, false; }
        let d = (c - '0') as f32;
        if !seen_dot { whole = whole * 10.0 + d; }
        else { frac += d * scale; scale *= 0.1; }
        digits += 1;
        i += 1;
    }
    if digits == 0 { return 0.0, false; }
    return sign * (whole + frac), true;
}

fn next_word(line: const u8[:], pos: i64&) -> i64, i64 {
    while pos < line.len && (line[pos] == ' ' || line[pos] == '\t' || line[pos] == '\r') { pos += 1; }
    let start = pos;
    while pos < line.len && line[pos] != ' ' && line[pos] != '\t' && line[pos] != '\r' { pos += 1; }
    return start, pos;
}

fn parse_obj(src: const u8[:], out: MeshData&) -> bool {
    out.positions.clear();
    out.normals.clear();
    out.indices.clear();

    var raw_v: float3[>..] = [];
    var line_start: i64 = 0;
    while line_start < src.len {
        var line_end = line_start;
        while line_end < src.len && src[line_end] != '\n' { line_end += 1; }
        let line = src[line_start..line_end];
        line_start = line_end + 1;

        var pos: i64 = 0;
        let k0, k1 = next_word(line, pos);
        if k0 == k1 || line[k0] == '#' { continue; }
        let kw = line[k0..k1];

        if kw == "v" {
            let x0, x1 = next_word(line, pos);
            let y0, y1 = next_word(line, pos);
            let z0, z1 = next_word(line, pos);
            let vx, okx = parse_f32_token(line[x0..x1]);
            let vy, oky = parse_f32_token(line[y0..y1]);
            let vz, okz = parse_f32_token(line[z0..z1]);
            if okx && oky && okz { raw_v.push(float3 { vx, vy, vz }); }
        } else if kw == "f" {
            var poly: i64[>..] = [];
            while pos < line.len {
                let t0, t1 = next_word(line, pos);
                if t0 == t1 { break; }
                let idx = parse_face_index(line[t0..t1], raw_v.len);
                if idx < 0 { poly.clear(); break; }
                poly.push(idx);
            }
            if poly.len >= 3 {
                // Fan triangulation with flat face normal per triangle.
                for t in 1..poly.len - 1 {
                    let p0 = raw_v[poly[0]];
                    let p1 = raw_v[poly[t]];
                    let p2 = raw_v[poly[t + 1]];
                    let cr = cross(p1 - p0, p2 - p0);
                    let cl = length(cr);
                    let n = if cl > 0.00001 { cr * float3 { 1.0 / cl, 1.0 / cl, 1.0 / cl } }
                            else { float3 { 0.0, 1.0, 0.0 } };
                    let base = out.positions.len as u32;
                    out.positions.push(p0);
                    out.positions.push(p1);
                    out.positions.push(p2);
                    out.normals.push(n);
                    out.normals.push(n);
                    out.normals.push(n);
                    out.indices.push(base);
                    out.indices.push(base + 1);
                    out.indices.push(base + 2);
                }
            }
        }
    }
    return out.indices.len >= 3;
}
