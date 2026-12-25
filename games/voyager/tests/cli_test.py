"""Batch automation needs a nonzero exit if any requested artifact is missing."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    binary = Path(sys.argv[1]).resolve()

    def invoke(*argv, want=0):
        result = subprocess.run([binary, *argv], capture_output=True, timeout=45)
        assert result.returncode == want, (
            argv,
            result.returncode,
            result.stdout[-180:],
            result.stderr[-180:],
        )
        if want:
            assert b"kx_world" in result.stderr and b"ok kx_world" not in result.stdout
        return result.stdout

    for flag in ("--help", "-h"):
        assert b"--mcp" in invoke(flag)
    for options in (
        ("--typo",),
        ("--world",),
        ("--session", "--mcp"),
        ("--camera", "-1"),
        ("--width", "100"),
        ("--height", "3000"),
        ("--warmup", "0"),
        ("--sim-frames", "abc"),
    ):
        invoke(*options, want=2)

    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)
        base = [
            "--headless",
            "--width",
            "320",
            "--height",
            "180",
            "--warmup",
            "1",
            "--out-dir",
            out,
        ]
        invoke(*base, "--world", out / "missing.kxworld", want=1)
        invoke(*base, "--patch", out / "missing.json", want=1)
        invoke(*base, "--camera", "10", want=2)
        invoke(*base, "--aovs", "beauty,unknown", want=2)
        invoke(*base, "--camera", "0", "--report", out, want=1)
        report = out / "report.json"
        invoke(
            *base,
            "--camera",
            "0",
            "--aovs",
            "beauty,normal",
            "--report",
            report,
            "--hud-snap",
            out / "hud.png",
        )
        assert (
            len(list(out.glob("*.png")))
            == json.loads(report.read_bytes())["rendered_images"]
            == 3
        )
    print(
        "ok kx_world help, bad flags, missing inputs, camera, AOV and batch report with HUD"
    )


if __name__ == "__main__":
    main()
