"""Paired KX trials of arm transfer, stale calibration recovery and gantry identification."""

import argparse
import json
import math
import random
import subprocess
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
USE = ROOT / "tools/robot_use.py"
VERIFY = ROOT / "tools/robot_use_verify.py"
ARM = range(116000, 116050)
GANTRY = range(116050, 116100)
SOURCE = 71
PHASES = ("cold", "reuse", "reversed_cold", "reversed_reuse")
INSTRUCTIONS = {"arm": "把末端移到目标", "gantry": "把工件放到目标"}
SOURCES = (
    "sim/robot/tests/evaluate_probe.py",
    "sim/robot/examples/probe_policy.py",
    "sim/robot/examples/use_policy.py",
    "sim/robot/scenes/arm.json",
    "sim/robot/scenes/gantry.json",
    "tools/robot_agent.py",
    "tools/robot_use.py",
    "tools/robot_use_verify.py",
    "tools/robot_use_decisions.py",
)


def encode(obj):
    return json.dumps(obj, separators=(",", ":"), sort_keys=True, allow_nan=False)


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def preset(kind):
    return json.loads((ROOT / "sim/robot/scenes" / (kind + ".json")).read_bytes())


def wire(scene, rng, reverse):
    """Rename, reorder and reflect motor coordinates, preserving physical travel."""
    motors = scene["drives"]
    names = sorted(f"act{n}" for n in rng.sample(range(10000, 100000), len(motors)))
    if reverse:
        rng.shuffle(names)
    else:
        # Keep the stock arm's lexical elbow-before-shoulder assignment.
        names[0], names[1] = names[1], names[0]
    mask = rng.randint(1, 3) if reverse else 0
    for i, d in enumerate(motors):
        d["id"] = names[i]
        if mask & (1 << i):
            d["axis"] = [-x for x in d["axis"]]
            d["low"], d["high"] = -d["high"], -d["low"]
    rng.shuffle(motors)
    scene["name"] = "unknown"
    return {"axes": names[:2], "reverse_mask": mask, "order": [m["id"] for m in motors]}


def arm(seed, reverse):
    rng = random.Random(seed)
    scene = preset("arm")
    dx = rng.uniform(-0.22, 0.22)
    for body in scene["bodies"]:
        if body["id"] != "floor":
            body["pos"][0] += dx
    for joint in scene["drives"][:2]:
        joint["anchor"][0] += dx
    # Physical angles generate a reachable point. No angles go into the job.
    sign = rng.choice((-1, 1))
    a = sign * rng.uniform(0.35, 1.05)
    b = sign * rng.uniform(0.31, 1.02)
    goal = [
        -0.55 + dx - math.sin(a) - 0.87 * math.sin(a + b),
        0.35 + math.cos(a) + 0.87 * math.cos(a + b),
        0,
    ]
    scene["goal"]["point"] = goal
    return scene, dict(wire(scene, rng, reverse), base_shift=dx, goal=goal)


def gantry(seed):
    rng = random.Random(seed)
    scene = preset("gantry")
    parts = {p["id"]: p for p in scene["bodies"]}
    start = rng.uniform(-1.20, -0.72)
    goal = [rng.uniform(0.65, 1.30), 0.2, 0]
    height = rng.uniform(0.35, 0.78)
    obstacle = rng.uniform(-0.10, 0.10)
    parts["parcel"]["pos"][0] = start
    parts["stop"]["pos"][:2] = [obstacle, height / 2]
    parts["stop"]["half"][1] = height / 2
    scene["goal"]["point"] = goal
    return scene, dict(wire(scene, rng, True), start=start, goal=goal, stop_x=obstacle, height=height)


def trial(kx, kind, seed, phase, directory, model, config, prior=None):
    row = {
        "kind": kind,
        "seed": seed,
        "phase": phase,
        "config": config,
        "success": False,
        "verified": False,
    }
    args = [
        sys.executable,
        USE,
        model,
        INSTRUCTIONS[kind],
        "--kx",
        kx,
        "--out",
        directory,
        "--seed",
        str(seed),
        "--noise-mm",
        "2",
        "--dropout",
        "0.05",
    ]
    if prior:
        args += ["--learn-from", prior]
    try:
        run = subprocess.run(args, capture_output=True, timeout=60, check=False)
        row["code"] = run.returncode
        if run.returncode not in (0, 3):
            row["error"] = "runner_error"
            return row
        (result,) = json.loads(run.stdout)["rounds"]
        row.update(result)
        verify = subprocess.run(
            [sys.executable, VERIFY, directory, "--kx", kx], capture_output=True, timeout=60, check=False
        )
        proof = json.loads(verify.stdout)
        row["verified"] = bool(
            verify.returncode == 0
            and proof["ok"]
            and proof["decisions_identical"]
            and proof["replay_identical"]
            and proof["audit_identical"]
            and proof["success"] == row["success"] == (run.returncode == 0)
        )
        if not row["verified"]:
            row["verification_error"] = proof.get("error", "verification_failed")
        episode = directory / "round-01"
        for path in (
            "actions.jsonl",
            "observations.jsonl",
            "audit.jsonl",
            "policy.stderr",
            "model.json",
            "job.json",
        ):
            row[path + "_sha256"] = digest(episode / path)
        events = list(map(json.loads, (episode / "policy.stderr").read_bytes().splitlines()))
        tags = [e["event"] for e in events]
        row["events"] = tags
        row["probes"] = tags.count("probe")
        if "discard" in tags:
            row["prediction_error"] = events[tags.index("discard")]["prediction_error"]
            row["discard_after"] = tags[tags.index("discard") - 1]
        if "survey" in tags:
            row["rise"] = events[tags.index("survey")]["rise"]
        if "lift" in tags:
            row["lift"] = events[tags.index("lift")]["height"]
        if kind == "gantry":
            axes = {e["axis"]: (e["motor"], e["gain"]) for e in events if e["event"] == "probe"}
            row["identified"] = all(
                axis in axes
                and axes[axis][0] == config["axes"][i]
                and axes[axis][1] * sign * (-1 if config["reverse_mask"] & (1 << i) else 1) > 0
                for i, (axis, sign) in enumerate((("x", 1), ("y", -1)))
            )
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError, IndexError) as e:
        row.update(verified=False, verification_error=type(e).__name__)
    return row


