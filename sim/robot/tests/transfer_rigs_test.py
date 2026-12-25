"""Physical reach checks using the model geometry as an independent test oracle."""

import argparse
import copy
import itertools
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import grip
import grip_vision
import transfer_rigs as rigs

HOME = (-0.4, 0, 0)
CORNERS = ((-1.16, -0.13, -1.02), (-1.16, 0.13, 1.02), (-0.84, 0.13, -1.02), (-0.84, -0.13, 1.02))
PADS = ((1, 0.04, 0), (1, 0.36, 0))


def solve(scene, x, z, yaw):
    """Invert the actual joint axes and anchors. No learned policy is involved."""
    shoulder, wrist = sorted(scene["drives"][:2], key=lambda d: d["a"] != "rail")
    ux, uy, uz = shoulder["axis"]
    vx, vy, vz = wrist["axis"]
    if shoulder["type"] == "slide":
        det = ux * vz - uz * vx
        assert abs(det) > 0.9
        a = ((x + 0.4) * vz - z * vx) / det
        b = (z * ux - (x + 0.4) * uz) / det
    else:
        cx, _, cz = shoulder["anchor"]
        bearing = math.atan2(x - cx, z - cz) - math.atan2(-0.4 - cx, -cz)
        d = math.hypot(x - cx, z - cz)
        if wrist["type"] == "slide":
            a = bearing / uy
            b = (d - math.hypot(-0.4 - cx, -cz)) * math.copysign(1, vx * (-0.4 - cx) - vz * cz)
        else:
            ex, _, ez = wrist["anchor"]
            arm = math.hypot(ex - cx, ez - cz)
            fore = math.hypot(-0.4 - ex, -ez)
            initial = math.remainder(math.atan2(-0.4 - ex, -ez) - math.atan2(ex - cx, ez - cz), math.tau)
            beta = math.copysign(
                math.acos((d * d - arm * arm - fore * fore) / (2 * arm * fore)), initial
            )

            def offset(q):
                return math.atan2(fore * math.sin(q), arm + fore * math.cos(q))

            a = (bearing - offset(beta) + offset(initial)) / uy
            b = (beta - initial) / vy
    targets = {shoulder["id"]: a, wrist["id"]: b, "yaw": yaw - a * uy - b * vy}
    for d in scene["drives"]:
        if d["id"] in targets:
            assert d["low"] <= targets[d["id"]] <= d["high"], (x, z, yaw, d, targets)
    return targets


def check_model(kind, rig, wiring):
    scene = grip.machine(seed=rig, view=rig + 17, family=grip.FAMILIES[rig % len(grip.FAMILIES)])
    before = copy.deepcopy(scene)
    assert rigs.configure(scene, kind, rig, wiring) is scene
    assert scene == rigs.configure(copy.deepcopy(before), kind, rig, wiring)
    # The task and the full sensor configuration must survive replacement.
    for key in before.keys() - {"drives", "bodies"}:
        assert scene[key] == before[key]
    assert scene.keys() == before.keys()
    moving = {"rail", "bridge", "sled"}
    assert [b for b in scene["bodies"] if b["id"] not in moving] == [
        b for b in before["bodies"] if b["id"] not in moving
    ]
    assert len(scene["bodies"]) == len(before["bodies"])
    old = before["drives"][2:]
    next(d for d in old if d["id"] == "yaw").update(low=-3.0, high=3.0)
    assert scene["drives"][2:] == old
    original = rigs.configure(before, kind, rig)["drives"][:2]
    if wiring & 4:
        original.reverse()
    for i, d in enumerate(scene["drives"][:2]):
        peer = original[i]
        assert d["id"] == f"m{i}" and d["a"] == peer["a"] and d["b"] == peer["b"]
        assert d["low"] <= -0.22 and d["high"] >= 0.22
        sign = -1 if wiring & (1 << i) else 1
        assert d["axis"] == [v * sign for v in peer["axis"]]
        assert [d["low"], d["high"]] == sorted((peer["low"] * sign, peer["high"] * sign))
    # Include the interior of the pickup rectangle and both yaw extremes.
    for x, z, yaw in itertools.product(
        (-1.16, -1.08, -1, -0.92, -0.84), (-0.13, 0, 0.13), (-1.02, 1.02)
    ):
        solve(scene, x, z, yaw)
    return scene


