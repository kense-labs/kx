"""Test two physical mechanisms and a policy with no access to the simulated world."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "examples"))
import dual_arm
from sensor_session import run_policy

KX = Path(sys.argv[1]).resolve()


def lines(path):
    return list(map(json.loads, path.read_text().splitlines()))


def policy_replay(case):
    actions = iter(lines(case/"actions.jsonl"))
    observations = iter(lines(case/"observations.jsonl"))
    current = next(observations)

    def request(**cmd):
        nonlocal current
        if cmd:
            assert next(actions) == cmd
            current = next(observations)
        assert not {"goal", "bodies", "passed", "checkpoints", "impulses_applied"}.intersection(current)
        if "scan" in current:
            assert set(current["scan"]) == {"ray", "width", "height", "distances", "fov_y", "aspect"}
        return current

    with patch.object(Path, "read_text", side_effect=AssertionError("policy read a file")), \
            patch.object(subprocess, "Popen", side_effect=AssertionError("policy started a simulator")):
        dual_arm.policy(request)
    assert next(actions, None) is None and next(observations, None) is None


def check_support(case, report):
    # Ask the physics engine for every intermediate state from the hit to
    # retraction. This includes the intervals between policy observations.
    steps = []
    tick = 0
    last = report["after_tick"] + 174
    for cmd in lines(case/"actions.jsonl"):
        if tick == last:
            break
        if cmd["op"] != "step":
            continue
        if tick + cmd["ticks"] >= report["disturbance_tick"]:
            steps.append(dict(cmd, ticks=1))
            steps.extend([dict(op="step", ticks=1)]*(cmd["ticks"]-1))
        else:
            steps.append(cmd)
        tick += cmd["ticks"]
    assert tick == last
    trace = subprocess.check_output([KX, "robot", "run", case/"model.json"],
                                    input="".join(json.dumps(c)+"\n" for c in steps),
                                    timeout=25, text=True)
    count = 0
    for state in map(json.loads, trace.splitlines()):
        if state["tick"] < report["disturbance_tick"]:
            continue
        body = state["bodies"]
        assert set(body["piece"]["contacts"]) == {"finger1", "finger2"}
        assert not body["observer"]["contacts"] and not body["boom"]["contacts"]
        assert all(t["force"] > 2 and t["contact"] for t in state["touch"].values())
        count += 1
    assert count == last - report["disturbance_tick"] + 1


def obstruct(directory, height):
    directory.mkdir()
    model = dual_arm.machine()
    # A bar intersects the first camera pose. A full screen blocks both poses.
    model["bodies"].append(dict(id="screen", pos=[-1.18, .65, .5], half=[.3, height, .023]))
    if height < .1:
        _, rows = dual_arm.evaluate(KX, directory, model, dual_arm.policy, None, 2, .05, False)
        views = [s for s in rows if s.get("scan", {}).get("ray") == "side"]
        assert len(views) == 3 and rows[-1]["passed"] == 7
        assert views[0]["scan"]["eye"][1] - views[1]["scan"]["eye"][1] > .10
        policy_replay(directory)
    else:
        path = directory/"model.json"
        path.write_text(json.dumps(model))
        try:
            run_policy([KX, "robot", "run", path, "--sensors-only"], directory, dual_arm.policy)
        except dual_arm.MissingFace:
            pass
        else:
            raise AssertionError("transfer proceeded with no useful side view")
        state = lines(directory/"observations.jsonl")[-1]
        assert state["scan"]["ray"] == "side" and all(t["contact"] for t in state["touch"].values())
        assert state["drives"]["tilt"]["target"] == 0 and state["drives"]["x"]["position"] < 0


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for name, force in [("demo", None), ("left", -.5), ("stable", 0)]:
        case = root/name
        case.mkdir()
        report = dual_arm.experiment(KX, case, None, 2, .05, impulse=force)
        policy_replay(case)
        assert report["success"] and report["held"] >= 90 and report["replay_identical"]
        if force == 0:
            assert report["views"] == 0
            assert not any("shoulder" in cmd.get("set", {}) for cmd in lines(case/"actions.jsonl"))
            continue
        assert report["views"] == 2 and not report["uncorrected"]["success"]
        assert .11 < abs(report["before_rad"]) < .25 and report["after_rad"] < .012
        assert report["scan_error_rad"] < .01 and report["error_m"] < .02
        assert math.copysign(1, report["offset_m"]) == math.copysign(1, report["impulse_ns"])
        check_support(case, report)
        if force is None:
            assert not report["turn_only"]["success"]
            assert json.loads((ROOT/"scenes/dual_arm.json").read_text()) == json.loads((case/"model.json").read_text())
            assert (ROOT/"tasks/dual_arm.jsonl").read_bytes() == (case/"actions.jsonl").read_bytes()
    print("ok opposite impulses, continuously supported grip, selective camera motion and translation correction")
    for seed in (6, 15, 22, 50, 103, 174):
        folder = root/str(seed)
        folder.mkdir()
        result = dual_arm.experiment(KX, folder, seed, 5, .1)
        assert result["views"] >= 2 and result["error_m"] < .025 and result["after_rad"] < .035
        policy_replay(folder)
    obstruct(root/"strip", .033)
    obstruct(root/"screen", .18)
    print("ok noisy wrist views, lower camera on occlusion and stop while gripping after a second failure")
