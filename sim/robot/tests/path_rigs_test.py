"""Physical stop-and-return checks with independently measured waypoint poses."""

import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT/"build/kx").resolve()
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import path_rigs


SCANS = [dict(op="scan", ray=f"v{i}", width=128, height=96) for i in range(3)]
DURATIONS = (240, 320, 280, 420, 360)


def kx(path, model, commands, expected=0):
    path.write_text(json.dumps(model))
    args = [KX, "robot", "run", path]
    if "goal" in model:
        args.append("--require-held")
    tape = "".join(json.dumps(c)+"\n" for c in commands)
    p = subprocess.run(args, input=tape, text=True, capture_output=True, timeout=20)
    assert p.returncode == expected, (p.stderr, p.stdout[-500:])
    frames = list(map(json.loads, p.stdout.splitlines()))
    assert len(frames) == len(commands)+1 and all(row["ok"] for row in frames)
    return frames


def error(a, b):
    p, q = a["quat"], b["quat"]
    cosine = abs(sum(u*v for u, v in zip(p, q)))/(math.hypot(*p)*math.hypot(*q))
    return math.dist(a["point"], b["point"]), 2*math.acos(min(1., cosine))


def sample(file, kind, seed, long_route, stats):
    scene = path_rigs.machine(kind, seed)
    old = path_rigs.RIGS[kind][0](seed)
    limits = old.pop("goal")
    assert scene == old and not scene.keys() & {"goal", "checkpoints"}
    assert all(len(set(b["rgb"])) == 1 for b in scene["bodies"])
    controls = {d["id"]: d for d in scene["drives"] if d["type"] != "weld"}
    assert len(controls) == 6
    options = dict(stops=5, durations=DURATIONS) if long_route else {}
    moves = path_rigs.steps(kind, seed, **options)
    assert path_rigs.steps(kind, seed, **options) == moves
    assert [c["ticks"] for c in moves] == (list(DURATIONS) if long_route else [360]*3)
    assert moves[0]["set"] == moves[-1]["set"] and moves[-1]["set"] is not moves[0]["set"]
    for c in moves:
        assert c.keys() == {"op", "ticks", "set"} and c["op"] == "step"
        assert c["set"].keys() == controls.keys()
        assert all(controls[k]["low"] < v < controls[k]["high"] for k, v in c["set"].items())

    # First run: no goal, no checkpoints, no installed task metadata.
    frames = kx(file, scene, [c for move in moves for c in (move, *SCANS)])
    assert all(f.get("goal") is None for f in frames)
    poses = []
    for n, move in enumerate(moves):
        end = frames[1+4*n]
        tool = end["bodies"]["tool"]
        poses.append(dict(limits, point=tool["p"], quat=tool["q"]))
        assert not tool["contacts"]
        for k, v in move["set"].items():
            drive = end["drives"][k]
            assert abs(drive.get("position", drive.get("angle"))-v) < .001
        for photo in frames[2+4*n:5+4*n]:
            assert photo["tick"] == end["tick"]
            scan = photo["scan"]
            # Offline visibility only. Measure the working head on the mill
            # rather than crediting its bare spindle.
            label = scan["labels"].index("head" if kind == "mill" else "tool")
            pixels = [i for i, hit in enumerate(scan["ids"]) if hit == label]
            assert len(pixels) >= 35, (kind, seed, n, scan["ray"], len(pixels))
            assert all(0 < i%128 < 127 and 0 < i//128 < 95 for i in pixels)
            stats["pixels"].append(len(pixels))
    for left, right in zip(poses, poses[1:]):
        distance, angle = error(left, right)
        assert distance > 2*limits["radius"] and angle > 2*limits["angle_tolerance"]
        stats["distance"].append(distance)
        stats["angle"].append(angle)
    assert all(p < .005 and q < .005 for p, q in (error(poses[0], poses[-1]), error(poses[0], limits)))

    # Only the independent scorer sees the measured stop poses. Use native
    # ordered checkpoints and inspect every one of the last 60 physical ticks.
    points = [dict(pose, id=f"point{i}") for i, pose in enumerate(poses[:-1])]
    grade = dict(scene, checkpoints=points, goal=poses[-1])
    assert limits["hold"] == 60
    split = []
    for move in moves:
        split.append(dict(move, ticks=move["ticks"]-60))
        split.extend(dict(op="step", ticks=1) for _ in range(60))
    checked = kx(file, grade, split)
    for n in range(len(moves)):
        tail = checked[2+n*61:62+n*61]
        assert len(tail) == 60
        assert tail[-1]["bodies"]["tool"] == frames[1+n*4]["bodies"]["tool"]
        if n < len(points):
            assert all(row["checkpoints"][n]["satisfied"] for row in tail)
            assert tail[-1]["passed"] == n+1
        else:
            assert tail[-1]["goal"]["held"] >= 60 and tail[-1]["goal"]["success"]
        for row in tail:
            tool = row["bodies"]["tool"]
            assert math.hypot(*tool["v"]) <= limits["max_speed"]
            assert math.hypot(*tool["omega"]) <= limits["max_angular_speed"]

    # Check both failures even though each replay physically finishes at A.
    if seed in (0, 1):
        for bad in ([moves[-1]], [moves[1], moves[0], *moves[2:]]):
            row = kx(file, grade, bad, expected=3)[-1]
            assert row["goal"]["distance"] < limits["radius"]
            assert row["goal"]["angle_error"] < limits["angle_tolerance"]
            assert row["passed"] < len(points) and row["goal"]["held"] == 0
            stats["negative"].append(1)


def rejected():
    for kwargs in (dict(stops=4), dict(stops=3.), dict(durations=[360, 360]),
                   dict(durations=[240, 239, 360]), dict(durations=[360, 2401, 240]),
                   dict(durations=[240, True, 240])):
        try:
            path_rigs.steps("bench", **kwargs)
        except ValueError:
            continue
        raise AssertionError(kwargs)


def main():
    rejected()
    with TemporaryDirectory() as temp:
        for kind in ("bench", "lathe", "mill"):
            stats = dict(distance=[], angle=[], pixels=[], negative=[])
            for seed in (*range(10), 71, 2**31-1):
                sample(Path(temp)/"scene.json", kind, seed, False, stats)
                if seed in (0, 1, 71, 2**31-1):
                    sample(Path(temp)/"scene.json", kind, seed, True, stats)
            print(f"{kind} 16 paths, {len(stats['pixels'])} depth images, "
                  f"minimum {min(stats['pixels'])} tool pixels, "
                  f"minimum separation {min(stats['distance']):.5f} m, "
                  f"{min(stats['angle']):.5f} rad, {len(stats['negative'])} rejected shortcuts")


if __name__ == "__main__":
    main()
