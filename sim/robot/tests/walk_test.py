"""Check Walker's contact sequence, balance, stop and replay via the local CLI."""
import argparse
from itertools import groupby
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SCENE = ROOT / "scenes" / "walker.json"
TAPE = ROOT / "tasks" / "walker.jsonl"
FEET = ("fl_foot", "fr_foot", "rl_foot", "rr_foot")
START, PERIOD, CYCLES = 186, 108, 6


def per_tick(tape):
    """Hold each target for exactly its recorded length, observing every tick."""
    for line in tape.splitlines():
        cmd = json.loads(line)
        assert cmd["op"] == "step"
        n = cmd["ticks"]
        yield json.dumps(dict(cmd, ticks=1)) + "\n"
        for _ in range(n - 1):
            yield '{"op":"step","ticks":1}\n'


def contact_mask(bodies):
    return sum(1 << i for i, leg in enumerate(FEET) if "floor" in bodies[leg]["contacts"])


def check_motion(rows):
    assert len(rows) == 1141
    assert all(r["ok"] and r["hz"] == 120 and r["tick"] == i for i, r in enumerate(rows))
    bodies = [r["bodies"] for r in rows]
    assert all("floor" not in part.get("contacts", [])
               for frame in bodies for name, part in frame.items() if name not in FEET)
    walk = bodies[START:START + PERIOD * CYCLES + 1]
    masks = [contact_mask(frame) for frame in walk]
    assert all(bin(mask).count("1") >= 2 for mask in masks)
    # Discard brief transitions. Require repeated support by both diagonals.
    supports = [mask for mask, phase in groupby(masks)
                if mask in (0b1001, 0b0110) and len(list(phase)) >= 8]
    assert len(supports) >= 10 and all(a != b for a, b in zip(supports, supports[1:])), supports
    for leg in FEET:
        assert max(frame[leg]["p"][1] for frame in walk) > 0.066 + 0.025
    for i in range(0, PERIOD * CYCLES, PERIOD):
        assert walk[i + PERIOD]["trunk"]["p"][0] - walk[i]["trunk"]["p"][0] > 0.07
    # For a unit quaternion, q.x and q.z give tilt from world up without yaw.
    tilt = max(2 * math.asin(math.hypot(q[0], q[2])) for q in (b["trunk"]["q"] for b in walk))
    assert tilt < math.radians(6)
    assert all(0.56 < b["trunk"]["p"][1] < 0.66 and abs(b["trunk"]["p"][2]) < 0.12 for b in walk)
    end = bodies[-1]["trunk"]["p"]
    assert end[0] - bodies[0]["trunk"]["p"][0] > 1.4
    goal = rows[-1]["goal"]
    assert goal["success"] and goal["held"] >= goal["hold"] >= 120 and goal["distance"] <= 0.09
    assert START + PERIOD * CYCLES < goal["completed_at"] <= rows[-1]["tick"]
    for frame in bodies[-120:]:
        trunk = frame["trunk"]
        assert contact_mask(frame) == 0b1111
        assert math.dist(trunk["p"], end) < 0.01
        assert math.hypot(*trunk["v"]) < 0.04 and math.hypot(*trunk["omega"]) < 0.05
    print(f"ok Walker x={end[0]:.4f} m, {len(supports)} diagonal supports, "
          f"peak tilt={math.degrees(tilt):.2f} degrees, error={goal['distance']:.4f} m, "
          f"completed={goal['completed_at']}, held={goal['held']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", nargs="?", default="./build/kx")
    parser.add_argument("--files-only", action="store_true", help="Test before embedding the preset")
    args = parser.parse_args()
    cli = [args.kx, "robot"]
    scene = json.loads(subprocess.check_output([*cli, "describe", SCENE], timeout=10))
    assert [b["id"] for b in scene["bodies"] if not b.get("dynamic")] == ["floor"]
    assert all(d["type"] in ("hinge", "weld") and d["a"] != "floor" for d in scene["drives"])
    assert {d["b"] for d in scene["drives"] if d["type"] == "weld"} == set(FEET)
    tape = subprocess.check_output([sys.executable, ROOT / "examples" / "walk.py"], timeout=10)
    assert tape == TAPE.read_bytes()
    with tempfile.TemporaryDirectory() as directory:
        record = Path(directory) / "record.jsonl"
        run = [*cli, "run", SCENE, "--require-success"]
        trace = subprocess.check_output([*run, "--record", record], input=tape, timeout=15)
        assert record.read_bytes() == tape
        assert trace == subprocess.check_output([*run, "--script", record], timeout=15)
        if not args.files_only:
            assert trace == subprocess.check_output([*cli, "demo", "walker", "--require-success"], timeout=15)
        dense = subprocess.check_output(run, input="".join(per_tick(tape)).encode(), timeout=20)
        ticks = dense.splitlines()
        assert all(ticks[json.loads(line)["tick"]] == line for line in trace.splitlines())
        check_motion([json.loads(line) for line in ticks])

        # Same hinges, same actions, no traction. Internal motion alone cannot
        # deliver the trunk to the target.
        for link in scene["bodies"]:
            if link["id"] in FEET:
                link["friction"] = 0
        slippery = Path(directory) / "slippery.json"
        slippery.write_text(json.dumps(scene))
        trial = subprocess.run([*cli, "run", slippery, "--script", record, "--require-success"],
                               stdout=subprocess.PIPE, timeout=15)
        assert trial.returncode == 3
        last = json.loads(trial.stdout.splitlines()[-1])
        x = last["bodies"]["trunk"]["p"][0]
        assert last["tick"] == 1140 and not last["goal"]["success"] and abs(x) < 0.02
        print(f"ok Walker replay and zero-friction control x={x:.5f} m")


if __name__ == "__main__":
    main()
