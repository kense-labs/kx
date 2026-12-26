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
import engine.domain.post_volume;
import engine.domain.time_of_day;
import engine.domain.ballistics;
import engine.domain.gas_abilities;
import engine.domain.squad_tactics;
import engine.domain.patch_manifest;
import engine.domain.gameplay_meta;
import engine.domain.physics_ccd;
import engine.domain.het_volume;
import engine.domain.restir_lights;
import engine.domain.usd_ascii;
import engine.domain.ai_scene_diff;
import engine.domain.asset_stream;
import engine.domain.audio_stream;
import engine.domain.ai_director;
import engine.domain.substrate_slab;
import engine.domain.anim_dynamics;
import engine.domain.gameplay_cues;
import engine.domain.movie_queue;
import engine.domain.post_accessibility;
import engine.domain.control_rig;
import engine.domain.debris_sleep;
import engine.domain.attr_aggregator;
import engine.domain.celestial_sky;
import engine.domain.mesh_uv_check;
import engine.domain.audio_ducking;
import engine.domain.asset_registry;
import engine.domain.world_ir;
import engine.domain.rdg_graph;
import engine.domain.mesh_sdf_bake;
import engine.domain.sky_lut;
import engine.domain.gameplay_tick;
import engine.domain.async_io_ring;
import engine.domain.dedicated_server;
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
    agent_protocol::register_ue5_ai_tools(reg);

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
    let _ = type_registry::register_struct(treg, "ColorGradeParams", post_volume::ColorGradeParams { .. });
    let _ = type_registry::register_struct(treg, "TimeOfDayClock", time_of_day::Clock { .. });
    let _ = type_registry::register_struct(treg, "SkyState", time_of_day::SkyState { .. });
    let _ = type_registry::register_struct(treg, "BallisticMaterial", ballistics::BallisticMaterial { .. });
    let _ = type_registry::register_struct(treg, "Projectile", ballistics::Projectile { .. });
    let _ = type_registry::register_struct(treg, "AbilitySpec", gas_abilities::AbilitySpec { .. });
    let _ = type_registry::register_struct(treg, "CoverPoint", squad_tactics::CoverPoint { .. });
    let _ = type_registry::register_struct(treg, "ChunkDesc", patch_manifest::ChunkDesc { .. });
    let _ = type_registry::register_struct(treg, "AchievementDef", gameplay_meta::AchievementDef { .. });
    let _ = type_registry::register_struct(treg, "CcdBody", physics_ccd::CcdBody { .. });
    let _ = type_registry::register_struct(treg, "TimeOfDaySpec", world_ir::TimeOfDaySpec { .. });
    let _ = type_registry::register_struct(treg, "PostVolumeSpec", world_ir::PostVolumeSpec { .. });
    let _ = type_registry::register_struct(treg, "AbilityDefSpec", world_ir::AbilityDefSpec { .. });
    let _ = type_registry::register_struct(treg, "QuestObjSpec", world_ir::QuestObjSpec { .. });
    let _ = type_registry::register_struct(treg, "HetVolumeSpec", het_volume::HetVolumeSpec { .. });
    let _ = type_registry::register_struct(treg, "Reservoir", restir_lights::Reservoir { .. });
    let _ = type_registry::register_struct(treg, "PointLight", restir_lights::PointLight { .. });
    let _ = type_registry::register_struct(treg, "DiffEntry", ai_scene_diff::DiffEntry { .. });
    let _ = type_registry::register_struct(treg, "StreamPage", asset_stream::StreamPage { .. });
    let _ = type_registry::register_struct(treg, "DirectorState", ai_director::DirectorState { .. });
    let _ = type_registry::register_struct(treg, "TuneResult", ai_director::TuneResult { .. });
    let _ = type_registry::register_struct(treg, "AdpcmCodecState", audio_stream::AdpcmCodecState { .. });
    let _ = type_registry::register_struct(treg, "SlabSpec", substrate_slab::SlabSpec { .. });
    let _ = type_registry::register_struct(treg, "ChainBone", anim_dynamics::ChainBone { .. });
    let _ = type_registry::register_struct(treg, "CueSlot", gameplay_cues::CueSlot { .. });
    let _ = type_registry::register_struct(treg, "RenderJob", movie_queue::RenderJob { .. });
    let _ = type_registry::register_struct(treg, "AccessProfile", post_accessibility::AccessProfile { .. });
    let _ = type_registry::register_struct(treg, "RigOp", control_rig::RigOp { .. });
    let _ = type_registry::register_struct(treg, "DebrisBody", debris_sleep::DebrisBody { .. });
    let _ = type_registry::register_struct(treg, "AttrMod", attr_aggregator::AttrMod { .. });
    let _ = type_registry::register_struct(treg, "CelestialState", celestial_sky::CelestialState { .. });
    let _ = type_registry::register_struct(treg, "MeshQaReport", mesh_uv_check::MeshQaReport { .. });
    let _ = type_registry::register_struct(treg, "VoiceSlot", audio_ducking::VoiceSlot { .. });
    let _ = type_registry::register_struct(treg, "AssetMeta", asset_registry::AssetMeta { .. });
    let _ = type_registry::register_struct(treg, "RdgResource", rdg_graph::RdgResource { .. });
    let _ = type_registry::register_struct(treg, "MdfBrick", mesh_sdf_bake::MdfBrick { .. });
    let _ = type_registry::register_struct(treg, "AtmosphereParams", sky_lut::AtmosphereParams { .. });
    let _ = type_registry::register_struct(treg, "TickFrame", gameplay_tick::TickFrame { .. });
    let _ = type_registry::register_struct(treg, "IoSlot", async_io_ring::IoSlot { .. });
    let _ = type_registry::register_struct(treg, "ReplicatedActor", dedicated_server::ReplicatedActor { .. });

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

    var ai_world = world_ir::World { .. };
    var ai_ctx = agent_server::EngineAiContext { .. };
    let _ = world_ir::parse_world("{\"title\":\"kx_mcp_default\",\"cameras\":[{\"name\":\"main\",\"pos\":[0,2,6],\"target\":[0,1,0]}],\"quests\":[{\"id\":1,\"prereq\":-1,\"target\":1},{\"id\":2,\"prereq\":0,\"target\":1}]}", ai_world);
    var line: u8[>..] = [];
    var resp: u8[>..] = [];
    while read_line(line) {
        if line.len > 0 {
            if agent_server::handle_rpc_line_v3(
                line, reg, treg, ui_tree, ai_world, ai_ctx, w, bp, prof, vis, eqs, resp, daemon_step, daemon_extra_tool
            ) {
                print(resp);
                flush_stdout();
            }
        }
        line.clear();
    }
}
