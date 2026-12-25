"""Evaluate an observation-driven gantry policy on reproducible, varied parcels."""
import argparse
import json
import math
from pathlib import Path
import random
import subprocess
import tempfile

BASELINE = Path(__file__).resolve().parents[1] / "tasks" / "gantry.jsonl"


def variant(cli, seed):
    model = json.loads(subprocess.check_output([*cli, "describe", "gantry"]))
    rng = random.Random(seed)
    parcel = next(b for b in model["bodies"] if b["id"] == "parcel")
    parcel["pos"][0] = rng.uniform(-1.42, -0.58)
    parcel["density"] = rng.uniform(60, 120)
    model["goal"]["point"][0] = rng.uniform(0.6, 1.4)
    return model


def policy(initial, request):
    """Use the cup's sensor and joint encoders. No access to parcel body poses."""
    def move(control, target):
        for _ in range(42):
            state = request(op="step", ticks=8, set={control: target})
            joint = state["drives"][control]
            if abs(joint["position"] - target) < 0.003 and abs(joint["speed"]) < 0.025:
                return state
        raise RuntimeError("motion timeout on " + control)

    # Reproject the visible parcel pixels in a horizontal scan line. The sensor
    # faces down and its image right axis points along the rail, world +X.
    request(op="step", ticks=30)
    for _ in range(3):
        state = request(op="scan", ray="gap", width=63, height=1)
        scan = state["scan"]
        half = math.tan(scan["fov_y"] / 2) * scan["aspect"]
        parcel_id = scan["labels"].index("parcel")
        xs = []
        for x, hit in enumerate(scan["ids"]):
            if hit == parcel_id:
                slope = half * ((2*x + 1) / scan["width"] - 1)
                xs.append(scan["distances"][x] * slope / math.hypot(1, slope))
        if not xs:
            raise RuntimeError("parcel outside the cup field of view")
        offset = (min(xs) + max(xs)) / 2
        if abs(offset) < 0.02:
            break
        move("rail_x", state["drives"]["rail_x"]["position"] + offset)
    else:
        raise RuntimeError("could not center the cup")
    gap = state["rays"]["gap"]
    if gap["hit"] != "parcel":
        raise RuntimeError("no package under the cup")
    descent = gap["distance"] + state["drives"]["lift"]["position"]
    for _ in range(30):
        state = request(op="step", ticks=8, set={"grip": 1, "lift": descent + 0.015})
        if state["drives"]["grip"]["attached"]:
            break
    else:
        raise RuntimeError("no contact")
    move("lift", 0)
    # Rail position is travel relative to the initial cup centre.
    desired = initial["goal"]["point"][0] - initial["bodies"]["cup"]["p"][0]
    carried = move("rail_x", desired)
    if not carried["drives"]["grip"]["attached"]:
        raise RuntimeError("lost grip in transit")
    move("lift", descent - 0.04)
    request(op="step", ticks=12, set={"grip": 0})
    return move("lift", 0)


def episode(cli, out, seed, capture):
    out.mkdir()
    model = out / "model.json"
    model.write_text(json.dumps(variant(cli, seed), indent=2) + "\n")
    baseline = subprocess.run([*cli, "run", model, "--script", BASELINE, "--require-success"],
                              stdout=subprocess.PIPE, timeout=10)
    (out / "baseline.jsonl").write_bytes(baseline.stdout)
    if baseline.returncode not in (0, 3):
        raise RuntimeError("baseline simulation failed")
    tape = out / "actions.jsonl"
    log = out / "observations.jsonl"
    with log.open("wb") as trace, subprocess.Popen(
            [*cli, "run", model, "--record", tape, "--require-success"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def request(**action):
            if action:
                proc.stdin.write(json.dumps(action).encode() + b"\n")
                proc.stdin.flush()
            line = proc.stdout.readline()
            trace.write(line)
            state = json.loads(line)
            if not state["ok"]:
                raise RuntimeError(state["error"])
            return state

        try:
            final = policy(request(), request)
        finally:
            proc.stdin.close()
        code = proc.wait(timeout=5)
    goal = final["goal"]
    if (code or not goal["success"] or goal["held"] < goal["hold"] or
            final["drives"]["grip"]["attached"] or "floor" not in final["bodies"]["parcel"]["contacts"]):
        raise RuntimeError("delivery failed")
    replay = [*cli, "run", model, "--script", tape, "--require-success"]
    if capture:
        replay += ["--capture", out / "end.png"]
    data = subprocess.check_output(replay, timeout=20)
    (out / "replay.jsonl").write_bytes(data)
    if data != log.read_bytes():
        raise RuntimeError("replay diverged")
    return dict(seed=seed, baseline=baseline.returncode == 0, tick=goal["completed_at"],
                error_m=goal["distance"], success=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--episodes", type=int, default=8, choices=range(1, 101), metavar="1..100")
    parser.add_argument("--capture", action="store_true")
    parser.add_argument("--out", type=Path, help="New directory for the batch")
    args = parser.parse_args()
    if args.out:
        args.out.mkdir(parents=True, exist_ok=False)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="pick.", dir="build"))
    results = []
    for seed in range(args.seed, args.seed + args.episodes):
        try:
            row = episode([args.kx, "robot"], args.out / str(seed), seed, args.capture)
        except (RuntimeError, subprocess.SubprocessError, ValueError) as problem:
            row = dict(seed=seed, success=False, error=str(problem))
        results.append(row)
    summary = dict(directory=str(args.out), passed=sum(r["success"] for r in results), results=results)
    (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary))
    return int(summary["passed"] != args.episodes)


if __name__ == "__main__":
    raise SystemExit(main())
