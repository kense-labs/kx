"""Physics and optical checks for the cylindrical arm, independent of a policy."""

import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
from path_holdout import machine, steps


def replay(kx, path, commands, *flags):
    tape = "".join(json.dumps(c) + "\n" for c in commands)
    r = subprocess.run([kx, "robot", "run", path, *flags], input=tape, text=True,
                       capture_output=True, timeout=20)
    assert r.returncode == 0, (r.stderr, r.stdout[-400:])
    result = list(map(json.loads, r.stdout.splitlines()))
    assert len(result) == len(commands)+1 and all(q["ok"] for q in result)
    return result


def angle(q, r):
    # Quotient out the two equivalent signs of a unit quaternion.
    dist = min(math.dist(q, [s*x for x in r]) for s in (-1, 1))
    return 4*math.asin(min(1, dist/2))


def target(scene, action):
    # Forward kinematics specialized to this chain. The pedestal and wrist
    # yaw rotate around vertical axes, with the radial slide between them.
    joint = {d["b"]: d for d in scene["drives"]}
    home = next(b["pos"] for b in scene["bodies"] if b["id"] == "tool")

    def setting(body):
        d = joint[body]
        return action["set"][d["id"]]*sum(d["axis"])

    center = joint["tower"]["anchor"][0]
    yaw = setting("tower")
    reach = joint["yoke"]["anchor"][0] - center + setting("beam")
    turn = yaw + setting("yoke")
    pitch, roll = setting("saddle"), setting("tool")
    stub = joint["saddle"]["anchor"][0] - joint["yoke"]["anchor"][0]
    nose = home[0] - joint["saddle"]["anchor"][0]
    projected = stub + nose*math.cos(pitch)
    point = [center + reach*math.cos(yaw) + projected*math.cos(turn),
             home[1] + setting("lift") + nose*math.sin(pitch),
             -reach*math.sin(yaw) - projected*math.sin(turn)]
    # XYZW quaternion for a Y, Z, X sequence of intrinsic rotations.
    u, v, w = (math.sin(a/2) for a in (turn, pitch, roll))
    a, b, c = (math.cos(a/2) for a in (turn, pitch, roll))
    quat = [a*b*w + u*v*c, u*b*c + a*v*w, a*v*c - u*b*w, a*b*c - u*v*w]
    return dict(link="tool", point=point, quat=quat, radius=.03, angle_tolerance=.08,
                max_speed=.05, max_angular_speed=.1, hold=60)


