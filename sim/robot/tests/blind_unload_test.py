"""Test a depth-only unload policy against the local KX simulation and recorded sensors."""
import argparse
import json
import math
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from unittest.mock import patch

EXAMPLE = Path(__file__).resolve().parents[1] / "examples/blind_unload.py"
POLICY = runpy.run_path(str(EXAMPLE))


def rows(path):
    return [json.loads(line) for line in path.read_bytes().splitlines()]


def evaluate(folder, *options, code=0):
    p = subprocess.run([sys.executable, EXAMPLE, "--kx", kx, "--out", folder, *options],
                       capture_output=True, timeout=60)
    assert p.returncode == code, (options, p.stdout[-512:], p.stderr)
    summary = json.loads(p.stdout)
    assert summary == json.loads((folder / "summary.json").read_bytes())
    return summary


def policy_only(sensor_rows, commands, blackout=False):
    # Replay the policy with no model, file reads, simulator or scoring data.
    remaining = iter(zip([{}] + commands, sensor_rows))
    lost = False

    def request(**cmd):
        nonlocal lost
        if lost:
            assert cmd["op"] == "scan" and cmd["ray"] == "gap", "motion after blackout"
            return {"scan": {"distances": [None] * (cmd["width"] * cmd["height"])}}
        expected, sensor = next(remaining)
        assert cmd == expected
        if blackout and sensor["drives"]["grip"]["attached"]:
            lost = True
            return dict(sensor, rays={k: {"distance": None} for k in sensor["rays"]})
        return sensor

    with patch("builtins.open", side_effect=AssertionError("policy read a file")), \
            patch.object(Path, "open", side_effect=AssertionError("policy read a path")), \
            patch.object(subprocess, "Popen", side_effect=AssertionError("policy opened a process")):
        try:
            estimate = POLICY["unload"](request)
        except POLICY["Stop"] as stop:
            assert blackout and lost and "lost cup view" in str(stop)
            return
    assert not blackout and next(remaining, None) is None
    return estimate


def verify(folder, result):
    assert result["success"] and result["sensor_replay_identical"] and result["touch_force_n"] > 0
    assert (folder / "sensors.jsonl").read_bytes() == (folder / "sensor-replay.jsonl").read_bytes()
    sensors = rows(folder / "sensors.jsonl")
    commands = rows(folder / "actions.jsonl")
    full = rows(folder / "evaluation.jsonl")
    assert len(sensors) == len(commands) + 1 == len(full)
    for sensor, state in zip(sensors, full):
        assert set(sensor) <= {"v", "ok", "scene", "hz", "tick", "drives", "rays", "touch", "scan"}
        assert sensor["tick"] == state["tick"] and sensor["drives"] == state["drives"]
        assert all(set(r) == {"distance"} for r in sensor["rays"].values())
        if "scan" in sensor:
            assert set(sensor["scan"]) == {"ray", "width", "height", "fov_y", "aspect", "distances"}
    scans = [c["ray"] for c in commands if c["op"] == "scan"]
    assert scans[:3] == ["profile", "profile", "gap"] and scans[-1] == "gap"
    grip = next(i for i, c in enumerate(commands) if c.get("set", {}).get("grip") == 1)
    assert sensors[grip]["touch"]["cup"]["contact"] and sensors[grip]["touch"]["cup"]["force"] > 0
    assert "workpiece" in full[grip]["bodies"]["cup"]["contacts"]
    assert sensors[grip+1]["drives"]["grip"]["attached"]
    initial = full[0]["bodies"]["workpiece"]["p"][::2]
    assert math.dist(initial, result["measured_xz"]) < 0.005
    end = full[-1]
    assert end["passed"] == 5 and end["goal"]["held"] >= end["goal"]["hold"]
    assert end["goal"]["distance"] < 0.01 and "tray" in end["bodies"]["workpiece"]["contacts"]
    times = [c["completed_at"] for c in end["checkpoints"]]
    assert 0 < times[0] < times[1] < times[2] < times[3] < times[4] < end["goal"]["completed_at"]
    assert policy_only(sensors, commands)["measured_xz"] == result["measured_xz"]
    policy_only(sensors, commands, blackout=True)


def cases(tmp):
    errors = []
    for i, dx in enumerate((-0.14, 0, 0.14)):
        for j, dz in enumerate((-0.10, 0, 0.10)):
            folder = tmp / f"grid{i}{j}"
            result = evaluate(folder, "--dx", str(dx), "--dz", str(dz))["results"][0]
            verify(folder / "42", result)
            errors.append(result["error_m"])
            if not dx and not dz:
                assert result["fixed_success"]
            if i == 2 and j == 0:
                assert not result["fixed_success"]
    batch = evaluate(tmp / "random", "--episodes", "5", "--seed", "42")
    assert batch["solved"] == 5 and batch["fixed_solved"] < 5
    for result in batch["results"]:
        verify(tmp / "random" / str(result["seed"]), result)
        errors.append(result["error_m"])
    print("ok noisy, unlabeled depth and touch,", len(errors), "episodes, max error", max(errors), "m")


def occlusions(tmp):
    for fault, options in (("profile", ["--occlude", "profile"]), ("gap", ["--occlude", "gap"]),
                           ("portal", ["--dropout", "1"])):
        result = evaluate(tmp / fault, *options, code=3)["results"][0]
        folder = tmp / fault / "42"
        assert not result["success"] and result["sensor_replay_identical"] and fault in result["stopped"]
        assert result["passed"] <= 1
        for cmd in rows(folder / "actions.jsonl"):
            targets = cmd.get("set", {})
            assert "lower" not in targets and "grip" not in targets
            if fault != "gap":
                assert "rail_x" not in targets
        end = rows(folder / "evaluation.jsonl")[-1]
        assert not end["drives"]["grip"]["attached"]
        assert "plate" in end["bodies"]["workpiece"]["contacts"]
    print("ok physical side and top obstructions, total dropout and in-transit blackout")


def repeatability():
    scan = dict(op="scan", ray="profile", width=63, height=31)
    move = dict(op="step", ticks=240, set=dict(open=1.95, inspect=0.48))
    cmds = [move, scan, scan, dict(scan, width=31), {"op": "reset"}, move, scan]
    tape = "".join(json.dumps(c) + "\n" for c in cmds)

    def sense(*flags):
        output = subprocess.check_output([kx, "robot", "run", "printer", *flags],
                                         input=tape, text=True, timeout=15)
        return [json.loads(line) for line in output.splitlines()]

    noisy = ["--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed"]
    a, b, ideal = sense(*noisy, "42"), sense(*noisy, "43"), sense()
    assert a[0] == a[5] and a[1] == a[6] and a[2] == a[3] == a[7]
    assert a[2]["scan"]["distances"] != b[2]["scan"]["distances"]
    for row in (a[2], a[4]):
        depths = row["scan"]["distances"]
        assert depths[len(depths)//2] == row["rays"]["profile"]["distance"]
    pairs = [(x, y) for x, y in zip(a[2]["scan"]["distances"], ideal[2]["scan"]["distances"])
             if y is not None]
    assert 0 < sum(x is None for x, _ in pairs) < len(pairs) // 5
    assert 0.001 < max(abs(x-y) for x, y in pairs if x is not None) <= 0.002001
    print("ok bounded depth noise, dropout, repeated beams, alternate seed and reset")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    kx = parser.parse_args().kx.resolve()
    with tempfile.TemporaryDirectory() as directory:
        repeatability()
        cases(Path(directory))
        occlusions(Path(directory))
