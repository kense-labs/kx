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
import engine.domain.time_of_day;
import engine.domain.post_volume;
import engine.domain.mesh_slice;
import engine.domain.ballistics;
import engine.domain.narrative_graph;
import engine.domain.inventory_craft;
import engine.domain.gas_abilities;
import engine.domain.squad_tactics;
import engine.domain.node_graph_ui;
import engine.domain.material_graph;
import engine.domain.usd_ascii;
import engine.domain.ai_diagnostics;
import engine.domain.ai_playtest;
import engine.domain.het_volume;
import engine.domain.restir_lights;
import engine.domain.facial_rig;
import engine.domain.ai_scene_diff;
import engine.domain.surface_cards;
import engine.domain.asset_stream;
import engine.domain.trimesh_bvh;
import engine.domain.audio_stream;
import engine.domain.ai_director;
import engine.domain.substrate_slab;
import engine.domain.anim_dynamics;
import engine.domain.gameplay_cues;
import engine.domain.nav_hpa;
import engine.domain.movie_queue;
import engine.domain.post_accessibility;
import engine.domain.control_rig;
import engine.domain.debris_sleep;
import engine.domain.attr_aggregator;
import engine.domain.rep_graph;
import engine.domain.celestial_sky;
import engine.domain.mesh_uv_check;
import engine.domain.audio_ducking;
import engine.domain.asset_registry;
import engine.domain.stream_sources;
import engine.domain.rdg_graph;
import engine.domain.nanite_stream;
import engine.domain.mesh_sdf_bake;
import engine.domain.geometry;
import engine.domain.ddc_cache;
import engine.domain.usd_stage;
import engine.domain.terrain;
import engine.domain.anim_motion_match;
import engine.domain.anim_inertial;
import engine.domain.net_secure_session;
import engine.domain.dedicated_server;
import engine.domain.sky_lut;
import engine.domain.crash_report;
import engine.domain.asset_cooker;
import engine.domain.compress_lz;
import engine.domain.patch_manifest;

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

