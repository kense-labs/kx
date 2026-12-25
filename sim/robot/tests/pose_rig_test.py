"""Motor reach, physical negative controls and independent RGB-D visibility checks."""

from copy import deepcopy
from itertools import combinations, product
import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import pose_rig

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
SCANS = [dict(op="scan", ray=f"v{i}", width=128, height=96, rgb=True) for i in range(3)]


def run(file, scene, actions, *flags, code=0):
    file.write_text(json.dumps(scene))
    tape = "".join(json.dumps(a) + "\n" for a in actions).encode()
    p = subprocess.run([KX, "robot", "run", file, *flags], input=tape, capture_output=True, timeout=25)
    assert p.returncode == code, (p.returncode, p.stdout[-650:], p.stderr[-200:])
    rows = list(map(json.loads, p.stdout.splitlines()))
    assert len(rows) == len(actions)+1 and all(s["ok"] for s in rows)
    return rows


def reference(scene):
    # Snapshot only. Independently rotate the initial tool and all three
    # markers, leaving the physical motion experiment untouched.
    ref = deepcopy(scene)
    goal = ref["goal"]
    parts = {b["id"]: b for b in ref["bodies"]}
    origin = parts["tool"]["pos"]
    x, y, z, w = goal["quat"]
    for key in ("tool", "bead0", "bead1", "bead2"):
        body = parts[key]
        u, v, s = [a-b for a, b in zip(body["pos"], origin)]
        i, j, k = 2*(y*s-z*v), 2*(z*u-x*s), 2*(x*v-y*u)
        offset = (u+w*i+y*k-z*j, v+w*j+z*i-x*k, s+w*k+x*j-y*i)
        body["pos"] = [a+b for a, b in zip(goal["point"], offset)]
        body["quat"] = goal["quat"]
    return ref


def check_mechanics(file):
    distances, errors, ticks, layouts = [], [], [], set()
    for seed in (*range(48), 2**31-1):
        m = pose_rig.machine(seed)
        assert m == pose_rig.machine(seed)
        drives = [d for d in m["drives"] if d["type"] != "weld"]
        labels = {d["b"] for d in m["drives"] if d["type"] == "weld" and d["a"] == "tool"}
        assert labels == {"bead0", "bead1", "bead2"}
        assert sorted(d["type"] for d in drives) == ["hinge"]*3 + ["slide"]*3
        settings = pose_rig.angles(seed)
        assert settings.keys() == {d["id"] for d in drives}
        assert all(abs(settings[d["id"]]) < d["high"] == -d["low"] for d in drives)
        layouts.add(tuple((d["b"], tuple(d["axis"])) for d in drives))
        command = dict(op="step", ticks=170, set=settings)
        first, last = run(file, m, [command], "--require-held")
        assert all(d["target"] == 0 for d in first["drives"].values())
        goal = last["goal"]
        assert goal["success"] and goal["held"] >= goal["hold"] == 60
        assert goal["distance"] < .001 and goal["angle_error"] < .002
        assert goal["radius"] <= .035 and goal["angle_tolerance"] <= .09
        assert goal["angular_speed"] <= goal["max_angular_speed"]
        assert math.hypot(*last["bodies"]["tool"]["v"]) <= goal["max_speed"]
        for part in reference(m)["bodies"]:
            if part["id"] in labels:
                assert math.dist(last["bodies"][part["id"]]["p"], part["pos"]) < .001
        distances.append(goal["distance"])
        errors.append(goal["angle_error"])
        ticks.append(goal["completed_at"])
        if seed < 4:
            # Suppress roll only. The tool origin reaches the correct point
            # while the orientation remains wrong, so KX must reject it.
            roll = next(d["id"] for d in drives if d["b"] == "tool")
            miss = dict(command, set={**settings, roll: 0})
            fail = run(file, m, [miss], "--require-held", code=3)[-1]["goal"]
            assert fail["distance"] < .001 and fail["angle_error"] > .15 and fail["held"] == 0
            replay = run(file, m, [dict(command, ticks=54), dict(op="step", ticks=116),
                                   dict(op="reset"), command], "--require-held")
            assert replay[2:] == [last, first, last]
    assert len(layouts) > 40
    print(f"pose reach {len(ticks)} cases, max {max(distances):.6f} m, "
          f"{max(errors):.6f} rad, latest completion tick {max(ticks)}")


def check_limits(file):
    for seed in range(3):
        scene = pose_rig.machine(seed)
        drives = [d for d in scene["drives"] if d["type"] != "weld"]
        commands = []
        for signs in product((-1, 1), repeat=6):
            limits = {d["id"]: sign*d["high"] for d, sign in zip(drives, signs)}
            commands.extend([dict(op="reset"), dict(op="step", ticks=180, set=limits)])
        states = run(file, scene, commands)
        for cmd, s in zip(commands[1::2], states[2::2]):
            for k, value in cmd["set"].items():
                motor = s["drives"][k]
                assert abs(motor.get("position", motor.get("angle"))-value) < .002
            assert not any(body.get("contacts") for body in s["bodies"].values())
    print("pose travel 192 independent limit combinations from rest")


def check_cameras(file):
    min_count = 128*96
    for seed in range(16):
        m = pose_rig.machine(seed)
        assert set(m) & {"rays", "ranges", "tactile", "imus", "wrench_sensors"} == {"rays"}
        assert [s["id"] for s in m["rays"]] == ["v0", "v1", "v2"]
        bodies = {b["id"]: b for b in m["bodies"]}
        assert all(not bodies[s["link"]].get("dynamic") for s in m["rays"])
        beads = [bodies[f"bead{i}"] for i in range(3)]
        assert all(math.dist(a["pos"], b["pos"]) > .23 for a, b in combinations(beads, 2))
        colors = [int.from_bytes(bytes(b["rgb"]), "big") for b in beads]
        for bead in beads:
            assert .07 <= bead["radius"] <= .105
            assert sum(b["rgb"] == bead["rgb"] for b in bodies.values()) == 1
        clean = run(file, reference(m), SCANS, "--sensors-only")[1:]
        step = dict(op="step", ticks=170, set=pose_rig.angles(seed))
        live = run(file, m, SCANS+[step]+SCANS, "--sensors-only", "--seed", str(seed),
                   "--noise-mm", "2", "--dropout", ".05")
        assert all(not s.keys() & {"bodies", "goal"} and len(s["drives"]) == 6 for s in live)
        for frames in (clean, live[1:4], live[-3:]):
            counts = [[s["scan"]["rgb"].count(c) for c in colors] for s in frames]
            # Each marker must have enough samples in at least one side view.
            n = min(map(max, zip(counts[1], counts[2])))
            assert n >= 15, (seed, counts)
            min_count = min(min_count, n)
            if frames[0] is live[1]:
                visible = [{i for i, n in enumerate(row) if n >= 15} for row in counts]
                if seed % 8 in (0, 4, 7):
                    assert all(len(v) == 2 for v in visible)
                    assert len(set.intersection(*visible)) == 0
                if seed % 8 in (2, 6):
                    assert all(len(v) == 3 for v in visible)
    print(f"pose RGB-D 144 exposures, minimum {min_count} pixels in better side view")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        path = Path(tmp)/"scene.json"
        check_mechanics(path)
        check_limits(path)
        check_cameras(path)
