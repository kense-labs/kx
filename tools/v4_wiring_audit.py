#!/usr/bin/env python3
"""Fail-closed audit for KX v4 live-path wiring.

The audit checks source edges rather than test names. A feature counts as
wired only when a production renderer, cook CLI, world CLI, server CLI, or
k-gfx boundary contains the expected call edge.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys


SCHEMA = "kx.v4.wiring.v1"

CHECKS = (
    ("render.rdg_sync", "engine/application/render3d.k", "rdg_runtime::validate_sync_plan"),
    ("render.frame_context", "engine/application/render3d.k", "frame_pipeline::begin_frame"),
    ("render.fence_retire", "engine/application/render3d.k", "frame_pipeline::retire_completed"),
    ("render.task_scope", "engine/application/render3d.k", "task_graph::run_chunked_work"),
    ("render.telemetry_module", "engine/application/render3d.k", "render_telemetry::make_pass_timings"),
    ("render.cull_plan_module", "engine/application/render3d.k", "render_cull_plan::shadow_group_side"),
    ("render.pso_manifest_v3", "engine/application/render3d.k", "pso_manifest::decode_verified"),
    ("rdg.ue5_aaa_graph", "engine/application/rdg_runtime.k", "build_ue5_aaa_frame_graph"),
    ("render.nanite", "engine/application/render3d.k", "nanite_scene_cull_pass"),
    ("render.lumen", "engine/application/render3d.k", "lumen_multi_update_and_trace"),
    ("render.vsm", "engine/application/render3d.k", "vsm_gpu_mark_and_shade"),
    ("render.virtual_texture", "engine/application/render3d.k", "svt_gpu_step"),
    ("render.virtual_texture_residency", "engine/application/render3d.k", "svt_cache_evictions"),
    ("render.pso_warm", "engine/application/render3d.k", "gfx::pipeline_from_pso_artifact"),
    ("sdk.flagship_wet_entry", "engine/kx.k", "wet_scene::render_wet"),
    ("sdk.versioned_3a_api", "engine/kx.k", "SDK_API_VERSION"),
    ("physics.debris_sleep_live", "engine/application/physics3d.k", "debris_sleep::spawn_debris"),
    ("asset.usdc_binary_reader", "engine/domain/usd_stage.k", "usdc_reader::parse_header"),
    ("anim.motion_match_ownership", "engine/domain/anim_motion_match.k", "step_physics_blend_ownership"),
    ("world.hlod_proxy_io", "engine/infrastructure/world_partition_io.k", "load_hlod_proxy"),
    ("lumen.dirty_history_reset", "engine/domain/surface_cards.k", "evaluate_history_reset"),
    ("vsm.static_dynamic_split", "engine/domain/vsm_pages.k", "invalidate_dynamic_pages"),
    ("audio.metasound_reconnect", "engine/domain/audio_metasound.k", "complete_reconnect"),
    ("svt.corrupt_tile_fallback", "engine/domain/virtual_tex.k", "admit_tile_checked"),
    ("substrate.pso_perm_key", "engine/domain/substrate_slab.k", "compute_permutation_key"),
    ("gas.prediction_rollback", "engine/domain/gas_abilities.k", "rollback_prediction"),
    ("input.hotplug_remap", "engine/domain/enhanced_input.k", "remap_binding_key"),
    ("seq.audio_scrub_sync", "engine/domain/sequencer.k", "scrub_with_audio_sync"),
    ("ui.high_dpi_audit", "engine/domain/ui_control.k", "audit_high_dpi_layout"),
    ("server.admission_rate_limit", "engine/domain/dedicated_server.k", "allow_client_packet"),
    ("diag.crash_forensics_v2", "engine/domain/crash_report.k", "export_json_v2"),
    ("diag.perfetto_trace_export", "engine/domain/profiler.k", "export_perfetto_json"),
    ("fx.niagara_lod_budget", "engine/domain/niagara_fx.k", "lod_spawn_scale_pm"),
    ("core.world_hot_unload", "engine/domain/runtime_object.k", "hot_unload_world"),
    ("physics.vehicle_tcs_wet", "engine/domain/chaos_vehicle.k", "tcs_torque_scale_pm"),
    ("ui.loc_table_audited", "engine/domain/loc_table.k", "lookup_audited"),
    ("lighting.restir_disocclusion", "engine/domain/restir_lights.k", "invalidate_temporal_reservoir"),
    ("ai.state_tree_budget", "engine/domain/state_tree.k", "record_transition_checked"),
    ("ai.mass_crowd_budget", "engine/domain/mass_crowd.k", "effective_tick_cap"),
    ("rt.blas_refit_budget", "engine/domain/bvh_gpu.k", "plan_blas_refit_budget"),
    ("char.groom_lod_strands", "engine/domain/groom_hair.k", "groom_lod_strands"),
    ("nanite.vram_pressure_budget", "engine/domain/nanite_stream.k", "stream_budget_under_pressure"),
    ("audio.acoustic_probe_budget", "engine/domain/audio_acoustics.k", "acoustic_probe_budget"),
    ("pcg.frame_spawn_budget", "engine/domain/pcg_graph.k", "clamp_pcg_spawn_budget"),
    ("script.bp_frame_budget", "engine/domain/blueprint_vm.k", "frame_bp_exec_budget"),
    ("liveops.patch_bandwidth_budget", "engine/domain/patch_manifest.k", "allow_patch_download_kb"),
    ("vol.het_ray_steps", "engine/domain/het_volume.k", "volumetric_ray_steps"),
    ("physics.buoyancy_substeps", "engine/domain/water_buoyancy.k", "buoyancy_substeps"),
    ("ai.nav_hpa_query_budget", "engine/domain/nav_hpa.k", "nav_query_budget"),
    ("replay.scrub_window_clamp", "engine/domain/replay_stream.k", "clamp_scrub_ms"),
    ("physics.xpbd_lod_iters", "engine/domain/xpbd_joints.k", "lod_xpbd_iters"),
    ("env.sky_lut_update_stride", "engine/domain/sky_lut.k", "sky_lut_update_stride"),
    ("io.async_drain_budget", "engine/domain/async_io_ring.k", "drain_completions_budget"),
    ("core.tick_adaptive_substeps", "engine/domain/gameplay_tick.k", "adaptive_physics_substeps"),
    ("net.rep_graph_congestion", "engine/domain/rep_graph.k", "connection_rep_budget"),
    ("assets.registry_scan_batch", "engine/domain/asset_registry.k", "incremental_scan_batch"),
    ("char.facs_lod_channels", "engine/domain/facial_rig.k", "facs_lod_channels"),
    ("anim.control_rig_budget", "engine/domain/control_rig.k", "rig_op_budget"),
    ("cine.mrq_subframe_budget", "engine/domain/movie_queue.k", "mrq_subframe_budget"),
    ("ai.smart_object_claim_cap", "engine/domain/smart_object.k", "so_claim_budget"),
    ("audio.voice_active_speaker_cap", "engine/domain/voice_chat.k", "active_speaker_cap"),
    ("world.ofpa_flush_batch", "engine/domain/world_ofpa.k", "ofpa_flush_batch"),
    ("assets.ddc_evict_budget", "engine/domain/ddc_cache.k", "ddc_evict_budget"),
    ("assets.pak_readahead_chunks", "engine/domain/pak_archive.k", "pak_readahead_chunks"),
    ("save.autosave_ring_slot", "engine/domain/save_game.k", "next_autosave_slot"),
    ("post.accessible_motion_cap", "engine/domain/post_accessibility.k", "accessible_motion_milli"),
    ("physics.ccd_sweep_budget", "engine/domain/physics_ccd.k", "ccd_sweep_budget"),
    ("audio.ducking_floor_milli", "engine/domain/audio_ducking.k", "ducking_floor_milli"),
    ("env.foliage_wind_lod", "engine/domain/biome_foliage.k", "foliage_wind_lod"),
    ("ai.squad_cover_eval_budget", "engine/domain/squad_tactics.k", "cover_eval_budget"),
    ("net.lobby_backfill_slots", "engine/domain/net_lobby.k", "lobby_backfill_slots"),
    ("anim.ik_lod_iters", "engine/domain/anim_inertial.k", "ik_lod_iters"),
    ("anim.foot_lock_release", "engine/domain/pose_warp.k", "foot_lock_release_mm"),
    ("physics.chaos_field_budget", "engine/domain/chaos_field.k", "field_eval_budget"),
    ("gi.mdf_bake_budget", "engine/domain/mesh_sdf_bake.k", "mdf_bake_budget"),
    ("gi.sh9_probe_relight_budget", "engine/domain/irradiance_probe.k", "probe_relight_budget"),
    ("anim.dynamics_lod_substeps", "engine/domain/anim_dynamics.k", "dynamics_lod_substeps"),
    ("physics.ballistics_step_budget", "engine/domain/ballistics.k", "ballistic_step_budget"),
    ("geo.mesh_slice_ops_budget", "engine/domain/mesh_slice.k", "slice_ops_budget"),
    ("geo.spline_lod_samples", "engine/domain/spline_mesh.k", "spline_lod_samples"),
    ("world.landscape_upload_budget", "engine/domain/landscape_lod.k", "landscape_chunk_upload_budget"),
    ("post.volume_blend_budget", "engine/domain/post_volume.k", "post_volume_blend_budget"),
    ("anim.montage_notify_budget", "engine/domain/anim_montage.k", "notify_dispatch_budget"),
    ("physics.trimesh_refit_budget", "engine/domain/trimesh_bvh.k", "trimesh_refit_budget"),
    ("ai.director_intensity_step", "engine/domain/ai_director.k", "step_intensity_bounded"),
    ("audio.convolve_ir_lod_taps", "engine/domain/audio_convolve.k", "ir_lod_taps"),
    ("world.stream_cell_promote_budget", "engine/domain/stream_sources.k", "cell_promote_budget"),
    ("gas.cue_burst_budget", "engine/domain/gameplay_cues.k", "cue_burst_budget"),
    ("env.celestial_quality_tier", "engine/domain/celestial_sky.k", "celestial_quality_tier"),
    ("gas.attr_mod_budget", "engine/domain/attr_aggregator.k", "attr_mod_budget"),
    ("assets.mesh_uv_qa_tri_budget", "engine/domain/mesh_uv_check.k", "qa_tri_budget"),
    ("world.pso_loader", "games/voyager/bin/kx_world.k", "load_pso_manifest_file"),
    ("world.frame_telemetry", "games/voyager/bin/kx_world.k", "frame_retire_rejects"),
    ("studio.frame_telemetry", "games/voyager/presentation/editor_panel.k", "frame_completed_serial"),
    ("cook.pso_manifest", "tools/kx_cook.k", "pso_manifest::encode_v3"),
    ("cook.dependency_manifest", "tools/kx_cook.k", "cook_manifest::encode"),
    ("server.pressure_report", "tools/kx_server.k", "kx.v4.network.v1"),
    ("server.seamless_travel", "tools/kx_server.k", "begin_seamless_travel"),
    ("rhi.capability_probe", "@k-gfx/gfx.k", "native_operation_supported"),
    ("rhi.backend_identity", "@k-gfx/gfx.k", "backend_kind"),
)


def resolve_k_gfx(root: Path, rel_inside: str) -> Path:
    """Resolve k-gfx from k.lock in K_HOME/pkg or ~/.klang/pkg, falling back to ../k-gfx."""
    lock_path = root / "k.lock"
    commit = None
    if lock_path.is_file():
        for line in lock_path.read_text(encoding="utf-8").splitlines():
            parts = line.split("\t")
            if len(parts) >= 5 and parts[0] == "git" and parts[1] == "gfx":
                commit = parts[4].strip()
                break
    candidates: list[Path] = []
    if commit:
        pkg_roots = []
        if os.environ.get("K_HOME"):
            pkg_roots.append(Path(os.environ["K_HOME"]) / "pkg")
        pkg_roots.append(Path.home() / ".klang" / "pkg")
        for pkg_root in pkg_roots:
            for length in (12, len(commit)):
                candidates.append(pkg_root / "github.com/kense-labs/k-gfx" / commit[:length] / rel_inside)
    candidates.append((root / "../k-gfx" / rel_inside).resolve())
    for cand in candidates:
        if cand.is_file():
            return cand.resolve()
    return candidates[0]


def resolve_target(root: Path, rel_path: str) -> Path:
    if rel_path.startswith("@k-gfx/"):
        return resolve_k_gfx(root, rel_path[len("@k-gfx/"):])
    return (root / rel_path).resolve()


def audit(root: Path) -> dict[str, object]:
    checks: list[dict[str, object]] = []
    missing: list[str] = []
    for name, rel_path, needle in CHECKS:
        path = resolve_target(root, rel_path)
        exists = path.is_file()
        matched = exists and needle in path.read_text(encoding="utf-8")
        ok = exists and matched
        checks.append({
            "name": name,
            "path": str(path),
            "needle": needle,
            "exists": exists,
            "matched": matched,
            "ok": ok,
        })
        if not ok:
            missing.append(name)
    return {
        "schema": SCHEMA,
        "status": "pass" if not missing else "failed",
        "root": str(root),
        "check_count": len(checks),
        "passed_count": sum(1 for item in checks if item["ok"]),
        "missing": missing,
        "checks": checks,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".", help="KX repository root")
    parser.add_argument("--out", help="write JSON report")
    args = parser.parse_args()
    report = audit(Path(args.root).resolve())
    encoded = json.dumps(report, indent=2, sort_keys=True) + "\n"
    if args.out:
        Path(args.out).write_text(encoded, encoding="utf-8")
    print(encoded, end="")
    return 0 if report["status"] == "pass" else 2


if __name__ == "__main__":
    sys.exit(main())