def case(kx, prior, seed):
    with TemporaryDirectory() as tmp:
        base = Path(tmp)
        if seed in GANTRY:
            model, config = gantry(seed)
            path = base / "machine.json"
            path.write_text(encode(model))
            return [trial(kx, "gantry", seed, "deliver", base / "run", path, config)]
        rows = []
        for reverse in (False, True):
            model, config = arm(seed, reverse)
            path = base / "machine.json"
            path.write_text(encode(model))
            for warm in (False, True):
                phase = PHASES[2 * reverse + warm]
                rows.append(
                    trial(kx, "arm", seed, phase, base / phase, path, config, prior if warm else None)
                )
        return rows


def summarize(rows):
    def ok(row):
        return row["verified"] and row["success"]

    def stats(group):
        complete = [r for r in group if r["verified"]]
        return {
            "total": len(group),
            "verified": len(complete),
            "passed": sum(map(ok, group)),
            "median_ticks": median(r["ticks"] for r in complete) if complete else None,
            "median_distance_m": median(r["distance"] for r in complete) if complete else None,
            "errors": dict(
                Counter(
                    r.get("verification_error") or r.get("stop") or r.get("error") or "unknown"
                    for r in group
                    if not ok(r)
                )
            ),
        }

    def recovered(row):
        events = iter(row.get("events", []))
        return (
            ok(row)
            and row["probes"] == 4
            and all(
                tag in events for tag in ("recall", "check", "discard", "probe", "fit", "attempt", "end")
            )
        )

    groups = {
        phase: [r for r in rows if r["phase"] == phase] for phase in ("source", *PHASES, "deliver")
    }

    def savings(prefix):
        return [
            cold["ticks"] - warm["ticks"]
            for cold, warm in zip(groups[prefix + "cold"], groups[prefix + "reuse"])
            if ok(cold)
            and ok(warm)
            and cold["seed"] == warm["seed"]
            and cold["model.json_sha256"] == warm["model.json_sha256"]
        ]

    paired = savings("")
    reversed_pairs = savings("reversed_")
    return {
        "v": 1,
        "noise_mm": 2,
        "dropout": 0.05,
        "source_seed": SOURCE,
        "total": stats(rows),
        "groups": {phase: stats(group) for phase, group in groups.items()},
        "compatible": {
            "paired_passed": len(paired),
            "faster": sum(t > 0 for t in paired),
            "median_ticks_saved": median(paired) if paired else None,
            "reused_without_new_probes": sum(
                ok(r) and "check" in r["events"] and r["probes"] == 0 for r in groups["reuse"]
            ),
            "discard_after": dict(
                Counter(r["discard_after"] for r in groups["reuse"] if "discard_after" in r)
            ),
        },
        "reversed": {
            "paired_passed": len(reversed_pairs),
            "median_ticks_saved": median(reversed_pairs) if reversed_pairs else None,
            "discard_after": dict(
                Counter(r["discard_after"] for r in groups["reversed_reuse"] if "discard_after" in r)
            ),
            "discarded": sum("discard" in r.get("events", []) for r in groups["reversed_reuse"]),
            "recovered": sum(map(recovered, groups["reversed_reuse"])),
        },
        "gantry_identified": sum(ok(r) and r.get("identified", False) for r in groups["deliver"]),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, choices=range(1, 33), default=6)
    args = parser.parse_args()
    kx = args.kx.resolve(strict=True)
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    frozen = {name: digest(ROOT / name) for name in SOURCES}
    (out / "policy.json").write_text(encode(frozen) + "\n")
    rows = []
    with TemporaryDirectory() as tmp, (out / "results.jsonl").open("x") as stream:
        prior = Path(tmp) / "source"
        rows.append(trial(kx, "arm", SOURCE, "source", prior, "arm", {}))
        print(encode(rows[0]), file=stream, flush=True)
        with ThreadPoolExecutor(args.jobs) as pool:
            for group in pool.map(lambda seed: case(kx, prior, seed), (*ARM, *GANTRY)):
                for row in group:
                    print(encode(row), file=stream, flush=True)
                    rows.append(row)
    summary = summarize(rows)
    summary["unchanged_sources"] = frozen == {name: digest(ROOT / name) for name in SOURCES}
    (out / "summary.json").write_text(encode(summary) + "\n")
    print(encode(summary))
    return 0 if summary["unchanged_sources"] and summary["total"]["verified"] == len(rows) else 2


if __name__ == "__main__":
    sys.exit(main())
