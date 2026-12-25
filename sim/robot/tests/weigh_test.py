"""Black-box checks of depth and force sorting through both KX policy interfaces."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

import evaluate_weigh as suite
import weigh_holdout
from evaluate_weigh import weigh

KX = Path(sys.argv[1]).resolve()


def episode(parent, name, **settings):
    folder = parent / name
    folder.mkdir()
    report = weigh.experiment(KX, folder, **settings)
    with patch.object(subprocess, "Popen", side_effect=AssertionError("second simulator")):
        items = suite.check(folder)
    for result, item in zip(report["items"], items):
        assert item["tray"] == result["tray"]
        assert item["continuous_ticks"] > 400
        assert item["position_error_m"] < 0.025 and item["angle_error_rad"] < 0.01
        assert item["mass_error_kg"] < 0.003
    return folder, items


def compare(parent):
    default, a = episode(parent, "default")
    assert (default / "actions.jsonl").read_bytes() == (weigh.ROOT / "tasks/weigh.jsonl").read_bytes()
    assert json.loads((default / "model.json").read_text()) == json.loads(
        (weigh.ROOT / "scenes/weigh.json").read_text()
    )
    flipped, b = episode(parent, "flipped", masses=[1.32, 0.58])
    assert [x["tray"] for x in a] == ["light0", "heavy1"]
    assert [x["tray"] for x in b] == ["heavy0", "light1"]
    assert a[0]["pick_xz"] == b[0]["pick_xz"]
    assert a[1]["slip_m"] > 0.015
    assert a[0]["loaded_n"] < b[0]["loaded_n"] and a[1]["loaded_n"] > b[1]["loaded_n"]
    for scene, opposite in [(default, flipped), (flipped, default)]:
        p = subprocess.run(
            [
                KX,
                "robot",
                "run",
                scene / "model.json",
                "--script",
                opposite / "actions.jsonl",
                "--require-held",
            ],
            capture_output=True,
            timeout=20,
        )
        assert p.returncode == 3
        last = json.loads(p.stdout.splitlines()[-1])
        assert last["passed"] < 4 and last["goal"]["held"] == 0
    print("ok calibrated wrist, mass swap, changed destinations and rejected swapped recordings")


def agent(parent, name, model, expected, dropout=0.05):
    source = parent / (name + ".json")
    source.write_text(json.dumps(model))
    folder = parent / name
    proc = subprocess.run(
        [
            sys.executable,
            suite.AGENT,
            source,
            "--kx",
            KX,
            "--out",
            folder,
            "--noise-mm",
            "2",
            "--dropout",
            str(dropout),
            "--",
            sys.executable,
            suite.POLICY,
        ],
        capture_output=True,
        timeout=35,
    )
    result = json.loads(proc.stdout)
    assert proc.returncode == (0 if expected else 3), (result, proc.stderr)
    assert result["success"] == expected and result["replay_identical"]
    if expected:
        suite.check(folder)
        for f in ["actions.jsonl", "observations.jsonl", "audit.jsonl"]:
            assert (parent / "default" / f).read_bytes() == (folder / f).read_bytes()
    else:
        assert result["error"] == "goal_not_held" and result["passed"] < 3
    return folder, result


def controls(parent):
    agent(parent, "external", weigh.machine(), True)
    dark, failure = agent(parent, "dark", weigh.machine(), False, dropout=1)
    assert failure["passed"] == 0
    assert "No reliable surface" in (dark / "policy.stderr").read_text()
    ambiguous, failure = agent(parent, "ambiguous", weigh.machine(masses=[1, 0.65]), False)
    assert failure["passed"] == 2
    assert "Cannot resolve" in (ambiguous / "policy.stderr").read_text()
    last = json.loads((ambiguous / "audit.jsonl").read_bytes().splitlines()[-1])
    assert last["bodies"]["part0"]["contacts"] == ["finger1", "finger2"]
    assert last["bodies"]["part0"]["p"][0] < 0
    poor = weigh.machine()
    for b in poor["bodies"]:
        if b["id"] in ("finger1", "finger2", "part0"):
            b["friction"] = 0
    agent(parent, "slippery", poor, False)
    print(
        "ok external process matches in-process decisions, dropout, ambiguous weight and friction loss"
    )


def regressions(parent):
    # First-generation policy lost contact on the turn or met the tray early.
    for seed in [3006, 3045, 3069, 3075, 3076, 3108, 3115, 3117]:
        scene, _ = suite.weigh_unseen.machine(seed)
        folder = parent / str(seed)
        folder.mkdir()
        weigh.evaluate(KX, folder, scene, weigh.sort, seed, 5, 0.10, False)
        suite.check(folder)
    # A nearly square flange can slip if the fingers close on its corners.
    for seed in [5075, 5106, 5110, 9007, 9025, 9100, 9236]:
        scene, families = weigh_holdout.machine(seed)
        folder = parent / str(seed)
        folder.mkdir()
        weigh.evaluate(KX, folder, scene, weigh.sort, seed, 5, 0.10, False)
        items = suite.check(folder)
        assert 0.1 < abs(items[families.index("coupling")]["yaw"]) <= 0.79
    for i, family in enumerate(weigh.FAMILIES):
        _, items = episode(
            parent,
            family,
            seed=i + 6,
            noise_mm=5,
            dropout=0.1,
            families=(family, family),
            twins=True,
            masses=[0.62, 1.37],
        )
        assert items[0]["tray"] == "light0" and items[1]["tray"] == "heavy1"
    print("ok friction grip through 15 past failures and 5 pairs with matching outlines")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        compare(Path(d))
        controls(Path(d))
        regressions(Path(d))
