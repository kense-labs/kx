// Pure-K, KRun-safe Engine-Level MCP JSON-RPC 2.0 Server (game-agnostic AI Native interface).
// Any KX game, editor, or headless simulator can expose full inspection, deterministic stepping,
// transactional dry-run/commit/rollback, and EQS spatial reasoning over stdio or in-process RPC.
namespace agent_server;

import std;
import vec;
import engine.domain.ecs;
import engine.domain.snapshot;
import engine.domain.profiler;
import engine.domain.world_ir;
import engine.domain.ai_grid;
import engine.domain.ai_eqs;
import engine.domain.agent_protocol;
import engine.domain.type_registry;
import engine.domain.ui_control;
import engine.domain.surface_shader;

fn append_json_escaped(out: u8[>..]&, s: const u8[:]) {
    for c in s {
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c >= 32 { out.push(c); }
    }
}

fn extract_rpc_id(src: const u8[:], r0: i64, r1: i64, out_id: u8[>..]&) -> bool {
    out_id.clear();
    let ik = world_ir::find_prop(src, r0, r1, "id");
    if ik < 0 { return false; }
    var p = ik;
    world_ir::skip_ws(src, p, r1);
    if p >= r1 { return false; }
    if src[p] == '"' {
        out_id.push('"');
        p += 1;
        while p < r1 && src[p] != '"' {
            if src[p] == '\\' && p + 1 < r1 { out_id.push(src[p]); out_id.push(src[p + 1]); p += 2; continue; }
            out_id.push(src[p]);
            p += 1;
        }
        out_id.push('"');
        return true;
    }
    let start = p;
    while p < r1 && src[p] != ',' && src[p] != '}' && src[p] > 32 {
        out_id.push(src[p]);
        p += 1;
    }
    return p > start;
}

fn wrap_tool_text_result(id_raw: const u8[:], payload_json: const u8[:], is_error: bool, out_resp: u8[>..]&) {
    var inner: u8[>..] = [];
    inner.append("{\"content\":[{\"type\":\"text\",\"text\":\"");
    append_json_escaped(inner, payload_json);
    inner.append("\"}],\"isError\":");
    inner.append(if is_error { "true" } else { "false" });
    inner.push('}');
    agent_protocol::format_jsonrpc_result(id_raw, inner, out_resp);
}

// Execute a single MCP JSON-RPC 2.0 request line against the live engine state.
// Returns true if a response was written into `out_resp` (notifications return false).
fn handle_rpc_line<
    StepFn: fn(i64, ecs::World&),
    ExtraToolFn: fn(i32, const u8[:], i64, i64, u8[>..]&) -> bool
