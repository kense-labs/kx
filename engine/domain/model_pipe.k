// Pure-K Bob/Sculta-Compatible `.pipe` Procedural Solid Modeling Language & Evaluator (KRun-safe).
// Lets AI agents and developers author watertight 3D models via concise pipe chains,
// inspect millisecond topology/gap diagnostics (JSON or text), run parameterized variants,
// and export to GLB, STL, OBJ or render directly in KX Voyager.
namespace model_pipe;

import std;
import vec;
import math;
import engine.domain.geometry;
import engine.domain.subd;
import engine.domain.solid_model;

let MAX_SCRIPT_BYTES: i64 = 131072; // 128 KiB script cap
let MAX_EVAL_STEPS:   i64 = 256;    // Hard budget against runaway scripts
let MAX_PARTS:        i64 = 64;
let MAX_VARS:         i64 = 128;
let MAX_WARNINGS:     i64 = 32;

// Token kinds
let TOK_EOF:      i32 = 0;
let TOK_NEWLINE:  i32 = 1;
let TOK_IDENT:    i32 = 2;
let TOK_NUM:      i32 = 3;
let TOK_STR:      i32 = 4;
let TOK_PIPE:     i32 = 5;  // |
let TOK_EQ:       i32 = 6;  // =
let TOK_COMMA:    i32 = 7;  // ,
let TOK_LPAREN:   i32 = 8;  // (
let TOK_RPAREN:   i32 = 9;  // )
let TOK_LBRACK:   i32 = 10; // [
let TOK_RBRACK:   i32 = 11; // ]
let TOK_PLUS:     i32 = 12; // +
let TOK_MINUS:    i32 = 13; // -
let TOK_STAR:     i32 = 14; // *
let TOK_SLASH:    i32 = 15; // /
let TOK_SEMI:     i32 = 16; // ;

struct Token {
    kind:  i32 = TOK_EOF,
    start: i64 = 0,
    end:   i64 = 0,
    line:  i64 = 1,
    col:   i64 = 1,
    num:   f32 = 0.0,
}

let VAL_NUM:   i32 = 0;
let VAL_VEC3:  i32 = 1;
let VAL_STR:   i32 = 2;
let VAL_PART:  i32 = 3;

struct VarEntry {
    name:     u8[32]  = [0; 32],
    name_len: i64     = 0,
    kind:     i32     = VAL_NUM,
    num:      f32     = 0.0,
    vec:      float3  = float3 { 0.0, 0.0, 0.0 },
    str_buf:  u8[64]  = [0; 64],
    str_len:  i64     = 0,
    part_idx: i64     = -1,
    locked:   bool    = false, // true for --variant overrides (script top-level assignment yields)
}

struct WarnEntry {
    msg:     u8[128] = [0; 128],
    msg_len: i64     = 0,
}

struct CameraDirective {
    present: bool   = false,
    pos:     float3 = float3 { 3.6, 2.4, 4.2 },
    target:  float3 = float3 { 0.0, 0.3, 0.0 },
    fov:     f32    = 40.0,
}

root struct EvalResult {
    ok:         bool            = false,
    err_line:   i64             = 0,
    err_col:    i64             = 0,
    err_msg:    u8[160]         = [0; 160],
    err_len:    i64             = 0,
    steps_used: i64             = 0,
    unit_scale: f32             = 1.0,
    camera:     CameraDirective = CameraDirective { .. },
    warnings:   WarnEntry[>..]  = [],
}

// ============================================================================
// 1. Lexer
// ============================================================================

