"""Check direct positioning, physical clearances, and cropped RGB-D tracking."""

import argparse
import itertools
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import motion_vision
import servo_rigs


def solution(scene):
    """Ground-truth test fixture using only joint positions in the generated model."""
    x, _, z = next(b["pos"] for b in scene["bodies"] if b["id"] == "payload")
    gx, _, gz = scene["goal"]["point"]
    command = {}
    for drive in scene["drives"][:2]:
        if drive["type"] == "slide":
            u, _, v = drive["axis"]
            angle = u * (gx - x) + v * (gz - z)
        else:
            elbow = next(d for d in scene["drives"] if d["a"] == drive["b"])
            ex, _, ez = elbow["anchor"]
            a, _, b = drive["anchor"]
            l = math.hypot(ex - a, ez - b)
            r = math.hypot(ex - x, ez - z)
            # Intersect the shoulder and destination circles. Choose the
            # same branch of the two intersections as the home mechanism.
            dx, dz = gx - a, gz - b
            span = math.hypot(dx, dz)
            near = (l * l + span * span - r * r) / (2 * span)
            lateral = math.copysign(math.sqrt(l * l - near * near), a)
            ux = (dx * near + dz * lateral) / span
            uz = (dz * near - dx * lateral) / span
            angle = drive["axis"][1] * math.atan2(
                ux * (ez - b) - uz * (ex - a), ux * (ex - a) + uz * (ez - b)
            )
        assert 0.1 < abs(angle) < drive["high"]
        command[drive["id"]] = angle
    return command


def tape(scene):
    def step(n, values):
        return {"op": "step", "ticks": n, "set": values}

    moves = [step(48, {})]
    for d in scene["drives"][:2]:
        # Test small, signed 5% motor motions before the longer traverse.
        for scale in (0.05, -0.05, 0):
            moves.append(step(36, {d["id"]: d["high"] * scale}))
    command = solution(scene)
    for i in range(1, 17):
        moves.append(step(12, {name: value * i / 16 for name, value in command.items()}))
    moves.append(step(120, command))
    return moves


def guard(scene):
    """Every collision-enabled pair with a dynamic endpoint, at every physics tick."""
    fixed_pairs = [{d["a"], d["b"]} for d in scene["drives"]]
    links = [b for b in scene["bodies"] if not b.get("visual_only")]
    pairs = [
        [a["id"], b["id"]]
        for a, b in itertools.combinations(links, 2)
        if (a.get("dynamic") or b.get("dynamic")) and {a["id"], b["id"]} not in fixed_pairs
    ]
    # KX has separate 64-pair budgets for forbidden contacts and counters.
    assert 1 <= len(pairs) <= 128
    scene["avoid_pairs"] = pairs[:64]
    if len(pairs) > 64:
        scene["touch_pairs"] = pairs[64:]


def replay(args, moves):
    script = "".join(json.dumps(action) + "\n" for action in moves)
    rows = list(
        map(json.loads, subprocess.check_output(args, input=script, text=True, timeout=15).splitlines())
    )
    assert len(rows) == len(moves) + 1 and all(r["ok"] for r in rows)
    return rows


def track(command, seed, moves):
    # Choose the next crop before the reference replay reads the mechanism.
    options = ["--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed", str(seed)]
    scan = {"op": "scan", "ray": "cam", "width": 128, "height": 96, "rgb": True}
    points = []
    with subprocess.Popen(
        command + options, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE
    ) as proc:

        def exchange(action):
            if action is not None:
                print(json.dumps(action), file=proc.stdin, flush=True)
            state = json.loads(proc.stdout.readline())
            assert state["ok"] and "bodies" not in state
            return state

        for step in [None, *moves]:
            state = exchange(step)
            assert list(state["drives"]) == ["m0", "m1"]
            image = exchange(scan)["scan"]
            points.append(motion_vision.observe(image))
            scan["crop"] = motion_vision.crop(image)
        proc.stdin.close()
        assert proc.wait(timeout=10) == 0
    return points


def trial(kx, path, kind, seed):
    scene = servo_rigs.machine(kind, seed, seed, seed)
    assert scene == servo_rigs.machine(kind, seed, seed, seed)
    motion_vision.mount(scene, seed)
    guard(scene)
    path.write_text(json.dumps(scene))
    cmd = [kx, "robot", "run", path]
    moves = tape(scene)
    tracked = track(cmd, seed, moves)
    rows = replay(cmd + ["--require-held"], moves)
    end = rows[-1]
    assert end["safety"]["violation_at"] == -1
    assert all(item["first_at"] == -1 for item in end.get("touch_pairs", []))
    assert end["goal"]["held"] >= 60 and end["goal"]["distance"] < 0.003
    p = [r["bodies"]["payload"]["p"] for r in rows]
    assert math.dist(p[0], p[1]) < 0.001
    for i in (2, 5):
        plus = [a - b for a, b in zip(p[i], p[1])]
        minus = [a - b for a, b in zip(p[i + 1], p[1])]
        assert min(math.hypot(*plus), math.hypot(*minus)) > 0.024
        assert sum(a * b for a, b in zip(plus, minus)) < 0
    if kind == "fivebar":
        assert all(r["drives"][j]["torque"] == 0 for r in rows for j in ("elbow0", "elbow1", "pin"))
    camera = next(b for b in scene["bodies"] if b["id"] == "cam_mount")
    yaw = 2 * math.asin(camera["quat"][1])
    c, s = math.cos(yaw), math.sin(yaw)
    errors = []
    for truth, measurement in zip(p, tracked):
        dx, _, dz = [v - o for v, o in zip(truth, camera["pos"])]
        errors.append(math.dist(measurement, (c * dx - s * dz, s * dx + c * dz)))
    assert max(errors) < 0.003
    if seed == 0:
        # A real obstruction in the path must be detected by the same guard.
        scene["bodies"].append(
            {"id": "obstacle", "pos": scene["goal"]["point"], "half": [0.08, 0.08, 0.08]}
        )
        scene["avoid_pairs"] = [["payload", "obstacle"]]
        path.write_text(json.dumps(scene))
        assert replay(cmd, moves)[-1]["safety"]["violation_at"] > 0
    return math.dist(p[0], p[1]), end["goal"]["distance"], errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--rigs", type=int, default=8)
    args = parser.parse_args()
    if not 8 <= args.rigs <= 4096:
        parser.error("Use 8 to 4096 rigs")
    base = ROOT / "build/servo-lab"
    base.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as temp:
        for kind in servo_rigs.KINDS:
            trials = [trial(args.kx, Path(temp) / "fixture.json", kind, i) for i in range(args.rigs)]
            drift, end, tracked = zip(*trials)
            errors = list(itertools.chain.from_iterable(tracked))
            print(
                json.dumps(
                    {
                        "kind": kind,
                        "rigs": args.rigs,
                        "frames": len(errors),
                        "max_drift_mm": 1000 * max(drift),
                        "max_final_mm": 1000 * max(end),
                        "mean_vision_mm": 1000 * sum(errors) / len(errors),
                        "max_vision_mm": 1000 * max(errors),
                    }
                )
            )


if __name__ == "__main__":
    main()
