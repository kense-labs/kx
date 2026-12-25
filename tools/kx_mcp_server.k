// Standalone KX Engine MCP JSON-RPC 2.0 Stdio Server (Game-Agnostic AI-Native Daemon).
// Exposes all 11 core V1+V2 MCP tools over newline-delimited stdin/stdout JSON-RPC 2.0:
// initialize, tools/list, engine.inspect_world, engine.step_sim, engine.tx_begin/commit/rollback,
// engine.eqs_query, engine.inspect_metrics, engine.list_types, engine.type_schema,
// engine.audit_ui, and engine.compile_surface_shader.
import std;
import os;
import vec;
import engine.domain.ecs;
import engine.domain.snapshot;
import engine.domain.profiler;
import engine.domain.ai_grid;
import engine.domain.ai_eqs;
import engine.domain.agent_protocol;
import engine.domain.type_registry;
import engine.domain.ui_control;
import engine.interfaces.agent_server;

struct TransformMeta {
    x: f32 = 0.0,
    y: f32 = 0.0,
    z: f32 = 0.0,
}

struct AgentStateMeta {
    entity_id: i64  = 0,
    hp:        f32  = 100.0,
    alive:     bool = true,
}

fn daemon_step(ticks: i64, w: ecs::World&) {
    for _t in ticks {
        for id in 1..w.entities.len {
            if !w.entities[id].alive { continue; }
            if ecs::has(w, id, 0) && ecs::has(w, id, 1) {
                let p = ecs::get(w, id, 0);
                let v = ecs::get(w, id, 1);
                ecs::put(w, id, 0, p.x + v.x, p.y + v.y);
            }
        }
        ecs::flush(w);
        w.tick += 1;
    }
}

fn daemon_extra_tool(_hid: i32, _line: const u8[:], _a0: i64, _a1: i64, _out: u8[>..]&) -> bool {
    return false;
}

fn main() {
    var reg = agent_protocol::ToolRegistry { .. };
    agent_protocol::register_core_engine_tools(reg);

    var w = ecs::World { .. };
    let e1 = ecs::spawn(w);
    ecs::put(w, e1, 0, 2, 3);
    ecs::put(w, e1, 1, 1, 0);
    ecs::flush(w);

    var bp = snapshot::BranchPool { .. };
    var prof = profiler::Tracker { .. };
    profiler::record(prof, profiler::FrameSample { total_ms: 4.2, render_ms: 3.6, upload_count: 1, .. });

    var vis = ai_grid::VisibilityGrid { .. };
    let _ = ai_grid::vis_init(vis, 32, 32, 2.0, -32.0, -32.0);
    ai_grid::vis_set_occluder(vis, 16, 16, 2.5);
    var eqs = ai_eqs::QueryResult { .. };

    var treg = type_registry::Registry { .. };
    let tm = TransformMeta { .. };
    let am = AgentStateMeta { .. };
    let _ = type_registry::register_struct(treg, "TransformMeta", tm);
    let _ = type_registry::register_struct(treg, "AgentStateMeta", am);

    var ui_tree = ui_control::Tree { .. };
    let root = ui_control::reset(ui_tree);
    let top = ui_control::add_control(ui_tree, root, "hud_bar", ui_control::Control {
        kind: ui_control::CTRL_HBOX, anchor_l: 0.0, anchor_t: 0.0, anchor_r: 1.0, anchor_b: 0.08,
        padding: 6.0, gap: 6.0, ..
    });
    let _ = ui_control::add_control(ui_tree, top, "btn_run", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });
    let _ = ui_control::add_control(ui_tree, top, "btn_reset", ui_control::Control {
        kind: ui_control::CTRL_BUTTON, flex: 1.0, focusable: true, ..
    });

    var line: u8[>..] = [];
    var resp: u8[>..] = [];
    while read_line(line) {
        if line.len > 0 {
            if agent_server::handle_rpc_line_v2(
                line, reg, treg, ui_tree, w, bp, prof, vis, eqs, resp, daemon_step, daemon_extra_tool
            ) {
                print(resp);
                flush_stdout();
            }
        }
        line.clear();
    }
}
