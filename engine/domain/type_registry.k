// Pure-K, KRun-safe Compile-Time Reflection Registry (Godot ClassDB-aligned).
// Uses K's `const for <N, A> in fields<T>` so MCP JSON Schema, WorldIR serialization,
// and Studio Inspector metadata all derive from ONE single source of truth.
namespace type_registry;

import std;
import vec;
import math;

let MAX_TYPES:  i64 = 128;
let MAX_FIELDS: i64 = 1024;

let KIND_I32:  i32 = 1;
let KIND_I64:  i32 = 2;
let KIND_U32:  i32 = 3;
let KIND_U64:  i32 = 4;
let KIND_F32:  i32 = 5;
let KIND_F64:  i32 = 6;
let KIND_BOOL: i32 = 7;
let KIND_VEC2: i32 = 8;
let KIND_VEC3:  i32 = 9;
let KIND_VEC4:  i32 = 10;
let KIND_BYTES: i32 = 11;

// Bounds-checked type ID validator (native K formal verification target).
fn valid_type_id(tid: i64, type_count: i64) -> bool
    requires type_count >= 0 && type_count <= 128
    ensures result == (tid >= 0 && tid < type_count)
{
    return tid >= 0 && tid < type_count;
}

// Bounds-checked field slot validator (native K formal verification target).
fn valid_field_index(idx: i64, field_count: i64) -> bool
    requires field_count >= 0 && field_count <= 1024
    ensures result == (idx >= 0 && idx < field_count)
{
    return idx >= 0 && idx < field_count;
}

struct FieldDesc {
    name:     u8[32] = [0; 32],
    name_len: i64    = 0,
    kind:     i32    = KIND_F32,
    min_val:  f32    = -1e9,
    max_val:  f32    = 1e9,
    has_rng:  bool   = false,
}

struct TypeDesc {
    name:        u8[48] = [0; 48],
    name_len:    i64    = 0,
    field_start: i64    = 0,
    field_count: i64    = 0,
}

root struct Registry {
    types:  TypeDesc[>..]  = [],
    fields: FieldDesc[>..] = [],
}

fn copy32(src: const u8[:], dst: u8[32]&) -> i64 {
    let n = if src.len < 32 { src.len } else { 32 };
    for i in n { dst[i] = src[i]; }
    for i in n..32 { dst[i] = 0; }
    return n;
}

fn copy48(src: const u8[:], dst: u8[48]&) -> i64 {
    let n = if src.len < 48 { src.len } else { 48 };
    for i in n { dst[i] = src[i]; }
    for i in n..48 { dst[i] = 0; }
    return n;
}

