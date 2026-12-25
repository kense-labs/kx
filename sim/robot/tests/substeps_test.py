"""Verify the KX solver clock, reaction forces and tunable joint compliance."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ZERO = [0, 0, 0]
COUNTS = (1, 2, 3, 4, 8, 16, 32)


def step(n, **targets):
    return dict(op="step", ticks=n, set=targets)


def raw(scene, commands, *flags, code=0):
    path.write_text(json.dumps(scene))
    stream = "".join(json.dumps(row) + "\n" for row in commands).encode()
    p = subprocess.run([KX, "robot", "run", path, *flags], input=stream,
                       capture_output=True, timeout=15)
    assert p.returncode == code, (p.returncode, p.stdout[-500:], p.stderr)
    return p.stdout


def rows(scene, commands, *flags, code=0):
    trace = list(map(json.loads, raw(scene, commands, *flags, code=code).splitlines()))
    assert len(trace) == len(commands)+1 and all(s["hz"] == 120 for s in trace)
    return trace


def cube(n, pos):
    # A 1 kg cube beside a static support.
    return dict(version=1, name="solver", substeps=n, bodies=[
        dict(id="base", pos=ZERO, half=[.1]*3),
        dict(id="load", pos=pos, half=[.1]*3, density=125, dynamic=True)])


def joint(kind="hinge", n=4, hz=None):
    # The load acts half a metre from the anchor. Gravity bends the
    # constrained axes even when the motor has no position error.
    suction = kind == "suction"
    scene = cube(n, [0, .2, 0] if suction else [.5, 0, 0])
    drive = dict(id="mount", type=kind, a="base", b="load")
    if kind in ("slide", "spin", "hinge"):
        drive.update(anchor=ZERO, axis=[1, 0, 0] if kind == "slide" else [0, 1, 0])
    if kind in ("slide", "hinge"):
        drive.update(low=-1, high=1)
    if hz is not None:
        drive["constraint_hz"] = hz
    scene.update(drives=[drive], wrench_sensors=[dict(id="w", drive="mount")],
                 ranges=[dict(id="y", link="load", start=ZERO, anchor=[.5, -2, 0])])
    return scene


def clock():
    errors = []
    for n in COUNTS:
        scene = cube(n, [1, 10, 0])
        end = rows(scene, [step(120)])[-1]
        assert end["tick"] == 120
        # Semi-implicit Euler is exact in velocity here. Its 1 s position
        # error is g/(2*120*N) before single-precision rounding.
        body = end["bodies"]["load"]
        error = (10 - 9.81/2) - body["p"][1]
        assert abs(body["v"][1]+9.81) < .001
        assert abs(error-9.81/(240*n)) < .0002, (n, error)
        errors.append(error)
        scene.update(gravity=0, imus=[dict(id="acc", link="load")],
                     impulses=[dict(tick=1, link="load", impulse=[1, 0, 0])])
        _, before, hit, after = rows(scene, [step(1), step(1), step(1)])
        assert before["impulses_applied"] == 0 and after["impulses_applied"] == 1
        assert math.dist(hit["imu"]["acc"]["specific_force"], [120, 0, 0]) < .001
        assert math.dist(after["imu"]["acc"]["specific_force"], ZERO) < .001
    assert all(b < a for a, b in zip(errors, errors[1:]))
    print("ok substeps 120 Hz, one impulse, IMU window and falling error in mm",
          [round(e*1000, 3) for e in errors])


def audit():
    for n in COUNTS:
        scene = cube(n, [0, .2, 0])
        scene.update(tactile=["load"], touch_pairs=[["base", "load"]],
                     load_limits=[dict(link="load", window=5, max_mean=6.15)],
                     goal=dict(link="load", point=[0, .2, 0], radius=.01, max_speed=1, hold=2))
        dense = rows(scene, [step(1)]*5+[step(235)], "--require-held", code=3)
        end = dense[-1]
        assert end == rows(scene, [step(240)], "--require-success")[-1]
        assert end["goal"]["completed_at"] == 2 and end["goal"]["held"] == 0
        assert end["touch_pairs"][0]["ticks"] == end["touch_pairs"][0]["longest"] == 240
        assert end["safety"]["violation_at"] == end["loads"][0]["violation_at"] == 4
        assert abs(end["touch"]["load"]["force"]-9.81) < .001
        assert abs(end["loads"][0]["mean"]-9.81) < .001
        for i in range(1, 6):
            expected = sum(s["touch"]["load"]["force"] for s in dense[1:i+1]) / 5
            assert abs(dense[i]["loads"][0]["mean"] - expected) < 1e-5
        for kind, field, limit in [("slide", "force", 2), ("hinge", "torque", .05)]:
            scene = joint(kind, n)
            scene["gravity"] = 0
            move = dict(step(2, mount=1), effort=dict(mount=limit))
            _, moving, stopped = rows(scene, [move, dict(step(1), effort=dict(mount=0))])
            assert abs(moving["drives"]["mount"][field]-limit) < 1e-5
            assert stopped["drives"]["mount"][field] == 0
    print("ok substeps tactile force, rolling window, task hold, motor limits and warm start")


def bias():
    for kind in ("hinge", "spin", "slide", "weld"):
        sag = []
        for n, hz in [(4, 30), (4, 60), (4, 120), (8, 240), (32, 960)]:
            scene = joint(kind, n, hz)
            cmd = [step(480), dict(op="reset"), step(60), step(420)]
            initial, end, reset, split, replay = rows(scene, cmd)
            assert initial == reset and end == replay
            assert split["tick"] == 60
            sag.append(-end["bodies"]["load"]["p"][1])
            assert abs(sag[-1] - (2-end["ranges"]["y"]["distance"])) < 2e-6
            sensor = end["wrench"]["w"]
            assert sensor["valid"] and abs(math.hypot(*sensor["force"])-9.81) < .002
            assert abs(math.hypot(*sensor["torque"])-4.905) < .003
        assert all(3.8 < sag[i]/sag[i+1] < 4.2 for i in range(3))
        assert sag[4] < sag[3] * .08
        print("ok", kind, "sag in mm at 30/60/120/240/960 Hz", [round(d*1000, 4) for d in sag])
    # Mirrored arms share one support and differ only in constraint frequency.
    scene = joint(hz=30)
    scene["bodies"].append(dict(scene["bodies"][1], id="second", pos=[-.5, 0, 0]))
    scene["drives"].append(dict(scene["drives"][0], id="stiff", b="second", constraint_hz=120))
    bodies = rows(scene, [step(480)])[-1]["bodies"]
    assert 15.8 < bodies["load"]["p"][1] / bodies["second"]["p"][1] < 16.2
    # A new world and a repeated attachment must both use the requested
    # constraint frequency, even though the suction weld is built lazily.
    for hz in (30, 120):
        scene = joint("suction", 4, hz)
        scene["drives"].append(dict(type="thrust", id="up", a="load", anchor=ZERO,
                                    axis=[0, 1, 0], high=20))
        cycle = [step(120, mount=0, up=0), step(120, mount=1, up=20)]
        trace = rows(scene, cycle*2 + [dict(op="reset")] + cycle)
        assert trace[:3] == trace[5:]
        for free, held in [(trace[1], trace[2]), (trace[3], trace[4])]:
            assert not free["drives"]["mount"]["attached"] and held["drives"]["mount"]["attached"]
            assert abs(held["wrench"]["w"]["force"][1] + 10.19) < .002
            stretch = held["bodies"]["load"]["p"][1] - free["bodies"]["load"]["p"][1]
            assert abs(stretch - 10.19/(2*math.pi*hz)**2) < 2e-6
    print("ok suction detachment, recreation and reset")


def compatibility():
    actions = [step(12), step(10, mount=.5), dict(op="reset"), step(29)]
    for flags in [(), ("--sensors-only", "--seed", "32", "--noise-mm", "2", "--dropout", ".1")]:
        scene = joint()
        del scene["substeps"]
        assert raw(scene, actions, *flags) == raw(joint("hinge", 4, 60), actions, *flags)
        assert raw(joint("hinge", 1), actions, *flags) == raw(joint("hinge", 1, 30), actions, *flags)
    for n in [None, 0, 33, -1, 4.0, 1.5, True, "8", {}]:
        assert json.loads(raw(joint(n=n), [], code=2))["error"] == "bad_substeps"
    for n, hz in [(1, 60), (4, 120.000001), (32, 961), (8, .9999), (4, False), (4, "120")]:
        assert json.loads(raw(joint(n=n, hz=hz), [], code=2))["error"] == "bad_drive"
    for hz in (1, 31.25):
        assert rows(joint(hz=hz), [step(1)])[-1]["ok"]
    for kind, body in [("thrust", "load"), ("belt", "base")]:
        scene = cube(4, [1, 0, 0])
        drive = dict(type=kind, id="push", a=body, axis=[1, 0, 0], high=1, constraint_hz=10)
        if kind == "thrust":
            drive["anchor"] = ZERO
        scene["drives"] = [drive]
        assert json.loads(raw(scene, [], code=2))["error"] == "bad_drive"
    print("ok default bytes, Box3D frequency cap, invalid fields and ineligible drives")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "model.json"
        clock()
        audit()
        bias()
        compatibility()