fn is_alpha(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

fn is_digit(c: u8) -> bool {
    return c >= '0' && c <= '9';
}

fn is_alnum(c: u8) -> bool {
    return is_alpha(c) || is_digit(c);
}

fn parse_f32_span(src: const u8[:], s: i64, e: i64) -> f32 {
    var i = s;
    var whole: f64 = 0.0;
    var frac: f64 = 0.0;
    var scale: f64 = 0.1;
    var dot_seen = false;
    while i < e {
        let c = src[i];
        if c == '.' && !dot_seen { dot_seen = true; i += 1; continue; }
        if is_digit(c) {
            let d: f64 = c - '0';
            if !dot_seen { whole = whole * 10.0 + d; }
            else { frac += d * scale; scale *= 0.1; }
        }
        i += 1;
    }
    return (whole + frac) as f32;
}

fn tokenize(src: const u8[:], out: Token[>..]&, err_line: i64&, err_col: i64&, err_out: u8[>..]&) -> bool {
    out.clear();
    err_out.clear();
    var i: i64 = 0;
    var line: i64 = 1;
    var col: i64 = 1;
    var paren_depth: i64 = 0;

    while i < src.len {
        let c = src[i];
        if c == ' ' || c == '\t' || c == '\r' {
            i += 1; col += 1; continue;
        }
        if c == '#' || (c == '/' && i + 1 < src.len && src[i + 1] == '/') {
            while i < src.len && src[i] != '\n' { i += 1; col += 1; }
            continue;
        }
        if c == '\n' {
            // Suppress newlines inside (...) or [...] so multi-line lists parse naturally
            if paren_depth == 0 {
                out.push(Token { kind: TOK_NEWLINE, start: i, end: i + 1, line: line, col: col, .. });
            }
            i += 1; line += 1; col = 1; continue;
        }
        let s_col = col;
        if c == '|' { out.push(Token { kind: TOK_PIPE, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '=' { out.push(Token { kind: TOK_EQ, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == ',' { out.push(Token { kind: TOK_COMMA, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == ';' { out.push(Token { kind: TOK_SEMI, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '+' { out.push(Token { kind: TOK_PLUS, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '-' { out.push(Token { kind: TOK_MINUS, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '*' { out.push(Token { kind: TOK_STAR, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '/' { out.push(Token { kind: TOK_SLASH, start: i, end: i + 1, line: line, col: s_col, .. }); i += 1; col += 1; continue; }
        if c == '(' {
            paren_depth += 1;
            out.push(Token { kind: TOK_LPAREN, start: i, end: i + 1, line: line, col: s_col, .. });
            i += 1; col += 1; continue;
        }
        if c == ')' {
            if paren_depth > 0 { paren_depth -= 1; }
            out.push(Token { kind: TOK_RPAREN, start: i, end: i + 1, line: line, col: s_col, .. });
            i += 1; col += 1; continue;
        }
        if c == '[' {
            paren_depth += 1;
            out.push(Token { kind: TOK_LBRACK, start: i, end: i + 1, line: line, col: s_col, .. });
            i += 1; col += 1; continue;
        }
        if c == ']' {
            if paren_depth > 0 { paren_depth -= 1; }
            out.push(Token { kind: TOK_RBRACK, start: i, end: i + 1, line: line, col: s_col, .. });
            i += 1; col += 1; continue;
        }
        if c == '"' || c == '\'' {
            let q = c;
            i += 1; col += 1;
            let st = i;
            while i < src.len && src[i] != q && src[i] != '\n' {
                if src[i] == '\\' && i + 1 < src.len { i += 2; col += 2; continue; }
                i += 1; col += 1;
            }
            if i >= src.len || src[i] != q {
                err_line = line; err_col = s_col;
                err_out.append("unterminated string literal");
                return false;
            }
            out.push(Token { kind: TOK_STR, start: st, end: i, line: line, col: s_col, .. });
            i += 1; col += 1; continue;
        }
        if is_digit(c) || (c == '.' && i + 1 < src.len && is_digit(src[i + 1])) {
            let st = i;
            var seen_dot = false;
            while i < src.len && (is_digit(src[i]) || (src[i] == '.' && !seen_dot)) {
                if src[i] == '.' { seen_dot = true; }
                i += 1; col += 1;
            }
            let num = parse_f32_span(src, st, i);
            out.push(Token { kind: TOK_NUM, start: st, end: i, line: line, col: s_col, num: num });
            continue;
        }
        if is_alpha(c) {
            let st = i;
            while i < src.len && is_alnum(src[i]) { i += 1; col += 1; }
            out.push(Token { kind: TOK_IDENT, start: st, end: i, line: line, col: s_col, .. });
            continue;
        }
        err_line = line; err_col = s_col;
        err_out.append("unexpected character in pipe script");
        return false;
    }
    out.push(Token { kind: TOK_EOF, start: src.len, end: src.len, line: line, col: col, .. });
    return true;
}

// ============================================================================
// 2. Evaluator Context & Helpers
// ============================================================================

root struct EvalCtx {
    tokens:   Token[>..]    = [],
    pos:      i64           = 0,
    vars:     VarEntry[>..] = [],
    steps:    i64           = 0,
    has_err:  bool          = false,
    err_line: i64           = 0,
    err_col:  i64           = 0,
    err_msg:  u8[160]       = [0; 160],
    err_len:  i64           = 0,
}

fn set_error(ctx: EvalCtx&, tok: Token, msg: const u8[:]) {
    if ctx.has_err { return; }
    ctx.has_err = true;
    ctx.err_line = tok.line;
    ctx.err_col = tok.col;
    let n = min(msg.len, 160);
    for i in n { ctx.err_msg[i] = msg[i]; }
    ctx.err_len = n;
}

fn add_warning(res: EvalResult&, msg: const u8[:]) {
    if res.warnings.len >= MAX_WARNINGS { return; }
    var w = WarnEntry { .. };
    let n = min(msg.len, 128);
    for i in n { w.msg[i] = msg[i]; }
    w.msg_len = n;
    res.warnings.push(w);
}

fn peek(ctx: const EvalCtx&, off: i64 = 0) -> Token {
    let idx = ctx.pos + off;
    if idx >= 0 && idx < ctx.tokens.len { return ctx.tokens[idx]; }
    return Token { kind: TOK_EOF, .. };
}

fn tok_text(src: const u8[:], t: Token) -> const u8[:] {
    if t.start >= 0 && t.end >= t.start && t.end <= src.len {
        return src[t.start..t.end];
    }
    return "";
}

fn skip_newlines(ctx: EvalCtx&) {
    while peek(ctx).kind == TOK_NEWLINE || peek(ctx).kind == TOK_SEMI {
        ctx.pos += 1;
    }
}

fn consume_step(ctx: EvalCtx&, tok: Token) -> bool {
    if ctx.steps >= MAX_EVAL_STEPS {
        set_error(ctx, tok, "evaluation step budget exceeded (MAX_EVAL_STEPS=256)");
        return false;
    }
    ctx.steps += 1;
    return true;
}

fn find_var(ctx: const EvalCtx&, name: const u8[:]) -> i64 {
    for i in ctx.vars.len {
        if ctx.vars[i].name_len == name.len && ctx.vars[i].name[..ctx.vars[i].name_len] == name {
            return i;
        }
    }
    return -1;
}

fn set_var(ctx: EvalCtx&, name: const u8[:], entry: VarEntry, is_override: bool) -> bool {
    let idx = find_var(ctx, name);
    if idx >= 0 {
        // Locked --variant override wins over top-level script constant assignment
        if ctx.vars[idx].locked && !is_override { return true; }
        ctx.vars[idx] = entry;
        let n = min(name.len, 32);
        for i in n { ctx.vars[idx].name[i] = name[i]; }
        ctx.vars[idx].name_len = n;
        ctx.vars[idx].locked = is_override;
        return true;
    }
    if ctx.vars.len >= MAX_VARS { return false; }
    var e = entry;
    let n = min(name.len, 32);
    for i in n { e.name[i] = name[i]; }
    e.name_len = n;
    e.locked = is_override;
    ctx.vars.push(e);
    return true;
}

fn hex_nibble(c: u8) -> i64 {
    if c >= '0' && c <= '9' { return (c - '0') as i64; }
    if c >= 'a' && c <= 'f' { return 10 + (c - 'a') as i64; }
    if c >= 'A' && c <= 'F' { return 10 + (c - 'A') as i64; }
    return -1;
}

// Parse CSS hex string "#rrggbb" to sRGB float3 in [0..1].
fn parse_hex_color(s: const u8[:]) -> float3, bool {
    if s.len != 7 || s[0] != '#' { return float3 { 0.8, 0.8, 0.8 }, false; }
    let r0 = hex_nibble(s[1]); let r1 = hex_nibble(s[2]);
    let g0 = hex_nibble(s[3]); let g1 = hex_nibble(s[4]);
    let b0 = hex_nibble(s[5]); let b1 = hex_nibble(s[6]);
    if r0 < 0 || r1 < 0 || g0 < 0 || g1 < 0 || b0 < 0 || b1 < 0 {
        return float3 { 0.8, 0.8, 0.8 }, false;
    }
    return float3 {
        (r0 * 16 + r1) / 255.0,
        (g0 * 16 + g1) / 255.0,
        (b0 * 16 + b1) / 255.0,
    }, true;
}

fn selector_from_name(s: const u8[:]) -> i32 {
    if s == "top" || s == "top_rim" { return solid_model::SEL_TOP; }
    if s == "bottom" { return solid_model::SEL_BOTTOM; }
    if s == "left" { return solid_model::SEL_LEFT; }
    if s == "right" { return solid_model::SEL_RIGHT; }
    if s == "front" { return solid_model::SEL_FRONT; }
    if s == "back" { return solid_model::SEL_BACK; }
    if s == "sides" { return solid_model::SEL_SIDES; }
    if s == "vertical" { return solid_model::SEL_VERTICAL; }
    return solid_model::SEL_ALL;
}

// ============================================================================
// 3. Expression Parser (Scalar Arithmetic, Tuples, Point Lists)
// ============================================================================

recursive fn parse_expr_num(src: const u8[:], ctx: EvalCtx&, depth: i64) -> f32, bool {
    if depth > 24 || ctx.has_err { return 0.0, false; }
    let lhs, ok = parse_term_num(src, ctx, depth + 1);
    if !ok { return 0.0, false; }
    var acc = lhs;
    while !ctx.has_err {
        let t = peek(ctx);
        if t.kind == TOK_PLUS {
            ctx.pos += 1;
            let rhs, ok2 = parse_term_num(src, ctx, depth + 1);
            if !ok2 { return 0.0, false; }
            acc += rhs;
        } else if t.kind == TOK_MINUS {
            ctx.pos += 1;
            let rhs, ok2 = parse_term_num(src, ctx, depth + 1);
            if !ok2 { return 0.0, false; }
            acc -= rhs;
        } else {
            break;
        }
    }
    return acc, true;
}

recursive fn parse_term_num(src: const u8[:], ctx: EvalCtx&, depth: i64) -> f32, bool {
    if depth > 24 || ctx.has_err { return 0.0, false; }
    let lhs, ok = parse_unary_num(src, ctx, depth + 1);
    if !ok { return 0.0, false; }
    var acc = lhs;
    while !ctx.has_err {
        let t = peek(ctx);
        if t.kind == TOK_STAR {
            ctx.pos += 1;
            let rhs, ok2 = parse_unary_num(src, ctx, depth + 1);
            if !ok2 { return 0.0, false; }
            acc *= rhs;
        } else if t.kind == TOK_SLASH {
            ctx.pos += 1;
            let rhs, ok2 = parse_unary_num(src, ctx, depth + 1);
            if !ok2 { return 0.0, false; }
            if abs(rhs) < 1e-9 {
                set_error(ctx, t, "division by zero in pipe expression");
                return 0.0, false;
            }
            acc /= rhs;
        } else {
            break;
        }
    }
    return acc, true;
}

recursive fn parse_unary_num(src: const u8[:], ctx: EvalCtx&, depth: i64) -> f32, bool {
    if depth > 24 || ctx.has_err { return 0.0, false; }
    let t = peek(ctx);
    if t.kind == TOK_MINUS {
        ctx.pos += 1;
        let v, ok = parse_unary_num(src, ctx, depth + 1);
        return -v, ok;
    }
    if t.kind == TOK_PLUS {
        ctx.pos += 1;
        return parse_unary_num(src, ctx, depth + 1);
    }
    if t.kind == TOK_NUM {
        ctx.pos += 1;
        return t.num, true;
    }
    if t.kind == TOK_LPAREN {
        ctx.pos += 1;
        let v, ok = parse_expr_num(src, ctx, depth + 1);
        if !ok { return 0.0, false; }
        if peek(ctx).kind != TOK_RPAREN {
            set_error(ctx, peek(ctx), "expected ')' in numeric expression");
            return 0.0, false;
        }
        ctx.pos += 1;
        return v, true;
    }
    if t.kind == TOK_IDENT {
        let name = tok_text(src, t);
        ctx.pos += 1;
        if name == "pi" || name == "PI" { return solid_model::PI, true; }
        if name == "true" { return 1.0, true; }
        if name == "false" { return 0.0, true; }
        if peek(ctx).kind == TOK_LPAREN {
            ctx.pos += 1;
            let a, ok1 = parse_expr_num(src, ctx, depth + 1);
            if !ok1 { return 0.0, false; }
            var b: f32 = 0.0;
            var has_b = false;
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                let bv, ok2 = parse_expr_num(src, ctx, depth + 1);
                if !ok2 { return 0.0, false; }
                b = bv; has_b = true;
            }
            if peek(ctx).kind != TOK_RPAREN {
                set_error(ctx, peek(ctx), "expected ')' after math function call");
                return 0.0, false;
            }
            ctx.pos += 1;
            if name == "sin" { return sin(a), true; }
            if name == "cos" { return cos(a), true; }
            if name == "abs" { return abs(a), true; }
            if name == "sqrt" { return sqrt(max(0.0, a)), true; }
            if name == "min" && has_b { return min(a, b), true; }
            if name == "max" && has_b { return max(a, b), true; }
            set_error(ctx, t, "unknown math function");
            return 0.0, false;
        }
        let vi = find_var(ctx, name);
        if vi >= 0 && ctx.vars[vi].kind == VAL_NUM {
            return ctx.vars[vi].num, true;
        }
        set_error(ctx, t, "undefined numeric identifier");
        return 0.0, false;
    }
    set_error(ctx, t, "expected number or numeric expression");
    return 0.0, false;
}

// Parse a 3D tuple `(x, y, z)` or 2D tuple `(x, y)` (z=0) or vector variable.
fn parse_vec3(src: const u8[:], ctx: EvalCtx&) -> float3, bool {
    let t = peek(ctx);
    if t.kind == TOK_IDENT {
        let vi = find_var(ctx, tok_text(src, t));
        if vi >= 0 && ctx.vars[vi].kind == VAL_VEC3 {
            ctx.pos += 1;
            return ctx.vars[vi].vec, true;
        }
    }
    if t.kind != TOK_LPAREN {
        set_error(ctx, t, "expected tuple '(x, y, z)'");
        return float3 { 0.0, 0.0, 0.0 }, false;
    }
    ctx.pos += 1;
    let x, ok1 = parse_expr_num(src, ctx, 0);
    if !ok1 { return float3 { 0.0, 0.0, 0.0 }, false; }
    if peek(ctx).kind != TOK_COMMA {
        set_error(ctx, peek(ctx), "expected ',' in tuple");
        return float3 { 0.0, 0.0, 0.0 }, false;
    }
    ctx.pos += 1;
    let y, ok2 = parse_expr_num(src, ctx, 0);
    if !ok2 { return float3 { 0.0, 0.0, 0.0 }, false; }
    var z: f32 = 0.0;
    if peek(ctx).kind == TOK_COMMA {
        ctx.pos += 1;
        let zv, ok3 = parse_expr_num(src, ctx, 0);
        if !ok3 { return float3 { 0.0, 0.0, 0.0 }, false; }
        z = zv;
    }
    if peek(ctx).kind != TOK_RPAREN {
        set_error(ctx, peek(ctx), "expected ')' to close tuple");
        return float3 { 0.0, 0.0, 0.0 }, false;
    }
    ctx.pos += 1;
    return float3 { x, y, z }, true;
}

// Parse either a single `(x,y,z)`, a list `[(x,y,z), ...]`, or `spline([...], steps)`.
fn parse_vec3_list(src: const u8[:], ctx: EvalCtx&, out: float3[>..]&) -> bool {
    out.clear();
    if peek(ctx).kind == TOK_IDENT && tok_text(src, peek(ctx)) == "spline" && peek(ctx, 1).kind == TOK_LPAREN {
        ctx.pos += 2;
        var ctrl: float3[>..] = [];
        if !parse_vec3_list_raw(src, ctx, ctrl) { return false; }
        var steps: i64 = 6;
        if peek(ctx).kind == TOK_COMMA {
            ctx.pos += 1;
            let sv, ok = parse_expr_num(src, ctx, 0);
            if !ok { return false; }
            steps = round(sv) as i64;
        }
        if peek(ctx).kind != TOK_RPAREN {
            set_error(ctx, peek(ctx), "expected ')' after spline()");
            return false;
        }
        ctx.pos += 1;
        solid_model::resample_catmull_rom(ctrl[..], steps, out);
        return true;
    }
    return parse_vec3_list_raw(src, ctx, out);
}

fn parse_vec3_list_raw(src: const u8[:], ctx: EvalCtx&, out: float3[>..]&) -> bool {
    out.clear();
    if peek(ctx).kind == TOK_LBRACK {
        ctx.pos += 1;
        while !ctx.has_err && peek(ctx).kind != TOK_RBRACK && peek(ctx).kind != TOK_EOF {
            let v, ok = parse_vec3(src, ctx);
            if !ok { return false; }
            out.push(v);
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
            else { break; }
        }
        if peek(ctx).kind != TOK_RBRACK {
            set_error(ctx, peek(ctx), "expected ']' to close point list");
            return false;
        }
        ctx.pos += 1;
        return true;
    }
    let v, ok = parse_vec3(src, ctx);
    if !ok { return false; }
    out.push(v);
    return true;
}

fn parse_num_list(src: const u8[:], ctx: EvalCtx&, out: f32[>..]&) -> bool {
    out.clear();
    if peek(ctx).kind == TOK_LBRACK {
        ctx.pos += 1;
        while !ctx.has_err && peek(ctx).kind != TOK_RBRACK && peek(ctx).kind != TOK_EOF {
            let v, ok = parse_expr_num(src, ctx, 0);
            if !ok { return false; }
            out.push(v);
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
            else { break; }
        }
        if peek(ctx).kind != TOK_RBRACK {
            set_error(ctx, peek(ctx), "expected ']' to close number list");
            return false;
        }
        ctx.pos += 1;
        return true;
    }
    let v, ok = parse_expr_num(src, ctx, 0);
    if !ok { return false; }
    out.push(v);
    return true;
}

fn is_primitive_name(name: const u8[:]) -> bool {
    return name == "box" || name == "cyl" || name == "cylinder" || name == "cone"
        || name == "sphere" || name == "icosphere" || name == "torus"
        || name == "revolve" || name == "extrude" || name == "tube"
        || name == "capsule" || name == "gear";
}

// ============================================================================
// 4. Shape Primitive & Pipe Chain Evaluator
// ============================================================================

fn apply_placement_opts(m: geometry::MeshData&, has_y0: bool, y0: f32, has_z0: bool, z0: f32,
                        has_at: bool, at_pts: const float3[:]) {
    if has_y0 { solid_model::align_y0(m, y0); }
    if has_z0 { solid_model::align_z0(m, z0); }
    if has_at && at_pts.len > 0 {
        if at_pts.len == 1 {
            solid_model::transform_mesh(m, at_pts[0], float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        } else {
            var base = geometry::MeshData { .. };
            solid_model::copy_mesh(base, m);
            geometry::clear(m);
            for pt in at_pts {
                geometry::append_transformed(m, base, pt);
            }
            geometry::compute_tangents(m);
        }
    }
}

// Parse one primitive call (e.g. box(...), cyl(...), revolve(...)) or existing part variable reference.
fn eval_shape_atom(src: const u8[:], ctx: EvalCtx&, sc: const solid_model::PartScene&,
                   out_mesh: geometry::MeshData&, out_mat: solid_model::PartMaterial&) -> bool {
    geometry::clear(out_mesh);
    let t = peek(ctx);
    if !consume_step(ctx, t) { return false; }
    if t.kind != TOK_IDENT {
        set_error(ctx, t, "expected shape primitive or part variable");
        return false;
    }
    let name = tok_text(src, t);
    ctx.pos += 1;

    // Reference to previously created part variable
    if peek(ctx).kind != TOK_LPAREN {
        let vi = find_var(ctx, name);
        if vi >= 0 && ctx.vars[vi].kind == VAL_PART {
            let pi = ctx.vars[vi].part_idx;
            if pi >= 0 && pi < sc.parts.len {
                out_mat = sc.parts[pi].mat;
                return solid_model::scene_extract_mesh(sc, pi, out_mesh);
            }
        }
        set_error(ctx, t, "unknown part variable or missing '('");
        return false;
    }

    // Consume '('
    ctx.pos += 1;

    var pos_nums: f32[>..] = [];
    var pts_arg: float3[>..] = [];
    var rad_arg: f32[>..] = [];
    var at_pts: float3[>..] = [];
    var has_at = false;
    var has_y0 = false; var y0_v: f32 = 0.0;
    var has_z0 = false; var z0_v: f32 = 0.0;
    var segs_v: i64 = 24;
    var rings_v: i64 = 12;
    var subdiv_v: i64 = 2;
    var bevel_v: f32 = 0.0;
    var has_bevel = false;

    var arg_idx: i64 = 0;
    while !ctx.has_err && peek(ctx).kind != TOK_RPAREN && peek(ctx).kind != TOK_EOF {
        // Check keyword arg `ident = ...`
        if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ {
            let kt = peek(ctx);
            let kname = tok_text(src, kt);
            ctx.pos += 2;
            if kname == "at" {
                if !parse_vec3_list(src, ctx, at_pts) { return false; }
                has_at = true;
            } else if kname == "y0" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                has_y0 = true; y0_v = v;
            } else if kname == "z0" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                has_z0 = true; z0_v = v;
            } else if kname == "segs" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                segs_v = round(v) as i64;
            } else if kname == "rings" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                rings_v = round(v) as i64;
            } else if kname == "subdiv" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                subdiv_v = round(v) as i64;
            } else if kname == "bevel" {
                let v, ok = parse_expr_num(src, ctx, 0);
                if !ok { return false; }
                bevel_v = v; has_bevel = true;
            } else {
                set_error(ctx, kt, "unknown keyword argument on primitive");
                return false;
            }
        } else if (name == "revolve" || name == "extrude" || name == "tube") && arg_idx == 0 {
            // Point list [(x,y), ...] or [(x,y,z), ...]
            if !parse_vec3_list(src, ctx, pts_arg) { return false; }
        } else if name == "tube" && arg_idx == 1 {
            if !parse_num_list(src, ctx, rad_arg) { return false; }
        } else {
            let v, ok = parse_expr_num(src, ctx, 0);
            if !ok { return false; }
            pos_nums.push(v);
        }
        arg_idx += 1;
        if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
        else { break; }
    }
    if peek(ctx).kind != TOK_RPAREN {
        set_error(ctx, peek(ctx), "expected ')' to close primitive arguments");
        return false;
    }
    ctx.pos += 1;

    if name == "box" {
        var sz = float3 { 1.0, 1.0, 1.0 };
        if pos_nums.len == 1 { sz = float3 { pos_nums[0], pos_nums[0], pos_nums[0] }; }
        else if pos_nums.len == 2 { sz = float3 { pos_nums[0], pos_nums[1], pos_nums[0] }; }
        else if pos_nums.len >= 3 { sz = float3 { pos_nums[0], pos_nums[1], pos_nums[2] }; }
        if has_bevel && bevel_v > 0.001 {
            solid_model::prim_bevel_box(out_mesh, sz, bevel_v, clamp(segs_v, 1, 4));
        } else {
            solid_model::prim_box(out_mesh, sz);
        }
    } else if name == "cyl" || name == "cylinder" {
        var rb: f32 = 0.5; var rt: f32 = 0.5; var h: f32 = 1.0;
        if pos_nums.len == 1 { rb = pos_nums[0]; rt = pos_nums[0]; }
        else if pos_nums.len == 2 { rb = pos_nums[0]; rt = pos_nums[0]; h = pos_nums[1]; }
        else if pos_nums.len >= 3 { rb = pos_nums[0]; rt = pos_nums[1]; h = pos_nums[2]; }
        solid_model::prim_cylinder(out_mesh, rb, rt, h, segs_v);
    } else if name == "cone" {
        var rb: f32 = 0.5; var rt: f32 = 0.0; var h: f32 = 1.0;
        if pos_nums.len == 2 { rb = pos_nums[0]; rt = 0.0; h = pos_nums[1]; }
        else if pos_nums.len >= 3 { rb = pos_nums[0]; rt = pos_nums[1]; h = pos_nums[2]; }
        solid_model::prim_cylinder(out_mesh, rb, rt, h, segs_v);
    } else if name == "sphere" || name == "icosphere" {
        let r: f32 = if pos_nums.len >= 1 { pos_nums[0] } else { 0.5 };
        let sd: i64 = if pos_nums.len >= 2 { round(pos_nums[1]) as i64 } else { subdiv_v };
        solid_model::prim_icosphere(out_mesh, r, sd);
    } else if name == "torus" {
        let maj: f32 = if pos_nums.len >= 1 { pos_nums[0] } else { 0.5 };
        let mnr: f32 = if pos_nums.len >= 2 { pos_nums[1] } else { 0.15 };
        solid_model::prim_torus(out_mesh, maj, mnr, segs_v, rings_v);
    } else if name == "revolve" {
        var pr: f32[>..] = [];
        var py: f32[>..] = [];
        for pt in pts_arg { pr.push(pt.x); py.push(pt.y); }
        solid_model::prim_revolve(out_mesh, pr[..], py[..], segs_v);
    } else if name == "extrude" {
        var xs: f32[>..] = [];
        var zs: f32[>..] = [];
        for pt in pts_arg { xs.push(pt.x); zs.push(pt.y); }
        let h: f32 = if pos_nums.len >= 1 { pos_nums[0] } else { 1.0 };
        solid_model::prim_extrude(out_mesh, xs[..], zs[..], h);
    } else if name == "tube" {
        solid_model::prim_tube(out_mesh, pts_arg[..], rad_arg[..], segs_v);
    } else if name == "capsule" {
        let r: f32 = if pos_nums.len >= 1 { pos_nums[0] } else { 0.3 };
        let h: f32 = if pos_nums.len >= 2 { pos_nums[1] } else { 1.2 };
        solid_model::prim_capsule(out_mesh, r, h, segs_v);
    } else if name == "gear" {
        let teeth: i64 = if pos_nums.len >= 1 { round(pos_nums[0]) as i64 } else { 16 };
        let modu: f32 = if pos_nums.len >= 2 { pos_nums[1] } else { 0.08 };
        let gh: f32 = if pos_nums.len >= 3 { pos_nums[2] } else { 0.2 };
        solid_model::prim_gear(out_mesh, teeth, modu, gh);
    } else {
        set_error(ctx, t, "unknown primitive name");
        return false;
    }

    apply_placement_opts(out_mesh, has_y0, y0_v, has_z0, z0_v, has_at, at_pts[..]);
    return out_mesh.indices.len >= 3;
}

// Parse a shape atom plus optional chained transforms inside boolean args (e.g. cut(cyl(0.2, 2) | rot(90, 0, 0))).
fn eval_tool_shape(src: const u8[:], ctx: EvalCtx&, sc: const solid_model::PartScene&,
                   out_mesh: geometry::MeshData&, out_mat: solid_model::PartMaterial&) -> bool {
    if !eval_shape_atom(src, ctx, sc, out_mesh, out_mat) { return false; }
    while !ctx.has_err && peek(ctx).kind == TOK_PIPE {
        ctx.pos += 1;
        let op_tok = peek(ctx);
        if !consume_step(ctx, op_tok) { return false; }
        if op_tok.kind != TOK_IDENT || peek(ctx, 1).kind != TOK_LPAREN {
            set_error(ctx, op_tok, "expected transform op after '|' inside tool expression");
            return false;
        }
        let op = tok_text(src, op_tok);
        ctx.pos += 2;
        if op == "move" || op == "translate" {
            let x, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var y: f32 = 0.0; var z: f32 = 0.0;
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } y = v; }
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } z = v; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, float3 { x, y, z }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        } else if op == "rot" || op == "rotate" {
            let rx, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var ry: f32 = 0.0; var rz: f32 = 0.0;
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } ry = v; }
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } rz = v; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, float3 { 0.0, 0.0, 0.0 }, float3 { rx, ry, rz }, float3 { 1.0, 1.0, 1.0 });
        } else if op == "scale" {
            let sx, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var sy = sx; var sz = sx;
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } sy = v; }
            if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } sz = v; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { sx, sy, sz });
        } else if op == "align_y0" {
            let yv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::align_y0(out_mesh, yv);
        } else if op == "align_z0" {
            let zv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::align_z0(out_mesh, zv);
        } else if op == "mirror" {
            var ax: i32 = 0;
            let at = peek(ctx);
            if at.kind == TOK_STR || at.kind == TOK_IDENT {
                let s = tok_text(src, at);
                if s == "y" || s == "Y" { ax = 1; } else if s == "z" || s == "Z" { ax = 2; }
                ctx.pos += 1;
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')'"); return false; }
            ctx.pos += 1;
            solid_model::mirror_mesh(out_mesh, ax);
        } else {
            set_error(ctx, op_tok, "unsupported nested op inside tool expression");
            return false;
        }
    }
    return !ctx.has_err;
}

// Parse a full pipe chain: `atom | op1(...) | op2(...) ...`
// Supports multi-line pipe continuations (newline followed by `|`).
fn eval_pipe_chain(src: const u8[:], ctx: EvalCtx&, sc: const solid_model::PartScene&,
                   res: EvalResult&, out_mesh: geometry::MeshData&,
                   out_mat: solid_model::PartMaterial&) -> bool {
    if !eval_shape_atom(src, ctx, sc, out_mesh, out_mat) { return false; }

    while !ctx.has_err {
        // Peek past optional newlines to see if chain continues with `|`
        var look = ctx.pos;
        while look < ctx.tokens.len && ctx.tokens[look].kind == TOK_NEWLINE { look += 1; }
        if look >= ctx.tokens.len || ctx.tokens[look].kind != TOK_PIPE { break; }
        ctx.pos = look + 1;

        let op_tok = peek(ctx);
        if !consume_step(ctx, op_tok) { return false; }
        if op_tok.kind != TOK_IDENT {
            set_error(ctx, op_tok, "expected operation name after '|'");
            return false;
        }
        let op = tok_text(src, op_tok);
        ctx.pos += 1;
        if peek(ctx).kind != TOK_LPAREN {
            set_error(ctx, peek(ctx), "expected '(' after pipe operation name");
            return false;
        }
        ctx.pos += 1;

        if op == "add" || op == "union" || op == "cut" || op == "diff" || op == "intersect" || op == "join" {
            var rhs_mesh = geometry::MeshData { .. };
            var rhs_mat = solid_model::PartMaterial { .. };
            if !eval_tool_shape(src, ctx, sc, rhs_mesh, rhs_mat) { return false; }
            var at_pts: float3[>..] = [];
            var has_at = false;
            while !ctx.has_err && peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ {
                    let kt = peek(ctx);
                    let kn = tok_text(src, kt);
                    ctx.pos += 2;
                    if kn == "at" {
                        if !parse_vec3_list(src, ctx, at_pts) { return false; }
                        has_at = true;
                    } else {
                        set_error(ctx, kt, "unknown keyword argument on boolean op");
                        return false;
                    }
                } else {
                    set_error(ctx, peek(ctx), "expected keyword argument (e.g. at=...)");
                    return false;
                }
            }
            if peek(ctx).kind != TOK_RPAREN {
                set_error(ctx, peek(ctx), "expected ')' after boolean operation");
                return false;
            }
            ctx.pos += 1;

            if !has_at { at_pts.push(float3 { 0.0, 0.0, 0.0 }); }

            // Fast batch CSG for pairwise-disjoint multi-point patterns (e.g. bolt hole arrays):
            // builds target BSP once instead of N sequential rebuilds while keeping overlapping cuts exact.
            var all_disjoint = at_pts.len > 1 && (op == "cut" || op == "diff" || op == "add" || op == "union");
            if all_disjoint {
                geometry::compute_bounds(rhs_mesh);
                let rmin = rhs_mesh.aabb_min;
                let rmax = rhs_mesh.aabb_max;
                for i in at_pts.len {
                    if !all_disjoint { break; }
                    let amin = rmin + at_pts[i];
                    let amax = rmax + at_pts[i];
                    var j = i + 1;
                    while j < at_pts.len {
                        let bmin = rmin + at_pts[j];
                        let bmax = rmax + at_pts[j];
                        if solid_model::aabb_gap(amin, amax, bmin, bmax) <= 0.002 {
                            all_disjoint = false;
                            break;
                        }
                        j += 1;
                    }
                }
            }

            if all_disjoint {
                var batch_tool = geometry::MeshData { .. };
                for pt in at_pts {
                    geometry::append_transformed(batch_tool, rhs_mesh, pt);
                }
                geometry::compute_bounds(batch_tool);
                var combined = geometry::MeshData { .. };
                if op == "add" || op == "union" {
                    solid_model::csg_union(out_mesh, batch_tool, combined);
                    solid_model::copy_mesh(out_mesh, combined);
                } else {
                    let hit = solid_model::csg_cut(out_mesh, batch_tool, combined);
                    if !hit {
                        add_warning(res, "cut() tool missed target bounding box (no geometry removed)");
                    }
                    solid_model::copy_mesh(out_mesh, combined);
                }
            } else {
                for pt in at_pts {
                    var tool = geometry::MeshData { .. };
                    solid_model::copy_mesh(tool, rhs_mesh);
                    if has_at {
                        solid_model::transform_mesh(tool, pt, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
                    }
                    var combined = geometry::MeshData { .. };
                    if op == "add" || op == "union" {
                        solid_model::csg_union(out_mesh, tool, combined);
                        solid_model::copy_mesh(out_mesh, combined);
                    } else if op == "cut" || op == "diff" {
                        let hit = solid_model::csg_cut(out_mesh, tool, combined);
                        if !hit {
                            add_warning(res, "cut() tool missed target bounding box (no geometry removed)");
                        }
                        solid_model::copy_mesh(out_mesh, combined);
                    } else if op == "intersect" {
                        solid_model::csg_intersect(out_mesh, tool, combined);
                        solid_model::copy_mesh(out_mesh, combined);
                    } else {
                        solid_model::join_meshes(out_mesh, tool, combined);
                        solid_model::copy_mesh(out_mesh, combined);
                    }
                }
            }
        } else if op == "move" || op == "translate" {
            var v = float3 { 0.0, 0.0, 0.0 };
            if peek(ctx).kind == TOK_LPAREN {
                let tv, ok = parse_vec3(src, ctx);
                if !ok { return false; }
                v = tv;
            } else {
                let x, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
                var y: f32 = 0.0; var z: f32 = 0.0;
                if peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    let yv, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                    y = yv;
                }
                if peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    let zv, ok3 = parse_expr_num(src, ctx, 0); if !ok3 { return false; }
                    z = zv;
                }
                v = float3 { x, y, z };
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after move()"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, v, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
        } else if op == "rot" || op == "rotate" {
            let rx, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var ry: f32 = 0.0; var rz: f32 = 0.0;
            var orig = float3 { 0.0, 0.0, 0.0 };
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                let ryv, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                ry = ryv;
            }
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                let rzv, ok3 = parse_expr_num(src, ctx, 0); if !ok3 { return false; }
                rz = rzv;
            }
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && tok_text(src, peek(ctx)) == "origin" && peek(ctx, 1).kind == TOK_EQ {
                    ctx.pos += 2;
                    let ov, ok4 = parse_vec3(src, ctx); if !ok4 { return false; }
                    orig = ov;
                }
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after rot()"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, float3 { 0.0, 0.0, 0.0 }, float3 { rx, ry, rz }, float3 { 1.0, 1.0, 1.0 }, orig);
        } else if op == "scale" {
            let sx, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var sy = sx; var sz = sx;
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                let syv, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                sy = syv;
                if peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    let szv, ok3 = parse_expr_num(src, ctx, 0); if !ok3 { return false; }
                    sz = szv;
                }
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after scale()"); return false; }
            ctx.pos += 1;
            solid_model::transform_mesh(out_mesh, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { sx, sy, sz });
        } else if op == "mirror" {
            let at = peek(ctx);
            var ax: i32 = 0;
            if at.kind == TOK_STR || at.kind == TOK_IDENT {
                let s = tok_text(src, at);
                if s == "y" || s == "Y" { ax = 1; }
                else if s == "z" || s == "Z" { ax = 2; }
                ctx.pos += 1;
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after mirror()"); return false; }
            ctx.pos += 1;
            solid_model::mirror_mesh(out_mesh, ax);
        } else if op == "align_y0" {
            let yv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after align_y0()"); return false; }
            ctx.pos += 1;
            solid_model::align_y0(out_mesh, yv);
        } else if op == "align_z0" {
            let zv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after align_z0()"); return false; }
            ctx.pos += 1;
            solid_model::align_z0(out_mesh, zv);
        } else if op == "bevel" {
            var rad: f32 = 0.05;
            var segs: i64 = 2;
            // Optional leading selector (`all`, `vertical`, `top_rim`, ...)
            if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_COMMA {
                ctx.pos += 2;
            }
            if peek(ctx).kind != TOK_RPAREN {
                let rv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                rad = rv;
            }
            while peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && tok_text(src, peek(ctx)) == "segs" && peek(ctx, 1).kind == TOK_EQ {
                    ctx.pos += 2;
                    let sv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                    segs = round(sv) as i64;
                } else {
                    let sv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                    segs = round(sv) as i64;
                }
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after bevel()"); return false; }
            ctx.pos += 1;
            solid_model::bevel_mesh(out_mesh, rad, segs);
        } else if op == "inset" {
            var sel: i32 = solid_model::SEL_TOP;
            if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_COMMA {
                sel = selector_from_name(tok_text(src, peek(ctx)));
                ctx.pos += 2;
            }
            let width, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var depth: f32 = 0.0;
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && tok_text(src, peek(ctx)) == "depth" && peek(ctx, 1).kind == TOK_EQ {
                    ctx.pos += 2;
                }
                let dv, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                depth = dv;
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after inset()"); return false; }
            ctx.pos += 1;
            solid_model::inset_faces(out_mesh, sel, width, depth);
        } else if op == "shell" {
            let th, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var open_top = true;
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ { ctx.pos += 2; }
                let ov, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                open_top = ov > 0.5;
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after shell()"); return false; }
            ctx.pos += 1;
            solid_model::shell_mesh(out_mesh, th, open_top);
        } else if op == "subsurf" || op == "subd" {
            let lv, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after subsurf()"); return false; }
            ctx.pos += 1;
            subd::subdivide_loop(out_mesh, clamp(round(lv) as i64, 1, 2) as i32, 60.0);
        } else if op == "smooth" {
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after smooth()"); return false; }
            ctx.pos += 1;
            solid_model::smooth_normals(out_mesh);
        } else if op == "flat" {
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after flat()"); return false; }
            ctx.pos += 1;
            solid_model::flat_normals(out_mesh);
        } else if op == "taper" {
            let f, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after taper()"); return false; }
            ctx.pos += 1;
            solid_model::deform_taper(out_mesh, f);
        } else if op == "twist" {
            let d, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after twist()"); return false; }
            ctx.pos += 1;
            solid_model::deform_twist(out_mesh, d);
        } else if op == "bend" {
            let d, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after bend()"); return false; }
            ctx.pos += 1;
            solid_model::deform_bend(out_mesh, d);
        } else if op == "array" {
            let cn, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            if peek(ctx).kind != TOK_COMMA { set_error(ctx, peek(ctx), "expected ',' in array()"); return false; }
            ctx.pos += 1;
            var step = float3 { 1.0, 0.0, 0.0 };
            if peek(ctx).kind == TOK_LPAREN {
                let sv, ok2 = parse_vec3(src, ctx); if !ok2 { return false; }
                step = sv;
            } else {
                let dx, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                var dy: f32 = 0.0; var dz: f32 = 0.0;
                if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } dy = v; }
                if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; } dz = v; }
                step = float3 { dx, dy, dz };
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after array()"); return false; }
            ctx.pos += 1;
            solid_model::array_mesh(out_mesh, round(cn) as i64, step);
        } else if op == "radial" {
            let cn, ok1 = parse_expr_num(src, ctx, 0); if !ok1 { return false; }
            var rad: f32 = 0.0;
            if peek(ctx).kind == TOK_COMMA {
                ctx.pos += 1;
                if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ { ctx.pos += 2; }
                let rv, ok2 = parse_expr_num(src, ctx, 0); if !ok2 { return false; }
                rad = rv;
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after radial()"); return false; }
            ctx.pos += 1;
            solid_model::radial_mesh(out_mesh, round(cn) as i64, rad);
        } else if op == "mat" {
            while !ctx.has_err && peek(ctx).kind != TOK_RPAREN && peek(ctx).kind != TOK_EOF {
                if peek(ctx).kind == TOK_STR {
                    let s = tok_text(src, peek(ctx));
                    let n = min(s.len, 32);
                    for i in n { out_mat.name[i] = s[i]; }
                    out_mat.name_len = n;
                    // Friendly material presets matching Bob names
                    if s == "steel" || s == "metal" || s == "chrome" {
                        out_mat.color = float3 { 0.72, 0.75, 0.78 };
                        out_mat.metallic = 0.95; out_mat.roughness = 0.28;
                    } else if s == "gold" || s == "brass" {
                        out_mat.color = float3 { 0.92, 0.72, 0.24 };
                        out_mat.metallic = 0.95; out_mat.roughness = 0.22;
                    } else if s == "ceramic" || s == "porcelain" {
                        out_mat.color = float3 { 0.94, 0.93, 0.90 };
                        out_mat.metallic = 0.0; out_mat.roughness = 0.18; out_mat.clearcoat = 0.8;
                    } else if s == "wood" || s == "oak" || s == "walnut" {
                        out_mat.color = float3 { 0.45, 0.28, 0.16 };
                        out_mat.metallic = 0.0; out_mat.roughness = 0.65;
                    } else if s == "stone" || s == "concrete" {
                        out_mat.color = float3 { 0.58, 0.56, 0.52 };
                        out_mat.metallic = 0.0; out_mat.roughness = 0.88;
                    }
                    ctx.pos += 1;
                } else if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ {
                    let kt = peek(ctx);
                    let kn = tok_text(src, kt);
                    ctx.pos += 2;
                    if kn == "color" || kn == "colour" {
                        if peek(ctx).kind == TOK_STR {
                            let c, ok = parse_hex_color(tok_text(src, peek(ctx)));
                            if !ok { set_error(ctx, peek(ctx), "invalid hex color (expected #rrggbb)"); return false; }
                            out_mat.color = c;
                            ctx.pos += 1;
                        } else {
                            let c, ok = parse_vec3(src, ctx); if !ok { return false; }
                            out_mat.color = c;
                        }
                    } else if kn == "metallic" || kn == "metal" {
                        let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                        out_mat.metallic = clamp(v, 0.0, 1.0);
                    } else if kn == "roughness" || kn == "rough" {
                        let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                        out_mat.roughness = clamp(v, 0.02, 1.0);
                    } else if kn == "clearcoat" {
                        let v, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                        out_mat.clearcoat = clamp(v, 0.0, 1.0);
                    } else if kn == "emission" || kn == "emissive" {
                        if peek(ctx).kind == TOK_LPAREN {
                            let ev, ok = parse_vec3(src, ctx); if !ok { return false; }
                            out_mat.emissive = ev;
                        } else {
                            let ev, ok = parse_expr_num(src, ctx, 0); if !ok { return false; }
                            out_mat.emissive = out_mat.color * float3 { ev, ev, ev };
                        }
                    } else {
                        set_error(ctx, kt, "unknown material parameter");
                        return false;
                    }
                } else {
                    set_error(ctx, peek(ctx), "invalid argument in mat()");
                    return false;
                }
                if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
                else { break; }
            }
            if peek(ctx).kind != TOK_RPAREN { set_error(ctx, peek(ctx), "expected ')' after mat()"); return false; }
            ctx.pos += 1;
        } else {
            set_error(ctx, op_tok, "unknown pipe operation");
            return false;
        }
    }
    return !ctx.has_err;
}

// ============================================================================
// 5. Top-Level Script & Variant Evaluator (Strict Per-Run Isolation)
// ============================================================================

fn apply_variant_overrides(variant_src: const u8[:], ctx: EvalCtx&) -> bool {
    if variant_src.len == 0 { return true; }
    var vtoks: Token[>..] = [];
    var el: i64 = 0; var ec: i64 = 0;
    var emsg: u8[>..] = [];
    if !tokenize(variant_src, vtoks, el, ec, emsg) {
        set_error(ctx, Token { line: el, col: ec, .. }, emsg);
        return false;
    }
    var vctx = EvalCtx { tokens: copy(vtoks), .. };
    skip_newlines(vctx);
    while !vctx.has_err && peek(vctx).kind != TOK_EOF {
        let nt = peek(vctx);
        if nt.kind != TOK_IDENT || peek(vctx, 1).kind != TOK_EQ {
            set_error(ctx, nt, "variant override must be 'name=value' pairs separated by ';'");
            return false;
        }
        let name = tok_text(variant_src, nt);
        vctx.pos += 2;
        if peek(vctx).kind == TOK_STR {
            let sv = tok_text(variant_src, peek(vctx));
            var ve = VarEntry { kind: VAL_STR, .. };
            let n = min(sv.len, 64);
            for i in n { ve.str_buf[i] = sv[i]; }
            ve.str_len = n;
            let _ = set_var(ctx, name, ve, true);
            vctx.pos += 1;
        } else if peek(vctx).kind == TOK_LPAREN {
            let vv, ok = parse_vec3(variant_src, vctx);
            if !ok { set_error(ctx, nt, "invalid vector in variant override"); return false; }
            let _ = set_var(ctx, name, VarEntry { kind: VAL_VEC3, vec: vv, .. }, true);
        } else {
            let nv, ok = parse_expr_num(variant_src, vctx, 0);
            if !ok { set_error(ctx, nt, "invalid number in variant override"); return false; }
            let _ = set_var(ctx, name, VarEntry { kind: VAL_NUM, num: nv, .. }, true);
        }
        skip_newlines(vctx);
    }
    return !ctx.has_err;
}

// Reset all per-run state and evaluate a `.pipe` modeling script + optional variant overrides.
// Strictly isolated per invocation: no parts, variables, or warnings leak across runs.
fn eval_script(src: const u8[:], variant_src: const u8[:],
               sc: solid_model::PartScene&, res: EvalResult&) -> bool {
    solid_model::scene_clear(sc);
    res.ok = false;
    res.err_line = 0;
    res.err_col = 0;
    res.err_len = 0;
    res.steps_used = 0;
    res.unit_scale = 1.0;
    res.camera = CameraDirective { .. };
    res.warnings.clear();

    if src.len == 0 || src.len > MAX_SCRIPT_BYTES {
        let m = "pipe script empty or exceeds 128 KiB limit";
        for i in m.len { res.err_msg[i] = m[i]; }
        res.err_len = m.len;
        return false;
    }

    var toks: Token[>..] = [];
    var el: i64 = 0; var ec: i64 = 0;
    var emsg: u8[>..] = [];
    if !tokenize(src, toks, el, ec, emsg) {
        res.err_line = el; res.err_col = ec;
        let n = min(emsg.len, 160);
        for i in n { res.err_msg[i] = emsg[i]; }
        res.err_len = n;
        return false;
    }

    var ctx = EvalCtx { tokens: copy(toks), .. };
    if !apply_variant_overrides(variant_src, ctx) {
        res.err_line = ctx.err_line; res.err_col = ctx.err_col;
        for i in ctx.err_len { res.err_msg[i] = ctx.err_msg[i]; }
        res.err_len = ctx.err_len;
        return false;
    }

    skip_newlines(ctx);
    while !ctx.has_err && peek(ctx).kind != TOK_EOF {
        let t0 = peek(ctx);
        if !consume_step(ctx, t0) { break; }

        // Assignment: `ident = <rhs>`
        if t0.kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ {
            let lhs = tok_text(src, t0);
            ctx.pos += 2;
            let rhs0 = peek(ctx);
            let rhs_is_shape = (rhs0.kind == TOK_IDENT && is_primitive_name(tok_text(src, rhs0)))
                || (rhs0.kind == TOK_IDENT && find_var(ctx, tok_text(src, rhs0)) >= 0
                    && ctx.vars[find_var(ctx, tok_text(src, rhs0))].kind == VAL_PART);
            if rhs_is_shape {
                if sc.parts.len >= MAX_PARTS {
                    set_error(ctx, t0, "exceeded MAX_PARTS (64) limit");
                    break;
                }
                var mesh = geometry::MeshData { .. };
                var mat = solid_model::PartMaterial { .. };
                if !eval_pipe_chain(src, ctx, sc, res, mesh, mat) { break; }
                let hidden = lhs.len > 0 && lhs[0] == '_';
                let pid = solid_model::scene_add_part(sc, lhs, mesh, mat, hidden);
                let _ = set_var(ctx, lhs, VarEntry { kind: VAL_PART, part_idx: pid, .. }, false);
            } else if rhs0.kind == TOK_STR {
                let sv = tok_text(src, rhs0);
                var ve = VarEntry { kind: VAL_STR, .. };
                let n = min(sv.len, 64);
                for i in n { ve.str_buf[i] = sv[i]; }
                ve.str_len = n;
                let _ = set_var(ctx, lhs, ve, false);
                ctx.pos += 1;
            } else if rhs0.kind == TOK_LPAREN {
                // Disambiguate `(x, y, z)` tuple vs `(1 + 2)` scalar expression by scanning for comma
                var is_tuple = false;
                var scan = ctx.pos + 1;
                var d: i64 = 1;
                while scan < ctx.tokens.len && d > 0 {
                    let tk = ctx.tokens[scan].kind;
                    if tk == TOK_LPAREN { d += 1; }
                    else if tk == TOK_RPAREN { d -= 1; }
                    else if tk == TOK_COMMA && d == 1 { is_tuple = true; break; }
                    scan += 1;
                }
                if is_tuple {
                    let vv, ok = parse_vec3(src, ctx);
                    if !ok { break; }
                    let _ = set_var(ctx, lhs, VarEntry { kind: VAL_VEC3, vec: vv, .. }, false);
                } else {
                    let nv, ok = parse_expr_num(src, ctx, 0);
                    if !ok { break; }
                    let _ = set_var(ctx, lhs, VarEntry { kind: VAL_NUM, num: nv, .. }, false);
                }
            } else {
                let nv, ok = parse_expr_num(src, ctx, 0);
                if !ok { break; }
                let _ = set_var(ctx, lhs, VarEntry { kind: VAL_NUM, num: nv, .. }, false);
            }
            skip_newlines(ctx);
            continue;
        }

        // Scene directives: inst(...), group(...), camera(...), units(...), light(...), world(...), render(...)
        if t0.kind == TOK_IDENT && peek(ctx, 1).kind == TOK_LPAREN {
            let dname = tok_text(src, t0);
            if dname == "inst" {
                ctx.pos += 2;
                let src_tok = peek(ctx);
                if src_tok.kind != TOK_IDENT { set_error(ctx, src_tok, "inst() expects a part variable name"); break; }
                let sname = tok_text(src, src_tok);
                let vi = find_var(ctx, sname);
                if vi < 0 || ctx.vars[vi].kind != VAL_PART {
                    set_error(ctx, src_tok, "inst() references unknown part");
                    break;
                }
                let src_pi = ctx.vars[vi].part_idx;
                ctx.pos += 1;
                var at_pts: float3[>..] = [];
                var rot_pts: float3[>..] = [];
                while !ctx.has_err && peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ {
                        let kn = tok_text(src, peek(ctx));
                        ctx.pos += 2;
                        if kn == "at" { if !parse_vec3_list(src, ctx, at_pts) { break; } }
                        else if kn == "rot" { if !parse_vec3_list(src, ctx, rot_pts) { break; } }
                        else { set_error(ctx, peek(ctx), "unknown keyword in inst()"); break; }
                    }
                }
                if !ctx.has_err && peek(ctx).kind == TOK_RPAREN { ctx.pos += 1; }
                else { set_error(ctx, peek(ctx), "expected ')' after inst()"); break; }
                if at_pts.len == 0 { at_pts.push(float3 { 0.0, 0.0, 0.0 }); }
                var base_mesh = geometry::MeshData { .. };
                let _ = solid_model::scene_extract_mesh(sc, src_pi, base_mesh);
                let base_mat = sc.parts[src_pi].mat;
                // Strip leading '_' from instance names
                let clean_start: i64 = if sname.len > 1 && sname[0] == '_' { 1 } else { 0 };
                let base_nm = sname[clean_start..];
                for ii in at_pts.len {
                    if sc.parts.len >= MAX_PARTS { set_error(ctx, t0, "exceeded MAX_PARTS (64)"); break; }
                    var cm = geometry::MeshData { .. };
                    solid_model::copy_mesh(cm, base_mesh);
                    let rv = if ii < rot_pts.len { rot_pts[ii] } else { float3 { 0.0, 0.0, 0.0 } };
                    solid_model::transform_mesh(cm, at_pts[ii], rv, float3 { 1.0, 1.0, 1.0 });
                    var iname: u8[>..] = [];
                    if at_pts.len == 1 { iname.append(base_nm); }
                    else { format(iname, base_nm, "_", ii); }
                    let _ = solid_model::scene_add_part(sc, iname, cm, base_mat, false);
                }
                skip_newlines(ctx);
                continue;
            } else if dname == "group" {
                ctx.pos += 2;
                var gname: u8[>..] = [];
                if peek(ctx).kind == TOK_STR {
                    gname.append(tok_text(src, peek(ctx)));
                    ctx.pos += 1;
                }
                if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
                if peek(ctx).kind == TOK_LBRACK {
                    ctx.pos += 1;
                    while !ctx.has_err && peek(ctx).kind != TOK_RBRACK && peek(ctx).kind != TOK_EOF {
                        if peek(ctx).kind == TOK_STR {
                            let pn = tok_text(src, peek(ctx));
                            for pi in sc.parts.len {
                                let pnm = sc.parts[pi].name[..sc.parts[pi].name_len];
                                if pnm == pn || (pnm.len > pn.len && pnm[..pn.len] == pn && pnm[pn.len] == '_') {
                                    let gl = min(gname.len, 64);
                                    for gi in gl { sc.parts[pi].group[gi] = gname[gi]; }
                                    sc.parts[pi].group_len = gl;
                                }
                            }
                            ctx.pos += 1;
                        }
                        if peek(ctx).kind == TOK_COMMA { ctx.pos += 1; }
                        else { break; }
                    }
                    if peek(ctx).kind == TOK_RBRACK { ctx.pos += 1; }
                }
                if peek(ctx).kind == TOK_RPAREN { ctx.pos += 1; }
                skip_newlines(ctx);
                continue;
            } else if dname == "camera" {
                ctx.pos += 2;
                let cp, ok1 = parse_vec3(src, ctx); if !ok1 { break; }
                var ct = float3 { 0.0, 0.0, 0.0 };
                var cfov: f32 = 40.0;
                if peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    let tv, ok2 = parse_vec3(src, ctx); if !ok2 { break; }
                    ct = tv;
                }
                if peek(ctx).kind == TOK_COMMA {
                    ctx.pos += 1;
                    if peek(ctx).kind == TOK_IDENT && peek(ctx, 1).kind == TOK_EQ { ctx.pos += 2; }
                    let fv, ok3 = parse_expr_num(src, ctx, 0); if !ok3 { break; }
                    cfov = clamp(fv, 15.0, 110.0);
                }
                if peek(ctx).kind == TOK_RPAREN { ctx.pos += 1; }
                res.camera = CameraDirective { present: true, pos: cp, target: ct, fov: cfov };
                skip_newlines(ctx);
                continue;
            } else if dname == "units" {
                ctx.pos += 2;
                if peek(ctx).kind == TOK_STR {
                    let u = tok_text(src, peek(ctx));
                    if u == "mm" { res.unit_scale = 0.001; }
                    else if u == "cm" { res.unit_scale = 0.01; }
                    else { res.unit_scale = 1.0; }
                    ctx.pos += 1;
                }
                if peek(ctx).kind == TOK_RPAREN { ctx.pos += 1; }
                skip_newlines(ctx);
                continue;
            } else if dname == "light" || dname == "world" || dname == "render" || dname == "flat" || dname == "photo" {
                // Accept render/scene directives gracefully by consuming balanced parens
                ctx.pos += 2;
                var d: i64 = 1;
                while ctx.pos < ctx.tokens.len && d > 0 {
                    let tk = peek(ctx).kind;
                    if tk == TOK_LPAREN { d += 1; }
                    else if tk == TOK_RPAREN { d -= 1; }
                    ctx.pos += 1;
                }
                skip_newlines(ctx);
                continue;
            }
        }

        // Anonymous shape expression (convenient for 1-line inline `.kxworld` mesh scripts)
        if sc.parts.len >= MAX_PARTS {
            set_error(ctx, t0, "exceeded MAX_PARTS (64) limit");
            break;
        }
        var mesh = geometry::MeshData { .. };
        var mat = solid_model::PartMaterial { .. };
        if !eval_pipe_chain(src, ctx, sc, res, mesh, mat) { break; }
        let _ = solid_model::scene_add_part(sc, "part", mesh, mat, false);
        skip_newlines(ctx);
    }

    res.steps_used = ctx.steps;
    if ctx.has_err {
        res.ok = false;
        res.err_line = ctx.err_line;
        res.err_col = ctx.err_col;
        for i in ctx.err_len { res.err_msg[i] = ctx.err_msg[i]; }
        res.err_len = ctx.err_len;
        return false;
    }

    // Check near-touching gaps between visible parts (Bob's signature agent feedback!)
    var gaps: solid_model::GapWarning[>..] = [];
    solid_model::check_part_gaps(sc.parts[..], 0.02, gaps);
    for g in gaps {
        let na = sc.parts[g.part_a].name[..sc.parts[g.part_a].name_len];
        let nb = sc.parts[g.part_b].name[..sc.parts[g.part_b].name_len];
        var wm: u8[>..] = [];
        format(wm, "parts \"", na, "\" and \"", nb, "\" almost touch (gap ");
        solid_model::fmt_f4(wm, g.gap);
        wm.append("); join them with add() or move one");
        add_warning(res, wm);
    }
    for p in sc.parts {
        if !p.hidden && !p.topo.watertight {
            var wm: u8[>..] = [];
            format(wm, "part \"", p.name[..p.name_len], "\" is not watertight (boundary=",
                   p.topo.boundary_edges, ", non_manifold=", p.topo.non_manifold_edges, ")");
            add_warning(res, wm);
        }
    }

    res.ok = true;
    return true;
}

