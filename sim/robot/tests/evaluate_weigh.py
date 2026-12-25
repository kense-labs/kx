"""Audit a fixed KX policy on two-object sorting jobs, including swapped weights."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile

import weigh_unseen

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "examples"))
import weigh
import weigh_policy

AGENT = ROOT.parents[1] / "tools/robot_agent.py"
POLICY = ROOT / "examples/weigh_policy.py"


def replay_policy(folder):
    """Reconstruct all decisions using only raw measurements, without KX."""
    commands = iter(map(json.loads, (folder / "actions.jsonl").read_text().splitlines()))
    frames = iter(map(json.loads, (folder / "observations.jsonl").read_text().splitlines()))

    def request(**cmd):
        if cmd and cmd != next(commands, None):
            raise RuntimeError("Controller replay diverged")
        frame = next(frames)
        if {"bodies", "goal", "checkpoints", "passed", "impulses_applied"} & frame.keys():
            raise RuntimeError("Privileged observation")
        return frame

    results = weigh_policy.sort(request)
    if next(commands, None) is not None or next(frames, None) is not None:
        raise RuntimeError("Unused actions or samples")
    return results


def check(folder):
    items = replay_policy(folder)
    with (folder / "audit.jsonl").open() as audit:
        start = json.loads(next(audit))
        for line in audit:
            end = json.loads(line)
    if end["passed"] != 8 or end["goal"]["held"] < end["goal"]["hold"]:
        raise RuntimeError("Incomplete job")
    for i, item in enumerate(items):
        name = "part" + str(i)
        body = start["bodies"][name]
        final = end["bodies"][name]
        lift = end["checkpoints"][4 * i + 1]
        dock = end["checkpoints"][4 * i + 2]
        placed = end["checkpoints"][4 * i + 3]
        tray = ("light" if body["mass"] < 1 else "heavy") + str(i)
        if (
            final["contacts"] != [tray]
            or item["tray"] != tray
            or lift["contact_lost_at"] != -1
            or not placed["satisfied"]
            or dock["completed_at"] <= lift["completed_at"]
        ):
            raise RuntimeError("Incorrect route, drop or extra support")
        # Independently reconstruct target height from the bottom of the workpiece.
        pos = body["p"]
        target = [(0.52, 1.20)[i], pos[1] - 0.004, -0.32 if body["mass"] < 1 else 0.32]
        item.update(
            mass_kg=body["mass"],
            mass_error_kg=abs(item["estimate_kg"] - body["mass"]),
            position_error_m=math.dist(final["p"], target),
            scan_error_m=math.dist(item["pick_xz"], pos[::2]),
            continuous_ticks=dock["completed_at"] - lift["completed_at"],
            angle_error_rad=placed["angle_error"],
        )
    return items


def trial(args, name, scene, seed, families):
    source = args.out / (name + ".json")
    source.write_text(json.dumps(scene, indent=2) + "\n")
    dest = args.out / name
    process = subprocess.run(
        [
            sys.executable,
            AGENT,
            source,
            "--out",
            dest,
            "--kx",
            args.kx,
            "--seed",
            str(seed),
            "--noise-mm",
            str(args.noise_mm),
            "--dropout",
            str(args.dropout),
            "--",
            sys.executable,
            POLICY,
        ],
        capture_output=True,
        timeout=80,
        text=True,
    )
    if process.returncode not in (0, 3):
        raise RuntimeError((process.returncode, process.stdout[-300:], process.stderr[-300:]))
    result = json.loads(process.stdout)
    row = dict(
        case=name,
        seed=seed,
        families=families,
        success=result["success"],
        tick=result["tick"],
        passed=result.get("passed", 0),
        replay_identical=result["replay_identical"],
    )
    if row["success"]:
        row["items"] = check(dest)
    else:
        row.update(
            error=result["error"],
            detail=(dest / "policy.stderr").read_text().strip()[-250:],
            contact_lost_at=[
                c["contact_lost_at"]
                for c in result.get("checkpoints", [])
                if c.get("contact_lost_at", -1) >= 0
            ],
        )
    return row


def jobs(args, seed):
    prefix = f"{seed:04}"
    if args.suite == "holdout":
        import weigh_holdout
        scene, families = weigh_holdout.machine(seed)
        return [trial(args, prefix, scene, seed, families)]
    if args.suite == "unseen":
        scene, families = weigh_unseen.machine(seed)
        return [trial(args, prefix, scene, seed, families)]
    rng = random.Random(seed)
    if args.suite == "stock":
        families = [rng.choice(weigh.FAMILIES) for _ in range(2)]
        return [trial(args, prefix, weigh.machine(seed), seed, families)]
    families = [rng.choice(weigh.FAMILIES)] * 2
    masses = [rng.uniform(0.32, 0.91), rng.uniform(1.09, 1.68)]
    rows = []
    for suffix, order in (("a", masses), ("b", masses[::-1])):
        scene = weigh.machine(seed, families, order, twins=True)
        rows.append(trial(args, prefix + suffix, scene, seed, families))
    for row, other in zip(rows, rows[::-1]):
        # Reuse an entire action tape in its twin world. The only input
        # change is density. The scorekeeper changes the requested trays.
        proc = subprocess.run(
            [
                args.kx,
                "robot",
                "run",
                args.out / row["case"] / "model.json",
                "--script",
                args.out / other["case"] / "actions.jsonl",
                "--require-held",
            ],
            timeout=20,
            stdout=subprocess.DEVNULL,
        )
        if proc.returncode not in (0, 3):
            proc.check_returncode()
        row["swapped_tape_success"] = proc.returncode == 0
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=["stock", "unseen", "holdout", "twins"])
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument(
        "--episodes", type=int, default=10, help="Number of seeds. Twins run twice per seed."
    )
    parser.add_argument("--noise-mm", type=float, default=5)
    parser.add_argument("--dropout", type=float, default=0.1)
    parser.add_argument("--workers", type=int, default=1)
    args = parser.parse_args()
    if not (
        0 <= args.seed < args.seed + args.episodes <= 2**31
        and 1 <= args.workers <= 8
        and 0 <= args.noise_mm <= 1000
        and 0 <= args.dropout <= 1
    ):
        parser.error("Invalid seed range, worker count or sensor settings")
    if args.out:
        args.out.mkdir(parents=True)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="evaluate-weigh.", dir="build"))
    policy = POLICY.read_bytes()
    with ThreadPoolExecutor(args.workers) as pool:
        rows = [
            r
            for batch in pool.map(lambda n: jobs(args, n), range(args.seed, args.seed + args.episodes))
            for r in batch
        ]
    if policy != POLICY.read_bytes():
        raise RuntimeError("Policy changed during evaluation")
    items = [item for row in rows if row["success"] for item in row["items"]]
    summary = dict(
        directory=str(args.out),
        suite=args.suite,
        seed=args.seed,
        noise_mm=args.noise_mm,
        dropout=args.dropout,
        policy_sha256=hashlib.sha256(policy).hexdigest(),
        episodes=len(rows),
        successes=sum(r["success"] for r in rows),
        replays=sum(r["replay_identical"] for r in rows),
        items=len(items),
        continuous_ticks=sum(i["continuous_ticks"] for i in items),
    )
    for key in ("scan_error_m", "mass_error_kg", "position_error_m", "angle_error_rad"):
        summary["max_" + key] = max((i[key] for i in items), default=None)
    if args.suite == "twins":
        summary["swapped_tape_successes"] = sum(r["swapped_tape_success"] for r in rows)
    for name, value in [("summary", summary), ("results", rows)]:
        (args.out / (name + ".json")).write_text(json.dumps(value, indent=2) + "\n")
    print(json.dumps(summary))
    if summary["successes"] != len(rows):
        raise SystemExit(3)


if __name__ == "__main__":
    main()
