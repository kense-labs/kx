"""Exercise the inspection arm and the cameras without importing a policy."""

from itertools import combinations
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
from unseen_pose import angles, machine

RGB = dict(red=0xff0000, green=0x00ff00, blue=0x0000ff)
SEEDS = (0, 1, 17, 2**31 - 1, *range(122200, 122230))


def replay(kx, path, commands, *options):
    tape = "".join(json.dumps(c) + "\n" for c in commands)
    r = subprocess.run([kx, "robot", "run", path, *options],
                       input=tape, text=True, capture_output=True, timeout=15)
    assert r.returncode == 0, (r.stderr, r.stdout[-240:])
    rows = list(map(json.loads, r.stdout.splitlines()))
    assert len(rows) == len(commands) + 1 and all(r["ok"] for r in rows)
    return rows


def geometry(scene, setting):
    bodies = {b["id"]: b for b in scene["bodies"]}
    motors = [d for d in scene["drives"] if d["type"] == "hinge"]
    assert set(setting) == {f"m{i}" for i in range(6)} == {d["id"] for d in motors}
    for d in motors:
        assert d["high"] == -d["low"] > abs(setting[d["id"]])
    assert [r["id"] for r in scene["rays"]] == ["v0", "v1", "v2"]
    assert all(not bodies[r["link"]].get("dynamic") for r in scene["rays"])
    assert {d["b"] for d in scene["drives"] if d["type"] == "weld" and
            d["a"] == "tool"} == set(RGB)
    for b in bodies.values():
        packed = int.from_bytes(bytes(b["rgb"]), "big")
        if b["id"] in RGB:
            assert b["dynamic"] and .07 <= b["radius"] <= .105
            assert packed == RGB[b["id"]]
        else:
            assert packed not in RGB.values()
    sides = [math.dist(bodies[a]["pos"], bodies[b]["pos"])
             for a, b in combinations(RGB, 2)]
    assert min(sides) > .24 and sum(sides) > 2 * max(sides)
    return motors


def check(kx, path, seed, stats):
    m, desired = machine(seed), angles(seed)
    assert machine(seed) == m and desired == angles(seed)
    motors = geometry(m, desired)
    path.write_text(json.dumps(m))
    scans = [dict(op="scan", ray=r["id"], width=128, height=96, rgb=True)
             for r in m["rays"]]
    reach = [*scans, dict(op="step", ticks=160, set=desired), *scans]
    probes = [(d["id"], s*.18*d["high"]) for d in motors for s in (-1, 1)]
    commands = reach.copy()
    for channel, value in probes:
        commands.extend([dict(op="reset"), dict(op="step", ticks=160, set={channel: value})])
    rows = replay(kx, path, commands)
    noisy = replay(kx, path, reach, "--sensors-only", "--noise-mm", "2",
                   "--dropout", ".05", "--seed", str(seed), "--require-held")
    start, end = rows[0], rows[4]
    assert start["tick"] == 0 and not start["goal"]["success"]
    assert end["tick"] == 160 and end["goal"]["held"] >= 60
    assert end["goal"]["success"] and end["goal"]["link"] == "tool"
    assert end["goal"]["distance"] < .005 and end["goal"]["angle_error"] < .005
    stats["mm"].append(end["goal"]["distance"]*1000)
    stats["rad"].append(end["goal"]["angle_error"])
    stats["held_at"].append(end["goal"]["completed_at"])

    for index in (0, 4):
        ideal_scans = [r["scan"] for r in rows[index+1:index+4]]
        noisy_scans = [r["scan"] for r in noisy[index+1:index+4]]
        for full, measured in zip(ideal_scans, noisy_scans):
            assert len(measured["rgb"]) == len(measured["distances"]) == 128*96
            assert "ids" not in measured and "eye" not in measured
            for i, color in enumerate(measured["rgb"]):
                if color is not None:
                    assert color == full["rgb"][i]
                    assert abs(measured["distances"][i] - full["distances"][i]) <= .002001
        for name, color in RGB.items():
            p = rows[index]["bodies"][name]["p"]
            for scan in ideal_scans:
                distance = math.dist(p, scan["eye"])
                assert 1.2 <= distance <= 2.3, (seed, index, name, distance)
                stats["m"].append(distance)
            for label, group in (("ideal", ideal_scans), ("noisy", noisy_scans)):
                best = max(s["rgb"].count(color) for s in group)
                assert best >= 15, (seed, index, name, label, best)
                stats[label].append(best)

    for (channel, target), reset, moved in zip(probes, rows[8::2], rows[9::2]):
        assert reset["tick"] == 0 and moved["tick"] == 160
        assert abs(moved["drives"][channel]["angle"] - target) < .001
        assert math.hypot(*moved["bodies"]["tool"]["v"]) < .001
        motion = max(math.dist(start["bodies"][name]["p"], moved["bodies"][name]["p"])
                     for name in RGB)
        assert .03 <= motion <= .17, (seed, channel, target, motion)
        stats["probe_mm"].append(motion * 1000)


def main():
    kx = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/kx"
    for invalid in (True, 0., "1", -1, 2**31, None):
        for generate in (angles, machine):
            try:
                generate(invalid)
            except ValueError:
                continue
            raise AssertionError((generate.__name__, invalid))
    stats = {key: [] for key in ("mm", "rad", "held_at", "m", "ideal", "noisy", "probe_mm")}
    with tempfile.TemporaryDirectory() as tmp:
        for seed in SEEDS:
            check(kx, Path(tmp) / "arm.json", seed, stats)
    print(f"inspection arm: {len(SEEDS)} goals and {len(stats['probe_mm'])} probes passed")
    print(json.dumps({k: [min(v), max(v)] for k, v in stats.items()}, sort_keys=True))


if __name__ == "__main__":
    main()
