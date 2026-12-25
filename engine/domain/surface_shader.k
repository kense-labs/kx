// Pure-K, KRun-safe Godot-Style Surface Shader Snippet Validator & OpenPBR Template Compiler.
// Lets humans or AI Agents write 10-20 line custom surface effects (holograms, thermal, dissolve,
// FoW, forcefields) safely injected into KX's PBR pipeline without touching raw descriptor sets.
namespace surface_shader;

import std;

let MAX_SNIPPET_BYTES: i64 = 4096;

let ERR_OK:               i32 = 0;
let ERR_EMPTY:            i32 = 1;
let ERR_TOO_LARGE:        i32 = 2;
let ERR_FORBIDDEN_TOKEN:  i32 = 3;
let ERR_UNBALANCED_BRACE: i32 = 4;

// Bounds-checked snippet length validator (native K formal verification target).
fn valid_snippet_len(len: i64) -> bool
    ensures result == (len > 0 && len <= 4096)
{
    return len > 0 && len <= 4096;
}

fn contains_token(src: const u8[:], tok: const u8[:]) -> bool {
    if tok.len == 0 || src.len < tok.len { return false; }
    for i in src.len - tok.len + 1 {
        if src[i..i + tok.len] == tok { return true; }
    }
    return false;
}

// Validate untrusted / AI-authored GLSL surface snippet for sandbox safety.
fn validate_snippet(src: const u8[:]) -> i32 {
    if src.len == 0 { return ERR_EMPTY; }
    if !valid_snippet_len(src.len) { return ERR_TOO_LARGE; }
    // Forbid raw descriptor manipulation, unbounded loops, and preprocessor directives.
    if contains_token(src, "layout(") { return ERR_FORBIDDEN_TOKEN; }
    if contains_token(src, "while(") || contains_token(src, "while ") { return ERR_FORBIDDEN_TOKEN; }
    if contains_token(src, "#version") || contains_token(src, "#extension") { return ERR_FORBIDDEN_TOKEN; }
    if contains_token(src, "imageStore") || contains_token(src, "atomic") { return ERR_FORBIDDEN_TOKEN; }
    var depth: i64 = 0;
    for c in src {
        if c == '{' { depth += 1; }
        else if c == '}' {
            depth -= 1;
            if depth < 0 { return ERR_UNBALANCED_BRACE; }
        }
    }
    if depth != 0 { return ERR_UNBALANCED_BRACE; }
    return ERR_OK;
}

// Compile a validated user/AI surface snippet into a complete OpenPBR-compatible fragment hook function.
fn compile_surface_hook(snippet: const u8[:], out_glsl: u8[>..]&) -> i32 {
    out_glsl.clear();
    let code = validate_snippet(snippet);
    if code != ERR_OK { return code; }
    out_glsl.append(
        "struct SurfaceInput { vec3 world_pos; vec3 normal; vec2 uv; float time; vec4 custom; };\n"
    );
    out_glsl.append(
        "struct SurfaceOutput { vec3 albedo; float roughness; float metallic; vec3 emission; float alpha; };\n"
    );
    out_glsl.append("void kx_user_surface(SurfaceInput IN, inout SurfaceOutput OUT) {\n");
    out_glsl.append(snippet);
    out_glsl.append("\n}\n");
    return ERR_OK;
}