// Extract the final non-hidden part (or union of all visible parts if merge_all == true) into MeshData.
fn extract_result_mesh(sc: const solid_model::PartScene&, out: geometry::MeshData&, merge_all: bool = false) -> bool {
    geometry::clear(out);
    if merge_all {
        var added: i64 = 0;
        for i in sc.parts.len {
            if sc.parts[i].hidden || sc.parts[i].i_count < 3 { continue; }
            var pm = geometry::MeshData { .. };
            if solid_model::scene_extract_mesh(sc, i, pm) {
                let c = sc.parts[i].mat.color;
                let tint: u8[4] = [
                    clamp(round(c.x * 255.0) as i64, 0, 255) as u8,
                    clamp(round(c.y * 255.0) as i64, 0, 255) as u8,
                    clamp(round(c.z * 255.0) as i64, 0, 255) as u8,
                    255,
                ];
                geometry::append_transformed(out, pm, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 }, tint);
                added += 1;
            }
        }
        if added > 0 { geometry::compute_tangents(out); return true; }
        return false;
    }
    var last: i64 = -1;
    for i in sc.parts.len {
        if !sc.parts[i].hidden && sc.parts[i].i_count >= 3 { last = i; }
    }
    if last < 0 { return false; }
    return solid_model::scene_extract_mesh(sc, last, out);
}