def physical(kx, path, scene, substeps, worst):
    if substeps is not None:
        scene["substeps"] = substeps
    path.write_text(json.dumps(scene))
    run = [kx, "robot", "run", path]
    first = '{"op":"step","ticks":111,"set":{}}\n'
    photo = '{"op":"scan","ray":"top","width":128,"height":96}\n'
    sensor = subprocess.check_output(
        [*run, "--sensors-only", "--noise-mm", "2", "--dropout", ".05", "--seed", "31"],
        input=first + photo,
        text=True,
        timeout=10,
    )
    image = json.loads(sensor.splitlines()[-1])["scan"]
    x, z, *_ = grip_vision.locate(image)
    pulses = [{axis: step} for axis in ("m0", "m1") for step in (-0.22, 0.22, 0)]
    poses = (*CORNERS, *PADS, HOME)
    commands = [(200, p) for p in pulses] + [(344, solve(scene, *p)) for p in poses]
    tape = first + "".join(
        json.dumps({"op": "step", "ticks": ticks, "set": targets}) + "\n" for ticks, targets in commands
    )
    lines = subprocess.check_output(run, input=tape, text=True, timeout=15)
    states = list(map(json.loads, lines.splitlines()))
    assert len(states) == 2 + len(commands)
    assert all(row["safety"]["violation_at"] == -1 for row in states)
    for state in states:
        assert all(not body.get("contacts") for name, body in state["bodies"].items() if name != "piece")
    error = math.dist((x, z), states[1]["bodies"]["piece"]["p"][::2])
    assert error < 0.011, error
    worst["vision_m"] = max(worst["vision_m"], error)
    for row, (_, targets) in zip(states[2:], commands):
        for key, v in targets.items():
            drive = row["drives"][key]
            assert abs(drive.get("position", drive.get("angle")) - v) < 0.0005, (key, drive, v)
    for row, (x, z, yaw) in zip([states[1], *states[2 + len(pulses) :]], (HOME, *poses)):
        palm = row["bodies"]["palm"]
        a, y, b = palm["p"]
        q = palm["q"]
        err = {
            "xz_m": math.hypot(x - a, z - b),
            "height_m": abs(y - 1.34),
            "yaw_rad": abs(math.remainder(2 * math.atan2(q[1], q[3]) - yaw, math.tau)),
            "tilt_rad": 2 * math.asin(math.hypot(q[0], q[2])),
        }
        for name, limit in (
            ("xz_m", 0.004),
            ("height_m", 0.005),
            ("yaw_rad", 0.001),
            ("tilt_rad", 0.007),
        ):
            assert err[name] < limit, (x, z, yaw, name, err[name])
            worst[name] = max(worst.get(name, 0), err[name])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--substeps", type=int, choices=(4, 8, 16))
    args = parser.parse_args()
    root = ROOT / "build/transfer-lab"
    root.mkdir(parents=True, exist_ok=True)
    for kind, rig, mask in [("bad", 0, 0), ("cart", True, 0), ("polar", 0, 8), ("skew", -1, 0)]:
        try:
            rigs.configure(grip.machine(), kind, rig, mask)
        except ValueError:
            pass
        else:
            raise AssertionError((kind, rig, mask))
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        for kind in rigs.KINDS:
            worst = {"vision_m": 0.0}
            for mask in range(8):
                scene = check_model(kind, mask, mask)
                physical(args.kx.resolve(), Path(tmp) / "rig.json", scene, args.substeps, worst)
            print(
                json.dumps(
                    {"kind": kind, "cases": 8, "substeps": args.substeps or 4, "max_errors": worst}
                )
            )


if __name__ == "__main__":
    main()
