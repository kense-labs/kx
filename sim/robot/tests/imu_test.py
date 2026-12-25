"""Black-box tests for KX body-mounted accelerometers and gyroscopes."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
Z = [0, 0, 0]
H = math.sqrt(0.5)
SENSORS = ("--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed", "40")


def step(n, **targets):
    return dict(op="step", ticks=n, set=targets)


def close(actual, expected, tol=0.001):
    assert math.dist(actual, expected) < tol, (actual, expected)


def run(model, commands, *options, code=0):
    path.write_text(json.dumps(model))
    data = "".join(json.dumps(c) + "\n" for c in commands).encode()
    p = subprocess.run([KX, "robot", "run", path, *options], input=data, capture_output=True, timeout=15)
    assert p.returncode == code, (p.stdout[-600:], p.stderr)
    return p.stdout


def rows(model, commands, *options):
    data = run(model, commands, *options)
    states = list(map(json.loads, data.splitlines()))
    assert len(states) == len(commands) + 1
    for state in states:
        assert state["ok"] and state["hz"] == 120
        for sample in state["imu"].values():
            assert sample.keys() == {"valid", "gyro", "specific_force"}
            assert sample["valid"] == (state["tick"] > 0)
            if not sample["valid"]:
                assert sample["gyro"] == sample["specific_force"] == Z
    return states


def gravity_and_thrust():
    model = dict(version=1, name="drop", bodies=[
        dict(id="table", pos=[0, -0.1, 0], half=[2, 0.1, 2]),
        dict(id="payload", pos=[0, 2, 0], half=[0.1]*3, dynamic=True, density=125)],
        imus=[dict(id="nav", link="payload"), dict(id="ground", link="table"),
              dict(id="side", link="table", quat=[0, 0, H, H])])
    commands = [step(1), step(30), step(200), dict(op="reset"), step(1)]
    full = rows(model, commands)
    limited = rows(model, commands, *SENSORS)
    for actual, hidden in zip(full, limited):
        assert hidden["imu"] == actual["imu"]
        assert hidden.keys() == {"v", "ok", "scene", "hz", "tick", "imu", "rays", "drives"}
        assert "payload" not in json.dumps(hidden)
    for state in full[1:4]:
        close(state["imu"]["ground"]["specific_force"], [0, 9.81, 0])
        close(state["imu"]["side"]["specific_force"], [9.81, 0, 0])
        close(state["imu"]["nav"]["gyro"], Z)
    for state in full[1:3]:
        close(state["imu"]["nav"]["specific_force"], Z)
    assert full[3]["bodies"]["payload"]["contacts"] == ["table"]
    close(full[3]["imu"]["nav"]["specific_force"], [0, 9.81, 0])
    assert full[4:] == full[:2]

    drone = json.loads((Path(__file__).resolve().parents[1] / "scenes" / "drone.json").read_text())
    drone["bodies"][1]["pos"][1] = 2
    drone["imus"] = [dict(id="nav", link="frame")]
    drone["gravity"] = -6
    thrust = [step(120, **{d["id"]: force for d in drone["drives"]}) for force in (1.5, 2.0, 0.0)]
    _, hover, climb, coast = rows(drone, thrust)
    close(hover["bodies"]["frame"]["v"], Z)
    close(hover["imu"]["nav"]["specific_force"], [0, 6, 0])
    close(climb["bodies"]["frame"]["v"], [0, 2, 0])
    close(climb["imu"]["nav"]["specific_force"], [0, 8, 0])
    close(coast["imu"]["nav"]["specific_force"], Z)
    print("ok IMU free fall, supported rest, mounting axes, hover, climb and coast")


def spinning():
    # A pure couple about Z applied to a 1 kg body with an offset centre of mass.
    # The pairs below are respectively 0.20 m ahead and 0.08 m behind the centre.
    model = dict(version=1, name="spin", gravity=0, bodies=[
        dict(id="frame", pos=[0, 1.5, 0], half=[0.3, 0.2, 0.2], dynamic=True,
             inertial=dict(mass=1, center=[0.08, 0, 0], diagonal=[0.01]*3))],
        imus=[dict(id="com", link="frame", pos=[0.08, 0, 0]),
              dict(id="tip", link="frame", pos=[0.28, 0, 0]),
              dict(id="origin", link="frame"),
              dict(id="rotated", link="frame", pos=[0.28, 0, 0], quat=[H, 0, 0, H])],
        impulses=[dict(tick=5, link="frame", point=[0.18, 0, 0], impulse=[0, 0.15, 0]),
                  dict(tick=5, link="frame", point=[-0.02, 0, 0], impulse=[0, -0.15, 0])],
        rays=[dict(id="probe", link="frame", start=[0, 0, 0.25], axis=[0, 0, 1])])
    dense = rows(model, [step(1)]*107)
    assert dense[5]["imu"]["com"]["gyro"] == Z
    assert 2.99 < dense[6]["imu"]["com"]["gyro"][2] < 3
    for previous, current in zip(dense, dense[1:]):
        w = current["bodies"]["frame"]["omega"][2]
        alpha = 120 * (w - previous["bodies"]["frame"]["omega"][2])
        samples = current["imu"]
        close(samples["com"]["specific_force"], Z)
        close(samples["tip"]["gyro"], [0, 0, w])
        close(samples["tip"]["specific_force"], [-0.2*w*w, 0.2*alpha, 0])
        close(samples["origin"]["specific_force"], [0.08*w*w, -0.08*alpha, 0])
        close(samples["rotated"]["gyro"], [0, w, 0])
        close(samples["rotated"]["specific_force"], [-0.2*w*w, 0, -0.2*alpha])

    commands = [step(5), step(1), dict(op="observe"), dict(op="scan", ray="probe", width=2, height=2),
                step(1), step(100), dict(op="reset"), step(6), step(101), dict(op="reset"), step(107)]
    grouped = rows(model, commands)
    for state in grouped:
        assert state["imu"] == dense[state["tick"]]["imu"]
    assert grouped[-1] == dense[-1]
    tape = path.with_name("actions.jsonl")
    trace = run(model, commands, *SENSORS, "--record", tape)
    assert trace == run(model, [], *SENSORS, "--script", tape)
    assert [json.loads(line)["imu"] for line in trace.splitlines()] == [r["imu"] for r in grouped]
    print("ok IMU offset inertia, tangential and radial acceleration, split steps, scans, reset and replay")


def translation_and_validation():
    # An impulse on the first step must survive aggregation into that sample.
    model = dict(version=1, name="pulse", gravity=0, bodies=[
        dict(id="body", dynamic=True, pos=Z, half=[0.1]*3, density=125, quat=[0, 0, H, H])],
        impulses=[dict(link="body", tick=0, impulse=[0.25, 0, 0])])
    commands = [step(1), step(1), dict(op="reset"), step(2)]
    before = run(model, commands)
    assert b'"imu"' not in before and before == run(dict(model, imus=[]), commands)
    nav = dict(id="nav", link="body")
    _, first, second, _, skipped = rows(dict(model, imus=[nav]), commands)
    close(first["imu"]["nav"]["specific_force"], [0, -30, 0])
    close(second["imu"]["nav"]["specific_force"], Z)
    assert skipped == second
    for invalid in (None, {}, [nav]*33, [nav, nav], [0], [{}], [dict(nav, id="bad id")],
                    [dict(nav, link="missing")], [dict(nav, axis=Z)], [dict(nav, pos=[1, 2])],
                    [dict(nav, pos=[0, 0, 1001])], [dict(nav, quat=[1, 1, 1, 1])]):
        error = json.loads(run(dict(model, imus=invalid), [], code=2))
        assert not error["ok"] and error["error"] in ("bad_imu", "bad_imu_count")
    print("ok IMU first-tick impulse, skipped frame, empty mounts and invalid models")


with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "test.json"
    gravity_and_thrust()
    spinning()
    translation_and_validation()
