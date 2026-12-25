"""Check traction physics, zero-speed braking and anonymised RGB-D ports."""

import argparse
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "sim/robot/examples"), str(ROOT / "tools")]
import motion_vision
import robot_port
import speed_rig


def execute(cmd, scene, seed, request):
    # The scripted fixture knows the wiring. No learner is invoked.
    adapter = robot_port.Port(robot_port.ports(scene))
    scan = {"op": "scan", "ray": "cam", "width": 128, "height": 96, "rgb": True}
    measurements = []
    tape = []
    options = ["--sensors-only", "--seed", str(seed), "--noise-mm", "2", "--dropout", "0.05"]
    with subprocess.Popen(cmd + options, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:

        def send(action):
            msg = adapter.command((json.dumps(action) + "\n").encode())
            proc.stdin.write(msg)
            proc.stdin.flush()
            return msg

        def receive():
            row = json.loads(adapter.observation(proc.stdout.readline()))
            assert set(row) <= {"v", "tick", "hz", "controls", "scan"} and row["controls"] == ["a", "b"]
            return row

        for i in range(14):
            if i:
                n = 48 if i == 1 else 120 if i == 13 else 12
                values = request if 2 <= i <= 11 else {"a": 0, "b": 0}
                tape.append(send({"op": "step", "ticks": n, "set": values}))
            receive()
            send(scan)
            image = receive()["scan"]
            measurements.append(motion_vision.observe(image))
            scan["crop"] = motion_vision.crop(image)
        proc.stdin.close()
        assert proc.wait(timeout=10) == 0
    return b"".join(tape), measurements


def trial(kx, path, i):
    scene = speed_rig.machine(i, i, i)
    assert scene == speed_rig.machine(i, i, i)
    bodies = {b["id"]: b for b in scene["bodies"]}
    x, _, z = bodies["payload"]["pos"]
    gx, _, gz = scene["goal"]["point"]
    dx, dz = gx - x, gz - z
    assert math.hypot(dx, dz) > 0.4
    # One second of rolling at speed omega*r along each signed axis.
    request = {}
    for key, d in zip(("a", "b"), scene["drives"][:2]):
        u, _, v = d["axis"]
        request[key] = (u * dz - v * dx) / (d["rate"] * bodies[d["b"]]["radius"])
    motion_vision.mount(scene, i)
    scene["touch_pairs"] = [["wheel_x", "bridge"], ["wheel_z", "rail"]]
    path.write_text(json.dumps(scene))
    cmd = [kx, "robot", "run", path]
    tape, points = execute(cmd, scene, i, request)
    rows = list(
        map(
            json.loads,
            subprocess.check_output(cmd + ["--require-held"], input=tape, timeout=10).splitlines(),
        )
    )
    assert rows[-1]["goal"]["held"] >= 60 and len(rows) == len(points)
    assert all(p["ticks"] > 220 for p in rows[-1]["touch_pairs"])
    for row in rows[5:12]:
        vx, _, vz = row["bodies"]["payload"]["v"]
        assert math.hypot(vx - dx, vz - dz) < 0.04
    assert math.hypot(*rows[-1]["bodies"]["payload"]["v"]) < 0.005
    assert math.dist(rows[-1]["bodies"]["payload"]["p"], rows[-2]["bodies"]["payload"]["p"]) < 0.006
    camera = scene["bodies"][-1]
    yaw = 2 * math.asin(camera["quat"][1])
    c, s = math.cos(yaw), math.sin(yaw)
    errors = []
    for row, measured in zip(rows, points):
        x, _, z = [v - o for v, o in zip(row["bodies"]["payload"]["p"], camera["pos"])]
        errors.append(math.dist(measured, (x * c - z * s, x * s + z * c)))
    assert max(errors) < 0.003
    if i == 0:
        # Same drive tape and joints, no friction on either wheel. Motors
        # can turn, but the payload should remain at its original location.
        for name in ("wheel_x", "wheel_z"):
            bodies[name]["friction"] = 0
        path.write_text(json.dumps(scene))
        free = list(map(json.loads, subprocess.check_output(cmd, input=tape, timeout=10).splitlines()))
        assert all(abs(free[9]["drives"][k]["speed"]) > 1 for k in ("m0", "m1"))
        assert math.dist(free[0]["bodies"]["payload"]["p"], free[-1]["bodies"]["payload"]["p"]) < 0.01
        assert not free[-1]["goal"]["success"]
    return rows[-1]["goal"]["distance"], errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--rigs", type=int, default=8)
    args = parser.parse_args()
    if not 8 <= args.rigs <= 4096:
        parser.error("Use 8 to 4096 rigs")
    work = ROOT / "build/servo-lab/speed"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        trials = [trial(args.kx, Path(tmp) / "stage.json", i) for i in range(args.rigs)]
    errors = [e for _, values in trials for e in values]
    print(
        json.dumps(
            {
                "rigs": args.rigs,
                "frames": len(errors),
                "max_final_mm": 1000 * max(d for d, _ in trials),
                "max_vision_mm": 1000 * max(errors),
            }
        )
    )


if __name__ == "__main__":
    main()
