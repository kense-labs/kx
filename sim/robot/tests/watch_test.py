"""Exercise the live task CLI, sensor-only tracking and compiled replay examples."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import evaluate_belt
from evaluate_route import ROOT, TASKS, read_end
from evaluate_watch import initial_prefix, motor_targets, record
from post_watch import Watch

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ROBOT = ROOT / "sim" / "robot"


def run(out, kind, task, *args, code=0):
    cmd = [sys.executable, ROOT / "tools/robot_task.py", kind, task, "--out", out, "--kx", KX, *args]
    p = subprocess.run(cmd, capture_output=True, timeout=35)
    assert p.returncode == code, (cmd, p.returncode, p.stdout[-500:], p.stderr)
    report = json.loads(p.stdout)
    if code == 2:
        assert not out.exists() and report["error"]
        return
    assert report["success"] == (code == 0) and report["replay_identical"]
    for obs in map(json.loads, (out / "observations.jsonl").read_bytes().splitlines()):
        assert obs["scene"] == "episode"
        assert not (
            {
                "contact_impulses",
                "impulses_applied",
                "safety",
                "touch_pairs",
                "checkpoints",
                "bodies",
                "goal",
                "passed",
            }
            & obs.keys()
        )
        assert "ids" not in obs.get("scan", {})
    return (evaluate_belt.measure if kind == "belt_cell" else record)(out, report)


def embedded(out, name):
    assert (out / "actions.jsonl").read_bytes() == (ROBOT / "tasks" / (name + ".jsonl")).read_bytes()
    assert json.loads((out / "original-model.json").read_text()) == json.loads(
        (ROBOT / "scenes" / (name + ".json")).read_text()
    )


def watch(root):
    now, old, full = (root / name for name in ["now", "old", "full"])
    args = ["scara", TASKS[0], "--seed", "3", "--post", "crossing"]
    new = run(now, *args)
    before = run(old, *args, "--mode", "plan", code=3)
    equivalent = run(full, *args, "--mode", "full")
    embedded(now, "watch")
    assert new["mode"] == "watch" and new["passed"] == 6
    assert new["applied"] == [952] and new["paused"] == [960] and new["resumed"] == [1008]
    assert initial_prefix(now, 952) == initial_prefix(old, 952)
    assert before["safety"] == dict(pair=["blue", "post"], violation_at=1074)
    assert new["watch_pixels"] < equivalent["watch_pixels"] / 25
    assert motor_targets(now) == motor_targets(full) and read_end(now) == read_end(full)
    print(
        "ok matching disturbance, plan-only collision, cropped and full monitoring with identical motors"
    )
    two = run(root / "two", "polar", TASKS[0], "--seed", "3", "--post", "returning")
    assert two["recovered"] and len(two["paused"]) == 2 and max(two["delays"]) <= 12
    back = run(root / "back", "scara", "把紫色圆片推到金色目标区", "--seed", "29", "--post", "crossing")
    assert back["retreats"] == 1 and back["recovered"]
    clear = run(root / "clear", "plotter", TASKS[0], "--post", "loose")
    assert not clear["paused"] and not clear["applied"] and not clear["recovered"]
    partial = root / "partial"
    run(partial, "plotter", "push the blue puck to the green target", "--seed", "3", "--dropout", ".6")
    partial_report = json.loads((partial / "summary.json").read_bytes())
    assert partial_report["success"] and partial_report["policy_stop"] == "Cannot resolve a flat surface"
    assert json.loads((now / "summary.json").read_bytes())["policy_stop"] is None
    print("ok second impulse, radial retreat and stationary control")


def missing():
    image = dict(width=128, height=96, fov_y=0.96, aspect=1.6)
    events, steps = [], []

    def request(**cmd):
        if cmd["op"] == "step":
            steps.append(cmd)
            return dict(tick=6 * len(steps))
        return dict(scan=dict(**image, rgb=[], distances=[], crop=cmd["crop"]))

    def note(event, tick, **info):
        events.append(event)

    w = Watch(request, dict(**image, rgb=[123], distances=[3.0]), 123, note)
    try:
        w.monitor(0, [0, 0], [0.6, 0])
    except RuntimeError as err:
        assert "holding position" in str(err)
    else:
        raise AssertionError("Motion must stop if the obstacle disappears")
    assert events == ["pause"] and steps == [dict(op="step", ticks=6, set={})] * 16
    print("ok simulated sustained occlusion holds servo targets and never resumes")


def invalid_calibration(root):
    original = (ROBOT / "calibrations/scara.json").read_text()
    bad = root / "bad.json"
    for data in (
        "null",
        "[]",
        "{}",
        "x" * 65537,
        "[" * 1200 + "]" * 1200,
        "invalid payload",
        original.replace('"version": 1', '"version": true'),
        original.replace('"version": 1', '"version": 1, "version": 1'),
        original.replace('"version": 1', '"version": 1e400'),
        json.dumps(dict(json.loads(original), samples=5)),
        (ROBOT / "calibrations/polar.json").read_text(),
    ):
        bad.write_text(data)
        run(root / "invalid", "scara", TASKS[0], "--load", bad, code=2)
    fifo = root / "waiting"
    os.mkfifo(fifo)
    run(root / "invalid", "scara", TASKS[0], "--load", fifo, code=2)
    for policy, arg in [("route_policy.py", TASKS[0]), ("panel_policy.py", "red")]:
        result = subprocess.run(
            [sys.executable, ROBOT / "examples" / policy, arg, "--load", fifo],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=3,
        )
        assert result.returncode == 2 and not result.stdout and b"regular" in result.stderr
    print(
        "ok untrained, invalid and mismatched calibrations rejected before recording, nonblocking FIFO"
    )


def conveyor(root):
    path = root / "red"
    args = [
        "belt_cell",
        evaluate_belt.TASKS[0],
        "--speed",
        ".78",
        "--spacing",
        ".88",
        "--dropout",
        ".12",
    ]
    good = run(path, *args)
    late = run(root / "late", *args, "--mode", "late", code=3)
    embedded(path, "belt_cell")
    assert good["fire_tick"] == 152 and good["mode"] == "intercept"
    assert late["fire_tick"] == 185 and late["safety"]["violation_at"] == 265
    assert not (path / "calibration.json").exists()
    mid = run(root / "middle", "belt_cell", evaluate_belt.TASKS[4], "--seed", "4")
    assert mid["reference"] == "middle" and mid["selected"] == mid["order"][1]
    for seed in ["13", "16"]:
        stopped = run(root / ("lost-" + seed), *args[:-1], ".9", "--seed", seed, code=3)
        assert stopped["fire_tick"] is None and stopped["stop"] == "Missed safe interception window"
        assert all(t == -1 for t in stopped["touches"].values())
    for kind, task, options in [
        ("belt_cell", "按红键", []),
        ("belt_cell", "分拣红色工件", ["--mode", "watch"]),
        ("belt_cell", "分拣红色工件", ["--speed", "nan"]),
        ("belt_cell", "分拣红色工件", ["--post", "bumped"]),
        ("scara", "分拣蓝色方块", []),
        ("polar", "按金键", ["--post", "crossing"]),
        ("plotter", "按红键", ["--mode", "intercept"]),
        ("scara", TASKS[0], ["--spacing", "1.0"]),
    ]:
        run(root / "bad", kind, task, *options, code=2)
    print("ok belt task entry point, spatial reference, wrong return contact and incompatible arguments")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        watch(Path(folder))
        missing()
        conveyor(Path(folder))
        invalid_calibration(Path(folder))
