#!/usr/bin/env python3
"""Generate and validate fail-closed KX enterprise GA evidence.

The report binds runtime measurements to the current source tree, lockfiles,
backend identity, scene digest, and host preflight. A pending or blocked report
is useful for tracking, but never passes validation.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import sys
from datetime import datetime, timezone
from pathlib import Path

from v4_baseline import git_revision, git_worktree_clean, run_text, sha256_file

SCHEMA = "kx.v4.ga.evidence.v1"
PERFORMANCE_SCHEMA = "kx.v4.performance.v1"
ALLOWED_BACKENDS = {"Metal", "D3D12", "Vulkan", "SDL_GPU"}
REQUIRED_GATES = ("wiring", "k_verify", "tla_mutants", "e2e", "leak")


def fail(message: str) -> int:
    print(f"GA evidence failed: {message}", file=sys.stderr)
    return 2


def load_json(path: Path) -> dict[str, object] | None:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    return value if isinstance(value, dict) else None


def scene_digest(root: Path, scene: str, scene_file: str) -> str | None:
    candidate = Path(scene_file) if scene_file else Path(scene)
    if not candidate.is_absolute():
        candidate = root / candidate
    return sha256_file(candidate) if candidate.is_file() else None


def locked_package_version(root: Path, package: str) -> str | None:
    try:
        for line in (root / "k.lock").read_text(encoding="utf-8").splitlines():
            fields = line.split("\t")
            if len(fields) >= 4 and fields[1] == package:
                return fields[3]
    except OSError:
        return None
    return None


def domain_module_count(root: Path) -> int:
    return len(list((root / "engine" / "domain").glob("*.k")))


def identity(root: Path, host: str, backend: str, scene: str, scene_file: str) -> dict[str, object]:
    gfx_root = root.parent / "k-gfx"
    return {
        "host": host,
        "backend": backend,
        "scene": scene,
        "scene_sha256": scene_digest(root, scene, scene_file),
        "kx_commit": git_revision(root),
        "k_gfx_commit": git_revision(gfx_root),
        "kx_lock_sha256": sha256_file(root / "k.lock"),
        "k_gfx_lock_sha256": sha256_file(gfx_root / "k.lock"),
        "k_gfx_locked_version": locked_package_version(root, "gfx"),
        "engine_domain_module_count": domain_module_count(root),
        "kx_worktree_clean": git_worktree_clean(root),
        "k_gfx_worktree_clean": git_worktree_clean(gfx_root),
        "compiler": run_text(["k", "--version"]),
        "zig": run_text(["zig", "version"]),
        "controller_platform": {
            "system": platform.system(),
            "release": platform.release(),
            "machine": platform.machine(),
        },
    }


def gate_value(path: Path) -> dict[str, object]:
    data = load_json(path)
    if data is None:
        return {"status": "blocked", "path": str(path), "reason": "invalid_json"}
    status = data.get("status")
    if status in ("pass", "passed", "measured"):
        return {"status": "pass", "path": str(path), "report_schema": data.get("schema")}
    return {"status": "blocked", "path": str(path), "report_schema": data.get("schema"), "reason": str(status)}


def parse_gate_values(values: list[str]) -> dict[str, dict[str, object]]:
    gates: dict[str, dict[str, object]] = {}
    for item in values:
        if "=" not in item:
            raise ValueError("--gate must use NAME=PATH")
        name, raw_path = item.split("=", 1)
        if name not in REQUIRED_GATES:
            raise ValueError(f"unsupported gate {name}")
        gates[name] = gate_value(Path(raw_path))
    return gates


def make_report(args: argparse.Namespace, root: Path) -> dict[str, object]:
    gates = parse_gate_values(args.gate)
    preflight = load_json(Path(args.preflight)) if args.preflight else None
    performance = load_json(Path(args.performance)) if args.performance else None
    measurements = performance.get("measurements") if performance else None
    if not isinstance(measurements, dict):
        measurements = {}
    report = {
        "schema": SCHEMA,
        "captured_at_utc": datetime.now(timezone.utc).isoformat(),
        "status": args.status,
        "identity": identity(root, args.host, args.backend, args.scene, args.scene_file),
        "artifacts": {
            "baseline": str(Path(args.baseline)) if args.baseline else None,
            "preflight": str(Path(args.preflight)) if args.preflight else None,
            "performance": str(Path(args.performance)) if args.performance else None,
        },
        "preflight": {
            "ready": preflight.get("ready") is True if preflight else False,
            "schema": preflight.get("schema") if preflight else None,
            "failed_probes": preflight.get("failed_probes", []) if preflight else ["missing"],
        },
        "performance": {
            "schema": performance.get("schema") if performance else None,
            "status": performance.get("status") if performance else "missing",
            "hardware_evidence": performance.get("hardware_evidence") is True if performance else False,
            "handles_end": measurements.get("handles_end"),
            "frame_time_p99_us": measurements.get("frame_time_p99_us"),
            "max_frame_time_us": measurements.get("max_frame_time_us"),
        },
        "gates": gates,
        "handles": {"all_handles_end": None},
        "notes": args.notes,
    }
    if performance and isinstance(performance.get("measurements"), dict):
        report["handles"] = {"all_handles_end": performance["measurements"].get("handles_end")}
    return report


def validate_report(report: dict[str, object], root: Path, max_age_hours: float) -> list[str]:
    errors: list[str] = []
    if report.get("schema") != SCHEMA:
        errors.append("schema must be kx.v4.ga.evidence.v1")
    if report.get("status") != "measured":
        errors.append("status must be measured")
    captured = report.get("captured_at_utc")
    if not isinstance(captured, str):
        errors.append("captured_at_utc is required")
    else:
        try:
            age = (datetime.now(timezone.utc) - datetime.fromisoformat(captured)).total_seconds() / 3600
            if age < -0.05 or age > max_age_hours:
                errors.append("evidence is outside the allowed age window")
        except ValueError:
            errors.append("captured_at_utc is invalid")

    ident = report.get("identity")
    if not isinstance(ident, dict):
        errors.append("identity object is required")
        ident = {}
    backend = ident.get("backend")
    if backend not in ALLOWED_BACKENDS:
        errors.append("identity.backend is unsupported")
    if not isinstance(ident.get("scene_sha256"), str) or not ident.get("scene_sha256"):
        errors.append("identity.scene_sha256 is required")
    for field in ("kx_commit", "k_gfx_commit", "kx_lock_sha256", "compiler"):
        if not isinstance(ident.get(field), str) or not ident.get(field):
            errors.append(f"identity.{field} is required")
    module_count = ident.get("engine_domain_module_count")
    if not isinstance(module_count, int) or module_count <= 0:
        errors.append("identity.engine_domain_module_count is required")
    if ident.get("kx_worktree_clean") is not True or ident.get("k_gfx_worktree_clean") is not True:
        errors.append("both source worktrees must be clean")
    locked_version = ident.get("k_gfx_locked_version")
    try:
        version_tuple = tuple(int(part) for part in str(locked_version).split(".")[:3])
    except ValueError:
        version_tuple = ()
    if len(version_tuple) != 3 or version_tuple < (2, 0, 0):
        errors.append("k.lock must pin k-gfx >= 2.0.0")
    if report.get("status") == "measured" and not isinstance(ident.get("scene_sha256"), str):
        errors.append("identity.scene_sha256 is required")
    current = identity(root, str(ident.get("host", "")), str(backend or ""), str(ident.get("scene", "")), "")
    for field in ("kx_commit", "k_gfx_commit", "kx_lock_sha256", "k_gfx_lock_sha256", "engine_domain_module_count"):
        if ident.get(field) != current.get(field):
            errors.append(f"identity.{field} does not match current source")

    preflight = report.get("preflight")
    if not isinstance(preflight, dict) or preflight.get("ready") is not True:
        errors.append("host preflight is not ready")
    performance = report.get("performance")
    if not isinstance(performance, dict):
        errors.append("performance evidence is required")
    else:
        if performance.get("schema") != PERFORMANCE_SCHEMA:
            errors.append("performance schema is invalid")
        if performance.get("status") != "measured":
            errors.append("performance status must be measured")
        if performance.get("hardware_evidence") is not True:
            errors.append("hardware_evidence must be true")
        if performance.get("handles_end") != 0:
            errors.append("performance handles_end must be zero")
        p99 = performance.get("frame_time_p99_us")
        spike = performance.get("max_frame_time_us")
        if not isinstance(p99, (int, float)) or p99 > 16670:
            errors.append("frame_time_p99_us exceeds the 60 FPS budget")
        if not isinstance(spike, (int, float)) or spike > 33340:
            errors.append("max_frame_time_us exceeds the spike budget")

    gates = report.get("gates")
    if not isinstance(gates, dict):
        errors.append("gates object is required")
    else:
        for name in REQUIRED_GATES:
            if not isinstance(gates.get(name), dict) or gates[name].get("status") != "pass":
                errors.append(f"gate {name} is not passing")
    handles = report.get("handles")
    if not isinstance(handles, dict) or handles.get("all_handles_end") != 0:
        errors.append("all_handles_end must be zero")
    return errors


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    generate = sub.add_parser("generate")
    generate.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    generate.add_argument("--out", type=Path, required=True)
    generate.add_argument("--host", required=True)
    generate.add_argument("--backend", required=True, choices=sorted(ALLOWED_BACKENDS))
    generate.add_argument("--scene", default="kx_v4_100k_instances")
    generate.add_argument("--scene-file", default="")
    generate.add_argument("--baseline", default="")
    generate.add_argument("--preflight", default="")
    generate.add_argument("--performance", default="")
    generate.add_argument("--gate", action="append", default=[])
    generate.add_argument("--status", choices=("pending", "blocked", "measured"), default="pending")
    generate.add_argument("--notes", default="")
    validate = sub.add_parser("validate")
    validate.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    validate.add_argument("--report", type=Path, required=True)
    validate.add_argument("--max-age-hours", type=float, default=168.0)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.command == "generate":
        try:
            report = make_report(args, args.root.resolve())
        except ValueError as exc:
            return fail(str(exc))
        args.out.parent.mkdir(parents=True, exist_ok=True)
        tmp = args.out.with_suffix(args.out.suffix + ".tmp")
        tmp.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        tmp.replace(args.out)
        print(args.out)
        if args.status == "measured":
            errors = validate_report(report, args.root.resolve(), 168.0)
            if errors:
                return fail("; ".join(errors))
        return 0
    report = load_json(args.report)
    if report is None:
        return fail("cannot read report")
    errors = validate_report(report, args.root.resolve(), args.max_age_hours)
    if errors:
        return fail("; ".join(errors))
    print(f"ok GA evidence host={report['identity']['host']} backend={report['identity']['backend']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
