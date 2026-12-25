"""Black-box physics checks for the thrust chamber, without any learning code."""

from itertools import product
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/kx"
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import air_table as air


def payload(m):
    return next(b for b in m["bodies"] if b["id"] == "payload")


def commands(m, fx, fz):
    """White-box allocation for the physics test only, independent of motor order."""
    axes = [(d["axis"][0], d["axis"][2]) for d in m["drives"]]
    # The two opposed pairs each count twice in the Gram matrix.
    xx = sum(x*x for x, z in axes) / 2
    zz = sum(z*z for x, z in axes) / 2
    xz = sum(x*z for x, z in axes) / 2
    det = xx*zz - xz*xz
    assert det > .80
    a, b = (zz*fx - xz*fz)/det, (xx*fz - xz*fx)/det
    answer = {f"m{i}": max(0, a*x + b*z) for i, (x, z) in enumerate(axes)}
    assert all(answer[d["id"]] <= d["high"] for d in m["drives"])
    return answer


def run(m, actions, *flags, code=0):
    path.write_text(json.dumps(m))
    tape = "".join(json.dumps(a) + "\n" for a in actions)
    result = subprocess.run([KX, "robot", "run", path, *flags], input=tape,
                            text=True, capture_output=True, timeout=15)
    assert result.returncode == code, (result.stderr, result.stdout[-200:])
    return [json.loads(row) for row in result.stdout.splitlines()]


def step(ticks, targets):
    return dict(op="step", ticks=ticks, set=targets)


def test_seeds():
    for name in ("rig", "task", "wiring"):
        for bad in (-1, 2**31, True, 1.5, "2", None):
            try:
                air.machine(**{name: bad})
            except ValueError:
                continue
            raise AssertionError((name, bad))
    for i in range(40):
        seed = i * 1009
        m = air.machine(i, seed, 17)
        assert m == air.machine(i, seed, 17)
        straight = air.machine(i, 0, 17)
        other = air.machine(i, seed, 19)
        assert m["bodies"] == straight["bodies"] and m["drives"] == other["drives"]
        assert m["goal"] == air.machine(task=17)["goal"]
        assert payload(m)["pos"] != payload(other)["pos"]
        assert m["gravity"] == 0 and m["goal"]["link"] == "payload"
        assert [d["id"] for d in m["drives"]] == [f"m{i}" for i in range(4)]
        assert all(d["type"] == "thrust" and d["a"] == "payload"
                   and d["anchor"] == [0, 0, 0] and d["axis"][1] == 0 for d in m["drives"])
        axes = [d["axis"] for d in m["drives"]]
        assert sorted(axes) == sorted(d["axis"] for d in straight["drives"])
        assert all([-v for v in axis] in axes for axis in axes)
        mass = payload(m)["inertial"]["mass"]
        dx, _, dz = [x-y for x, y in zip(m["goal"]["point"], payload(m)["pos"])]
        # No actuator by itself can drive through the target from rest.
        assert min(abs(dx*z - dz*x) for x, y, z in axes) > .20
        assert min(d["high"]/mass for d in m["drives"]) >= 1.5
        for enabled in product((0, 1), repeat=4):
            force = [sum(flag*d["high"]*d["axis"][j] for flag, d in zip(enabled, m["drives"]))
                     for j in (0, 2)]
            assert math.hypot(*force)/mass <= 3


def test_ballistic(m):
    mass = payload(m)["inertial"]["mass"]
    for d in m["drives"]:
        key = d["id"]
        states = run(m, [step(17, {key: d["high"]}), step(80, {key: 0})])
        assert all(s["ok"] for s in states)
        assert states[0]["drives"][key]["min"] == 0
        start, moving, free = [s["bodies"]["payload"] for s in states]
        assert math.isclose(start["mass"], mass, rel_tol=1e-6)
        assert start["inertia"]["center"] == [0, 0, 0]
        assert math.dist(start["inertia"]["diagonal"], payload(m)["inertial"]["diagonal"]) < 1e-6
        expected = [a * d["high"] / mass * 17/120 for a in d["axis"]]
        assert math.dist(moving["v"], expected) < 2e-6
        assert math.dist(free["v"], expected) < 2e-6
        assert math.dist(free["p"], [p+v*80/120 for p, v in zip(moving["p"], expected)]) < .00003
        assert free["q"] == start["q"] and not free["contacts"]
    bad = run(m, [step(1, {"m0": -.1})], code=2)
    assert bad[-1]["error"] == "bad_target" and bad[-1]["tick"] == 0


def test_dock(m):
    body = payload(m)
    x, _, z = body["pos"]
    u, _, v = m["goal"]["point"]
    # Two equal constant-acceleration intervals put a frictionless body at
    # the requested point with zero speed. The last interval verifies hold.
    ticks = 162
    k = body["inertial"]["mass"] / (ticks/120)**2
    fx, fz = k*(u-x), k*(v-z)
    positive, negative = commands(m, fx, fz), commands(m, -fx, -fz)
    assert sum(t > 0 for t in positive.values()) == 2
    tape = [step(ticks, positive), step(ticks, negative), step(60, commands(m, 0, 0))]
    states = run(m, tape)
    assert states == run(m, tape)
    assert not states[1]["goal"]["success"] and not states[2]["goal"]["success"]
    assert states[3]["goal"]["success"] and states[3]["goal"]["distance"] < .00002
    assert math.dist(states[3]["bodies"]["payload"]["v"], [0, 0, 0]) < 1e-5
    assert all(not s["bodies"]["payload"]["contacts"] for s in states)
    assert all(s["bodies"]["payload"]["p"][1] == air.HEIGHT for s in states)


def test_walls(m, axis):
    body = payload(m)
    sign = math.copysign(1, body["pos"][axis])
    fx, fz = (1.1 * sign, .09) if axis == 0 else (.09, 1.1 * sign)
    # Oblique impact. Tangential momentum survives, normal motion stops.
    states = run(m, [step(1, commands(m, fx, fz))] * 200)
    trace = [q["bodies"]["payload"] for q in states]
    assert trace[0]["contacts"] == [] and trace[-1]["contacts"] == ["walls"]
    assert all(abs(s["p"][axis]) < air.TRAVEL + .008 for s in trace)
    assert all(abs(s["p"][1] - air.HEIGHT) < 1e-5 for s in trace)
    assert max(math.hypot(*s["omega"]) for s in trace) < 1e-4
    assert abs(trace[-1]["v"][axis]) < 1e-4
    tangent = .09 * 200/120 / body["inertial"]["mass"]
    assert abs(trace[-1]["v"][2-axis] - tangent) < 1e-5


def test_camera():
    m = air.machine()
    m["rays"] = [dict(id="eye", link="floor", start=[0, 3.65, 0], axis=[0, -1, 0], range=5)]
    scan = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
    state = run(m, [scan], "--sensors-only")[-1]
    assert "bodies" not in state and "goal" not in state and "ids" not in state["scan"]
    colors = state["scan"]["rgb"]
    assert colors.count(int.from_bytes(bytes(air.ORANGE), "big")) > 35
    assert colors.count(int.from_bytes(bytes(air.CYAN), "big")) > 10


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "air.json"
        test_seeds()
        test_camera()
        print("ok seed isolation, thrust bounds and overhead RGB-D visibility")
        for seed in (0, 7, 215, 2**31 - 1):
            model = air.machine(seed, seed, seed)
            test_ballistic(model)
            test_dock(model)
            test_walls(model, 0)
            test_walls(model, 2)
        print("ok acceleration, coasting, braking, goal dwell, side impacts and deterministic replay")
