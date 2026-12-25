"""Exercise sensor-only handling with perturbed workpieces, faults and independent scoring."""

import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import blind_unload
import dual_arm
import handling_policy
import printer_cell
import righting
import sensor_session

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
CASES = {
    "printer": ("unload", "vacuum_unload", 5),
    "gripper": ("orient", "square", 4),
    "righting": ("orient", "upright", 4),
    "printer_cell": ("unload", "gated_upright", 7),
    "dual_arm": ("unload", "inspected_upright", 7),
}


def variant(name, seed):
    if name == "dual_arm":
        return dual_arm.machine(seed=seed, impulse=0)
    if name == "printer_cell":
        return printer_cell.machine(seed=seed)
    scene = json.loads(subprocess.check_output([KX, "robot", "describe", name], timeout=10))
    if name == "righting":
        righting.randomize(scene, seed)
    else:
        part = next(b for b in scene["bodies"] if b["id"] in ("piece", "workpiece"))
        if name == "printer":
            part["pos"][0] += 0.08
            part["pos"][2] -= 0.05
            scene["tactile"] = ["cup"]
        else:
            part["pos"][0] = -1.13
            part["pos"][2] = 0.1
            part["quat"] = [0, math.sin(-0.425), 0, math.cos(-0.425)]
    return scene


def trial(folder, name, scene=None, seed=71, dropout=0.05, blocked=False):
    folder.mkdir()
    task, expected, count = CASES[name]
    model = name
    if scene is not None:
        model = folder / "model.json"
        model.write_text(json.dumps(dict(scene, name="episode")))
    run = [KX, "robot", "run", model]
    sensors = [*run, "--sensors-only", "--seed", str(seed), "--noise-mm", "2", "--dropout", str(dropout)]
    events = []

    def dispatch(io):
        # Simulate the unified caller. Zero-argument calls always return the first frame.
        initial = dict(io(), scene="episode")
        method = handling_policy.choose(initial, task)
        assert method == expected
        assert handling_policy.choose(initial, "orient" if task == "unload" else "unload") is None
        for missing in initial["rays"]:
            rays = initial["rays"].copy()
            del rays[missing]
            assert handling_policy.choose(dict(initial, rays=rays), task) is None
        drives = initial["drives"].copy()
        drives["lower"] = dict(drives["lower"], type="hinge")
        assert handling_policy.choose(dict(initial, drives=drives), task) is None

        def request(**command):
            return dict(io(**command), scene="episode") if command else initial

        try:
            handling_policy.run(request, events.append, method, None)
        except RuntimeError as exc:
            return str(exc)

    stopped = sensor_session.run_policy(sensors, folder, dispatch)
    tape = folder / "actions.jsonl"
    replay = subprocess.run(
        [*run, "--script", tape, "--require-held"], capture_output=True, timeout=20, check=False
    )
    actions = list(map(json.loads, tape.read_bytes().splitlines()))
    end = json.loads(replay.stdout.splitlines()[-1])
    if dropout == 1 or blocked:
        assert stopped and not events and replay.returncode == 3 and not end["goal"]["success"]
        if blocked:
            assert stopped == "Transfer path obstructed"
        assert all(set(a.get("set", {})) <= {"open"} for a in actions)
        return

    assert not stopped and replay.returncode == 0, (name, stopped, replay.stderr, end["goal"])
    assert (
        end["passed"] == count and end["goal"]["success"] and end["goal"]["held"] >= end["goal"]["hold"]
    )
    assert "tray" in end["bodies"][end["goal"]["link"]]["contacts"]
    (evidence,) = events
    assert evidence["event"] == "handled" and evidence["tick"] == end["tick"]
    if name == "printer":
        if scene is None:
            assert evidence["touch_force_n"] is None
        else:
            assert evidence["touch_force_n"] > 0
            # The original tactile entry point must issue the same commands.
            old = folder / "tactile"
            old.mkdir()
            original = sensor_session.run_policy(sensors, old, blind_unload.unload)
            assert original["touch_force_n"] == evidence["touch_force_n"]
            assert tape.read_bytes() == (old / "actions.jsonl").read_bytes()
    else:
        assert min(evidence["grip_force_n"]) >= 2
    if name == "dual_arm":
        views = sum(a.get("ray") == "side" for a in actions)
        assert views == evidence["side_scans"]
        assert views >= 2 if scene is None else views == 0
    return [a["set"] for a in actions if a.get("set")]


def run(directory):
    for name in CASES:
        normal = trial(directory / name, name)
        changed = trial(directory / (name + "-changed"), name, variant(name, 58), seed=58)
        assert normal != changed
        trial(directory / (name + "-lost"), name, dropout=1)
    trial(directory / "blocked", "printer_cell", printer_cell.machine(obstruct=True), blocked=True)
    print("ok five handling interfaces, changed poses, conditional inspection, loss and obstruction")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        run(Path(tmp))