fn eq32(buf: const u8[32]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn eq48(buf: const u8[48]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn field_kind_of(v: i32) -> i32 { let _ = v; return KIND_I32; }
fn field_kind_of(v: i64) -> i32 { let _ = v; return KIND_I64; }
fn field_kind_of(v: u32) -> i32 { let _ = v; return KIND_U32; }
fn field_kind_of(v: u64) -> i32 { let _ = v; return KIND_U64; }
fn field_kind_of(v: f32) -> i32 { let _ = v; return KIND_F32; }
fn field_kind_of(v: f64) -> i32 { let _ = v; return KIND_F64; }
fn field_kind_of(v: bool) -> i32 { let _ = v; return KIND_BOOL; }
fn field_kind_of(v: float2) -> i32 { let _ = v; return KIND_VEC2; }
fn field_kind_of(v: float3) -> i32 { let _ = v; return KIND_VEC3; }
fn field_kind_of(v: float4) -> i32 { let _ = v; return KIND_VEC4; }
fn field_kind_of(v: const u8[:]) -> i32 { let _ = v; return KIND_BYTES; }

fn append_f32_json(v: f32, out: u8[>..]&) {
    let sc = round(v * 1000.0) as i64;
    if sc < 0 { out.push('-'); }
    let mag = if sc < 0 { -sc } else { sc };
    format(out, mag / 1000, ".");
    let frac = mag % 1000;
    if frac < 100 { out.push('0'); }
    if frac < 10 { out.push('0'); }
    format(out, frac);
}

fn append_val_json(v: i32, out: u8[>..]&) { format(out, v); }
fn append_val_json(v: i64, out: u8[>..]&) { format(out, v); }
fn append_val_json(v: u32, out: u8[>..]&) { format(out, v); }
fn append_val_json(v: u64, out: u8[>..]&) { format(out, v); }
fn append_val_json(v: f32, out: u8[>..]&) { append_f32_json(v, out); }
fn append_val_json(v: f64, out: u8[>..]&) { append_f32_json(v as f32, out); }
fn append_val_json(v: bool, out: u8[>..]&) { out.append(if v { "true" } else { "false" }); }
fn append_val_json(v: float2, out: u8[>..]&) {
    out.push('['); append_f32_json(v.x, out); out.push(','); append_f32_json(v.y, out); out.push(']');
}
fn append_val_json(v: float3, out: u8[>..]&) {
    out.push('['); append_f32_json(v.x, out); out.push(','); append_f32_json(v.y, out); out.push(','); append_f32_json(v.z, out); out.push(']');
}
fn append_val_json(v: float4, out: u8[>..]&) {
    out.push('['); append_f32_json(v.x, out); out.push(','); append_f32_json(v.y, out); out.push(','); append_f32_json(v.z, out); out.push(','); append_f32_json(v.w, out); out.push(']');
}
fn append_val_json(v: const u8[:], out: u8[>..]&) {
    out.append("{\"bytes\":"); format(out, v.len); out.push('}');
}

fn find_type(reg: const Registry&, name: const u8[:]) -> i64 {
    for i in reg.types.len {
        if eq48(reg.types[i].name, reg.types[i].name_len, name) { return i; }
    }
    return -1;
}

fn find_field(reg: const Registry&, tid: i64, field_name: const u8[:]) -> i64 {
    if !valid_type_id(tid, reg.types.len) { return -1; }
    let td = reg.types[tid];
    for i in td.field_count {
        let fi = td.field_start + i;
        if valid_field_index(fi, reg.fields.len) && eq32(reg.fields[fi].name, reg.fields[fi].name_len, field_name) {
            return fi;
        }
    }
    return -1;
}

fn set_field_range(reg: Registry&, tid: i64, field_name: const u8[:], min_v: f32, max_v: f32) -> bool {
    let fi = find_field(reg, tid, field_name);
    if !valid_field_index(fi, reg.fields.len) { return false; }
    reg.fields[fi].min_val = min_v;
    reg.fields[fi].max_val = max_v;
    reg.fields[fi].has_rng = true;
    return true;
}

// Compile-time struct registration via K's `const for <N, A> in fields<T>`!
fn register_struct<T>(reg: Registry&, type_name: const u8[:], sample: const T&) -> i64 {
    if type_name.len == 0 || reg.types.len >= MAX_TYPES || find_type(reg, type_name) >= 0 { return -1; }
    let fstart = reg.fields.len;
    const for <N, A> in fields<T> {
        if reg.fields.len < MAX_FIELDS {
            var fd = FieldDesc { kind: field_kind_of(sample.A), .. };
            fd.name_len = copy32(N, fd.name);
            reg.fields.push(fd);
        }
    }
    var td = TypeDesc { field_start: fstart, field_count: reg.fields.len - fstart, .. };
    td.name_len = copy48(type_name, td.name);
    let tid = reg.types.len;
    reg.types.push(td);
    return tid;
}

// Zero-boilerplate deterministic JSON serializer for ANY concrete K struct!
fn serialize_struct_json<T>(val: const T&, out: u8[>..]&) {
    out.clear();
    out.push('{');
    var first = true;
    const for <N, A> in fields<T> {
        if !first { out.push(','); }
        first = false;
        out.push('"'); out.append(N); out.append("\":");
        append_val_json(val.A, out);
    }
    out.push('}');
}

fn schema_type_str(kind: i32) -> const u8[:] {
    if kind == KIND_I32 || kind == KIND_I64 || kind == KIND_U32 || kind == KIND_U64 { return "\"integer\""; }
    if kind == KIND_F32 || kind == KIND_F64 { return "\"number\""; }
    if kind == KIND_BOOL { return "\"boolean\""; }
    if kind == KIND_BYTES { return "\"string\""; }
    return "\"array\"";
}

// Emit MCP / WorldIR JSON Schema directly from registered compile-time reflection metadata!
fn emit_json_schema(reg: const Registry&, tid: i64, out: u8[>..]&) -> bool {
    out.clear();
    if !valid_type_id(tid, reg.types.len) { return false; }
    let td = reg.types[tid];
    out.append("{\"title\":\""); out.append(td.name[..td.name_len]);
    out.append("\",\"type\":\"object\",\"properties\":{");
    for i in td.field_count {
        let fi = td.field_start + i;
        if !valid_field_index(fi, reg.fields.len) { continue; }
        if i > 0 { out.push(','); }
        let f = reg.fields[fi];
        out.push('"'); out.append(f.name[..f.name_len]); out.append("\":{\"type\":");
        out.append(schema_type_str(f.kind));
        if f.has_rng {
            out.append(",\"minimum\":"); append_f32_json(f.min_val, out);
            out.append(",\"maximum\":"); append_f32_json(f.max_val, out);
        }
        out.push('}');
    }
    out.append("}}");
    return true;
}

fn list_types_json(reg: const Registry&, out: u8[>..]&) {
    out.clear();
    out.push('[');
    for i in reg.types.len {
        if i > 0 { out.push(','); }
        let td = reg.types[i];
        out.append("{\"id\":"); format(out, i);
        out.append(",\"name\":\""); out.append(td.name[..td.name_len]);
        out.append("\",\"fields\":"); format(out, td.field_count);
        out.push('}');
    }
    out.push(']');
}
