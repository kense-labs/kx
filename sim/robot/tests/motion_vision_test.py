"""Compare restricted RGB-D tracking to a separate replay of the physics trajectory."""

import argparse
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import air_table
import motion_rigs
import motion_vision

SCAN = {"op": "scan", "ray": "cam", "width": 128, "height": 96, "rgb": True}


def tape(kind):
    commands = []
    for i in range(1, 19):
        controls = {}
        if i in (1, 7):
            if kind == "air":
                controls = {"m0": 1.5, "m3": 1.3} if i == 1 else {"m0": 0, "m3": 0}
            else:
                u, v = (0.14, -0.11) if kind == "plate" else (0.28, -0.23)
                controls = {"m0": u, "m1": v} if i == 1 else {"m0": 0, "m1": 0}
        commands.append({"op": "step", "ticks": 12, "set": controls})
    return commands


def track(command, actions, seed):
    # The policy gets the limited stream exclusively. No scene state or
    # ground truth is available while choosing the next crop.
    args = command + ["--sensors-only", "--seed", str(seed), "--noise-mm", "2", "--dropout", "0.05"]
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:

        def exchange(action):
            print(json.dumps(action), file=process.stdin, flush=True)
            row = json.loads(process.stdout.readline())
            assert row["ok"] and "bodies" not in row
            return row

        initial = json.loads(process.stdout.readline())
        assert initial["ok"]
        scan = exchange(SCAN)["scan"]
        assert not {"eye", "up", "forward", "ids", "labels"} & scan.keys()
        points = [motion_vision.observe(scan)]
        assert points[0] == motion_vision.observe(dict(scan, eye=[8, 9, 10], forward=[0, 0, 1], ids=[]))
        if seed == 0:
            for invalid in (
                {},
                dict(scan, crop=[0, 0, 129, 96]),
                dict(scan, crop=[False, 0, 128, 96]),
                dict(scan, rgb=[]),
                dict(scan, rgb=[None] * 12288),
                dict(scan, distances=[None] * 12288),
            ):
                for operation in (motion_vision.observe, motion_vision.crop):
                    try:
                        operation(invalid)
                    except ValueError:
                        continue
                    raise AssertionError("Accepted a missing or malformed observation")
        for i, step in enumerate(actions):
            rect = motion_vision.crop(scan)
            x, y, w, h = rect
            assert 0 <= x < x + w <= 128 and 0 <= y < y + h <= 96 and max(w, h) <= 32
            state = exchange(step)
            assert state["tick"] == 12 * (i + 1)
            scan = exchange(dict(SCAN, crop=rect))["scan"]
            assert scan["crop"] == rect and len(scan["rgb"]) == w * h
            p = motion_vision.observe(scan)
            if i == 0:
                assert p == motion_vision.observe(exchange(SCAN)["scan"])
            points.append(p)
        process.stdin.close()
        assert process.wait(timeout=10) == 0
        return points


def trial(kx, path, kind, seed):
    scene = (
        air_table.machine(seed, seed, seed)
        if kind == "air"
        else motion_rigs.machine(kind, seed, seed, seed)
    )
    motion_vision.mount(scene, seed)
    if seed == 0:
        try:
            motion_vision.mount(scene, seed)
        except ValueError:
            pass
        else:
            raise AssertionError("Duplicate camera")
    path.write_text(json.dumps(scene))
    command = [kx, "robot", "run", path]
    actions = tape(kind)
    tracked = track(command, actions, seed)
    # Score after tracking. Convert the independently replayed positions
    # to the true camera axes; no first-frame translation is fitted.
    script = "".join(json.dumps(step) + "\n" for step in actions)
    log = subprocess.check_output(command, input=script, text=True, timeout=10)
    rows = list(map(json.loads, log.splitlines()))
    assert len(rows) == len(tracked)
    cam = next(b for b in scene["bodies"] if b["id"] == "cam_mount")
    yaw = 2 * math.asin(cam["quat"][1])
    c, s = math.cos(yaw), math.sin(yaw)
    sign = -1 if kind == "crane" else 1
    errors = []
    for row, xy in zip(rows, tracked):
        x, _, z = [a - b for a, b in zip(row["bodies"]["payload"]["p"], cam["pos"])]
        err = math.dist(xy, (sign * (c * x - s * z), s * x + c * z))
        assert err < 0.003, (kind, seed, row["tick"], err)
        errors.append(err)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--views", type=int, default=6)
    args = parser.parse_args()
    if not 1 <= args.views <= 4096:
        parser.error("Use 1 to 4096 views")
    work = ROOT / "build/motion-lab"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        for kind in ("plate", "crane", "air"):
            errors = []
            for seed in range(args.views):
                errors.extend(trial(args.kx, Path(tmp) / "model.json", kind, seed))
            print(
                json.dumps(
                    {
                        "kind": kind,
                        "frames": len(errors),
                        "mean_mm": 1000 * sum(errors) / len(errors),
                        "max_mm": 1000 * max(errors),
                    }
                )
            )


if __name__ == "__main__":
    main()