>(
    line: const u8[:],
    reg: agent_protocol::ToolRegistry&,
    w: ecs::World&,
    bp: snapshot::BranchPool&,
    prof: const profiler::Tracker&,
    vis: const ai_grid::VisibilityGrid&,
    eqs: ai_eqs::QueryResult&,
    out_resp: u8[>..]&
) -> bool {
    out_resp.clear();
    let r0, r1 = world_ir::match_bracket(line, 0, line.len, '{', '}');
    if r0 < 0 { return false; }

    var id_buf: u8[>..] = [];
    let has_id = extract_rpc_id(line, r0, r1, id_buf);
    var method_buf: u8[>..] = [];
    let mk = world_ir::find_prop(line, r0, r1, "method");
    if mk < 0 || !world_ir::read_str_val(line, mk, r1, method_buf) {
        if has_id {
            agent_protocol::format_jsonrpc_error(id_buf, -32600, "invalid json-rpc request", out_resp);
            return true;
        }
        return false;
    }

    if method_buf == "notifications/initialized" || !has_id {
        return false;
    }

    if method_buf == "initialize" {
        agent_protocol::format_jsonrpc_result(id_buf,
            "{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"kx-engine\",\"version\":\"0.3.0\"}}",
            out_resp);
        return true;
    }

    if method_buf == "ping" {
        agent_protocol::format_jsonrpc_result(id_buf, "{}", out_resp);
        return true;
    }

    if method_buf == "tools/list" {
        var list_json: u8[>..] = [];
        agent_protocol::render_tools_list_json(reg, list_json);
        var res: u8[>..] = [];
        res.append("{\"tools\":");
        res.append(list_json);
        res.push('}');
        agent_protocol::format_jsonrpc_result(id_buf, res, out_resp);
        return true;
    }

    if method_buf == "tools/call" {
        let pk = world_ir::find_prop(line, r0, r1, "params");
        var p0: i64 = r0;
        var p1: i64 = r1;
        if pk >= 0 { p0, p1 = world_ir::match_bracket(line, pk, r1, '{', '}'); }
        var tool_name: u8[>..] = [];
        let nk = world_ir::find_prop(line, p0, p1, "name");
        if nk < 0 || !world_ir::read_str_val(line, nk, p1, tool_name) {
            agent_protocol::format_jsonrpc_error(id_buf, -32602, "missing tool name", out_resp);
            return true;
        }
        let tidx = agent_protocol::find_tool(reg, tool_name);
        if tidx < 0 {
            reg.calls_fail += 1;
            agent_protocol::format_jsonrpc_error(id_buf, -32601, "unknown tool", out_resp);
            return true;
        }
        let ak = world_ir::find_prop(line, p0, p1, "arguments");
        var a0: i64 = p0;
        var a1: i64 = p1;
        if ak >= 0 { a0, a1 = world_ir::match_bracket(line, ak, p1, '{', '}'); }

        let hid = reg.tools[tidx].handler_id;
        var payload: u8[>..] = [];
        var ok = true;

        if hid == 1 {
            // engine.inspect_metrics
            profiler::to_json(prof, payload);
        } else if hid == 2 {
            // engine.step_sim
            let ticks = world_ir::prop_f32(line, a0, a1, "ticks", 1.0) as i64;
            let n = if ticks < 1 { 1 } else if ticks > 10000 { 10000 } else { ticks };
            StepFn(n, w);
            ecs::flush(w);
            payload.append("{\"tick\":"); format(payload, w.tick);
            payload.append(",\"state_hash\":"); format(payload, snapshot::state_hash(w));
            payload.push('}');
        } else if hid == 3 {
            // engine.state_hash
            payload.append("{\"tick\":"); format(payload, w.tick);
            payload.append(",\"state_hash\":"); format(payload, snapshot::state_hash(w));
            payload.push('}');
        } else if hid == 4 {
            // engine.tx_begin
            let bid = snapshot::pool_fork(bp, w);
            if bid >= 0 && agent_protocol::tx_begin(reg, bid) {
                payload.append("{\"tx_state\":\"dry_running\",\"branch_id\":"); format(payload, bid);
                payload.push('}');
            } else {
                ok = false;
                payload.append("{\"error\":\"tx_begin rejected\"}");
            }
        } else if hid == 5 {
            // engine.tx_commit
            if agent_protocol::tx_commit(reg) {
                payload.append("{\"tx_state\":\"committed\",\"state_hash\":"); format(payload, snapshot::state_hash(w));
                payload.push('}');
            } else {
                ok = false;
                payload.append("{\"error\":\"no active transaction to commit\"}");
            }
        } else if hid == 6 {
            // engine.tx_rollback
            let bid, rb_ok = agent_protocol::tx_rollback(reg);
            if rb_ok && snapshot::pool_restore(bp, bid, w) {
                payload.append("{\"tx_state\":\"rolled_back\",\"tick\":"); format(payload, w.tick);
                payload.append(",\"state_hash\":"); format(payload, snapshot::state_hash(w));
                payload.push('}');
            } else {
                ok = false;
                payload.append("{\"error\":\"no active transaction to rollback\"}");
            }
        } else if hid == 7 {
            // engine.eqs_query
            let center = world_ir::prop_vec3(line, a0, a1, "center", float3 { 0.0, 0.0, 0.0 });
            let radius = world_ir::prop_f32(line, a0, a1, "radius", 6.0);
            let observer = world_ir::prop_vec3(line, a0, a1, "observer", float3 { 0.0, 1.5, 0.0 });
            let prefer_occ = world_ir::prop_bool(line, a0, a1, "prefer_occluded", true);
            let _ = ai_eqs::gen_rings(eqs, center, max(1.0, radius * 0.5), max(2.0, radius), 2, 8);
            if vis.w > 0 && vis.h > 0 {
                ai_eqs::score_los(eqs, vis, observer, 1.5, prefer_occ, 10.0, false);
            }
            let best = ai_eqs::finalize_best(eqs);
            if best >= 0 {
                let p = eqs.items[best].pos;
                payload.append("{\"best_idx\":"); format(payload, best);
                payload.append(",\"x\":"); profiler::append_fixed2(payload, p.x);
                payload.append(",\"y\":"); profiler::append_fixed2(payload, p.y);
                payload.append(",\"z\":"); profiler::append_fixed2(payload, p.z);
                payload.push('}');
            } else {
                payload.append("{\"best_idx\":-1}");
            }
        } else {
            ok = ExtraToolFn(hid, line, a0, a1, payload);
        }

        if ok { reg.calls_ok += 1; } else { reg.calls_fail += 1; }
        wrap_tool_text_result(id_buf, payload, !ok, out_resp);
        return true;
    }

    agent_protocol::format_jsonrpc_error(id_buf, -32601, "method not found", out_resp);
    return true;
}

