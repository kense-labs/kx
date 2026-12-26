#!/usr/bin/env python3
"""Collect fail-closed identity and toolchain evidence for one KX v4 host.

The script never invents hardware facts. A probe failure is recorded in the
JSON and makes the command return non-zero. Performance evidence is produced
by gpu_frame_bench, not by this preflight step.
"""

from __future__ import annotations

import argparse
import json
import platform
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def run_probe(command: str, target: str | None, timeout: int) -> dict[str, object]:
    if target:
        argv = ["ssh", target, command]
        display = "ssh " + target + " " + command
    else:
        argv = ["/bin/sh", "-lc", command]
        display = command
    try:
        result = subprocess.run(argv, check=False, capture_output=True, text=True, timeout=timeout)
        return {
            "command": display,
            "returncode": result.returncode,
            "stdout": result.stdout.strip(),
            "stderr": result.stderr.strip(),
        }
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"command": display, "returncode": -1, "stdout": "", "stderr": str(exc)}


def probe_commands(backend: str) -> dict[str, str]:
    commands = {
        "uname": "uname -a",
        "python": "python3 --version",
        "k": "k --version",
        "git": "git --version",
    }
    if backend == "Metal":
        commands["display"] = "system_profiler SPDisplaysDataType"
        commands["sdk"] = "xcrun --sdk macosx --find metal"
        commands["compiler"] = "xcrun --sdk macosx metal --version"
    elif backend == "D3D12":
        commands["display"] = (
            "powershell -NoProfile -NonInteractive -Command "
            "\"Get-CimInstance Win32_VideoController | "
            "Select-Object Name,DriverVersion,AdapterRAM | ConvertTo-Json -Compress\""
        )
        commands["sdk"] = "powershell -NoProfile -NonInteractive -Command \"$PSVersionTable.PSVersion\""
        commands["compiler"] = (
            "powershell -NoProfile -NonInteractive -Command "
            "\"Get-Command dxc,fxc -ErrorAction SilentlyContinue | "
            "Select-Object Name,Source | ConvertTo-Json -Compress\""
        )
    elif backend == "Vulkan":
        commands["display"] = "vulkaninfo --summary"
        commands["sdk"] = "vulkaninfo --summary"
        commands["compiler"] = "sh -lc 'command -v glslc || command -v glslangValidator'"
    elif backend == "SDL_GPU":
        commands["display"] = "k --version"
    else:
        raise ValueError(f"unsupported backend {backend}")
    return commands


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--backend", required=True, choices=("Metal", "D3D12", "Vulkan", "SDL_GPU"))
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--ssh-target", default="")
    parser.add_argument("--timeout", type=int, default=20)
    args = parser.parse_args()

    target = args.ssh_target or None
    probes = {name: run_probe(command, target, args.timeout)
              for name, command in probe_commands(args.backend).items()}
    failed = [name for name, result in probes.items() if result["returncode"] != 0]
    record = {
        "schema": "kx.v4.host_preflight.v1",
        "captured_at_utc": datetime.now(timezone.utc).isoformat(),
        "host": args.host,
        "ssh_target": args.ssh_target or None,
        "backend": args.backend,
        "controller_platform": {
            "system": platform.system(),
            "release": platform.release(),
            "machine": platform.machine(),
        },
        "probes": probes,
        "failed_probes": failed,
        "ready": not failed,
        "hardware_evidence": False,
        "notes": "identity and toolchain preflight only; performance requires gpu_frame_bench",
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    print(args.out)
    if failed:
        print("v4 host preflight failed: " + ", ".join(failed), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
