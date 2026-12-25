"""Calibrate from a verified lesson, then reject impossible and altered speed profiles."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from use_verify_test import KX, ROOT

sys.path.insert(0, str(ROOT / "tools"))
import robot_tune_guard as tune


def cli(action, *args, code=0):
    p = subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_tune_guard.py",
            action,
            "--kx",
            KX,
            *args,
        ],
        capture_output=True,
        timeout=120,
    )
    assert not p.stderr and p.returncode == code, (
        p.returncode,
        p.stdout[-320:],
        p.stderr[-240:],
    )
    return json.loads(p.stdout)


def exercise(d):
    scene = tune.teach.machine(35, "length", "x", [0, 1, 2, 3], True)
    for cap in (-1, 0, 0.3, True, float("inf"), float("nan")):
        try:
            tune.configure(scene, cap)
        except ValueError:
            pass
        else:
            raise AssertionError(cap)
    lesson = d / "demo"
    tune.teach.build(
        KX,
        lesson,
        [tune.teach.machine(i, "length", "x", [0, 1, 2, 3]) for i in range(3)],
        0,
    )
    model = d / "payload.json"
    tune.teach.save(model, scene)
    fit, output = d / "fit", d / "slower.json"
    opts = ["--complete", model, "--demonstration", lesson, "--seed", "35"]
    result = cli("fit", *opts, "--rates", ".08", ".06", "--out", fit)
    assert result["selected_m_s"] == 0.08 and result["verified"] == 2
    assert result["scores"][0]["eligible"] and not result["scores"][1]["eligible"]
    applied = cli("apply", fit, model, "--out", output)
    assert applied["verified"] == 2 and not applied["demonstration_checked"]
    actual = json.loads(output.read_bytes())
    for v in scene["drives"]:
        if v["id"] in ("jaw1", "jaw2"):
            assert v["rate"] == 0.2
            v["rate"] = 0.08
    assert scene == actual
    record = fit / "calibration.json"
    summary = json.loads(record.read_bytes())
    summary["selected_m_s"] = 0.06
    record.write_text(json.dumps(summary))
    assert cli("verify", fit, code=2)["error"] == "calibration_mismatch"
    missing = d / "none"
    not_applied = d / "not_applied.json"
    assert (
        cli("fit", *opts, "--rates", ".06", "--out", missing, code=3)["selected_m_s"]
        is None
    )
    assert (
        cli("apply", missing, model, "--out", not_applied, code=2)["error"]
        == "no_qualified_rate"
    )
    assert not not_applied.exists()


if __name__ == "__main__":
    with TemporaryDirectory() as d:
        exercise(Path(d))
    print(
        "ok simulated speed selection, no viable speed, two-field change and rejected tampering"
    )
