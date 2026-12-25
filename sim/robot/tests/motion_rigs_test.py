"""Physical reachability fixtures using the known mechanism, independently of learned control."""

import argparse
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import motion_rigs


def simulate(kx, path, tape, *, require=False, restricted=False):
    command = [kx, "robot", "run", path]
    if require:
        command.append("--require-held")
    if restricted:
        command.append("--sensors-only")
    script = "".join(
        json.dumps({"op": "step", "ticks": n, "set": targets}) + "\n" for n, targets in tape
    )
    raw = subprocess.check_output(command, input=script, text=True, timeout=15)
    rows = list(map(json.loads, raw.splitlines()))
    assert len(rows) == 1 + len(tape) and all(row["ok"] for row in rows)
    return rows


def profile(kind, scene):
    """Map a physical displacement to reference inputs from the test's ground truth."""
    payload = next(b for b in scene["bodies"] if b["id"] == "payload")
    delta = [v - a for v, a in zip(scene["goal"]["point"], payload["pos"])]
    assert math.hypot(*delta) > 0.4 and min(abs(delta[0]), abs(delta[2])) > 0.28

    def project(scale):
        # For small angles the rolling acceleration is proportional to
        # (-axis.z, axis.x) for each motor. Slides translate along their axes.
        vec = [delta[2], 0, -delta[0]] if kind == "plate" else delta
        return {d["id"]: sum(a * b for a, b in zip(d["axis"], vec)) * scale for d in scene["drives"][:2]}

    if kind == "plate":
        # Cycloidal displacement over three seconds. For a solid sphere
        # rolling without slip I/(mr^2)=2/5 and a/g is 5/7 of the slope.
        def angle(t):
            duration = 3
            phase = math.tau * t / 120 / duration
            acceleration = math.tau * math.sin(phase) / duration**2
            velocity = (1 - math.cos(phase)) / duration
            return (acceleration + 0.08 * (2 / 7) * velocity) / (9.81 * 5 / 7)

        return [(60, {})] + [(6, project(angle(t))) for t in range(3, 360, 6)] + [(180, project(0))]
    # Input shaping at an estimated pendulum half-period. A rigid shaft
    # changes the exact period, so use three weighted copies of a smooth ramp.
    length = scene["drives"][2]["anchor"][1] - payload["pos"][1]
    shift = round(math.pi * 120 * math.sqrt(length / 9.81))

    def ramp(t):
        u = max(0, min(t / 92, 1))
        return 3 * u**2 - 2 * u**3

    def fraction(t):
        return sum(ramp(t - j * shift) * w for j, w in enumerate((0.25, 0.5, 0.25)))

    return (
        [(60, {})]
        + [(6, project(fraction(t))) for t in range(0, 2 * shift + 96, 6)]
        + [(165, project(1))]
    )


def physical_checks(kx, path, kind, scene):
    # Probe a single weak motor after a long rest. The small tilt catches
    # stale sphere contacts that can hold the ball still on a moving plate.
    weak = 0.03 if kind == "plate" else 0.24
    tape = [(300, {}), (60, {"m0": weak})]
    rows = simulate(kx, path, tape)
    begin, rest, move = [r["bodies"]["payload"] for r in rows]
    assert math.dist(begin["p"], rest["p"]) < 0.0015
    u, _, v = scene["drives"][0]["axis"]
    if kind == "plate":
        u, v = -v, u
        assert move["contacts"] == ["table"] and math.hypot(*move["omega"]) > 0.3
        pushed = simulate(kx, path, [(480, {"m0": 0.18, "m1": -0.18})])[-1]["bodies"]["payload"]
        assert pushed["contacts"] == ["table"] and pushed["p"][1] > 0.46
        assert math.hypot(pushed["p"][0], pushed["p"][2]) > 1
    else:
        # Holding the carriage at a displaced position does not stop the load.
        unloaded = simulate(kx, path, [(120, {"m0": 0.32, "m1": -0.25}), (116, {})])
        for row in unloaded[1:]:
            assert all(row["drives"][motor]["torque"] == 0 for motor in ("pitch", "roll"))
        last = unloaded[-1]
        assert abs(last["drives"]["m0"]["speed"]) < 0.001
        assert (
            math.hypot(*last["bodies"]["payload"]["v"]) > 0.15
            or abs(last["drives"]["pitch"]["angle"]) > 0.1
        )
    assert u * move["v"][0] + v * move["v"][2] > 0.05
    assert abs(v * move["v"][0] - u * move["v"][2]) < 0.01
    limited = simulate(kx, path, tape, restricted=True)
    assert all(list(r["drives"]) == ["m0", "m1"] for r in limited)


def check(kx, path, kind, rigs):
    distances = []
    speeds = []
    for index in range(rigs):
        scene = motion_rigs.machine(kind, index, index, index)
        assert scene == motion_rigs.machine(kind, index, index, index)
        assert (
            scene["goal"]["radius"] == 0.05
            and scene["goal"]["max_speed"] == 0.06
            and scene["goal"]["hold"] == 60
        )
        assert next(b for b in scene["bodies"] if b["id"] == "landing")["visual_only"]
        path.write_text(json.dumps(scene))
        if index < 8:
            physical_checks(kx, path, kind, scene)
        rows = simulate(kx, path, profile(kind, scene), require=True)
        end = rows[-1]
        assert end["goal"]["held"] >= 60
        assert all(
            row["bodies"]["payload"]["contacts"] == (["table"] if kind == "plate" else [])
            for row in rows[1:]
        )
        distances.append(end["goal"]["distance"])
        speeds.append(math.hypot(*end["bodies"]["payload"]["v"]))
    print(
        json.dumps(
            {"kind": kind, "rigs": rigs, "max_distance": max(distances), "max_speed": max(speeds)}
        )
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    parser.add_argument("--rigs", type=int, default=12)
    args = parser.parse_args()
    if not 8 <= args.rigs <= 4096:
        parser.error("Use 8 to 4096 rigs")
    for opts in ({"kind": "air"}, {"rig": False}, {"task": -2}, {"wiring": 2**31}):
        try:
            motion_rigs.machine(**opts)
        except ValueError:
            continue
        raise AssertionError(opts)
    base = ROOT / "build/motion-lab"
    base.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as tmp:
        for kind in motion_rigs.KINDS:
            check(args.kx, Path(tmp) / "fixture.json", kind, args.rigs)


if __name__ == "__main__":
    main()
