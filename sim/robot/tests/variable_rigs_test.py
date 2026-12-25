"""Exercise both unmarked instruments against analytic kinematics and KX depth scans."""

import json
import math
import subprocess
import sys
from itertools import combinations
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import variable_rigs as rigs


def mul(p, q):
    x, y, z, w = p
    a, b, c, d = q
    return [
        w * a + x * d + y * c - z * b,
        w * b + y * d + z * a - x * c,
        w * c + z * d + x * b - y * a,
        w * d - x * a - y * b - z * c,
    ]


def ideal(scene, setting):
    """Compose the nominal slide and hinge transforms without any simulated poses."""
    point = next(b["pos"] for b in scene["bodies"] if b["id"] == "tool")
    orientation = [0, 0, 0, 1]
    parent = {joint["b"]: joint for joint in scene["drives"]}
    name = "tool"
    while name in parent:
        d = parent.pop(name)
        axis, center = d["axis"], d["anchor"]
        value = setting[d["id"]]
        assert d["low"] == -d["high"] and abs(value) < d["high"]
        if d["type"] == "slide":
            point = [p + a * value for p, a in zip(point, axis)]
        else:
            assert d["type"] == "hinge"
            q = [x * math.sin(value / 2) for x in axis] + [math.cos(value / 2)]
            offset = [a - b for a, b in zip(point, center)]
            delta = mul(mul(q, [*offset, 0]), [-v for v in q[:3]] + [q[3]])
            point = [a + b for a, b in zip(center, delta)]
            orientation = mul(q, orientation)
        name = d["a"]
    assert not parent and name == "bed"
    return {
        "link": "tool",
        "point": point,
        "quat": orientation,
        "radius": 0.03,
        "angle_tolerance": 0.08,
        "max_speed": 0.05,
        "max_angular_speed": 0.1,
        "hold": 60,
    }


def run(model, moves, *flags):
    tape = b"".join((json.dumps(command) + "\n").encode() for command in moves)
    data = subprocess.check_output([KX, "robot", "run", model, *flags], input=tape, timeout=30)
    rows = [json.loads(line) for line in data.splitlines()]
    assert len(rows) == len(moves) + 1 and all(row["ok"] for row in rows)
    return rows


def visibility(model, steps):
    scans = [{"op": "scan", "ray": f"v{i}", "width": 128, "height": 96} for i in range(3)]
    commands = scans.copy()
    for move in steps:
        commands.extend(
            [
                dict(move, ticks=20),
                *scans,
                {"op": "step", "ticks": 40},
                *scans,
                {"op": "step", "ticks": 300},
                *scans,
            ]
        )
    full = run(model, commands)
    limited = run(model, commands, "--sensors-only")
    counts = []
    for state, obs in zip(full, limited):
        assert state["tick"] == obs["tick"]
        assert not any(body.get("contacts") for body in state["bodies"].values())
        if "scan" not in state:
            continue
        frame, depth = state["scan"], obs["scan"]
        assert depth.keys() == {"width", "height", "ray", "distances", "aspect", "fov_y"}
        assert all(depth[k] == frame[k] for k in depth)
        ident = frame["labels"].index("tool")
        pixels = [j for j, k in enumerate(frame["ids"]) if k == ident]
        assert all(0 < j % 128 < 127 and 0 < j // 128 < 95 for j in pixels)
        counts.append(len(pixels))
    assert len(counts) == 30 and min(counts) >= 80
    return min(counts)


def evaluate(tmp, kind, count):
    names = [f"m{i}" for i in range(count)]
    observations = []
    circuits = set()
    for seed in (0, 1, 2, 4, 7, 17, 44, 71, 2**31 - 1):
        scene = rigs.machine(kind, seed)
        assert scene == rigs.machine(kind, seed)
        assert not {"goal", "checkpoints", "score"} & scene.keys()
        assert [r["id"] for r in scene["rays"]] == ["v0", "v1", "v2"]
        assert all(r["link"] == "bed" for r in scene["rays"])
        assert len({tuple(b["rgb"]) for b in scene["bodies"]}) == 1
        assert [d["id"] for d in scene["drives"]] == names
        assert not any(d.get("passive") for d in scene["drives"])
        circuits.add(tuple((d["b"], tuple(d["axis"])) for d in scene["drives"]))
        first, second = rigs.steps(kind, seed), rigs.steps(kind, seed, 1)
        assert first[0] == first[-1] == second[-1]
        poses = []
        for variant, program in enumerate((first, second)):
            assert len(program) == 3 and program == rigs.steps(kind, seed, variant)
            assert all(set(move["set"]) == set(names) and move["ticks"] == 360 for move in program)
            goals = [ideal(scene, move["set"]) for move in program]
            model = tmp / "rig.json"
            checkpoints = [dict(g, id=f"path{i}") for i, g in enumerate(goals[:2], 1)]
            model.write_text(json.dumps(dict(scene, goal=goals[2], checkpoints=checkpoints)))
            rows = run(model, program, "--require-held")
            for i, state in enumerate(rows[1:]):
                score = state["checkpoints"][i] if i < 2 else state["goal"]
                assert score["held"] >= 60 and 360 * i < score["completed_at"] <= state["tick"]
                if i < 2:
                    assert score["satisfied"]
                link = state["bodies"]["tool"]
                assert math.hypot(*link["v"]) < 0.05 and math.hypot(*link["omega"]) < 0.1
                assert math.dist(link["p"], goals[i]["point"]) < 0.03 and score["angle_error"] < 0.08
                poses.append(link["p"])
            if seed in (0, 7):
                observations.append(visibility(model, program))
        assert max(math.dist(poses[0], poses[i]) for i in (2, 5)) < 0.003
        assert all(math.dist(poses[i], poses[j]) > 0.03 for i, j in combinations((0, 1, 3, 4), 2))
    assert len(circuits) > 1
    dest = tmp / kind
    cli = [sys.executable, "-B", rigs.__file__, kind, "--out", dest, "--variant", "1"]
    subprocess.run(cli, cwd=tmp, check=True)
    assert json.loads((dest / "model.json").read_bytes()) == rigs.machine(kind, 0)
    assert list(map(json.loads, (dest / "show.jsonl").read_bytes().splitlines())) == rigs.steps(
        kind, 0, 1
    )
    assert subprocess.run(cli, cwd=tmp, check=False, capture_output=True).returncode == 2
    print(
        "ok",
        kind,
        count,
        "axes, physical ABA and CDA sequences, minimum sampled tool pixels",
        min(observations),
    )


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        for kind, count in (("stamp", 4), ("rail", 7)):
            evaluate(Path(work), kind, count)
    for args in (("stamp", -1), ("rail", 2**31), ("invalid", 0), ("stamp", 0, 2), ("rail", 0, True)):
        try:
            rigs.steps(*args)
        except ValueError:
            continue
        raise AssertionError(args)
