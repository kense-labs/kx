// End-to-end KRun smoke test for KX's Engine-Level Native MCP JSON-RPC 2.0 Server.
import std;
import vec;
import engine.domain.ecs;
import engine.domain.snapshot;
import engine.domain.profiler;
import engine.domain.ai_grid;
import engine.domain.ai_eqs;
import engine.domain.agent_protocol;
import engine.domain.type_registry;
import engine.domain.ui_control;
import engine.domain.world_ir;
import engine.interfaces.agent_server;

struct DemoMcpComponent {
    mass:    f32  = 10.0,
    enabled: bool = true,
}

fn demo_step(n: i64, w: ecs::World&) {
    for _i in n {
        w.tick += 1;
        let v = ecs::get(w, 1, 0);
        ecs::put(w, 1, 0, v.x + 1, v.y + 10);
    }
}

fn no_extra(hid: i32, line: const u8[:], a0: i64, a1: i64, out: u8[>..]&) -> bool {
    let _ = hid; let _ = line; let _ = a0; let _ = a1;
    out.append("{\"error\":\"unhandled\"}");
    return false;
}

fn contains(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len == 0 { return true; }
    if hay.len < needle.len { return false; }
    for i in hay.len - needle.len + 1 {
        if hay[i..i + needle.len] == needle { return true; }
    }
    return false;
}

fn main() {
    var reg = agent_protocol::ToolRegistry { .. };
    agent_protocol::register_core_engine_tools(reg);
    var w = ecs::World { .. };
    let e = ecs::spawn(w);
    ecs::put(w, e, 0, 100, 0);
    var bp = snapshot::BranchPool { .. };
    var prof = profiler::Tracker { .. };
    profiler::record(prof, profiler::FrameSample { total_ms: 8.5, render_ms: 4.2, upload_count: 1, .. });
    var vis = ai_grid::VisibilityGrid { .. };
    assert(ai_grid::vis_init(vis, 32, 32, 1.0, 0.0, 0.0));
    for z in 4..28 { ai_grid::vis_set_occluder(vis, 12, z, 5.0); }
    var eqs = ai_eqs::QueryResult { .. };
    var resp: u8[>..] = [];

    // 1. initialize
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "\"kx-engine\"") && contains(resp, "\"2024-11-05\""));

    // 2. tools/list
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "engine.tx_begin") && contains(resp, "engine.eqs_query"));

    // 3. Dry-Run Transaction: tx_begin -> step_sim(5) -> verify state changed -> tx_rollback -> exact restore!
    let h0 = snapshot::state_hash(w);
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.tx_begin\",\"arguments\":{}}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "dry_running") && contains(resp, "\"isError\":false"));

    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.step_sim\",\"arguments\":{\"ticks\":5}}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(w.tick == 5 && ecs::get(w, 1, 0).x == 105 && snapshot::state_hash(w) != h0);

    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.tx_rollback\",\"arguments\":{}}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "rolled_back") && w.tick == 0 && ecs::get(w, 1, 0).x == 100 && snapshot::state_hash(w) == h0);

    // 4. Live EQS spatial query over MCP
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.eqs_query\",\"arguments\":{\"center\":[12.0,0.0,16.0],\"radius\":6.0,\"observer\":[8.0,1.5,16.0],\"prefer_occluded\":true}}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "best_idx") && !contains(resp, "best_idx\\\":-1"));

    // 5. Inspect profiler metrics over MCP
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.inspect_metrics\",\"arguments\":{}}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "upload_count") && contains(resp, "p95_ms"));

    // 6. V2 MCP Tools: TypeRegistry (ClassDB), Control UI Layout Audit & Surface Shader Sandbox
    var treg = type_registry::Registry { .. };
    let demo_c = DemoMcpComponent { .. };
    assert(type_registry::register_struct(treg, "DemoMcpComponent", demo_c) == 0);
    var ui_tree = ui_control::Tree { .. };
    let ur = ui_control::reset(ui_tree);
    let _ = ui_control::add_control(ui_tree, ur, "hud_panel", ui_control::Control {
        kind: ui_control::CTRL_PANEL, anchor_l: 0.02, anchor_t: 0.02, anchor_r: 0.30, anchor_b: 0.14, ..
    });

    assert(agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.list_types\",\"arguments\":{}}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "DemoMcpComponent"));

    assert(agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.type_schema\",\"arguments\":{\"type\":\"DemoMcpComponent\"}}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "mass") && contains(resp, "enabled"));

    assert(agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.audit_ui\",\"arguments\":{\"width\":1280,\"height\":720}}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "out_of_bounds\\\":0") && contains(resp, "sibling_overlap\\\":0"));

    assert(agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.compile_surface_shader\",\"arguments\":{\"snippet\":\"OUT.albedo = vec3(1.0);\"}}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "ok\\\":true"));

    assert(agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.compile_surface_shader\",\"arguments\":{\"snippet\":\"layout(set=0) uniform X { int a; };\"}}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "\"isError\":true"));

    assert(reg.calls_ok == 9 && reg.calls_fail == 1);

    // 7. Adversarial JSON-RPC 2.0 hardening checks (id injection, notifications, non-object params, escaped world_json)
    // 7a. Injected id ("id":1,"pwn":true) must NOT produce forged extra top-level JSON fields!
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"pwn\":true,\"method\":\"ping\"}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "\"id\":1,") && !contains(resp, "pwn"));
    // Malformed id value (object/array/garbage) must be rejected cleanly
    assert(!agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":{\"bad\":1},\"method\":\"ping\"}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    // 7b. JSON-RPC notifications (missing id) must return false without emitting invalid "id":,
    assert(!agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(!agent_server::handle_rpc_line_v2(
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\",\"params\":{}}",
        reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    // 7c. Non-object params on tools/call must fail closed with JSON-RPC -32602
    assert(agent_server::handle_rpc_line(
        "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"tools/call\",\"params\":123}",
        reg, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "-32602"));
    // 7d. V3 engine.load_world_ir must unescape standard JSON-encoded world_json strings!
    agent_protocol::register_ue5_ai_tools(reg);
    var v3_world = world_ir::World { .. };
    var v3_ctx = agent_server::EngineAiContext { .. };
    assert(!agent_server::handle_rpc_line_v3(
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
        reg, treg, ui_tree, v3_world, v3_ctx, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(agent_server::handle_rpc_line_v3(
        "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"tools/call\",\"params\":{\"name\":\"engine.load_world_ir\",\"arguments\":{\"world_json\":\"{\\\"meshes\\\":[{\\\"name\\\":\\\"b\\\",\\\"kind\\\":\\\"box\\\"}],\\\"materials\\\":[{\\\"name\\\":\\\"m\\\"}],\\\"nodes\\\":[{\\\"id\\\":\\\"n1\\\",\\\"mesh\\\":\\\"b\\\",\\\"material\\\":\\\"m\\\",\\\"pos\\\":[1,2,3]}]}\"}}}",
        reg, treg, ui_tree, v3_world, v3_ctx, w, bp, prof, vis, eqs, resp, demo_step, no_extra));
    assert(contains(resp, "loaded\\\":true") && v3_ctx.loaded && v3_world.nodes.len == 1);

    print("ok mcp-smoke (initialize, tools/list, dry-run tx_begin/step_sim/tx_rollback exact hash, eqs_query, inspect_metrics, list_types, type_schema, audit_ui, surface_shader, adversarial JSON-RPC hardening)");
}
