// Pure-K, KRun-safe Engine-Level AI Native Agent Protocol (MCP JSON-RPC 2.0 + Transactional Dry-Run).
// Game-agnostic tool registry & transaction state machine reusable by any KX game, editor, or headless runner.
namespace agent_protocol;

import std;

let MAX_TOOLS: i64 = 128;

let TX_IDLE:        i32 = 0;
let TX_DRY_RUNNING: i32 = 1;
let TX_COMMITTED:   i32 = 2;
let TX_ROLLED_BACK: i32 = 3;

let TX_OP_BEGIN:    i32 = 0;
let TX_OP_COMMIT:   i32 = 1;
let TX_OP_ROLLBACK: i32 = 2;

// Formally verified transactional state transition (returns next state in [0..3], or -1 if illegal).
// Guarantees commit/rollback can only finalize an active dry-run transaction and never double-commit.
fn next_tx_state(state: i32, op: i32) -> i32
    requires state >= 0 && state <= 3
    requires op >= 0 && op <= 2
    ensures result == -1 || (result >= 0 && result <= 3)
{
    if op == TX_OP_BEGIN {
        if state == TX_IDLE || state == TX_COMMITTED || state == TX_ROLLED_BACK {
            return TX_DRY_RUNNING;
        }
        return -1;
    }
    if op == TX_OP_COMMIT {
        if state == TX_DRY_RUNNING { return TX_COMMITTED; }
        return -1;
    }
    if op == TX_OP_ROLLBACK {
        if state == TX_DRY_RUNNING { return TX_ROLLED_BACK; }
        return -1;
    }
    return -1;
}

struct ToolSpec {
    name:        u8[64]  = [0; 64],
    name_len:    i64     = 0,
    desc:        u8[160] = [0; 160],
    desc_len:    i64     = 0,
    schema:      u8[256] = [0; 256],
    schema_len:  i64     = 0,
    handler_id:  i32     = 0,
    read_only:   bool    = false,
    supports_tx: bool    = true,
}

root struct ToolRegistry {
    tools:      ToolSpec[>..] = [],
    tx_state:   i32           = TX_IDLE,
    tx_branch:  i64           = -1,
    calls_ok:   i64           = 0,
    calls_fail: i64           = 0,
}

fn copy_fixed64(src: const u8[:], dst: u8[64]&) -> i64 {
    let n = if src.len < 64 { src.len } else { 64 };
    for i in n { dst[i] = src[i]; }
    for i in n..64 { dst[i] = 0; }
    return n;
}

fn copy_fixed160(src: const u8[:], dst: u8[160]&) -> i64 {
    let n = if src.len < 160 { src.len } else { 160 };
    for i in n { dst[i] = src[i]; }
    for i in n..160 { dst[i] = 0; }
    return n;
}

fn copy_fixed256(src: const u8[:], dst: u8[256]&) -> i64 {
    let n = if src.len < 256 { src.len } else { 256 };
    for i in n { dst[i] = src[i]; }
    for i in n..256 { dst[i] = 0; }
    return n;
}

fn eq_fixed64(buf: const u8[64]&, len: i64, s: const u8[:]) -> bool {
    if len != s.len { return false; }
    for i in len { if buf[i] != s[i] { return false; } }
    return true;
}

fn find_tool(reg: const ToolRegistry&, name: const u8[:]) -> i64 {
    for i in reg.tools.len {
        if eq_fixed64(reg.tools[i].name, reg.tools[i].name_len, name) { return i; }
    }
    return -1;
}

fn register_tool(reg: ToolRegistry&, name: const u8[:], desc: const u8[:],
                 schema_json: const u8[:], handler_id: i32,
                 read_only: bool = false, supports_tx: bool = true) -> bool {
    if name.len == 0 || reg.tools.len >= MAX_TOOLS || find_tool(reg, name) >= 0 { return false; }
    var spec = ToolSpec { handler_id: handler_id, read_only: read_only, supports_tx: supports_tx, .. };
    spec.name_len = copy_fixed64(name, spec.name);
    spec.desc_len = copy_fixed160(desc, spec.desc);
    spec.schema_len = copy_fixed256(schema_json, spec.schema);
    reg.tools.push(spec);
    return true;
}