def exercise(kx, path, seed, stats):
    m, tape = machine(seed), steps(seed)
    assert m == machine(seed) and tape == steps(seed)
    assert "goal" not in m and "checkpoints" not in m
    assert len(tape) == 3 and tape[0] == tape[2] and tape[0] is not tape[2]
    assert tape[0]["set"] is not tape[2]["set"]
    assert [q["id"] for q in m["rays"]] == ["v0", "v1", "v2"]
    assert len({tuple(b["rgb"]) for b in m["bodies"]}) == 1
    assert all("half" in s or "height" in s for b in m["bodies"] for s in b["shapes"])
    assert len(m["drives"]) == 6
    for a in tape:
        assert a["op"] == "step" and len(a["set"]) == 6
        for d in m["drives"]:
            assert d["low"] == -d["high"] and abs(a["set"][d["id"]]) < d["high"]
    goals = [target(m, a) for a in tape]
    assert goals[0] == goals[2]
    m["checkpoints"] = [dict(goals[0], id="first"), dict(goals[1], id="second")]
    m["goal"] = goals[0]
    path.write_text(json.dumps(m))
    views = [dict(op="scan", ray=f"v{i}", width=128, height=96) for i in range(3)]
    actions = list(views)
    for action in tape:
        actions.extend([action, *views])
    full = replay(kx, path, actions, "--require-held")
    limited = replay(kx, path, actions, "--require-held", "--sensors-only",
                     "--noise-mm", "2", "--dropout", ".05", "--seed", str(seed))
    assert full[0]["passed"] == 0 and full[0]["goal"]["held"] == 0
    poses = []
    for index in range(4):
        row = full[4*index]
        pose = row["bodies"]["tool"]
        assert row["passed"] == min(index, 2)
        assert not any(b.get("contacts") for b in row["bodies"].values())
        if index:
            dest = goals[index-1]
            delta = math.dist(pose["p"], dest["point"])
            twist = angle(pose["q"], dest["quat"])
            assert delta < .006 and twist < .009, (seed, delta, twist)
            gate = row["checkpoints"][index-1] if index <= 2 else row["goal"]
            dt = row["tick"] - tape[index-1]["ticks"]
            assert dt + 60 <= gate["completed_at"] <= row["tick"]
            assert gate["held"] >= 60
            assert math.hypot(*pose["v"]) < .05 and math.hypot(*pose["omega"]) < .1
            separation = math.dist(pose["p"], poses[-1]["p"])
            change = angle(pose["q"], poses[-1]["q"])
            assert separation > .075 and change > .16
            stats["position_mm"].append(1000*delta)
            stats["angle_rad"].append(twist)
            stats["leg_m"].append(separation)
            stats["leg_rad"].append(change)
            stats["held_at"].append(gate["completed_at"] - dt)
        poses.append(pose)
        counts = []
        for j in range(4*index+1, 4*index+4):
            ideal, noisy = full[j]["scan"], limited[j]["scan"]
            assert set(noisy) == {"ray", "width", "height", "aspect", "fov_y", "distances"}
            assert len(noisy["distances"]) == 128*96
            label = ideal["labels"].index("tool")
            pixels = [k for k, name in enumerate(ideal["ids"]) if name == label]
            assert all(0 < k%128 < 127 and 0 < k//128 < 95 for k in pixels)
            counts.append(sum(noisy["distances"][k] is not None for k in pixels))
        assert min(counts) >= 45 and max(counts) >= 140, (seed, counts)
        stats["pixels"].extend(counts)
        stats["best_view"].append(max(counts))
    assert math.dist(poses[1]["p"], poses[3]["p"]) < .0001
    assert angle(poses[1]["q"], poses[3]["q"]) < .0001
    assert full[12]["goal"]["success"]
    # Isolated signed motor probes exercise each joint independent of wiring.
    probes = [(d, sign*.19*d["high"]) for d in m["drives"] for sign in (-1, 1)]
    commands = []
    for d, v in probes:
        commands.extend([dict(op="reset"), dict(op="step", ticks=160, set={d["id"]: v})])
    frames = replay(kx, path, commands)
    for (d, v), frame in zip(probes, frames[2::2]):
        name = "angle" if d["type"] == "hinge" else "position"
        assert frame["tick"] == 160 and abs(frame["drives"][d["id"]][name]-v) < .001
        assert not frame["bodies"]["tool"]["contacts"]


def main():
    kx = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/kx"
    for invalid in (True, -1, 2**31, "1", .5):
        for generate in (machine, steps):
            try:
                generate(invalid)
            except ValueError:
                continue
            raise AssertionError((generate.__name__, invalid))
    stats = {k: [] for k in ("position_mm", "angle_rad", "leg_m", "leg_rad",
                             "held_at", "pixels", "best_view")}
    seeds = [0, 2**31-1, *random.Random(7391).sample(range(1, 2**31-1), 30)]
    with tempfile.TemporaryDirectory() as tmp:
        for seed in seeds:
            exercise(kx, Path(tmp)/"cell.json", seed, stats)
    print(f"{len(seeds)} return trips, {len(seeds)*12} views and {len(seeds)*12} probes passed")
    print(json.dumps({k: [min(v), max(v)] for k, v in stats.items()}, sort_keys=True))


if __name__ == "__main__":
    main()