// ============================================================================
// 6. Agent Feedback Reporters (JSON, Bob-Style Compact Text & Pipe Spec)
// ============================================================================

fn format_eval_json(sc: const solid_model::PartScene&, res: const EvalResult&, out: u8[>..]&) {
    out.clear();
    if !res.ok {
        format(out, "{\"ok\":false,\"error\":{\"line\":", res.err_line,
               ",\"col\":", res.err_col, ",\"message\":");
        solid_model::append_json_str(out, res.err_msg[..res.err_len]);
        out.append("}}");
        return;
    }
    format(out, "{\"ok\":true,\"steps\":", res.steps_used, ",\"parts\":[");
    var emitted: i64 = 0;
    for p in sc.parts {
        if p.hidden { continue; }
        if emitted > 0 { out.push(','); }
        emitted += 1;
        out.append("{\"name\":");
        solid_model::append_json_str(out, p.name[..p.name_len]);
        if p.group_len > 0 {
            out.append(",\"group\":");
            solid_model::append_json_str(out, p.group[..p.group_len]);
        }
        format(out, ",\"tris\":", p.topo.tris, ",\"verts\":", p.topo.welded_verts,
               ",\"watertight\":", if p.topo.watertight { "true" } else { "false" },
               ",\"boundary_edges\":", p.topo.boundary_edges,
               ",\"non_manifold_edges\":", p.topo.non_manifold_edges,
               ",\"shells\":", p.topo.shells, ",\"genus\":", p.topo.genus, ",\"volume\":");
        solid_model::fmt_f4(out, p.topo.volume);
        out.append(",\"area\":");
        solid_model::fmt_f4(out, p.topo.surface_area);
        out.append(",\"bbox_min\":[");
        solid_model::fmt_f4(out, p.topo.aabb_min.x); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_min.y); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_min.z);
        out.append("],\"bbox_max\":[");
        solid_model::fmt_f4(out, p.topo.aabb_max.x); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_max.y); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_max.z);
        out.push(']');
        if p.topo.has_leak {
            out.append(",\"open_at\":[");
            solid_model::fmt_f4(out, p.topo.leak_pos.x); out.push(',');
            solid_model::fmt_f4(out, p.topo.leak_pos.y); out.push(',');
            solid_model::fmt_f4(out, p.topo.leak_pos.z);
            out.push(']');
        }
        out.push('}');
    }
    out.append("],\"warnings\":[");
    for i in res.warnings.len {
        if i > 0 { out.push(','); }
        solid_model::append_json_str(out, res.warnings[i].msg[..res.warnings[i].msg_len]);
    }
    out.append("]}");
}

