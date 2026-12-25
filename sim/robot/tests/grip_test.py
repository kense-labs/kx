"""Black-box, counterfactual tests of the adaptive two-finger policy."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ROOT = Path(__file__).resolve().parents[3]
CLI = ROOT / "tools/robot_grip.py"


def rows(file):
    return list(map(json.loads, file.read_bytes().splitlines()))


def trial(label, material, *options, success=True, destination="近盘"):
    d = work / label
    run = subprocess.run(
        [sys.executable, CLI, destination, "--kx", KX, "--out", d, "--condition", material, *options],
        capture_output=True,
        timeout=20,
    )
    assert run.returncode == (0 if success else 3), (label, run.stdout, run.stderr)
    report = json.loads(run.stdout)
    assert report["replay_identical"] and report["success"] == success
    assert report == json.loads((d / "summary.json").read_bytes())
    assert (d / "replay.jsonl").read_bytes() == (d / "observations.jsonl").read_bytes()
    actions = rows(d / "actions.jsonl")
    sensors = rows(d / "observations.jsonl")
    assert len(sensors) == len(actions) + 1
    for r in sensors:
        assert r["scene"] == "episode"
        assert not {"loads", "bodies", "checkpoints", "goal", "safety", "touch_pairs"} & r.keys()
    (frame,) = [r["scan"] for r in sensors if "scan" in r]
    assert set(frame) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
    assert (frame["width"], frame["height"]) == (128, 96)
    events = rows(d / "policy.stderr")
    if success:
        assert report["passed"] == 5 and report["goal"]["held"] >= 90
        assert report["safety"]["violation_at"] == -1
        assert all(0 < f["peak_mean"] <= f["max_mean"] for f in report["loads"])
        assert report["checkpoints"][1]["contact_lost_at"] == -1
        assert events[-1]["event"] == "land"
        assert events[-2]["tray"] == ("near" if destination == "近盘" else "far")
    return report, actions, events


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as td:
        work = Path(td)
        a, act, events = trial("grip", "slick")
        b, weak, fail = trial("weak", "slick", "--mode", "light", success=False)
        c, strong, over = trial("strong", "fragile", "--mode", "firm", success=False)
        d, soft, light = trial("soft", "fragile")
        e, _, standard = trial("middle", "standard")
        assert light[1]["slip_m"] < 0.005 and not any("mu_est" in x for x in light)
        assert 0.025 < events[1]["slip_m"] < 0.035 and events[3]["slip_m"] < 0.005
        assert fail[:2] == events[:2] and weak[:-1] == act[: len(weak) - 1]
        assert b["passed"] == 1 and fail[-1]["event"] == "stop"
        assert over[-1]["event"] == "land" and c["goal"]["distance"] < 0.02
        assert c["safety"]["violation_at"] == min(t["violation_at"] for t in c["loads"]) > 0
        assert c["safety"]["pair"] is None and c["goal"]["held"] == 0
        assert light[1]["effort_n"] < standard[2]["effort_n"] < events[2]["effort_n"]
        # An unusually heavy but delicate load must be supported below 9 N.
        _, _, heavy = trial("heavy", "fragile", "--mass-kg", "1.6", "--seed", "9")
        assert 8 < heavy[2]["effort_n"] < 9
        assert math.isclose(heavy[3]["wrist_delta_n"], 1.6 * 9.81, abs_tol=0.2)
        for i, kind in enumerate(["bar", "drum", "bottle", "spool"]):
            seed = 115 + i
            trial(
                kind,
                "slick",
                "--family",
                kind,
                "--seed",
                str(seed),
                "--view",
                str(900 + 7 * seed),
                destination="远盘",
            )
        _, limited, stopped = trial("limit", "slick", "--max-effort", "4", success=False)
        assert stopped[-1]["event"] == "stop" and "operator limit" in stopped[-1]["reason"]
        model = json.loads((work / "limit/model.json").read_bytes())
        assert [j["effort"] for j in model["drives"] if j["id"].startswith("jaw")] == [4, 4]
        assert all(f <= 4 for a in limited for f in a.get("effort", {}).values())
        assert limited[-1]["set"] == dict(jaw1=0, jaw2=0)
        _, stalled, lost = trial("missing", "slick", "--dropout", "1", success=False)
        assert lost[-1]["event"] == "stop" and all(not a.get("set") for a in stalled)
        print("ok grip: five footprints, two trays, overload, slip, force cap and missing scan")
