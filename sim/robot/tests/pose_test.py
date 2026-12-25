"""Pose planning over the public JSONL API, including independent playback."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1]).resolve()


def cli(mode, *args, code=0, commands=()):
    model.write_text(json.dumps(scene))
    run = subprocess.run([KX, "robot", mode, model, *map(str, args)], text=True,
                         input="".join(json.dumps(c) + "\n" for c in commands),
                         capture_output=True, timeout=20)
    assert run.returncode == code, (args, run.stdout[-900:], run.stderr)
    return [json.loads(line) for line in run.stdout.splitlines()]


def fixture(count):
    # A single wrist or a Cartesian stage plus three revolute axes. Specify
    # the actuator inertia separately from the small collision proxies.
    bodies, drives = [], []
    for i in range(count + 1):
        point = [0, i * .25, 0]
        bodies.append(dict(id=f"part{i}", pos=point, half=[.079]*3, dynamic=bool(i)))
        if i:
            bodies[-1]["inertial"] = dict(mass=1, diagonal=[.08]*3)
            limit = 3 if count == 1 else .9
            drives.append(dict(id=f"axis{i}", type="hinge" if count == 1 or i > 3 else "slide",
                               a=f"part{i-1}", b=f"part{i}", anchor=point, effort=15, rate=4,
                               axis=[int(j == (i-1) % 3) for j in range(3)], low=-limit, high=limit))
    return dict(version=1, name="wrist", gravity=0, bodies=bodies, drives=drives,
                goal=dict(link=f"part{count}", point=point, radius=.005, hold=12,
                          max_speed=.05, max_angular_speed=.05))


def solve(*args):
    result, = cli("plan", *args, "--budget", 64)
    assert result["success"] and result["verified"] and result["baseline"]["held"] == 0
    final = cli("run", *args, "--require-held", commands=result["actions"])[-1]
    goal = final["goal"]
    assert goal["success"] and goal["held"] == result["best"]["held"] >= goal["hold"]
    assert goal["distance"] == result["best"]["distance"] <= goal["radius"]
    if "quat" in goal or "up" in goal:
        key = "quat" if "quat" in goal else "up"
        assert goal[key] == result[key]
        assert goal["angle_error"] == result["best"]["angle_error"] <= goal["angle_tolerance"]
    if "max_angular_speed" in goal:
        assert goal["angular_speed"] == result["best"]["angular_speed"] <= goal["max_angular_speed"]
    return result


with tempfile.TemporaryDirectory() as directory:
    model = Path(directory) / "test.json"
    scene = fixture(1)
    q = [math.sin(.6), 0, 0, math.cos(.6)]
    options = ["--angle-tolerance", .01, "--orient", *q]
    outcome = solve(*options)
    assert abs(outcome["baseline"]["angle_error"] - 1.2) < 1e-6
    assert outcome["baseline"]["distance"] == 0
    for sign in [-1, 1]:
        turn = solve("--orient", sign, 0, 0, 0, "--angle-tolerance", .15)
        assert abs(turn["baseline"]["angle_error"] - math.pi) < 1e-6
        if sign == -1:
            tape = turn["actions"]
        else:
            assert tape == turn["actions"]
    failed, = cli("plan", "--orient", 0, 1, 0, 0, "--budget", 10, code=3)
    assert failed["verified"] and not failed["success"] and failed["best"]["angle_error"] > 3
    scene.pop("goal")
    solve(*options, "--max-angular-speed", .05, "--reach", "part1", 0, .25, 0)
    print("ok orientation-only motion, half turns, equivalent signs, unreachable orientation and --reach")

    scene = fixture(1)
    scene["checkpoints"] = [dict(scene["goal"], id="turn", quat=q, angle_tolerance=.01)]
    stage = solve()
    assert stage["checkpoints"][0]["completed_at"] > 0
    scene.pop("checkpoints")
    motion = [dict(op="step", ticks=20, set={"axis1": 1.2})]
    goal = cli("run", "--require-held", commands=motion, code=3)[-1]["goal"]
    assert goal["distance"] < 1e-6 and goal["angular_speed"] > 1 and goal["held"] == 0
    cli("run", "--max-angular-speed", 5, "--require-held", commands=motion)
    print("ok orientation at intermediate stage and independent angular speed gate")

    scene = fixture(6)
    scene["goal"].update(point=[.24, 1.6037058, -.20339559],
                         quat=[.019490937, -.28682882, .31948495, .9029279], angle_tolerance=.01)
    pose = solve()
    assert pose["parameters"] == 6 and all(abs(v) > .05 for v in pose["actions"][0]["set"].values())
    print("ok six-axis plan with replay", pose["rollouts"], "trials", pose["best"])

    scene = fixture(1)
    for bad in (["--orient", 1, 0], ["--orient", 0, 0, 0, 0], ["--angle-tolerance", .1],
                options * 2, ["--max-angular-speed", -1], ["--angle-tolerance", 3.15]):
        for mode in ("run", "plan"):
            assert cli(mode, *bad, code=2)[0]["error"] == "bad_pose"
    for fields in (dict(quat=[0]*4), dict(angle_tolerance=.1), dict(max_angular_speed=-1),
                   dict(quat=q, angle_tolerance=3.15)):
        scene["goal"] = dict(fixture(1)["goal"], **fields)
        assert not cli("run", code=2)[0]["ok"]
    print("ok invalid pose arguments and scene goals")

    # Float32 products at exactly zero and pi must not overrun either gate.
    body = dict(id="turn", pos=[0]*3, half=[.04]*3, dynamic=True)
    scene = dict(name="edge", version=1, gravity=0, bodies=[body],
                 goal=dict(link="turn", point=[0]*3, hold=1,
                           quat=[.4898914553, .0033381413, .8717770465, 0],
                           angle_tolerance=math.pi))
    for tolerance in (math.pi, 0):
        if tolerance == 0:
            body["quat"] = [.73419676026, .08584920464, .38756553557, .55079759162]
            scene["goal"].update(quat=body["quat"], angle_tolerance=0)
        for _ in range(2):
            state = cli("run", "--require-held", commands=[dict(op="step", ticks=1)])[-1]
            assert state["goal"]["angle_error"] == state["goal"]["angle_tolerance"]
            scene["goal"]["quat"] = [-x for x in scene["goal"]["quat"]]
    print("ok zero and pi angular tolerance boundaries")

    scene = fixture(1)
    up = [0, math.cos(.82), math.sin(.82)]
    tilt = solve("--angle-tolerance", .012, "--up", *up)
    assert abs(tilt["baseline"]["angle_error"] - .82) < 1e-6 and "quat" not in tilt
    scene["goal"].update(up=up, angle_tolerance=.012)
    assert tilt["actions"] == solve()["actions"]
    scene["checkpoints"] = [dict(scene["goal"], id="tilted")]
    assert solve()["checkpoints"][0]["completed_at"] > 0
    # Yawing at rest preserves +Y even when the complete orientation is wrong.
    scene = fixture(1)
    scene["goal"].update(up=[0, 1, 0], angle_tolerance=0)
    scene["bodies"][1]["quat"] = [0, math.sin(.9), 0, math.cos(.9)]
    still = [dict(op="step", ticks=24)]
    last = cli("run", "--require-held", commands=still)[-1]
    assert last["goal"]["angle_error"] == 0 and "quat" not in last["goal"]
    last = cli("run", "--orient", 0, 0, 0, 1, "--require-held", commands=still, code=3)[-1]
    assert "up" not in last["goal"] and abs(last["goal"]["angle_error"]-1.8) < 1e-5
    last = cli("run", "--up", 0, -1, 0, "--require-held", commands=still, code=3)[-1]
    assert abs(last["goal"]["angle_error"]-math.pi) < 1e-6
    scene["goal"].pop("up")
    scene["goal"]["quat"] = [0, 0, 0, 1]
    assert "quat" not in cli("run", "--up", 0, 1, 0, "--require-held", commands=still)[-1]["goal"]
    for args in (["--up", 1, 0], ["--up", 0, 0, 0], ["--up", 0, 2, 0],
                 ["--up", 0, 1, 0]*2, ["--up", 0, 1, 0, "--orient", 0, 0, 0, 1]):
        for mode in ("run", "plan"):
            assert cli(mode, *args, code=2)[0]["error"] == "bad_pose"
    scene["goal"]["up"] = up
    assert cli("run", code=2)[0]["error"] == "bad_orientation"
    del scene["goal"]["quat"]
    for bad in ([], [0, 0, 0], [1, 1, 0], "Y", None):
        scene["goal"]["up"] = bad
        assert cli("run", code=2)[0]["error"] == "bad_orientation"
    print("ok free twist, directed up vector, antipode, pose overrides and plan replay")
