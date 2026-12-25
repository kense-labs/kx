"""Use both mounted sensors to extract a part from a KX printer."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROBOT = Path(__file__).resolve().parents[1]
KX = Path(sys.argv[1]).resolve()
CLI = [KX, "robot"]


def run(model, actions, code):
    trial = subprocess.run([*CLI, "run", model, "--script", actions, "--require-held"],
                           stdout=subprocess.PIPE, timeout=20)
    assert trial.returncode == code, (trial.returncode, trial.stdout[-500:])
    return [json.loads(line) for line in trial.stdout.splitlines()]


def check(path, dx, dz):
    cmd = [sys.executable, ROBOT / "examples/unload.py", "--kx", KX, "--out", path,
           "--dx", str(dx), "--dz", str(dz)]
    result = json.loads(subprocess.check_output(cmd, timeout=30))
    assert result["success"] and result["replay_identical"]
    assert math.dist(result["measured_xz"], [-1 + dx, -.2 + dz]) < .005
    assert (path / "observations.jsonl").read_bytes() == (path / "replay.jsonl").read_bytes()
    rows = run(path / "model.json", path / "actions.jsonl", 0)
    side, top = [s["scan"] for s in rows if "scan" in s]
    assert side["ray"] == "profile" and top["ray"] == "gap"
    assert "workpiece" in [side["labels"][i] for i in side["ids"] if i >= 0]
    assert top["labels"][top["ids"][len(top["ids"])//2]] == "workpiece"
    assert rows[0]["rays"]["portal"]["hit"] == "door"
    assert any(r["rays"]["portal"]["hit"] is None for r in rows)
    assert any(r["drives"]["grip"]["attached"] and abs(r["bodies"]["workpiece"]["p"][0]) < .03
               and r["bodies"]["workpiece"]["p"][1] > .9 for r in rows)
    final = rows[-1]
    assert final["passed"] == 5 and final["rays"]["portal"]["hit"] == "door"
    assert not final["drives"]["grip"]["attached"]
    assert "tray" in final["bodies"]["workpiece"]["contacts"]
    times = [c["completed_at"] for c in final["checkpoints"]]
    assert 0 < times[0] < times[1] < times[2] < times[3] < times[4] < final["goal"]["completed_at"]
    assert final["goal"]["distance"] < .01 and final["goal"]["held"] >= 60
    return result["error_m"]


with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    errors = []
    for i, dx in enumerate((-.14, 0, .14)):
        for j, dz in enumerate((-.10, 0, .10)):
            errors.append(check(tmp / f"case{i}{j}", dx, dz))
    baseline = tmp / "case11" / "actions.jsonl"
    assert baseline.read_bytes() == (ROBOT / "tasks/printer.jsonl").read_bytes()
    miss = run(tmp / "case20" / "model.json", baseline, 3)[-1]
    assert not miss["goal"]["success"] and miss["passed"] < 5
    print("ok printer, 9 two-view trials, max error", max(errors), "m, displaced fixed tape rejected")
    actions = [json.loads(line) for line in baseline.read_text().splitlines()]
    # Deliberately leave the door open after an otherwise correct delivery.
    assert actions[-1]["set"]["open"] == 0
    del actions[-1]["set"]["open"]
    opened = tmp / "opened.jsonl"
    opened.write_text("".join(json.dumps(a) + "\n" for a in actions))
    last = run("printer", opened, 3)[-1]
    assert last["passed"] == 4 and last["goal"]["held"] == 0
    assert last["goal"]["distance"] < .01 and last["rays"]["portal"]["hit"] is None
    print("ok incomplete task rejected after successful placement without door closure")
