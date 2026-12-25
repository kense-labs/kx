"""Exercise custom JSON transfer to four named pendulums with the unmodified CLI."""

import argparse
import json
import subprocess
import sys
import tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
GENERATOR = ROOT / "sim/robot/examples/chimes.py"
TRAIN = ROOT / "tools/robot_rhythm.py"
CHECK = ROOT / "tools/robot_rhythm_decisions.py"


def run(*args):
    return json.loads(subprocess.check_output([sys.executable, "-B", *args], timeout=30))


def missing_tube(kx, model, scene):
    # Move the first target beyond reach while leaving the original actuator.
    # Full travel now produces a miss despite the unchanged high setpoint.
    tube = next(b for b in scene["bodies"] if b["id"] == "tube_bass")
    tube["pos"][2] -= 1
    model.write_text(json.dumps(scene))
    drive = next(d for d in scene["drives"] if d["b"] == "pendulum_bass")
    action = {"op": "step", "ticks": 88, "set": {drive["id"]: drive["high"]}}
    raw = subprocess.check_output(
        [kx, "robot", "run", model], input=json.dumps(action) + "\n", text=True, timeout=10
    )
    begin, end = map(json.loads, raw.splitlines())
    assert begin["bodies"]["pendulum_bass"]["p"][2] > end["bodies"]["pendulum_bass"]["p"][2] + 0.3
    assert end["switches"]["bass"]["count"] == 0 and end["touch_pairs"][0]["ticks"] == 0


def trial(kx, base, rig):
    with tempfile.TemporaryDirectory(dir=base) as temp:
        folder = Path(temp)
        model = folder / "user.json"
        out = folder / "training"
        scene = run(GENERATOR, "--rig", str(rig), "--wiring", str(19 * rig % 97))
        model.write_text(json.dumps(scene))
        truth = {d["b"].removeprefix("pendulum_"): d["id"] for d in scene["drives"]}
        assert set(truth) == {"bass", "tenor", "alto", "treble"}
        assert set(truth.values()) == {"iris", "lumen", "ochre", "cobalt"}
        assert all(d["type"] == "hinge" and d["high"] > 0.4 for d in scene["drives"])
        assert scene["score"]["tolerance"] == 2 and len(scene["score"]["events"]) == 18
        # No registration, built-in scene name, wiring, or prior knowledge.
        report = run(TRAIN, model, "--out", out, "--kx", kx)
        rounds = report["rounds"]
        assert report["success"] and 2 <= len(rounds) <= 6
        assert rounds[0]["mode"] == "cold" and not rounds[0]["success"]
        assert all(r["accepted"] and r["replay_identical"] and r["verified_timing"] for r in rounds)
        assert rounds[-1]["score"]["matched"] == 18 and rounds[-1]["score"]["success"]
        learned = json.loads((out / "memory.json").read_bytes())["channels"]
        assert {k: v["motor"] for k, v in learned.items()} == truth
        last = out / f"round-{len(rounds):02d}"
        samples = list(map(json.loads, (last / "observations.jsonl").read_bytes().splitlines()))
        assert all(
            s["scene"] == "episode" and not {"bodies", "score", "goal", "touch_pairs"} & s.keys()
            for s in samples
        )
        assert set(samples[0]["drives"]) == set(truth.values()) and set(samples[0]["switches"]) == set(
            truth
        )
        # In the full physics audit all four bobs must contact their tubes
        # together, then return to rest by the predetermined deadline.
        rows = list(map(json.loads, (last / "audit.jsonl").read_bytes().splitlines()))
        chord = next(r for r in rows if all(s["down"] for s in r["switches"].values()))
        end = rows[-1]
        assert end["tick"] == 840 and end["score"]["success"] and end["goal"]["success"]
        counts = Counter(e["key"] for e in scene["score"]["events"])
        for key in truth:
            arm = "pendulum_" + key
            assert chord["bodies"][arm]["contacts"] == ["tube_" + key]
            assert not end["bodies"][arm]["contacts"]
            assert not end["switches"][key]["down"] and end["switches"][key]["count"] == counts[key]
        assert run(CHECK, out)["ok"]
        if rig == 0:
            missing_tube(kx, model, scene)
        return len(rounds)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kx", type=Path, nargs="?", default=ROOT / "build/kx")
    p.add_argument("--rigs", type=int, default=4)
    args = p.parse_args()
    if not 1 <= args.rigs <= 4096:
        p.error("Use 1 to 4096 rigs")
    work = ROOT / "build/keys-lab"
    work.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        attempts = Counter(pool.map(lambda rig: trial(args.kx, work, rig), range(args.rigs)))
    print(json.dumps({"rigs": args.rigs, "attempts": attempts}, sort_keys=True))


if __name__ == "__main__":
    main()