fn register_core_engine_tools(reg: ToolRegistry&) {
    let _ = register_tool(reg, "engine.inspect_metrics",
        "Return rolling CPU/GPU frame timings, percentiles, and upload/cull telemetry",
        "{\"type\":\"object\",\"properties\":{}}", 1, true, false);
    let _ = register_tool(reg, "engine.step_sim",
        "Advance deterministic world simulation by N fixed ticks",
        "{\"type\":\"object\",\"properties\":{\"ticks\":{\"type\":\"integer\",\"default\":1}}}", 2, false, true);
    let _ = register_tool(reg, "engine.state_hash",
        "Compute deterministic 64-bit world state hash for replay/lockstep verification",
        "{\"type\":\"object\",\"properties\":{}}", 3, true, false);
    let _ = register_tool(reg, "engine.tx_begin",
        "Fork an incremental snapshot branch for transactional dry-run authoring",
        "{\"type\":\"object\",\"properties\":{}}", 4, false, false);
    let _ = register_tool(reg, "engine.tx_commit",
        "Commit the active dry-run transaction after invariant & budget checks pass",
        "{\"type\":\"object\",\"properties\":{}}", 5, false, false);
    let _ = register_tool(reg, "engine.tx_rollback",
        "Rollback the active dry-run transaction to the forked snapshot state",
        "{\"type\":\"object\",\"properties\":{}}", 6, false, false);
    let _ = register_tool(reg, "engine.eqs_query",
        "Run a generic spatial EQS query and return ranked candidate coordinates",
        "{\"type\":\"object\",\"properties\":{\"center\":{\"type\":\"array\"},\"radius\":{\"type\":\"number\"}}}", 7, true, false);
    let _ = register_tool(reg, "engine.list_types",
        "List all compile-time reflected structs registered in KX ClassDB TypeRegistry",
        "{\"type\":\"object\",\"properties\":{}}", 8, true, false);
    let _ = register_tool(reg, "engine.type_schema",
        "Emit JSON Schema for a reflected engine or game struct by type name",
        "{\"type\":\"object\",\"properties\":{\"type\":{\"type\":\"string\"}},\"required\":[\"type\"]}", 9, true, false);
    let _ = register_tool(reg, "engine.audit_ui",
        "Audit declarative Control UI tree for out-of-bounds, clipped, or overlapping controls",
        "{\"type\":\"object\",\"properties\":{\"width\":{\"type\":\"number\"},\"height\":{\"type\":\"number\"}}}", 10, true, false);
    let _ = register_tool(reg, "engine.compile_surface_shader",
        "Validate and compile a sandboxed Godot-style GLSL surface shader snippet",
        "{\"type\":\"object\",\"properties\":{\"snippet\":{\"type\":\"string\"}},\"required\":[\"snippet\"]}", 11, true, false);
}

fn tx_begin(reg: ToolRegistry&, branch_id: i64) -> bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_BEGIN);
    if next_s < 0 { return false; }
    reg.tx_state = next_s;
    reg.tx_branch = branch_id;
    return true;
}

fn tx_commit(reg: ToolRegistry&) -> bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_COMMIT);
    if next_s < 0 { return false; }
    reg.tx_state = next_s;
    reg.tx_branch = -1;
    return true;
}

fn tx_rollback(reg: ToolRegistry&) -> i64, bool {
    let next_s = next_tx_state(reg.tx_state, TX_OP_ROLLBACK);
    if next_s < 0 { return -1, false; }
    let bid = reg.tx_branch;
    reg.tx_state = next_s;
    reg.tx_branch = -1;
    return bid, true;
}

// Render MCP `tools/list` JSON array directly from registered ToolSpecs.
fn render_tools_list_json(reg: const ToolRegistry&, out: u8[>..]&) {
    out.clear();
    out.push('[');
    for i in reg.tools.len {
        if i > 0 { out.push(','); }
        let t = reg.tools[i];
        out.append("{\"name\":\"");
        out.append(t.name[..t.name_len]);
        out.append("\",\"description\":\"");
        out.append(t.desc[..t.desc_len]);
        out.append("\",\"inputSchema\":");
        if t.schema_len > 0 { out.append(t.schema[..t.schema_len]); }
        else { out.append("{\"type\":\"object\",\"properties\":{}}"); }
        out.push('}');
    }
    out.push(']');
}

fn format_jsonrpc_result(id_raw: const u8[:], result_json: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"jsonrpc\":\"2.0\",\"id\":");
    out.append(if id_raw.len > 0 { id_raw } else { "null" });
    out.append(",\"result\":");
    out.append(result_json);
    out.push('}');
}

fn format_jsonrpc_error(id_raw: const u8[:], code: i64, msg: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"jsonrpc\":\"2.0\",\"id\":");
    out.append(if id_raw.len > 0 { id_raw } else { "null" });
    out.append(",\"error\":{\"code\":");
    format(out, code);
    out.append(",\"message\":\"");
    out.append(msg);
    out.append("\"}}");
}
