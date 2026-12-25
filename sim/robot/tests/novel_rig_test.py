"""Geometric reach and sensor checks for the held-out machine, independent of any learned policy."""

import argparse
import copy
from itertools import product
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import motion_vision
import novel_rig


SCAN = dict(op="scan", ray="cam", width=128, height=96, rgb=True)


def body(scene, name):
    return next(b for b in scene["bodies"] if b["id"] == name)


def inputs(scene):
    """Independent inverse kinematics oracle. Only tests see the physical geometry."""
    pivot = body(scene, "bed")["pos"]
    x, y, z = [a-b for a, b in zip(scene["goal"]["point"], pivot)]
    length = math.dist(pivot, body(scene, "payload")["pos"])
    assert y > 0 and math.isclose(math.hypot(x, y, z), length)
    assert math.hypot(x, z) > .4
    result = {}
    # The load axis must lie in the moving plane of each input bearing.
    for d in scene["drives"]:
        if d["type"] != "hinge" or d.get("passive"):
            continue
        u, _, v = d["axis"]
        command = math.atan2(u*z-v*x, y)
        assert d["low"] == -1 and d["high"] == 1 and -1 < command < 1
        result[d["id"]] = command
    assert result.keys() == {"m0", "m1"}
    return result


def run(kx, path, scene, actions, *flags, code=0):
    path.write_text(json.dumps(scene))
    data = "".join(json.dumps(a)+"\n" for a in actions).encode()
    p = subprocess.run([kx, "robot", "run", path, *flags], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (p.returncode, p.stdout[-450:], p.stderr[-450:])
    return list(map(json.loads, p.stdout.splitlines()))


def check_reach(kx, path):
    errors = []
    for wiring, delay in product(range(8), range(13)):
        case = 13*wiring+delay
        args = case, wiring, 79*case
        scene = novel_rig.machine(*args)
        assert scene == novel_rig.machine(*args)
        target = inputs(scene)
        for d in scene["drives"]:
            if d["id"] in target:
                d["delay_ticks"] = delay
        command = dict(op="step", ticks=240, set=target)
        start, end = run(kx, path, scene, [command], "--require-held")
        for name, angle in target.items():
            assert start["drives"][name]["target"] == 0
            assert abs(start["drives"][name]["angle"]) < 1e-5
            assert abs(end["drives"][name]["angle"]-angle) < .002
        assert all(not b.get("contacts") for b in end["bodies"].values())
        goal = end["goal"]
        assert goal["success"] and goal["held"] >= 60 and goal["distance"] < .05
        assert math.hypot(*end["bodies"]["payload"]["v"]) <= .06
        errors.append(goal["distance"])
        if delay == 12:
            # An idle motor pair cannot reach the target. Splitting the
            # successful command, even at its delay boundary, preserves it.
            run(kx, path, scene, [dict(op="step", ticks=240)], "--require-held", code=3)
            states = run(kx, path, scene, [dict(command, ticks=12), dict(op="step", ticks=228),
                                          dict(op="reset"), command], "--require-held")
            assert states[-2:] == [start, end] and states[2] == end
            assert all(states[1]["drives"][k]["applied_target"] == 0 for k in target)
    print(f"ok independent reach {len(errors)} cases, max error {max(errors):.6f} m")


def project(camera, point):
    # For a downward ray image right/down are local +X/+Z respectively.
    dx, dy, dz = [x-y for x, y in zip(point, camera["pos"])]
    _, s, _, c = camera["quat"]
    return ((1-2*s*s)*dx-2*s*c*dz, 2*s*c*dx+(1-2*s*s)*dz, -dy)


def check_camera(kx, path):
    errors = []
    for i in range(12):
        scene = novel_rig.machine(i, i % 8, 221*i)
        motion_vision.mount(scene, 37*i)
        camera = body(scene, "cam_mount")
        sphere = body(scene, "payload")
        command = dict(op="step", ticks=240, set=inputs(scene))
        actual = run(kx, path, scene, [command], "--require-held")[-1]["bodies"]["payload"]["p"]
        for flags, tolerance in (([], .001), (["--noise-mm", "2", "--dropout", ".05", "--seed", str(i)], .006)):
            args = ["--sensors-only", *flags]
            states = run(kx, path, scene, [SCAN, command, SCAN], *args)
            assert all(s["drives"].keys() == {"m0", "m1"} and "bodies" not in s for s in states)
            ref = copy.deepcopy(scene)
            # Only the stationary target exposure relocates the marker. The
            # live runs above start at the true initial pose and use motors.
            body(ref, "payload")["pos"] = scene["goal"]["point"]
            sample = run(kx, path, ref, [SCAN], *args)[1]
            assert sample["tick"] == 0
            for state, point in ((states[1], sphere["pos"]), (states[-1], actual), (sample, scene["goal"]["point"])):
                center, radius = motion_vision.estimate(state["scan"])
                error = math.dist(center, project(camera, point))
                assert error < tolerance and abs(radius-sphere["radius"]) < tolerance, (i, error, radius)
                errors.append(error)
    print(f"ok projection {len(errors)} exposures, max centre error {max(errors):.6f} m")


def check_limits(kx, path):
    moves = [dict(op="step", ticks=300, set=dict(m0=x, m1=y)) for x, y in product((-1, 1), repeat=2)]
    for wiring in range(8):
        scene = novel_rig.machine(wiring, wiring, 7)
        states = run(kx, path, scene, moves)
        for move, row in zip(moves, states[1:]):
            assert all(abs(row["drives"][k]["angle"]-v) < .002 for k, v in move["set"].items())
            assert all(not b.get("contacts") for b in row["bodies"].values())
    for value in (-1.01, 1.01):
        row = run(kx, path, scene, [dict(op="step", ticks=12, set=dict(m0=value))], code=2)[-1]
        assert not row["ok"] and row["tick"] == 0 and row["error"] == "bad_target"
    for args in ((True, 0, 0), (0, -1, 0), (0, 0, 2**31)):
        try:
            novel_rig.machine(*args)
        except ValueError:
            continue
        raise AssertionError(args)
    print("ok 32 actuator corners and invalid requests")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", type=Path, default=ROOT / "build/kx")
    kx = parser.parse_args().kx.resolve()
    work = ROOT / "build/novel-lab"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        path = Path(tmp) / "scene.json"
        check_reach(kx, path)
        check_camera(kx, path)
        check_limits(kx, path)


if __name__ == "__main__":
    main()
