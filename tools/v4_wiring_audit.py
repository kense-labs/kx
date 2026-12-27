#!/usr/bin/env python3
"""Fail-closed audit for KX v4 live-path wiring.

The audit checks source edges rather than test names. A feature counts as
wired only when a production renderer, cook CLI, world CLI, server CLI, or
k-gfx boundary contains the expected call edge.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys


SCHEMA = "kx.v4.wiring.v1"

CHECKS = (
    ("render.rdg_sync", "engine/application/render3d.k", "rdg_runtime::validate_sync_plan"),
    ("render.frame_context", "engine/application/render3d.k", "frame_pipeline::begin_frame"),
    ("render.fence_retire", "engine/application/render3d.k", "frame_pipeline::retire_completed"),
    ("render.task_scope", "engine/application/render3d.k", "task_graph::parallel_hash_range"),
    ("render.nanite", "engine/application/render3d.k", "nanite_scene_cull_pass"),
    ("render.lumen", "engine/application/render3d.k", "lumen_multi_update_and_trace"),
    ("render.vsm", "engine/application/render3d.k", "vsm_gpu_mark_and_shade"),
    ("render.virtual_texture", "engine/application/render3d.k", "svt_gpu_step"),
    ("render.virtual_texture_residency", "engine/application/render3d.k", "svt_cache_evictions"),
    ("render.pso_warm", "engine/application/render3d.k", "gfx::pipeline_from_pso_artifact"),
    ("world.pso_loader", "games/voyager/bin/kx_world.k", "load_pso_manifest_file"),
    ("world.frame_telemetry", "games/voyager/bin/kx_world.k", "frame_retire_rejects"),
    ("studio.frame_telemetry", "games/voyager/presentation/editor_panel.k", "frame_completed_serial"),
    ("cook.pso_manifest", "tools/kx_cook.k", "pso_manifest::encode"),
    ("cook.dependency_manifest", "tools/kx_cook.k", "cook_manifest::encode"),
    ("server.pressure_report", "tools/kx_server.k", "kx.v4.network.v1"),
    ("server.seamless_travel", "tools/kx_server.k", "begin_seamless_travel"),
    ("rhi.capability_probe", "../k-gfx/gfx.k", "native_operation_supported"),
    ("rhi.backend_identity", "../k-gfx/gfx.k", "backend_kind"),
)


def audit(root: Path) -> dict[str, object]:
    checks: list[dict[str, object]] = []
    missing: list[str] = []
    for name, rel_path, needle in CHECKS:
        path = (root / rel_path).resolve()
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