// Extended V2 MCP handler supporting ClassDB TypeRegistry, Control UI layout auditing, and Surface Shader compilation.
fn handle_rpc_line_v2<
    StepFn: fn(i64, ecs::World&),
    ExtraToolFn: fn(i32, const u8[:], i64, i64, u8[>..]&) -> bool
>(
    line: const u8[:],
    reg: agent_protocol::ToolRegistry&,
    treg: const type_registry::Registry&,
    ui_tree: ui_control::Tree&,
    w: ecs::World&,
    bp: snapshot::BranchPool&,
    prof: const profiler::Tracker&,
    vis: const ai_grid::VisibilityGrid&,
    eqs: ai_eqs::QueryResult&,
    out_resp: u8[>..]&
) -> bool {
    let r0, r1 = world_ir::match_bracket(line, 0, line.len, '{', '}');
    if r0 < 0 { out_resp.clear(); return false; }
    var method_buf: u8[>..] = [];
    let mk = world_ir::find_prop(line, r0, r1, "method");
    if mk >= 0 && world_ir::read_str_val(line, mk, r1, method_buf) && method_buf == "tools/call" {
        let pk = world_ir::find_prop(line, r0, r1, "params");
        var p0: i64 = r0; var p1: i64 = r1;
        if pk >= 0 { p0, p1 = world_ir::match_bracket(line, pk, r1, '{', '}'); }
        var tool_name: u8[>..] = [];
        let nk = world_ir::find_prop(line, p0, p1, "name");
        if nk >= 0 && world_ir::read_str_val(line, nk, p1, tool_name) {
            let tidx = agent_protocol::find_tool(reg, tool_name);
            if tidx >= 0 && reg.tools[tidx].handler_id >= 8 && reg.tools[tidx].handler_id <= 11 {
                var id_buf: u8[>..] = [];
                let _ = extract_rpc_id(line, r0, r1, id_buf);
                let ak = world_ir::find_prop(line, p0, p1, "arguments");
                var a0: i64 = p0; var a1: i64 = p1;
                if ak >= 0 { a0, a1 = world_ir::match_bracket(line, ak, p1, '{', '}'); }
                let hid = reg.tools[tidx].handler_id;
                var payload: u8[>..] = [];
                var ok = true;
                if hid == 8 {
                    type_registry::list_types_json(treg, payload);
                } else if hid == 9 {
                    var tname: u8[>..] = [];
                    let tk = world_ir::find_prop(line, a0, a1, "type");
                    let tid = if tk >= 0 && world_ir::read_str_val(line, tk, a1, tname) { type_registry::find_type(treg, tname) } else { -1 };
                    if !type_registry::emit_json_schema(treg, tid, payload) {
                        ok = false;
                        payload.append("{\"error\":\"unknown reflected type\"}");
                    }
                } else if hid == 10 {
                    let vw = world_ir::prop_f32(line, a0, a1, "width", 1280.0);
                    let vh = world_ir::prop_f32(line, a0, a1, "height", 720.0);
                    ui_control::solve_layout(ui_tree, vw, vh);
                    let rep = ui_control::audit_layout(ui_tree, vw, vh);
                    payload.append("{\"visible\":"); format(payload, rep.total_visible);
                    payload.append(",\"out_of_bounds\":"); format(payload, rep.out_of_bounds);
                    payload.append(",\"zero_area\":"); format(payload, rep.zero_area);
                    payload.append(",\"sibling_overlap\":"); format(payload, rep.sibling_overlap);
                    payload.push('}');
                } else if hid == 11 {
                    var snip: u8[>..] = [];
                    var compiled: u8[>..] = [];
                    let sk = world_ir::find_prop(line, a0, a1, "snippet");
                    if sk >= 0 && world_ir::read_str_val(line, sk, a1, snip) {
                        let rc = surface_shader::compile_surface_hook(snip, compiled);
                        if rc == surface_shader::ERR_OK {
                            payload.append("{\"ok\":true,\"bytes\":"); format(payload, compiled.len); payload.push('}');
                        } else {
                            ok = false;
                            payload.append("{\"ok\":false,\"error_code\":"); format(payload, rc); payload.push('}');
                        }
                    } else {
                        ok = false;
                        payload.append("{\"ok\":false,\"error\":\"missing snippet\"}");
                    }
                }
                if ok { reg.calls_ok += 1; } else { reg.calls_fail += 1; }
                wrap_tool_text_result(id_buf, payload, !ok, out_resp);
                return true;
            }
        }
    }
    return handle_rpc_line(line, reg, w, bp, prof, vis, eqs, out_resp, StepFn, ExtraToolFn);
}
