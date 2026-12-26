#!/usr/bin/env python3
"""Fail-closed validation for a real KX v4 performance capture.

Identity-only baselines and reports with missing measurements are rejected.
The validator never fills values or converts a fallback capture into hardware
evidence.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


ALLOWED_BACKENDS = {"Metal", "D3D12", "Vulkan", "SDL_GPU"}


def fail(message: str) -> int:
    print(f"v4 gate failed: {message}", file=sys.stderr)
    return 2


def numeric(value: object, name: str) -> float | int | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        print(f"missing numeric field: {name}", file=sys.stderr)
        return None
    return value


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", required=True, type=Path)
    parser.add_argument("--release", action="store_true")
    args = parser.parse_args()

    try:
        report = json.loads(args.report.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return fail(f"cannot read report: {exc}")

    if report.get("schema") != "kx.v4.performance.v1":
        return fail("schema must be kx.v4.performance.v1")
    backend = report.get("backend")
    if backend not in ALLOWED_BACKENDS:
        return fail("backend is missing or unsupported")
    if report.get("status") != "measured":
        return fail("status must be measured")
    capability_bits = report.get("capability_bits")
    if not isinstance(capability_bits, dict):
        return fail("capability_bits object is required")
    required_capabilities = (
        "has_async_compute",
        "has_heap_aliasing",
        "has_bindless",
        "has_mesh_shader",
        "has_ray_query",
    )
    if any(not isinstance(capability_bits.get(name), bool) for name in required_capabilities):
        return fail("capability_bits must contain boolean native feature probes")

    metrics = report.get("measurements")
    if not isinstance(metrics, dict):
        return fail("measurements object is required")
    required = (
        "frame_count",
        "cpu_submit_p50_us",
        "cpu_submit_p95_us",
        "frame_time_p99_us",
        "max_frame_time_us",
        "gpu_time_p99_us",
        "peak_vram_bytes",
        "queue_wait_count",
        "pso_warm_hit_rate_pct",
        "shader_compile_count_after_warmup",
        "handles_end",
    )
    values: dict[str, float | int] = {}
    for name in required:
        value = numeric(metrics.get(name), name)
        if value is None:
            return 2
        values[name] = value

    if any(value < 0 for value in values.values()):
        return fail("measurements cannot contain negative or unknown values")

    if values["frame_count"] < 60:
        return fail("frame_count must be at least 60")
    if values["frame_time_p99_us"] > 16670:
        return fail("frame_time_p99_us exceeds the 60 FPS budget")
    if values["max_frame_time_us"] > 33340:
        return fail("max_frame_time_us exceeds the 2x spike budget")
    if values["shader_compile_count_after_warmup"] != 0:
        return fail("runtime shader compilation remained after warmup")
    if values["handles_end"] != 0:
        return fail("handles_end is non-zero")

    if args.release:
        if values["frame_count"] < 900:
            return fail("release capture requires at least 900 measured frames")
        if values["pso_warm_hit_rate_pct"] < 100:
            return fail("release capture requires a 100 percent PSO warm hit rate")
        if values["gpu_time_p99_us"] <= 0:
            return fail("release capture requires a measured GPU completion timestamp")
        if values["peak_vram_bytes"] <= 0:
            return fail("release capture requires measured VRAM usage")
        if report.get("hardware_evidence") is not True:
            return fail("release capture requires hardware_evidence=true")

    print(f"ok v4 gate backend={backend} frames={values['frame_count']} p99_us={values['frame_time_p99_us']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