fn format_eval_text(sc: const solid_model::PartScene&, res: const EvalResult&, out: u8[>..]&) {
    out.clear();
    if !res.ok {
        format(out, "error at line ", res.err_line, " col ", res.err_col, ": ",
               res.err_msg[..res.err_len], "\n");
        return;
    }
    for w in res.warnings {
        format(out, "warning: ", w.msg[..w.msg_len], "\n");
    }
    for p in sc.parts {
        if p.hidden { continue; }
        format(out, "- ", p.name[..p.name_len], ": F=", p.topo.tris,
               " WT=", if p.topo.watertight { "ok" } else { "NO" },
               " shells=", p.topo.shells, " g=", p.topo.genus, " vol=");
        solid_model::fmt_f4(out, p.topo.volume);
        out.append(" bbox=[");
        solid_model::fmt_f4(out, p.topo.aabb_min.x); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_min.y); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_min.z); out.append("]..[");
        solid_model::fmt_f4(out, p.topo.aabb_max.x); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_max.y); out.push(',');
        solid_model::fmt_f4(out, p.topo.aabb_max.z); out.push(']');
        if p.topo.has_leak {
            out.append(" open_at=[");
            solid_model::fmt_f4(out, p.topo.leak_pos.x); out.push(',');
            solid_model::fmt_f4(out, p.topo.leak_pos.y); out.push(',');
            solid_model::fmt_f4(out, p.topo.leak_pos.z); out.push(']');
        }
        out.push('\n');
    }
}

