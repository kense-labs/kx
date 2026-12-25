"""Physical teacher, rewiring and visibility checks. No controller runs here."""

from itertools import combinations
import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import novel_holdout as rig
import rewire

SEEDS = (*range(5), *range(135200, 135210))
VIEWS = ("v0", "v1", "v2")
SCANS = [dict(op="scan", ray=v, width=128, height=96) for v in VIEWS]


def tape(commands):
    return b"".join((json.dumps(c, allow_nan=False) + "\n").encode() for c in commands)


def run(root, scene, commands, *options, code=0):
    path = root / "probe.json"
    path.write_text(json.dumps(scene, allow_nan=False))
    proc = subprocess.run(
        [KX, "robot", "run", path, *options], input=tape(commands), capture_output=True, timeout=30
    )
    assert proc.returncode == code, (proc.returncode, proc.stdout[-280:], proc.stderr[-200:])
    return list(map(json.loads, proc.stdout.splitlines()))


def angle(q, p):
    dot = sum(a*b for a, b in zip(q, p)) / (math.hypot(*q)*math.hypot(*p))
    return 2*math.acos(min(1, abs(dot)))


def predicted(scene, command):
    # Independent polar forward kinematics, including the per-axis sign.
    bodies = {b["id"]: b["pos"] for b in scene["bodies"]}
    angles = {d["b"]: command["set"][d["id"]] * sum(d["axis"]) for d in scene["drives"]}
    yaw, pitch = angles["fork"], angles["barrel"]
    x, h, z = bodies["fork"]
    radius = bodies["tool"][2] - z + angles["tool"]
    horizontal = radius * math.cos(pitch)
    point = [x+horizontal*math.sin(yaw), h-radius*math.sin(pitch), z+horizontal*math.cos(yaw)]
    a, b = yaw/2, pitch/2
    quat = [math.cos(a)*math.sin(b), math.sin(a)*math.cos(b),
            -math.sin(a)*math.sin(b), math.cos(a)*math.cos(b)]
    return point, quat


def inspect(root, scene, commands):
    frames = run(root, scene, commands, "--require-held")
    assert len(frames) == 4
    for step, frame, goal in zip(commands, frames[1:], [*scene["checkpoints"], scene["goal"]]):
        p, q = predicted(scene, step)
        body = frame["bodies"]["tool"]
        assert math.dist(p, body["p"]) < .002 and angle(q, body["q"]) < .003
        assert math.dist(goal["point"], body["p"]) < .002 and angle(goal["quat"], body["q"]) < .003
        assert math.hypot(*body["v"]) < .01 and math.hypot(*body["omega"]) < .01
    final = frames[-1]
    assert final["passed"] == 2 and final["goal"]["held"] >= 60 and final["goal"]["success"]


