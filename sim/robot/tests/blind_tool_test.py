"""Check reach, weld rigidity and optical coverage without any learned controller."""

import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import blind_tool
import unseen_pose


def run(kx, path, actions, *flags):
    data = "".join(json.dumps(a) + "\n" for a in actions)
    r = subprocess.run([kx, "robot", "run", path, *flags], input=data,
                       capture_output=True, timeout=20, text=True)
    assert r.returncode == 0, (r.stderr, r.stdout[-240:])
    rows = list(map(json.loads, r.stdout.splitlines()))
    assert len(rows) == len(actions)+1 and all(row["ok"] for row in rows)
    return rows


def check_weld(frame, local):
    head, tool = (frame["bodies"][name] for name in ("head", "tool"))
    assert not head["contacts"]
    assert math.dist(head["p"], tool["p"]) < .001
    # At home the head is mounted around +X. Compare tool rotation times
    # that fixed twist to the simulated body, allowing either quaternion sign.
    x, y, z, w = tool["q"]
    a, _, _, b = local
    expected = [x*b+w*a, y*b+z*a, z*b-y*a, w*b-x*a]
    assert min(math.dist(expected, [s*k for k in head["q"]]) for s in (1, -1)) < .001


def exercise(kx, path, seed, stats):
    scene = blind_tool.machine(seed)
    position = blind_tool.angles(seed)
    assert scene == blind_tool.machine(seed)
    old = unseen_pose.machine(seed)
    for key in ("rays", "goal", "substeps", "gravity"):
        assert scene[key] == old[key]
    motors = [d for d in old["drives"] if d["type"] == "hinge"]
    assert scene["drives"][:-1] == motors
    mount = scene["drives"][-1]
    assert mount["type"] == "weld" and mount["a"] == scene["goal"]["link"]
    head = next(b for b in scene["bodies"] if b["id"] == mount["b"])
    assert head["dynamic"] and not head.get("visual_only")
    assert all(b["rgb"] == [186]*3 for b in scene["bodies"])
    for body in scene["bodies"]:
        for shape in body.get("shapes", [body]):
            assert "half" in shape or ("radius" in shape and "height" in shape)
    path.write_text(json.dumps(scene))
    views = [dict(op="scan", ray=f"v{i}", width=128, height=96) for i in range(3)]
    reach = views + [dict(op="step", ticks=160, set=position)] + views
    commands = reach.copy()
    probes = [(d["id"], sign*.18*d["high"]) for d in motors for sign in (-1, 1)]
    for joint, angle in probes:
        commands.extend([dict(op="reset"), dict(op="step", ticks=160, set={joint: angle})])
    full = run(kx, path, commands)
    limited = run(kx, path, reach, "--sensors-only", "--noise-mm", "2",
                  "--dropout", ".05", "--seed", str(seed), "--require-held")
    assert not full[0]["goal"]["success"]
    goal = full[4]["goal"]
    assert goal["success"] and goal["held"] >= 60 and full[4]["tick"] == 160
    assert goal["distance"] <= .006 and goal["angle_error"] <= .009
    stats["position_mm"].append(1000*goal["distance"])
    stats["radians"].append(goal["angle_error"])
    stats["held_at"].append(goal["completed_at"])
    for index in (0, 4):
        check_weld(full[index], head["quat"])
        seen = []
        for j in range(index+1, index+4):
            ideal = full[j]["scan"]
            noisy = limited[j]["scan"]
            assert set(noisy) == {"width", "height", "aspect", "fov_y", "ray", "distances"}
            assert noisy["ray"] == views[j-index-1]["ray"]
            assert len(noisy["distances"]) == 128*96
            # Offline scoring only. ID labels come from the independent full replay.
            label = ideal["labels"].index(head["id"])
            pixels = []
            for p, value in enumerate(noisy["distances"]):
                if value is not None and ideal["ids"][p] == label:
                    assert abs(value-ideal["distances"][p]) <= .002001
                    pixels.append(p)
            assert len(pixels) >= 35, (seed, index, noisy["ray"], len(pixels))
            # Reject clipped silhouettes and test each camera separately.
            assert all(0 < p % 128 < 127 and 0 < p // 128 < 95 for p in pixels)
            seen.append(len(pixels))
        assert max(seen) >= 130
        stats["all_views"].extend(seen)
        stats["best_view"].append(max(seen))
    for (joint, angle), reset, actual in zip(probes, full[8::2], full[9::2]):
        assert reset["tick"] == 0 and actual["tick"] == 160
        assert abs(actual["drives"][joint]["angle"]-angle) < .001
        assert math.hypot(*actual["bodies"]["head"]["v"]) < .001
        check_weld(actual, head["quat"])
    return json.dumps(head["shapes"])


def main():
    kx = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/kx"
    for invalid in (False, "7", -1, 2**31, .5):
        for generate in (blind_tool.machine, blind_tool.angles):
            try:
                generate(invalid)
            except ValueError:
                continue
            raise AssertionError((generate.__name__, invalid))
    seeds = [0, 2**31-1, *random.Random(5101).sample(range(1, 2**31-1), 30)]
    stats = {k: [] for k in ("position_mm", "radians", "held_at", "all_views", "best_view")}
    with tempfile.TemporaryDirectory() as d:
        shapes = {exercise(kx, Path(d)/"machine.json", seed, stats) for seed in seeds}
    assert len(shapes) == len(seeds)
    print(f"{len(shapes)} gauges, {len(seeds)*12} probes and {len(seeds)*6} views passed")
    print(json.dumps({k: [min(v), max(v)] for k, v in stats.items()}, sort_keys=True))


if __name__ == "__main__":
    main()