fn format_topology_json(name: const u8[:], t: const solid_model::TopologyReport&, out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":true,\"name\":");
    solid_model::append_json_str(out, name);
    format(out, ",\"tris\":", t.tris, ",\"verts\":", t.welded_verts,
           ",\"watertight\":", if t.watertight { "true" } else { "false" },
           ",\"boundary_edges\":", t.boundary_edges,
           ",\"non_manifold_edges\":", t.non_manifold_edges,
           ",\"shells\":", t.shells, ",\"genus\":", t.genus, ",\"volume\":");
    solid_model::fmt_f4(out, t.volume);
    out.append(",\"area\":");
    solid_model::fmt_f4(out, t.surface_area);
    out.append(",\"bbox_min\":[");
    solid_model::fmt_f4(out, t.aabb_min.x); out.push(',');
    solid_model::fmt_f4(out, t.aabb_min.y); out.push(',');
    solid_model::fmt_f4(out, t.aabb_min.z);
    out.append("],\"bbox_max\":[");
    solid_model::fmt_f4(out, t.aabb_max.x); out.push(',');
    solid_model::fmt_f4(out, t.aabb_max.y); out.push(',');
    solid_model::fmt_f4(out, t.aabb_max.z);
    out.append("]}");
}

// Concise ~800-token reference spec for AI agents (`kx_world --pipe-spec` / MCP `pipe_spec`).
fn pipe_spec_text(out: u8[>..]&) {
    out.clear();
    out.append("# KX Native Pipe Solid Modeler Spec (Bob/Sculta-Compatible, Y-up)\n\n");
    out.append("## Syntax\n");
    out.append("  var = expr          # scalar, (x,y,z) tuple, or solid part\n");
    out.append("  _helper = ...       # leading '_' marks helper part hidden from export/render\n");
    out.append("  part = prim | op1 | op2   # pipe chains may span lines starting with '|'\n\n");
    out.append("## Primitives (all watertight, centered at origin; kwargs: at=(x,y,z)|[...], y0=, z0=, segs=)\n");
    out.append("  box(sx, sy, sz) | box(s)     # optional bevel=r, segs=2\n");
    out.append("  cyl(r, h, segs=24) | cyl(r_bot, r_top, h, segs=24)\n");
    out.append("  cone(r, h, segs=24) | cone(r_bot, r_top, h, segs=24)\n");
    out.append("  sphere(r, subdiv=2) | icosphere(r, subdiv=2)\n");
    out.append("  torus(major_r, minor_r, segs=24, rings=12)\n");
    out.append("  revolve([(r,y), ...] | spline([...], steps), segs=24)\n");
    out.append("  extrude([(x,z), ...] | spline([...], steps), h)\n");
    out.append("  tube([(x,y,z), ...] | spline([...], steps), r|[r0,r1,...], segs=14)\n");
    out.append("  capsule(r, h, segs=24)   gear(teeth, module, h)\n\n");
    out.append("## Pipe Operations\n");
    out.append("  Booleans: add(s, at=...)  cut(s, at=...)  intersect(s, at=...)  join(s, at=...)\n");
    out.append("  Transforms: move(dx,dy,dz)  rot(rx,ry,rz, origin=(...))  scale(sx,sy,sz)  mirror(\"x\"|\"y\"|\"z\")  align_y0(y)  align_z0(z)\n");
    out.append("  Shaping: bevel(all, r, segs=2)  inset(top|bottom|sides|all, w, depth=d)  shell(t)  subsurf(1..2)  smooth()  flat()\n");
    out.append("  Deforms & Copies: taper(f)  twist(deg)  bend(deg)  array(n, (dx,dy,dz))  radial(n, r)\n");
    out.append("  Material: mat(\"steel\"|\"gold\"|\"ceramic\"|\"wood\"|\"stone\", color=(r,g,b)|\"#rrggbb\", metallic=0..1, roughness=0.02..1, clearcoat=0..1, emission=v)\n\n");
    out.append("## Scene & CLI\n");
    out.append("  inst(_part, at=[...], rot=[...])   group(\"name\", [\"p1\", ...])   camera((px,py,pz), (tx,ty,tz), fov=40)   units(\"m\"|\"mm\")\n");
    out.append("  kx_world --eval-pipe model.pipe [--json] [--variant \"w=2.0\"] [--scene] [--strict-stl] [--out model.glb|.stl|.obj] [--render out.png]\n");
}