def visibility(root, scene, point, quat, exposure):
    # Project just the housing at the measured pose. The omitted first shape
    # is the long sliding tube. Move the camera support outside the ray range.
    tool = next(b for b in scene["bodies"] if b["id"] == "tool")
    support = dict(id="base", pos=[0, 0, 0], shapes=[dict(pos=[20, 0, 0], half=[.05]*3)])
    head = dict(tool, pos=point, quat=quat, dynamic=False, shapes=tool["shapes"][1:])
    optical = dict(version=1, name="optics", bodies=[support, head], rays=scene["rays"])
    shots = run(root, optical, SCANS, "--sensors-only")[1:]
    assert set(exposure) == set(VIEWS) and len(shots) == 3
    counts = []
    for state in shots:
        image = state["scan"]
        seen = exposure[image["ray"]]
        assert set(seen) == {"ray", "width", "height", "distances", "fov_y", "aspect"}
        assert (seen["width"], seen["height"], len(seen["distances"])) == (128, 96, 128*96)
        hits = [(i, d) for i, d in enumerate(image["distances"]) if d is not None]
        assert all(0 < i % 128 < 127 and 0 < i // 128 < 95 for i, _ in hits)
        count = sum(seen["distances"][i] is not None and abs(seen["distances"][i]-d) < .001
                    for i, d in hits)
        assert count >= 100 and count >= .95 * len(hits), (image["ray"], count, len(hits))
        counts.append(count)
    return min(counts)


def teach(root, seed, variant):
    task = root / f"task{variant}"
    script = root / "show.jsonl"
    commands = rig.steps(seed, variant)
    script.write_bytes(tape(commands))
    p = subprocess.run(
        [sys.executable, "-B", ROOT / "tools/robot_teach_path.py", root / "input.json",
         "--tool", "tool", "--script", script, "--out", task, "--kx", KX],
        capture_output=True, timeout=30,
    )
    assert p.returncode == 0, (seed, variant, p.stdout[-300:], p.stderr[-300:])
    source = json.loads((task / "source.json").read_bytes())
    assert source["at"] == [360, 720, 1080] and min(source["held"]) >= 60
    scene = json.loads((task / "model.json").read_bytes())
    assert {k: v for k, v in scene.items() if k not in ("checkpoints", "goal")} == rig.machine(seed)
    inspect(root, scene, commands)

    # An evaluator can remap the physical tape with the private wiring key.
    # Do not supply this key, the tape or the motor settings to a policy.
    changed, key = rewire.change(scene, seed)
    assert sorted(map(abs, key)) == [1, 2, 3] and min(key) < 0
    rewired = []
    for command in commands:
        values = {f"m{i}": (1 if j > 0 else -1)*command["set"][f"m{abs(j)-1}"]
                  for i, j in enumerate(key)}
        rewired.append(dict(command, set=values))
    inspect(root, changed, rewired)
    if variant == 2:
        failed = run(root, scene, rig.steps(seed, 0), "--require-held", code=3)[-1]
        assert failed["passed"] == 0 and failed["goal"]["held"] == 0
    goals = [*scene["checkpoints"], scene["goal"]]
    views = json.loads((task / "reference.json").read_bytes())["frames"]
    assert len(goals) == len(views) == 3
    pixels = min(visibility(root, scene, g["point"], g["quat"], v) for g, v in zip(goals, views))
    return goals, pixels, min(source["held"])


def trial(root, seed):
    scene = rig.machine(seed)
    assert len(scene["drives"]) == 3 and all(d["low"] == -d["high"] for d in scene["drives"])
    assert len({tuple(b["rgb"]) for b in scene["bodies"]}) == 1
    (root / "input.json").write_text(json.dumps(scene))
    start = run(root, scene, SCANS, "--sensors-only")
    exposure = {s["scan"]["ray"]: s["scan"] for s in start[1:]}
    tool = next(b for b in scene["bodies"] if b["id"] == "tool")
    visible = visibility(root, scene, tool["pos"], [0, 0, 0, 1], exposure)
    source, alt, novel = results = [teach(root, seed, v) for v in (0, 1, 2)]
    first = source[0][0]
    for repeated in (source[0][-1], alt[0][-1]):
        assert math.dist(first["point"], repeated["point"]) < .001
        assert angle(first["quat"], repeated["quat"]) < .002
    unique = source[0][:2] + alt[0][:2] + novel[0]
    distances, rotations = zip(*[(math.dist(a["point"], b["point"]), angle(a["quat"], b["quat"]))
                                 for a, b in combinations(unique, 2)])
    assert min(distances) > .085 and min(rotations) > .115, seed
    return min(distances), min(rotations), min(visible, *(r[1] for r in results)), min(r[2] for r in results)


if __name__ == "__main__":
    results = []
    for seed in SEEDS:
        with TemporaryDirectory() as work:
            results.append(trial(Path(work), seed))
    separation, rotation, pixels, held = map(min, zip(*results))
    print(f"ok {len(SEEDS)} swivel rigs x 3 paths, native and rewired, old tape rejected on new targets")
    print(f"minima {separation:.6f} m, {rotation:.6f} rad, {pixels} visible pixels, {held} held ticks")
