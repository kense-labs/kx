"""KX-only mechanical, optical and route checks for the indexer."""

import itertools
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
from variable_holdout import KIND, machine, steps


def replay(kx, path, tape, *flags):
    result = subprocess.run([kx, "robot", "run", path, *flags], timeout=20,
                            capture_output=True, text=True,
                            input="".join(json.dumps(q) + "\n" for q in tape))
    assert result.returncode == 0, (result.stderr, result.stdout[-240:])
    rows = list(map(json.loads, result.stdout.splitlines()))
    assert len(rows) == len(tape)+1 and all(r["ok"] for r in rows)
    return rows


def target(model, action):
    joints = {d["b"]: d for d in model["drives"]}

    def setting(name):
        j = joints[name]
        return action["set"][j["id"]]*sum(j["axis"])

    # Tilt displaces the origin along the arc of the spindle. The table's
    # own turn changes orientation without changing that origin.
    h = joints["trunnion"]["anchor"][1]
    rise = next(b["pos"][1] for b in model["bodies"] if b["id"] == "tool") - h
    tilt, turn = setting("trunnion"), setting("tool")
    p = [setting("carrier"), h+setting("fork")+rise*math.cos(tilt),
         setting("saddle")+rise*math.sin(tilt)]
    u, v = math.sin(tilt/2), math.sin(turn/2)
    a, b = math.cos(tilt/2), math.cos(turn/2)
    return dict(link="tool", point=p, quat=[u*b, v*a, u*v, a*b], radius=.03,
                angle_tolerance=.08, max_speed=.05, max_angular_speed=.1, hold=60)


def difference(q, r):
    chord = min(math.dist(q, [s*x for x in r]) for s in (1, -1))
    return 4*math.asin(min(1, chord/2))


def capture(kx, path, model, tape, seed, stats):
    goals = [target(model, action) for action in tape]
    scored = dict(model, goal=goals[2],
                  checkpoints=[dict(goals[i], id=f"step{i+1}") for i in range(2)])
    path.write_text(json.dumps(scored))
    scans = [dict(op="scan", ray=f"v{i}", width=128, height=96) for i in range(3)]
    commands = scans.copy()
    for action in tape:
        commands.extend([action, *scans])
    clean = replay(kx, path, commands, "--require-held")
    noisy = replay(kx, path, commands, "--require-held", "--sensors-only",
                   "--noise-mm", "2", "--dropout", ".05", "--seed", str(seed))
    assert clean[-1]["goal"]["success"]
    poses = []
    for i, row in enumerate(clean[::4]):
        tool = row["bodies"]["tool"]
        assert row["passed"] == min(i, 2)
        assert not any(b.get("contacts") for b in row["bodies"].values())
        if i:
            gate = row["goal"] if i == 3 else row["checkpoints"][i-1]
            elapsed = gate["completed_at"] - clean[4*i-4]["tick"]
            assert 60 <= elapsed <= tape[i-1]["ticks"] and gate["held"] >= 60
            assert math.hypot(*tool["v"]) < .05 and math.hypot(*tool["omega"]) < .1
            goal = goals[i-1]
            error = math.dist(tool["p"], goal["point"])
            angle = difference(tool["q"], goal["quat"])
            assert error < .006 and angle < .009, (seed, error, angle)
            stats["mm"].append(error*1000)
            stats["rad"].append(angle)
            stats["completed"].append(elapsed)
        poses.append(tool)
        counts = []
        for index in range(4*i+1, 4*i+4):
            ideal, limited = clean[index]["scan"], noisy[index]["scan"]
            assert set(limited) == {"ray", "width", "height", "distances", "fov_y", "aspect"}
            assert len(limited["distances"]) == 128*96
            label = ideal["labels"].index("tool")
            pixels = [n for n, hit in enumerate(ideal["ids"]) if hit == label]
            assert all(0 < n%128 < 127 and 0 < n//128 < 95 for n in pixels)
            counts.append(sum(limited["distances"][p] is not None for p in pixels))
        assert min(counts) >= 60 and max(counts) >= 180, (seed, counts)
        stats["pixels"].extend(counts)
        stats["best"].append(max(counts))
    return poses[1:]


def exercise(kx, path, seed, stats):
    m = machine(seed)
    assert m == machine(seed) and m["name"] == KIND
    assert "goal" not in m and "checkpoints" not in m
    assert len(m["drives"]) == 5 and len({d["id"] for d in m["drives"]}) == 5
    assert all(j["type"] in ("hinge", "slide") and j["high"] == -j["low"] > 0
               and j["effort"] > 0 and not j.get("passive") for j in m["drives"])
    assert len({tuple(b["rgb"]) for b in m["bodies"]}) == 1
    assert all("height" in s or "half" in s for b in m["bodies"] for s in b["shapes"])
    assert [r["id"] for r in m["rays"]] == ["v0", "v1", "v2"]
    assert all(r["link"] == "bed" for r in m["rays"])
    assert not next(b for b in m["bodies"] if b["id"] == "bed").get("dynamic")
    first, second = steps(seed), steps(seed, 1)
    assert first == steps(seed, 0) and second == steps(seed, 1)
    assert len(first) == len(second) == 3 and first[0] == first[2] == second[2]
    assert first[0]["set"] is not first[2]["set"]
    for action in first+second:
        assert action["op"] == "step" and len(action["set"]) == 5
        for d in m["drives"]:
            assert abs(action["set"][d["id"]]) < d["high"]
    a, b, back = capture(kx, path, m, first, seed, stats)
    c, d, shared = capture(kx, path, m, second, seed, stats)
    for pose in (back, shared):
        assert math.dist(a["p"], pose["p"]) < .0001
        assert difference(a["q"], pose["q"]) < .0001
    for v, w in itertools.combinations((a, b, c, d), 2):
        distance = math.dist(v["p"], w["p"])
        angle = difference(v["q"], w["q"])
        assert distance > .15 and angle > .25
        stats["separation_m"].append(distance)
        stats["rotation_rad"].append(angle)

    # One at a time, check that every motor responds in both directions.
    path.write_text(json.dumps(m))
    pairs = [(j, s*.19*j["high"]) for j in m["drives"] for s in (-1, 1)]
    commands = []
    for j, value in pairs:
        commands.extend([dict(op="reset"), dict(op="step", ticks=160, set={j["id"]: value})])
    for (j, value), row in zip(pairs, replay(kx, path, commands)[2::2]):
        key = "angle" if j["type"] == "hinge" else "position"
        assert row["tick"] == 160 and abs(row["drives"][j["id"]][key]-value) < .001
        assert not row["bodies"]["tool"]["contacts"]


def main():
    kx = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT/"build/kx"
    for func, index in [(machine, -1), (steps, -1), (lambda v: steps(0, v), 2)]:
        for bad in [index, 2**31, "0", False, .125]:
            try:
                func(bad)
            except ValueError:
                continue
            raise AssertionError((func, bad))
    stats = {k: [] for k in ["mm", "rad", "completed", "pixels", "best", "separation_m", "rotation_rad"]}
    seeds = [0, 2**31-1, *random.Random(48003).sample(range(1, 2**31-1), 22)]
    with tempfile.TemporaryDirectory() as tmp:
        for seed in seeds:
            exercise(kx, Path(tmp)/"machine.json", seed, stats)
    print(f"{2*len(seeds)} paths, {len(stats['pixels'])} depth scans, {10*len(seeds)} probes passed")
    print(json.dumps({k: [min(v), max(v)] for k, v in stats.items()}, sort_keys=True))


if __name__ == "__main__":
    main()