fn is_json_delim(c: u8) -> bool {
    return c == ',' || c == '}' || c == ']' || c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

// Strict JSON-RPC 2.0 `id` extractor: accepts ONLY a valid closed JSON string (re-escaped),
// a signed decimal integer (<=20 digits), or literal `null`. Rejects injection payloads!
fn extract_rpc_id(src: const u8[:], r0: i64, r1: i64, out_id: u8[>..]&) -> bool {
    out_id.clear();
    let ik = world_ir::find_prop(src, r0, r1, "id");
    if ik < 0 { return false; }
    var p = ik;
    world_ir::skip_ws(src, p, r1);
    if p >= r1 { return false; }
    if src[p] == '"' {
        var decoded: u8[>..] = [];
        if !world_ir::read_str_unescaped(src, p, r1, decoded) { return false; }
        out_id.push('"');
        append_json_escaped(out_id, decoded[..]);
        out_id.push('"');
        return true;
    }
    if p + 4 <= r1 && src[p..p + 4] == "null" && (p + 4 == r1 || is_json_delim(src[p + 4])) {
        out_id.append("null");
        return true;
    }
    let start = p;
    if src[p] == '-' { p += 1; }
    let dstart = p;
    var digits: i64 = 0;
    while p < r1 && src[p] >= '0' && src[p] <= '9' && digits < 20 {
        p += 1;
        digits += 1;
    }
    if digits == 0 || (p < r1 && !is_json_delim(src[p])) { return false; }
    out_id.append(src[start..p]);
    return true;
}

// Parse & validate a `tools/call` object span: enforces object `params` and object `arguments` (if present).
fn parse_tool_call_args(line: const u8[:], r0: i64, r1: i64,
                        p0: i64&, p1: i64&, a0: i64&, a1: i64&,
                        tool_name: u8[>..]&) -> bool {
    tool_name.clear();
    let pk = world_ir::find_prop(line, r0, r1, "params");
    if pk < 0 || pk >= r1 || line[pk] != '{' { return false; }
    p0, p1 = world_ir::match_bracket(line, pk, r1, '{', '}');
    if p0 != pk || p1 <= p0 + 1 { return false; }
    let nk = world_ir::find_prop(line, p0, p1, "name");
    if nk < 0 || !world_ir::read_str_unescaped(line, nk, p1, tool_name) || tool_name.len == 0 {
        return false;
    }
    let ak = world_ir::find_prop(line, p0, p1, "arguments");
    if ak >= 0 {
        if ak >= p1 || line[ak] != '{' { return false; }
        a0, a1 = world_ir::match_bracket(line, ak, p1, '{', '}');
        if a0 != ak || a1 <= a0 + 1 { return false; }
    } else {
        a0 = p0;
        a1 = p1;
    }
    return true;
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
        var p0: i64 = r0;
        var p1: i64 = r1;
        var a0: i64 = r0;
        var a1: i64 = r1;
        var tool_name: u8[>..] = [];
        if !parse_tool_call_args(line, r0, r1, p0, p1, a0, a1, tool_name) {
            agent_protocol::format_jsonrpc_error(id_buf, -32602, "invalid params", out_resp);
            return true;
        }
        let tidx = agent_protocol::find_tool(reg, tool_name);
        if tidx < 0 {
            reg.calls_fail += 1;
            agent_protocol::format_jsonrpc_error(id_buf, -32601, "unknown tool", out_resp);
            return true;
        }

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
    var id_buf: u8[>..] = [];
    if !extract_rpc_id(line, r0, r1, id_buf) { out_resp.clear(); return false; }
    var method_buf: u8[>..] = [];
    let mk = world_ir::find_prop(line, r0, r1, "method");
    if mk >= 0 && world_ir::read_str_val(line, mk, r1, method_buf) && method_buf == "tools/call" {
        var p0: i64 = r0; var p1: i64 = r1;
        var a0: i64 = r0; var a1: i64 = r1;
        var tool_name: u8[>..] = [];
        if parse_tool_call_args(line, r0, r1, p0, p1, a0, a1, tool_name) {
            let tidx = agent_protocol::find_tool(reg, tool_name);
            if tidx >= 0 && reg.tools[tidx].handler_id >= 8 && reg.tools[tidx].handler_id <= 11 {
                let hid = reg.tools[tidx].handler_id;
                var payload: u8[>..] = [];
                var ok = true;
                if hid == 8 {
                    type_registry::list_types_json(treg, payload);
                } else if hid == 9 {
                    var tname: u8[>..] = [];
                    let tk = world_ir::find_prop(line, a0, a1, "type");
                    let tid = if tk >= 0 && world_ir::read_str_unescaped(line, tk, a1, tname) { type_registry::find_type(treg, tname) } else { -1 };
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
                    if sk >= 0 && world_ir::read_str_unescaped(line, sk, a1, snip) {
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

// Wave 14 Z4: Unified AI-Native Session Context for 25-tool UE5 MCP server (`handle_rpc_line_v3`).
struct EngineAiContext {
    tod_clk:  time_of_day::Clock       = time_of_day::Clock { .. },
    post_vol: post_volume::VolumeStack = post_volume::VolumeStack { .. },
    rdg_prof: i32                      = rdg_graph::QUALITY_DESKTOP,
    loaded:   bool                     = false,
}

fn handle_rpc_line_v3<
    StepFn: fn(i64, ecs::World&),
    ExtraToolFn: fn(i32, const u8[:], i64, i64, u8[>..]&) -> bool
>(
    line: const u8[:],
    reg: agent_protocol::ToolRegistry&,
    treg: const type_registry::Registry&,
    ui_tree: ui_control::Tree&,
    ai_world: world_ir::World&,
    ctx: EngineAiContext&,
    w: ecs::World&,
    bp: snapshot::BranchPool&,
    prof: const profiler::Tracker&,
    vis: const ai_grid::VisibilityGrid&,
    eqs: ai_eqs::QueryResult&,
    out_resp: u8[>..]&
) -> bool {
    let r0, r1 = world_ir::match_bracket(line, 0, line.len, '{', '}');
    if r0 < 0 { out_resp.clear(); return false; }
    var id_buf: u8[>..] = [];
    if !extract_rpc_id(line, r0, r1, id_buf) { out_resp.clear(); return false; }
    var method_buf: u8[>..] = [];
    let mk = world_ir::find_prop(line, r0, r1, "method");
    if mk >= 0 && world_ir::read_str_val(line, mk, r1, method_buf) && method_buf == "tools/call" {
        var p0: i64 = r0; var p1: i64 = r1;
        var a0: i64 = r0; var a1: i64 = r1;
        var tool_name: u8[>..] = [];
        if parse_tool_call_args(line, r0, r1, p0, p1, a0, a1, tool_name) {
            let tidx = agent_protocol::find_tool(reg, tool_name);
            if tidx >= 0 && reg.tools[tidx].handler_id >= 12 && reg.tools[tidx].handler_id <= 65 {
                let hid = reg.tools[tidx].handler_id;
                var payload: u8[>..] = [];
                var ok = true;

                if hid == 12 {
                    // engine.inspect_capabilities
                    format(payload, "{\"engine\":\"kx-pure-k\",\"ir_version\":2,\"tools_count\":", reg.tools.len,
                           ",\"reflected_types\":", treg.types.len,
                           ",\"pillars\":[\"nanite\",\"lumen\",\"surface_cards\",\"vsm\",\"tsr\",\"pathtrace\",\"substrate\",\"substrate_slab\",\"celestial_sky\",\"post_accessibility\",\"ccd\",\"trimesh_bvh\",\"anim_dynamics\",\"control_rig\",\"debris_sleep\",\"mesh_uv_check\",\"convolve_reverb\",\"audio_adpcm\",\"audio_ducking\",\"asset_streamer\",\"asset_registry\",\"stream_sources\",\"openusd\",\"gas\",\"attr_aggregator\",\"gameplay_cues\",\"rep_graph\",\"nav_hpa\",\"movie_queue\",\"narrative\",\"crafting\",\"squad_tactics\",\"playtest\",\"self_diagnostics\",\"ai_director\"]}");
                } else if hid == 13 {
                    // engine.load_world_ir
                    var wjson: u8[>..] = [];
                    let wk = world_ir::find_prop(line, a0, a1, "world_json");
                    if wk >= 0 && world_ir::read_str_unescaped(line, wk, a1, wjson) && world_ir::parse_world(wjson[..], ai_world) {
                        ctx.loaded = true;
                        format(payload, "{\"loaded\":true,\"nodes\":", ai_world.nodes.len,
                               ",\"post_volumes\":", ai_world.post_volumes.len,
                               ",\"abilities\":", ai_world.abilities.len,
                               ",\"quests\":", ai_world.quests.len,
                               ",\"recipes\":", ai_world.recipes.len, "}");
                    } else {
                        ok = false;
                        payload.append("{\"loaded\":false,\"error\":\"invalid world_json\"}");
                    }
                } else if hid == 14 {
                    // engine.audit_world
                    var rep = ai_diagnostics::DiagReport { .. };
                    let _ = ai_diagnostics::audit_world_full(ai_world, rep);
                    ai_diagnostics::report_to_json(rep, payload);
                } else if hid == 15 {
                    // engine.run_playtest
                    let ticks = round(world_ir::prop_f32(line, a0, a1, "ticks", 64.0)) as i64;
                    var pt = ai_playtest::PlaytestReport { .. };
                    let _ = ai_playtest::run_headless_playtest(ai_world, ticks, ai_playtest::SCENARIO_DEFAULT, pt);
                    ai_playtest::playtest_to_json(pt, payload);
                } else if hid == 16 {
                    // engine.set_time_of_day
                    ctx.tod_clk.time_sec = round(world_ir::prop_f32(line, a0, a1, "time_sec", 43200.0)) as i64;
                    ctx.tod_clk.cloud_cover = world_ir::prop_f32(line, a0, a1, "cloud_cover", 0.35);
                    let sky = time_of_day::eval_ephemeris(ctx.tod_clk);
                    format(payload, "{\"phase\":", sky.phase, ",\"hour\":");
                    profiler::append_fixed2(payload, sky.hour);
                    payload.append(",\"sun_intensity\":");
                    profiler::append_fixed2(payload, sky.sun_intensity);
                    payload.push('}');
                } else if hid == 17 {
                    // engine.set_post_grade
                    let temp = world_ir::prop_f32(line, a0, a1, "temperature", 0.5);
                    let cont = world_ir::prop_f32(line, a0, a1, "contrast", 1.2);
                    let sat  = world_ir::prop_f32(line, a0, a1, "saturation", 1.15);
                    ctx.post_vol = post_volume::VolumeStack { .. };
                    let _ = post_volume::add_volume(ctx.post_vol, post_volume::PostVolume {
                        unbound: true, priority: 1,
                        grade: post_volume::ColorGradeParams {
                            enabled: true, temperature: temp, contrast: cont, saturation: sat, ..
                        }, ..
                    });
                    var cg = post_volume::ColorGradeParams { .. };
                    let act = post_volume::blend_volumes(ctx.post_vol, float3 { 0.0, 0.0, 0.0 }, cg);
                    format(payload, "{\"active_volumes\":", act, ",\"temperature\":");
                    profiler::append_fixed2(payload, cg.temperature);
                    payload.append(",\"contrast\":");
                    profiler::append_fixed2(payload, cg.contrast);
                    payload.push('}');
                } else if hid == 18 {
                    // engine.slice_mesh_preview
                    let py = world_ir::prop_f32(line, a0, a1, "plane_y", 0.0);
                    var src_m = mesh_slice::SliceMesh { .. };
                    var pos_m = mesh_slice::SliceMesh { .. };
                    var neg_m = mesh_slice::SliceMesh { .. };
                    mesh_slice::build_box_mesh(float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 }, src_m);
                    let res = mesh_slice::slice_mesh_plane(src_m, float3 { 0.0, py, 0.0 }, float3 { 0.0, 1.0, 0.0 }, true, pos_m, neg_m);
                    format(payload, "{\"pos_tris\":", res.pos_tris, ",\"neg_tris\":", res.neg_tris, ",\"cap_tris\":", res.cap_tris, "}");
                } else if hid == 19 {
                    // engine.simulate_ballistics
                    let spd = max(10.0, world_ir::prop_f32(line, a0, a1, "speed", 550.0));
                    let gdeg = clamp(world_ir::prop_f32(line, a0, a1, "grazing_deg", 12.0), 1.0, 89.0);
                    let thick = max(0.02, world_ir::prop_f32(line, a0, a1, "thickness", 0.15));
                    let rad = gdeg * 0.0174532925;
                    var bp_p = ballistics::Projectile {
                        pos: float3 { 0.0, 2.0, 0.0 },
                        vel: float3 { 0.0, -sin(rad) * spd, -cos(rad) * spd }, ..
                    };
                    let mat = ballistics::BallisticMaterial { mat_id: 1, ricochet_crit_deg: 24, ricochet_restit: 0.72, armor_resist_m: 1200.0 };
                    let kind = ballistics::resolve_surface_impact(bp_p, float3 { 0.0, 0.0, -5.0 }, float3 { 0.0, 1.0, 0.0 }, mat, thick);
                    format(payload, "{\"impact\":", kind, ",\"bounces\":", bp_p.bounces, ",\"penetrations\":", bp_p.penetrations, ",\"rem_speed\":");
                    profiler::append_fixed2(payload, length(bp_p.vel));
                    payload.push('}');
                } else if hid == 20 {
                    // engine.eval_narrative
                    let steps = clamp(round(world_ir::prop_f32(line, a0, a1, "steps", 2.0)) as i64, 1, 8);
                    var nar = narrative_graph::NarrativeState { .. };
                    let q0 = narrative_graph::add_quest_objective(nar, 1, -1, 1);
                    let q1 = narrative_graph::add_quest_objective(nar, 2, q0, 1);
                    var comp: i64 = 0;
                    for _ in steps {
                        if nar.objs[q0].state == narrative_graph::OBJ_ACTIVE && narrative_graph::advance_objective(nar, q0) { comp += 1; }
                        else if nar.objs[q1].state == narrative_graph::OBJ_ACTIVE && narrative_graph::advance_objective(nar, q1) { comp += 1; }
                    }
                    format(payload, "{\"completed\":", comp, ",\"q0_state\":", nar.objs[q0].state, ",\"q1_state\":", nar.objs[q1].state, "}");
                } else if hid == 21 {
                    // engine.eval_crafting
                    let iron = max(0, round(world_ir::prop_f32(line, a0, a1, "iron", 2.0)) as i64);
                    let wood = max(0, round(world_ir::prop_f32(line, a0, a1, "wood", 2.0)) as i64);
                    var inv = inventory_craft::Inventory { .. };
                    if iron > 0 { let _ = inventory_craft::add_item(inv, 1, iron); }
                    if wood > 0 { let _ = inventory_craft::add_item(inv, 2, wood); }
                    let rec = inventory_craft::CraftRecipe {
                        in_item: [1, 2, 0], in_count: [2, 2, 0], out_item: 50, out_count: 1, out_max_stk: 1, out_atk: 35, out_def: 5,
                    };
                    let crafted = inventory_craft::try_craft(inv, rec);
                    payload.append("{\"crafted\":");
                    payload.append(if crafted { "true" } else { "false" });
                    format(payload, ",\"iron_left\":", inventory_craft::count_item(inv, 1), ",\"wood_left\":", inventory_craft::count_item(inv, 2), "}");
                } else if hid == 22 {
                    // engine.eval_gas_ability
                    let res0 = clamp(round(world_ir::prop_f32(line, a0, a1, "resource", 100.0)) as i64, 0, 1000);
                    let cost = clamp(round(world_ir::prop_f32(line, a0, a1, "cost", 30.0)) as i64, 0, 1000);
                    var gas = gas_abilities::AbilitySystem { hp: 100, max_hp: 100, resource: res0, max_resource: max(100, res0), .. };
                    let ab = gas_abilities::grant_ability(gas, gas_abilities::AbilitySpec {
                        ability_id: 1, cost_resource: cost, cooldown_ms: 1000, effect_duration_ms: 1000, effect_period_ms: 500, effect_hp_delta: -10, ..
                    });
                    let fired = gas_abilities::try_activate(gas, ab);
                    let dots = gas_abilities::tick_abilities(gas, 1000);
                    payload.append("{\"activated\":");
                    payload.append(if fired { "true" } else { "false" });
                    format(payload, ",\"dot_ticks\":", dots, ",\"hp\":", gas.hp, ",\"resource\":", gas.resource, "}");
                } else if hid == 23 {
                    // engine.eval_squad_tactics
                    let mems = clamp(round(world_ir::prop_f32(line, a0, a1, "members", 4.0)) as i64, 1, 16);
                    let thr = world_ir::prop_vec3(line, a0, a1, "threat", float3 { 0.0, 0.0, -20.0 });
                    var sq = squad_tactics::Squad { .. };
                    for si in mems { let _ = squad_tactics::add_member(sq, si + 1, float3 { si * 1.5, 0.0, 0.0 }); }
                    let n_asgn = squad_tactics::assign_flank_orders(sq, thr, 8.0);
                    format(payload, "{\"assigned\":", n_asgn, ",\"leader_role\":", sq.members[0].role, "}");
                } else if hid == 24 {
                    // engine.compile_node_graph
                    let cr = clamp(world_ir::prop_f32(line, a0, a1, "r", 0.8), 0.0, 1.0);
                    let cg = clamp(world_ir::prop_f32(line, a0, a1, "g", 0.5), 0.0, 1.0);
                    let cb = clamp(world_ir::prop_f32(line, a0, a1, "b", 0.2), 0.0, 1.0);
                    var cv = node_graph_ui::Canvas { .. };
                    let n0 = node_graph_ui::add_node(cv, material_graph::OP_CONST_VEC3, 10.0, 10.0, cr, cg, cb, 0, 1);
                    let n1 = node_graph_ui::add_node(cv, material_graph::OP_OUT_ALBEDO, 200.0, 10.0, 0.0, 0.0, 0.0, 1, 0);
                    let wired = node_graph_ui::connect_wire(cv, n0, 0, n1, 0);
                    var mg = material_graph::Graph { .. };
                    var prog = material_graph::CompiledProgram { .. };
                    let comp = wired && node_graph_ui::compile_canvas_to_material_graph(cv, mg) && material_graph::compile(mg, prog);
                    payload.append("{\"compiled\":");
                    payload.append(if comp { "true" } else { "false" });
                    format(payload, ",\"vm_insts\":", prog.op_count, "}");
                } else if hid == 25 {
                    // engine.export_usd
                    var st = usd_ascii::UsdStage { .. };
                    if ai_world.nodes.len > 0 {
                        for i in min(ai_world.nodes.len, 16) {
                            let nd = ai_world.nodes[i];
                            let nm = if nd.id_len > 0 { nd.id[..nd.id_len] } else { "Node" };
                            let _ = usd_ascii::add_prim(st, nm, usd_ascii::USD_CUBE, nd.pos, nd.rot_deg, nd.scale);
                        }
                    } else {
                        let _ = usd_ascii::add_prim(st, "DefaultCube", usd_ascii::USD_CUBE, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 1.0 });
                    }
                    var usda: u8[>..] = [];
                    let pn = usd_ascii::export_stage_usda(st, usda);
                    var rt_st = usd_ascii::UsdStage { .. };
                    let roundtrip = usd_ascii::parse_usda(usda[..], rt_st) && rt_st.prim_count == pn;
                    format(payload, "{\"prims\":", pn, ",\"bytes\":", usda.len, ",\"mats\":", st.mat_count, ",\"joints\":", st.joint_count, ",\"roundtrip_ok\":");
                    payload.append(if roundtrip { "true" } else { "false" });
                    payload.push('}');
                } else if hid == 26 {
                    // engine.set_het_volume
                    let dens = clamp(world_ir::prop_f32(line, a0, a1, "density", 0.8), 0.0, 1.0);
                    let tk   = clamp(world_ir::prop_f32(line, a0, a1, "temp_k", 2400.0), 300.0, 4000.0);
                    var vv = het_volume::VoxelVolume { .. };
                    for gx in 3..5 { for gy in 2..5 { for gz in 3..5 {
                        let _ = het_volume::inject_fire_emitter(vv, gx, gy, gz, dens, tk);
                    } } }
                    let tr, rad = het_volume::march_ray_cpu(vv, float3 { 0.0, 2.0, 2.0 }, float3 { 0.0, 0.0, -1.0 }, 16);
                    payload.append("{\"transmittance\":"); profiler::append_fixed2(payload, tr);
                    payload.append(",\"emit_r\":"); profiler::append_fixed2(payload, rad.x);
                    payload.push('}');
                } else if hid == 27 {
                    // engine.eval_restir_lights
                    let n_l = clamp(round(world_ir::prop_f32(line, a0, a1, "lights", 128.0)) as i64, 1, 512);
                    let k_c = clamp(round(world_ir::prop_f32(line, a0, a1, "candidates", 16.0)) as i64, 1, 64);
                    var lp = restir_lights::LightPool { .. };
                    for li in n_l {
                        let ang: f32 = li;
                        let _ = restir_lights::add_light(lp, restir_lights::PointLight {
                            pos: float3 { cos(ang) * 4.0, 2.5, sin(ang) * 4.0 }, intensity: 25.0, radius: 14.0, ..
                        });
                    }
                    var r0_res = restir_lights::Reservoir { .. };
                    var sd: u32 = 1337;
                    let ok_r = restir_lights::sample_candidates_wrs(lp, float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, k_c, sd, r0_res);
                    payload.append("{\"ok\":"); payload.append(if ok_r { "true" } else { "false" });
                    format(payload, ",\"selected\":", r0_res.selected, ",\"m\":", r0_res.m, ",\"weight\":");
                    profiler::append_fixed2(payload, r0_res.unbiased_w);
                    payload.push('}');
                } else if hid == 28 {
                    // engine.eval_facial_lipsync
                    let emo = clamp(round(world_ir::prop_f32(line, a0, a1, "emotion", 1.0)) as i64, 0, 3);
                    let amp = clamp(world_ir::prop_f32(line, a0, a1, "rms", 0.25), 0.0, 1.0);
                    var frig = facial_rig::FacialRigState { .. };
                    facial_rig::apply_emotion_preset(frig, emo, 0.9);
                    var pcm: f32[8] = [amp, -amp, amp, -amp, amp, -amp, amp, -amp];
                    let vis_id = facial_rig::drive_audio_lipsync(frig, pcm[..], 1.0);
                    format(payload, "{\"viseme\":", vis_id, ",\"jaw_open\":");
                    profiler::append_fixed2(payload, frig.weights[facial_rig::CH_JAW_OPEN]);
                    payload.append(",\"smile_l\":");
                    profiler::append_fixed2(payload, frig.weights[facial_rig::CH_SMILE_L]);
                    payload.push('}');
                } else if hid == 29 {
                    // engine.diff_world_ir
                    var base_w = world_ir::World { .. };
                    var sd_res = ai_scene_diff::SceneDiff { .. };
                    let _ = ai_scene_diff::diff_worlds(base_w, ai_world, sd_res);
                    ai_scene_diff::diff_to_json(sd_res, payload);
                } else if hid == 30 {
                    // engine.serialize_world_ir
                    var ser_buf: u8[>..] = [];
                    world_ir::serialize_world_json(ai_world, ser_buf);
                    var re_w = world_ir::World { .. };
                    let ok_rt = world_ir::parse_world(ser_buf[..], re_w) && re_w.quests.len == ai_world.quests.len;
                    format(payload, "{\"bytes\":", ser_buf.len, ",\"roundtrip_ok\":");
                    payload.append(if ok_rt { "true" } else { "false" });
                    payload.push('}');
                } else if hid == 31 {
                    // engine.eval_surface_cards
                    let sun_y = clamp(world_ir::prop_f32(line, a0, a1, "sun_y", 0.85), 0.1, 1.0);
                    var cs = surface_cards::MeshCardSet { .. };
                    surface_cards::build_mesh_cards(cs, float3 { -2.0, 0.0, -2.0 }, float3 { 2.0, 4.0, 2.0 }, float3 { 0.8, 0.75, 0.7 });
                    let lit = surface_cards::inject_card_direct_light(cs, float3 { 0.35, sun_y, 0.25 }, float3 { 2.5, 2.3, 2.0 }, float3 { 0.2, 0.25, 0.35 });
                    let top_r = surface_cards::sample_surface_card(cs, float3 { 0.0, 3.9, 0.0 }, float3 { 0.0, 1.0, 0.0 });
                    format(payload, "{\"lit_texels\":", lit, ",\"top_r\":");
                    profiler::append_fixed2(payload, top_r.x);
                    payload.append(",\"top_g\":");
                    profiler::append_fixed2(payload, top_r.y);
                    payload.push('}');
                } else if hid == 32 {
                    // engine.step_asset_streamer
                    let vram_kb = clamp(round(world_ir::prop_f32(line, a0, a1, "vram_kb", 512.0)) as i64, 256, 8192);
                    let io_kb = clamp(round(world_ir::prop_f32(line, a0, a1, "io_kb", 512.0)) as i64, 128, 4096);
                    var pg = asset_stream::StreamPager { max_vram_kb: vram_kb, max_io_kb: io_kb, .. };
                    let p0_id = asset_stream::register_page(pg, 101, 256);
                    let p1_id = asset_stream::register_page(pg, 102, 256);
                    let p2_id = asset_stream::register_page(pg, 103, 256);
                    let _ = asset_stream::request_page(pg, p0_id, 900, 1);
                    let _ = asset_stream::request_page(pg, p1_id, 700, 2);
                    let l1 = asset_stream::step_streaming(pg, 2);
                    let _ = asset_stream::pin_page(pg, p0_id);
                    let _ = asset_stream::request_page(pg, p2_id, 950, 3);
                    let l2 = asset_stream::step_streaming(pg, 3);
                    format(payload, "{\"loaded\":", l1 + l2, ",\"used_vram_kb\":", pg.used_vram_kb,
                           ",\"evictions\":", pg.evictions, ",\"p0_pinned_res\":", pg.pages[p0_id].state, "}");
                } else if hid == 33 {
                    // engine.raycast_deformable_mesh
                    let lift_y = clamp(world_ir::prop_f32(line, a0, a1, "lift_y", 1.5), -5.0, 5.0);
                    var tm = trimesh_bvh::TriMeshBvh { .. };
                    let _ = trimesh_bvh::build_grid_mesh(tm, 4, 4, 4.0, 4.0);
                    for vi in tm.vert_count {
                        let p = tm.verts[vi];
                        let _ = trimesh_bvh::deform_vertex(tm, vi, float3 { p.x, lift_y, p.z });
                    }
                    let rf = trimesh_bvh::refit_bvh(tm);
                    let hit, ht, htri = trimesh_bvh::raycast_trimesh(tm, float3 { 0.1, 6.0, 0.1 }, float3 { 0.0, -1.0, 0.0 }, 20.0);
                    payload.append("{\"hit\":"); payload.append(if hit { "true" } else { "false" });
                    format(payload, ",\"refit_nodes\":", rf, ",\"tri\":", htri, ",\"hit_y\":");
                    profiler::append_fixed2(payload, 6.0 - ht);
                    payload.push('}');
                } else if hid == 34 {
                    // engine.stream_audio_adpcm
                    let n_smp = clamp(round(world_ir::prop_f32(line, a0, a1, "samples", 64.0)) as i64, 8, 256);
                    var pcm_in: f32[256] = [0.0; 256];
                    for si in n_smp {
                        let sf: f32 = si;
                        pcm_in[si] = sin(sf * 0.25) * 0.7;
                    }
                    var enc_st = audio_stream::AdpcmCodecState { .. };
                    var enc_bytes: u8[>..] = [];
                    let nb = audio_stream::adpcm_encode_block(enc_st, pcm_in[..n_smp], enc_bytes);
                    var dec_st = audio_stream::AdpcmCodecState { .. };
                    var pcm_out: f32[256] = [0.0; 256];
                    let nd = audio_stream::adpcm_decode_block(dec_st, enc_bytes[..], pcm_out[..n_smp]);
                    var ring = audio_stream::AudioStreamRing { .. };
                    let pushed = audio_stream::ring_push_pcm(ring, pcm_out[..nd]);
                    var pulled_buf: f32[256] = [0.0; 256];
                    let pulled = audio_stream::ring_pull_pcm(ring, pulled_buf[..n_smp]);
                    format(payload, "{\"encoded_bytes\":", nb, ",\"decoded\":", nd, ",\"pushed\":", pushed, ",\"pulled\":", pulled, "}");
                } else if hid == 35 {
                    // engine.run_ai_director
                    let hp = clamp(round(world_ir::prop_f32(line, a0, a1, "hp_pct", 45.0)) as i64, 1, 100);
                    let luma = clamp(round(world_ir::prop_f32(line, a0, a1, "luma_pct", 18.0)) as i64, 0, 100);
                    var dst = ai_director::DirectorState { .. };
                    let sb = ai_director::step_pacing_director(dst, hp, 30);
                    var tr = ai_director::TuneResult { .. };
                    let tuned = ai_director::auto_tune_exposure_and_lod(luma, 55, 19500, 16600, 16, tr);
                    payload.append("{\"tuned\":"); payload.append(if tuned { "true" } else { "false" });
                    format(payload, ",\"phase\":", dst.phase, ",\"spawn_budget\":", sb,
                           ",\"init_loss\":", tr.initial_loss, ",\"final_loss\":", tr.final_loss, ",\"ev_delta\":");
                    profiler::append_fixed2(payload, tr.ev_delta);
                    payload.push('}');
                } else if hid == 36 {
                    // engine.eval_substrate_slab
                    let fnm = clamp(round(world_ir::prop_f32(line, a0, a1, "film_nm", 420.0)) as i64, 100, 1200);
                    let ndv = clamp(world_ir::prop_f32(line, a0, a1, "ndotv", 0.65), 0.05, 1.0);
                    let top_s = substrate_slab::SlabSpec { base_rgb: float3 { 0.92, 0.95, 0.98 }, film_nm: fnm, ior_milli: 1520, trans_milli: 780, .. };
                    let bot_s = substrate_slab::SlabSpec { base_rgb: float3 { 0.25, 0.45, 0.85 }, .. };
                    let rgb, energy = substrate_slab::eval_substrate_layered(top_s, bot_s, ndv);
                    payload.append("{\"r\":"); profiler::append_fixed2(payload, rgb.x);
                    payload.append(",\"g\":"); profiler::append_fixed2(payload, rgb.y);
                    payload.append(",\"b\":"); profiler::append_fixed2(payload, rgb.z);
                    payload.append(",\"energy\":"); profiler::append_fixed2(payload, energy);
                    payload.push('}');
                } else if hid == 37 {
                    // engine.step_anim_dynamics
                    let nb = clamp(round(world_ir::prop_f32(line, a0, a1, "bones", 8.0)) as i64, 2, 32);
                    let wx = clamp(world_ir::prop_f32(line, a0, a1, "wind_x", 4.0), -20.0, 20.0);
                    var ch = anim_dynamics::DynamicsChain { .. };
                    let _ = anim_dynamics::build_chain(ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, nb, 0.2, 45, 920);
                    let _ = anim_dynamics::add_sphere_collider(ch, float3 { 0.1, 1.4, 0.0 }, 0.25);
                    var tip = float3 { 0.0, 0.0, 0.0 };
                    for _ in 6 { tip = anim_dynamics::step_chain(ch, float3 { 0.0, 2.0, 0.0 }, float3 { 0.0, -1.0, 0.0 }, 0.016, float3 { wx, 0.0, 0.0 }, 2); }
                    format(payload, "{\"bones\":", ch.bone_count, ",\"cone_clamps\":", ch.cone_clamps, ",\"col_pushes\":", ch.col_pushes, ",\"tip_x\":");
                    profiler::append_fixed2(payload, tip.x);
                    payload.push('}');
                } else if hid == 38 {
                    // engine.dispatch_gameplay_cue
                    let tag = clamp(round(world_ir::prop_f32(line, a0, a1, "tag", 101.0)) as i64, 1, 9999);
                    let dist = clamp(world_ir::prop_f32(line, a0, a1, "dist", 10.0), 0.0, 200.0);
                    var cm = gameplay_cues::CueManager { .. };
                    let _ = gameplay_cues::register_cue(cm, tag, 50);
                    let ev_b = gameplay_cues::execute_burst_cue(cm, tag, float3 { dist, 0.0, 0.0 }, float3 { 0.0, 0.0, 0.0 }, 100);
                    let ev_a1 = gameplay_cues::add_while_active_cue(cm, tag);
                    let ev_a2 = gameplay_cues::add_while_active_cue(cm, tag);
                    let ev_r1 = gameplay_cues::remove_while_active_cue(cm, tag);
                    let ev_r2 = gameplay_cues::remove_while_active_cue(cm, tag);
                    format(payload, "{\"burst\":", ev_b, ",\"on_active\":", cm.on_active_cnt, ",\"on_remove\":", cm.on_remove_cnt,
                           ",\"pair_ok\":", if ev_a1 == gameplay_cues::CUE_EV_ACTIVE && ev_a2 == 0 && ev_r1 == 0 && ev_r2 == gameplay_cues::CUE_EV_REMOVE { "true" } else { "false" }, "}");
                } else if hid == 39 {
                    // engine.plan_nav_hpa
                    let use_z = round(world_ir::prop_f32(line, a0, a1, "use_zipline", 1.0)) as i64;
                    var hg = nav_hpa::HpaGraph { .. };
                    let r0 = nav_hpa::add_region(hg, float3 { 0.0, 0.0, 0.0 }, 0);
                    let r1 = nav_hpa::add_region(hg, float3 { 10.0, 0.0, 0.0 }, 0);
                    let r2 = nav_hpa::add_region(hg, float3 { 20.0, 0.0, 0.0 }, 0);
                    let _ = nav_hpa::add_link(hg, r0, r1, nav_hpa::LINK_WALK, 15, true);
                    let _ = nav_hpa::add_link(hg, r1, r2, nav_hpa::LINK_WALK, 15, true);
                    let zl = nav_hpa::add_link(hg, r0, r2, nav_hpa::LINK_ZIPLINE, 8, false);
                    let _ = nav_hpa::set_link_enabled(hg, zl, use_z != 0);
                    var hp = nav_hpa::HpaPath { .. };
                    let ok_p = nav_hpa::find_hpa_path(hg, r0, r2, 31, hp);
                    payload.append("{\"found\":"); payload.append(if ok_p { "true" } else { "false" });
                    format(payload, ",\"len\":", hp.len, ",\"cost\":", hp.total_cost, ",\"offmesh\":", hp.used_offmesh, "}");
                } else if hid == 40 {
                    // engine.step_movie_queue
                    let nf = clamp(round(world_ir::prop_f32(line, a0, a1, "frames", 2.0)) as i64, 1, 16);
                    let wu = clamp(round(world_ir::prop_f32(line, a0, a1, "warmup", 2.0)) as i64, 0, 8);
                    var mq = movie_queue::MovieQueue { .. };
                    let _ = movie_queue::enqueue_job(mq, 1, nf, wu, 2, 15, 24);
                    for _ in (wu + nf * 2 + 2) { let _ = movie_queue::step_queue_subframe(mq); }
                    movie_queue::export_manifest_json(mq, payload);
                } else if hid == 41 {
                    // engine.eval_accessibility
                    let mode = clamp(round(world_ir::prop_f32(line, a0, a1, "cvd_mode", 1.0)) as i64, 0, 3);
                    let str = clamp(world_ir::prop_f32(line, a0, a1, "strength", 1.0), 0.0, 1.0);
                    let out_rgb = post_accessibility::eval_cvd_rgb(float3 { 0.9, 0.2, 0.1 }, mode, str);
                    let ratio = post_accessibility::eval_wcag_contrast_x10(float3 { 0.95, 0.95, 0.95 }, float3 { 0.1, 0.1, 0.12 });
                    let aa = post_accessibility::wcag_contrast_passes_aa(ratio);
                    format(payload, "{\"wcag_x10\":", ratio, ",\"aa_pass\":", if aa { "true" } else { "false" }, ",\"cvd_r\":");
                    profiler::append_fixed2(payload, out_rgb.x);
                    payload.append(",\"cvd_g\":"); profiler::append_fixed2(payload, out_rgb.y);
                    payload.push('}');
                } else if hid == 42 {
                    // engine.eval_control_rig
                    let gy = clamp(world_ir::prop_f32(line, a0, a1, "ground_y", 0.0), -10.0, 10.0);
                    let tw = clamp(world_ir::prop_f32(line, a0, a1, "twist", 1.2), -3.14, 3.14);
                    var vm = control_rig::ControlRigVm { .. };
                    let b0 = control_rig::add_bone(vm, float3 { 0.0, gy - 0.5, 0.0 }, float3 { 0.0, 0.0, 1.0 }, tw);
                    let b1 = control_rig::add_bone(vm, float3 { 0.0, 1.2, 0.0 }, float3 { 0.0, 0.0, 1.0 }, 0.0);
                    let _ = control_rig::add_op(vm, control_rig::RigOp { op_kind: control_rig::RIG_OP_GROUND_CLAMP, target_bone: b0, param0: gy, weight: 1.0, .. });
                    let _ = control_rig::add_op(vm, control_rig::RigOp { op_kind: control_rig::RIG_OP_TWIST_DIST, target_bone: b1, ref_bone: b0, weight: 0.5, .. });
                    let _ = control_rig::add_op(vm, control_rig::RigOp { op_kind: control_rig::RIG_OP_AIM, target_bone: b1, vec_arg: float3 { 5.0, 1.2, 0.0 }, weight: 1.0, .. });
                    let ops = control_rig::evaluate_rig(vm);
                    format(payload, "{\"ops\":", ops, ",\"foot_y\":");
                    profiler::append_fixed2(payload, vm.bones[b0].pos.y);
                    payload.append(",\"twist_half\":"); profiler::append_fixed2(payload, vm.bones[b1].twist_rad);
                    payload.push('}');
                } else if hid == 43 {
                    // engine.step_debris_pool
                    let bud = clamp(round(world_ir::prop_f32(line, a0, a1, "budget", 4.0)) as i64, 1, 32);
                    let sp = clamp(round(world_ir::prop_f32(line, a0, a1, "spawn", 6.0)) as i64, 1, 32);
                    var dp = debris_sleep::DebrisPool { max_awake_budget: bud, sleep_thresh: 2, .. };
                    for si in sp {
                        let sf: f32 = si;
                        let _ = debris_sleep::spawn_debris(dp, float3 { sf * 0.5, 0.5, 0.0 }, float3 { 0.05, 0.0, 0.0 });
                        let _ = debris_sleep::step_debris_pool(dp, 0.016, 0.25);
                    }
                    let woke = debris_sleep::wake_in_blast_radius(dp, float3 { 0.5, 0.5, 0.0 }, 4.0, 5.0);
                    format(payload, "{\"awake\":", dp.awake_count, ",\"sleeping\":", dp.sleep_count, ",\"woken\":", woke, ",\"budget_ok\":", if dp.awake_count <= bud { "true" } else { "false" }, "}");
                } else if hid == 44 {
                    // engine.eval_attr_aggregator
                    let base_m = clamp(round(world_ir::prop_f32(line, a0, a1, "base", 100000.0)) as i64, 0, 500000);
                    let add_m = clamp(round(world_ir::prop_f32(line, a0, a1, "add", 20000.0)) as i64, -100000, 200000);
                    var agg = attr_aggregator::AttrAggregator { .. };
                    let a0_id = attr_aggregator::define_attr(agg, base_m, 0, 1000000);
                    let _ = attr_aggregator::add_mod(agg, a0_id, 10, attr_aggregator::MOD_ADD, add_m, 0);
                    let _ = attr_aggregator::add_mod(agg, a0_id, 10, attr_aggregator::MOD_MUL_MILLI, 250, 0);
                    let buffed = attr_aggregator::evaluate_attr_milli(agg, a0_id);
                    let rem = attr_aggregator::remove_mods_by_source(agg, 10);
                    let dispelled = attr_aggregator::evaluate_attr_milli(agg, a0_id);
                    format(payload, "{\"buffed_milli\":", buffed, ",\"removed\":", rem, ",\"dispelled_milli\":", dispelled, "}");
                } else if hid == 45 {
                    // engine.gather_rep_graph
                    let bud = clamp(round(world_ir::prop_f32(line, a0, a1, "budget", 4.0)) as i64, 1, 32);
                    let rad = clamp(round(world_ir::prop_f32(line, a0, a1, "radius", 1.0)) as i64, 0, 4);
                    var rg = rep_graph::RepGraph { .. };
                    let _ = rep_graph::register_actor(rg, 1, float3 { 80.0, 0.0, 80.0 }, rep_graph::REP_ALWAYS, 100);
                    let _ = rep_graph::register_actor(rg, 2, float3 { 2.0, 0.0, 2.0 }, rep_graph::REP_SPATIAL, 50);
                    let _ = rep_graph::register_actor(rg, 3, float3 { 3.0, 0.0, 3.0 }, rep_graph::REP_DORMANT, 50);
                    let _ = rep_graph::register_actor(rg, 4, float3 { 95.0, 0.0, 95.0 }, rep_graph::REP_SPATIAL, 50);
                    var out_ids: i64[16] = [0; 16];
                    let sent = rep_graph::gather_for_connection(rg, float3 { 0.0, 0.0, 0.0 }, rad, bud, out_ids[..]);
                    format(payload, "{\"sent\":", sent, ",\"first_id\":", out_ids[0], ",\"second_id\":", out_ids[1], "}");
                } else if hid == 46 {
                    // engine.eval_celestial_sky
                    let se = clamp(world_ir::prop_f32(line, a0, a1, "sun_elev", -15.0), -90.0, 90.0);
                    let kp = clamp(round(world_ir::prop_f32(line, a0, a1, "kp", 7.0)) as i64, 0, 9);
                    var cs = celestial_sky::CelestialState { .. };
                    celestial_sky::eval_celestial_state(se, 500, kp, cs);
                    format(payload, "{\"aurora_milli\":", cs.aurora_milli, ",\"star_vis\":", cs.star_vis_milli, ",\"moon_lux\":");
                    profiler::append_fixed2(payload, cs.moon_lux);
                    payload.push('}');
                } else if hid == 47 {
                    // engine.audit_mesh_uv
                    let hole = round(world_ir::prop_f32(line, a0, a1, "open_hole", 0.0)) as i64;
                    var qm = mesh_uv_check::QaMesh { .. };
                    mesh_uv_check::build_closed_box_qa(qm, float3 { 1.0, 1.0, 1.0 });
                    if hole != 0 { qm.tri_count -= 1; }
                    let _ = mesh_uv_check::auto_unwrap_box_uv_and_tangents(qm);
                    var qr = mesh_uv_check::MeshQaReport { .. };
                    let pass_qa = mesh_uv_check::audit_mesh_topology(qm, qr);
                    format(payload, "{\"passed\":", if pass_qa { "true" } else { "false" },
                           ",\"watertight\":", if qr.watertight { "true" } else { "false" },
                           ",\"boundary\":", qr.boundary_edges, ",\"deg\":", qr.degenerate_tris, "}");
                } else if hid == 48 {
                    // engine.step_audio_ducking
                    let mv = clamp(round(world_ir::prop_f32(line, a0, a1, "max_voices", 2.0)) as i64, 1, 16);
                    let dlg = round(world_ir::prop_f32(line, a0, a1, "dialogue", 1.0)) as i64;
                    var mx = audio_ducking::DuckingMixer { max_voices: mv, .. };
                    let _ = audio_ducking::play_voice_with_steal(mx, 1, 20, 5.0);
                    let _ = audio_ducking::play_voice_with_steal(mx, 2, 40, 5.0);
                    let _ = audio_ducking::play_voice_with_steal(mx, 3, 90, 2.0);
                    let g = audio_ducking::step_sidechain_duck(mx, dlg != 0, 200, 80);
                    format(payload, "{\"active\":", mx.active_voices, ",\"steals\":", mx.steals, ",\"bgm_gain\":", g, "}");
                } else if hid == 49 {
                    // engine.query_asset_registry
                    let req = max(0, round(world_ir::prop_f32(line, a0, a1, "req_tags", 1.0)) as i64);
                    let excl = max(0, round(world_ir::prop_f32(line, a0, a1, "excl_tags", 4.0)) as i64);
                    var ar = asset_registry::AssetRegistry { .. };
                    let _ = asset_registry::register_asset(ar, 1001, asset_registry::ASSET_MESH, 3, 1, 512, 2);
                    let _ = asset_registry::register_asset(ar, 1002, asset_registry::ASSET_MESH, 5, 1, 256, 1);
                    let _ = asset_registry::register_asset(ar, 1003, asset_registry::ASSET_TEX, 1, 1, 1024, 0);
                    var ids: i64[8] = [0; 8];
                    let cnt = asset_registry::query_assets(ar, -1, req, excl, ids[..]);
                    let bkb = asset_registry::bundle_total_kb(ar, 1);
                    format(payload, "{\"found\":", cnt, ",\"first_id\":", ids[0], ",\"bundle_kb\":", bkb, "}");
                } else if hid == 50 {
                    // engine.eval_stream_sources
                    let drone = round(world_ir::prop_f32(line, a0, a1, "drone_on", 1.0)) as i64;
                    var sg = stream_sources::SourceGrid { .. };
                    let _ = stream_sources::add_source(sg, float3 { 0.0, 0.0, 0.0 }, 20.0, 50.0);
                    let s1 = stream_sources::add_source(sg, float3 { 100.0, 0.0, 0.0 }, 20.0, 50.0);
                    let _ = stream_sources::set_source_enabled(sg, s1, drone != 0);
                    let _ = stream_sources::add_cell(sg, float3 { 5.0, 0.0, 0.0 });
                    let _ = stream_sources::add_cell(sg, float3 { 105.0, 0.0, 0.0 });
                    let _ = stream_sources::add_cell(sg, float3 { 500.0, 0.0, 0.0 });
                    let cov = stream_sources::evaluate_streaming_union(sg);
                    format(payload, "{\"covered\":", cov, ",\"full\":", sg.full_count, ",\"hlod\":", sg.hlod_count, "}");
                } else if hid == 51 || hid == 52 {
                    // engine.rdg_inspect / engine.rdg_set_profile
                    var prof_s: u8[>..] = [];
                    let pk = world_ir::find_prop(line, a0, a1, "profile");
                    if pk >= 0 { let _ = world_ir::read_str_val(line, pk, a1, prof_s); }
                    let qbit = if prof_s == "mobile" { rdg_graph::QUALITY_MOBILE }
                               else if prof_s == "desktop" { rdg_graph::QUALITY_DESKTOP }
                               else { ctx.rdg_prof };
                    if hid == 52 { ctx.rdg_prof = qbit; }
                    let rw = clamp(round(world_ir::prop_f32(line, a0, a1, "w", 1280.0)) as i32, 64, 4096);
                    let rh = clamp(round(world_ir::prop_f32(line, a0, a1, "h", 720.0)) as i32, 64, 4096);
                    let hw = max(1, rw / 2); let hh = max(1, rh / 2);
                    var g = rdg_graph::RdgGraph { .. };
                    let r_dep  = rdg_graph::add_resource(g, "depth", rw, rh, 10, 3, 4, true);
                    let r_gbuf = rdg_graph::add_resource(g, "gbuf", rw, rh, 6, 3, 8, false);
                    let r_ao   = rdg_graph::add_resource(g, "gtao", hw, hh, 6, 3, 8, false);
                    let r_gi   = rdg_graph::add_resource(g, "ssgi", hw, hh, 6, 3, 8, false);
                    let r_lit  = rdg_graph::add_resource(g, "lit", rw, rh, 6, 3, 8, false);
                    let r_blm  = rdg_graph::add_resource(g, "bloom", hw, hh, 6, 3, 8, false);
                    let r_dof  = rdg_graph::add_resource(g, "dof", rw, rh, 6, 3, 8, false);
                    let r_dead = rdg_graph::add_resource(g, "dead", rw, rh, 6, 3, 8, false);
                    let r_swp  = rdg_graph::add_resource(g, "swap", rw, rh, 1, 3, 4, true);
                    let p0 = rdg_graph::add_pass(g, "gbuf", rdg_graph::QUALITY_ALL);
                    let _ = rdg_graph::pass_read(g, p0, r_dep); let _ = rdg_graph::pass_write(g, p0, r_gbuf);
                    let p1 = rdg_graph::add_pass(g, "gtao", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
                    let _ = rdg_graph::pass_read(g, p1, r_dep); let _ = rdg_graph::pass_write(g, p1, r_ao);
                    let p2 = rdg_graph::add_pass(g, "ssgi", rdg_graph::QUALITY_DESKTOP, false, rdg_graph::QUEUE_ASYNC_COMPUTE);
                    let _ = rdg_graph::pass_read(g, p2, r_gbuf); let _ = rdg_graph::pass_write(g, p2, r_gi);
                    let p3 = rdg_graph::add_pass(g, "lit", rdg_graph::QUALITY_ALL);
                    let _ = rdg_graph::pass_read(g, p3, r_gbuf); let _ = rdg_graph::pass_read(g, p3, r_ao); let _ = rdg_graph::pass_read(g, p3, r_gi);
                    let _ = rdg_graph::pass_write(g, p3, r_lit);
                    let p4 = rdg_graph::add_pass(g, "bloom", rdg_graph::QUALITY_ALL);
                    let _ = rdg_graph::pass_read(g, p4, r_lit); let _ = rdg_graph::pass_write(g, p4, r_blm);
                    let p5 = rdg_graph::add_pass(g, "dof", rdg_graph::QUALITY_DESKTOP);
                    let _ = rdg_graph::pass_read(g, p5, r_lit); let _ = rdg_graph::pass_write(g, p5, r_dof);
                    let p6 = rdg_graph::add_pass(g, "dead", rdg_graph::QUALITY_ALL);
                    let _ = rdg_graph::pass_read(g, p6, r_lit); let _ = rdg_graph::pass_write(g, p6, r_dead);
                    let p7 = rdg_graph::add_pass(g, "tonemap", rdg_graph::QUALITY_ALL);
                    let _ = rdg_graph::pass_read(g, p7, r_lit); let _ = rdg_graph::pass_read(g, p7, r_blm);
                    if qbit == rdg_graph::QUALITY_DESKTOP { let _ = rdg_graph::pass_read(g, p7, r_dof); }
                    let _ = rdg_graph::pass_write(g, p7, r_swp);
                    var sc = rdg_graph::RdgSchedule { .. };
                    ok = rdg_graph::compile(g, r_swp, qbit, sc);
                    var bl = rdg_graph::RdgBarrierList { .. };
                    let bcnt = rdg_graph::emit_barriers_and_fences(g, sc, bl);
                    let sav = rdg_graph::aliasing_savings_pct(sc.bytes_logical, sc.bytes_physical);
                    format(payload, "{\"profile\":\"", if qbit == rdg_graph::QUALITY_MOBILE { "mobile" } else { "desktop" },
                           "\",\"exec_passes\":", sc.exec_count, ",\"culled\":", sc.culled_passes,
                           ",\"phys_slots\":", sc.phys_count, ",\"savings_pct\":", sav,
                           ",\"barriers\":", bcnt, ",\"cross_fences\":", bl.fence_count, "}");
                } else if hid == 53 {
                    // engine.nanite_stream_stats
                    let slots = clamp(round(world_ir::prop_f32(line, a0, a1, "slots", 2.0)) as i32, 2, 16);
                    var nsp = nanite_stream::NaniteStreamPool { .. };
                    nanite_stream::init(nsp, slots);
                    let r0p = nanite_stream::register_page(nsp, -1, 0, true, 0, 512, float3 { -1.0, -1.0, -1.0 }, float3 { 1.0, 1.0, 1.0 });
                    let l1p = nanite_stream::register_page(nsp, r0p, 1, false, 512, 512, float3 { -1.0, -1.0, -1.0 }, float3 { 1.0, 1.0, 1.0 });
                    let l2p = nanite_stream::register_page(nsp, r0p, 1, false, 1024, 512, float3 { -1.0, -1.0, -1.0 }, float3 { 1.0, 1.0, 1.0 });
                    nanite_stream::begin_frame(nsp);
                    let _ = nanite_stream::resolve_drawable_page(nsp, l1p, 8.0);
                    let _ = nanite_stream::service_faults(nsp, 2);
                    nanite_stream::begin_frame(nsp);
                    let fb = nanite_stream::resolve_drawable_page(nsp, l2p, 12.0);
                    let _ = nanite_stream::service_faults(nsp, 2);
                    format(payload, "{\"evictions\":", nsp.total_evictions,
                           ",\"root_pinned\":", if nsp.pages[r0p].resident_slot >= 0 { "true" } else { "false" },
                           ",\"fallback_page\":", fb, "}");
                } else if hid == 54 {
                    // engine.bake_mesh_sdf
                    let he = clamp(world_ir::prop_f32(line, a0, a1, "half_extent", 2.0), 0.5, 10.0);
                    var m = geometry::MeshData { .. };
                    geometry::build_bevel_box(m, float3 { he, he, he }, 0.1, 1);
                    var atl = mesh_sdf_bake::MdfAtlas { .. };
                    let bi = mesh_sdf_bake::add_baked_mesh(atl, m, 0.25);
                    ok = bi >= 0;
                    let din = if ok { mesh_sdf_bake::sample_brick_local(atl.bricks[bi], float3 { 0.0, 0.0, 0.0 }) } else { 0.0 };
                    let dout = if ok { mesh_sdf_bake::sample_brick_local(atl.bricks[bi], float3 { he * 2.0, 0.0, 0.0 }) } else { 0.0 };
                    format(payload, "{\"brick_idx\":", bi, ",\"digest\":", if ok { atl.bricks[bi].digest } else { 0 }, ",\"d_in\":");
                    profiler::append_fixed2(payload, din);
                    payload.append(",\"d_out\":");
                    profiler::append_fixed2(payload, dout);
                    payload.push('}');
                } else if hid == 55 {
                    // engine.compile_material_glsl
                    let cr = clamp(world_ir::prop_f32(line, a0, a1, "r", 0.2), 0.0, 1.0);
                    let cg = clamp(world_ir::prop_f32(line, a0, a1, "g", 0.8), 0.0, 1.0);
                    let cb = clamp(world_ir::prop_f32(line, a0, a1, "b", 0.9), 0.0, 1.0);
                    var mg = material_graph::Graph { .. };
                    let nc = material_graph::add_node(mg, material_graph::OP_CONST_VEC3, -1, -1, -1, cr, cg, cb);
                    let nf = material_graph::add_node(mg, material_graph::OP_FRESNEL, -1, -1, -1, 2.5, 0.0, 0.0);
                    let nm = material_graph::add_node(mg, material_graph::OP_MUL, nc, nf);
                    let _ = material_graph::add_node(mg, material_graph::OP_OUT_ALBEDO, nc);
                    let _ = material_graph::add_node(mg, material_graph::OP_OUT_EMISSIVE, nm);
                    var glsl: u8[>..] = [];
                    var vhash: u64 = 0;
                    ok = material_graph::compile_to_glsl(mg, glsl, vhash);
                    format(payload, "{\"ok\":", if ok { "true" } else { "false" },
                           ",\"glsl_bytes\":", glsl.len, ",\"variant_hash\":", vhash, "}");
                } else if hid == 56 {
                    // engine.ddc_stats
                    let bkb = clamp(round(world_ir::prop_f32(line, a0, a1, "budget_kb", 256.0)) as i64, 4, 65536);
                    var idx = ddc_cache::DdcIndex { .. };
                    ddc_cache::init(idx, bkb * 1024);
                    let k1 = ddc_cache::make_key(0xABCDEF01, 1, ddc_cache::PLAT_MACOS_ARM64, 0);
                    let _ = ddc_cache::put(idx, k1, 4096, false);
                    let hit = ddc_cache::lookup(idx, k1) >= 0;
                    format(payload, "{\"entries\":", idx.entries.len, ",\"hits\":", idx.hits,
                           ",\"used_bytes\":", idx.used_bytes, ",\"warm_hit\":", if hit { "true" } else { "false" }, "}");
                } else if hid == 57 {
                    // engine.usd_compose_stage
                    let ox = world_ir::prop_f32(line, a0, a1, "override_x", 9.0);
                    var stg = usd_stage::Stage { .. };
                    let ls = usd_stage::add_layer(stg);
                    let lb = usd_stage::add_layer(stg);
                    let _ = usd_stage::add_opinion(stg, usd_stage::LayerOpinion {
                        layer_rank: lb, prim_hash: 77, has_pos: true, pos: float3 { 1.0, 0.0, 0.0 }, has_mat: true, mat_id: 2, ..
                    });
                    let _ = usd_stage::add_opinion(stg, usd_stage::LayerOpinion {
                        layer_rank: ls, prim_hash: 77, has_pos: true, pos: float3 { ox, 2.0, 0.0 }, ..
                    });
                    let cnt = usd_stage::compose(stg);
                    format(payload, "{\"composed_prims\":", cnt, ",\"mat_id\":",
                           if cnt > 0 { stg.composed[0].mat_id } else { -1 }, ",\"pos_x\":");
                    profiler::append_fixed2(payload, if cnt > 0 { stg.composed[0].pos.x } else { 0.0 });
                    payload.push('}');
                } else if hid == 58 {
                    // engine.ofpa_stream_radius
                    let rad = clamp(world_ir::prop_f32(line, a0, a1, "radius", 50.0), 1.0, 2000.0);
                    let r2 = rad * rad;
                    let d1 = length(float3 { 5.0, 0.0, 0.0 });
                    let d2 = length(float3 { 500.0, 0.0, 0.0 });
                    let near_c = (if d1 * d1 <= r2 { 1 } else { 0 }) + (if d2 * d2 <= r2 { 1 } else { 0 });
                    let far_c = 2 - near_c;
                    format(payload, "{\"near_count\":", near_c, ",\"far_hlod\":", far_c, "}");
                } else if hid == 59 {
                    // engine.sculpt_terrain
                    let sx = world_ir::prop_f32(line, a0, a1, "x", 0.0);
                    let sz = world_ir::prop_f32(line, a0, a1, "z", 0.0);
                    let sr = max(0.5, world_ir::prop_f32(line, a0, a1, "radius", 4.0));
                    let sd = clamp(world_ir::prop_f32(line, a0, a1, "delta", 1.5), -10.0, 10.0);
                    var tf = terrain::Field { .. };
                    terrain::init(tf);
                    var touched: i64 = 0;
                    for iz in terrain::GRID {
                        let gz = terrain::grid_z_world(iz);
                        for ix in terrain::GRID {
                            let gx = terrain::grid_x_world(ix);
                            let dist = sqrt((gx - sx) * (gx - sx) + (gz - sz) * (gz - sz));
                            if dist < sr {
                                let t = 1.0 - dist / sr;
                                let idx = terrain::cell_index(ix, iz);
                                tf.heights[idx] = clamp(tf.heights[idx] + sd * t * t * (3.0 - 2.0 * t), terrain::MIN_H, terrain::MAX_H);
                                touched += 1;
                            }
                        }
                    }
                    format(payload, "{\"touched_cells\":", touched, ",\"center_h\":");
                    profiler::append_fixed2(payload, terrain::sample_height(tf, sx, sz));
                    payload.push('}');
                } else if hid == 60 {
                    // engine.motion_match_query
                    let tx = world_ir::prop_f32(line, a0, a1, "target_x", 15.0);
                    var mdb = anim_motion_match::Database { .. };
                    for i in 256 {
                        let _ = anim_motion_match::add_frame(mdb, anim_motion_match::PoseFeature {
                            clip_id: (i / 64) as i32, frame_in_clip: (i % 64) as i32,
                            fut02_pos: float2 { i * 0.1, 0.0 }, fut05_pos: float2 { i * 0.25, 0.0 }, ..
                        });
                    }
                    var acc = anim_motion_match::AccelIndex { .. };
                    anim_motion_match::build_aabb_index(mdb, acc);
                    var mst = anim_motion_match::MatcherState { .. };
                    let best = anim_motion_match::update_accelerated(mdb, acc, mst, anim_motion_match::PoseFeature {
                        fut02_pos: float2 { tx, 0.0 }, fut05_pos: float2 { tx * 2.5, 0.0 }, ..
                    }, 0.016);
                    format(payload, "{\"best_frame\":", best, ",\"pruned_frames\":", acc.last_pruned,
                           ",\"visited_frames\":", acc.last_visited, "}");
                } else if hid == 61 {
                    // engine.fabrik_solve
                    let tx = world_ir::prop_f32(line, a0, a1, "tx", 0.8);
                    let ty = world_ir::prop_f32(line, a0, a1, "ty", 0.9);
                    var j: float3[4] = [
                        float3 { 0.0, 0.0, 0.0 }, float3 { 0.0, 0.5, 0.0 },
                        float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 1.5, 0.0 },
                    ];
                    let err = anim_inertial::solve_fabrik_chain(j[..], float3 { tx, ty, 0.0 }, float3 { 0.0, 0.8, 1.0 }, 12);
                    format(payload, "{\"err_mm\":");
                    profiler::append_fixed2(payload, err * 1000.0);
                    payload.push('}');
                } else if hid == 62 {
                    // engine.net_secure_status
                    let ncli = clamp(round(world_ir::prop_f32(line, a0, a1, "clients", 64.0)) as i64, 1, 64);
                    var sw = dedicated_server::ServerWorld { .. };
                    var ss = net_secure_session::ServerSessions { .. };
                    dedicated_server::init(sw, 60, ncli);
                    for cid in ncli {
                        let _ = dedicated_server::join_client(sw, ss, cid, 1000 + (cid as u64), 0x11223344, 0x55667788, float3 { 0.0, 0.0, 0.0 });
                    }
                    var pkt: u8[>..] = [];
                    var out_p: u8[>..] = [];
                    var c0 = ss.clients[0];
                    let _ = net_secure_session::seal_packet(c0, "PING", pkt);
                    let ok1 = net_secure_session::open_packet(ss.clients[0], pkt[..], out_p);
                    let ok_rep = net_secure_session::open_packet(ss.clients[0], pkt[..], out_p);
                    let ep = net_secure_session::begin_seamless_travel(ss);
                    format(payload, "{\"clients\":", ss.active_count,
                           ",\"auth_ok\":", if ok1 { "true" } else { "false" },
                           ",\"replay_blocked\":", if !ok_rep { "true" } else { "false" },
                           ",\"epoch\":", ep, "}");
                } else if hid == 63 {
                    // engine.sky_lut_eval
                    let alt = clamp(world_ir::prop_f32(line, a0, a1, "alt_km", 0.5), 0.0, 80.0);
                    let cz = clamp(world_ir::prop_f32(line, a0, a1, "cos_z", 0.5), -0.2, 1.0);
                    let ap = sky_lut::AtmosphereParams { .. };
                    let tr = sky_lut::eval_transmittance_cpu(ap, alt, cz);
                    let ph = sky_lut::cloud_dual_phase(cz);
                    payload.append("{\"trans_r\":"); profiler::append_fixed2(payload, tr.x);
                    payload.append(",\"trans_g\":"); profiler::append_fixed2(payload, tr.y);
                    payload.append(",\"trans_b\":"); profiler::append_fixed2(payload, tr.z);
                    payload.append(",\"cloud_phase\":"); profiler::append_fixed2(payload, ph);
                    payload.push('}');
                } else if hid == 64 {
                    // engine.crash_diag_export
                    var cr = crash_report::Report { .. };
                    crash_report::set_context(cr, "kx_mcp", "diag", 1048576, 123);
                    crash_report::record_breadcrumb(cr, 1, 10, "rdg_compile");
                    crash_report::record_breadcrumb(cr, 2, 20, "frame_submit");
                    var jout: u8[>..] = [];
                    crash_report::export_json(cr, "audit", jout);
                    format(payload, "{\"json_bytes\":", jout.len, ",\"breadcrumbs\":", cr.count, "}");
                } else if hid == 65 {
                    // engine.cook_project
                    let psz = clamp(round(world_ir::prop_f32(line, a0, a1, "payload_bytes", 1024.0)) as i64, 64, 8192);
                    var cg = asset_cooker::CookGraph { .. };
                    let a0c = asset_cooker::add_asset(cg, 1, asset_cooker::ASSET_SCENE, 1024, true, true);
                    let a1c = asset_cooker::add_asset(cg, 2, asset_cooker::ASSET_MESH, 4096, true, false);
                    let _ = asset_cooker::add_asset(cg, 3, asset_cooker::ASSET_TEX, 8192, true, false);
                    let _ = asset_cooker::add_dep(cg, a0c, a1c);
                    let rep = asset_cooker::analyze_and_treeshake(cg);
                    var raw: u8[>..] = [];
                    for i in psz { raw.push(((i % 16) + 65) as u8); }
                    var lz: u8[>..] = [];
                    let _ = compress_lz::compress(raw[..], lz);
                    var lm = patch_manifest::Manifest { build_version: 1, .. };
                    var rm = patch_manifest::Manifest { build_version: 2, .. };
                    let _ = patch_manifest::add_chunk(rm, 1, 2, lz.len, patch_manifest::fnv1a_64(lz[..]));
                    var ps = patch_manifest::PatchSession { .. };
                    let _ = patch_manifest::begin_patch(ps, lm, rm);
                    let _ = patch_manifest::stage_chunk_verify(ps, rm, 1, lz[..]);
                    let _ = patch_manifest::commit_or_rollback(ps);
                    format(payload, "{\"reachable\":", rep.reachable_count, ",\"pruned\":", rep.pruned_count,
                           ",\"lz_bytes\":", lz.len, ",\"patch_ver\":", ps.active_version, "}");
                }

                if ok { reg.calls_ok += 1; } else { reg.calls_fail += 1; }
                wrap_tool_text_result(id_buf, payload, !ok, out_resp);
                return true;
            }
        }
    }
    return handle_rpc_line_v2(line, reg, treg, ui_tree, w, bp, prof, vis, eqs, out_resp, StepFn, ExtraToolFn);
}
