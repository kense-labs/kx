#!/usr/bin/env python3
"""Write an auditable KX v4 baseline record without inventing measurements.

The script records host/toolchain identity and leaves performance fields null
until a real capture supplies them. It is intentionally usable on a headless
machine and never changes source files.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import subprocess
from datetime import datetime, timezone
from pathlib import Path


def run_text(command: list[str]) -> str | None:
    try:
        result = subprocess.run(command, check=True, capture_output=True, text=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    return result.stdout.strip() or None


def git_revision(root: Path) -> str | None:
    return run_text(["git", "-C", str(root), "rev-parse", "HEAD"])


def git_worktree_clean(root: Path) -> bool | None:
    try:
        result = subprocess.run(
            ["git", "-C", str(root), "status", "--porcelain"],
            check=True,
            capture_output=True,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError):
        return None
    return result.stdout.strip() == ""


def sha256_file(path: Path) -> str | None:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        return digest.hexdigest()
    except OSError:
        return None


def compiler_version() -> str | None:
    return run_text(["k", "--version"])


def zig_version() -> str | None:
    return run_text(["zig", "version"])


def make_record(args: argparse.Namespace, root: Path) -> dict[str, object]:
    gfx_root = root.parent / "k-gfx"
    domain_modules = sorted((root / "engine" / "domain").glob("*.k"))
    return {
        "schema": "kx.v4.baseline.v3",
        "captured_at_utc": datetime.now(timezone.utc).isoformat(),
        "host": args.host,
        "backend": args.backend,
        "scene": args.scene,
        "platform": {
            "system": platform.system(),
            "release": platform.release(),
            "machine": platform.machine(),
            "processor": platform.processor() or None,
        },
        "toolchain": {
            "k": compiler_version(),
            "zig": zig_version(),
        },
        "revisions": {
            "kx": git_revision(root),
            "k_gfx": git_revision(gfx_root),
            "kx_worktree_clean": git_worktree_clean(root),
            "k_gfx_worktree_clean": git_worktree_clean(gfx_root),
        },
        "inputs": {
            "kx_lock_sha256": sha256_file(root / "k.lock"),
            "k_gfx_lock_sha256": sha256_file(gfx_root / "k.lock"),
            "engine_domain_module_count": len(domain_modules),
        },
        "measurements": {
            "frame_count": None,
            "cpu_submit_p50_us": None,
            "cpu_submit_p95_us": None,
            "frame_time_p99_us": None,
            "max_frame_time_us": None,
            "gpu_time_p99_us": None,
            "peak_vram_bytes": None,
            "queue_wait_count": None,
            "pso_warm_hit_rate_pct": None,
            "shader_compile_count_after_warmup": None,
            "handles_end": None,
        },
        "hardware_evidence": False,
        "status": "identity_only",
        "notes": args.notes,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, help="JSON output path")
    parser.add_argument("--host", default=platform.node() or "unknown")
    parser.add_argument("--backend", default="unknown")
    parser.add_argument("--scene", default="kx_v4_100k_instances")
    parser.add_argument("--notes", default="")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    root = Path(__file__).resolve().parents[1]
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(make_record(args, root), indent=2) + "\n", encoding="utf-8")
    print(out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
