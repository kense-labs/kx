"""Matched, sensor-only KX transfer trials and changed-world tape controls."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import itertools
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
from robot_task import episode, route

TASKS = (
    route.DEFAULT,
    "把紫色圆片推到金色目标区，再把蓝色圆片推到绿色目标区",
    "push the blue puck to the gold target, then push the violet puck to the green target",
    "把最左边的圆片推到右边的目标区",
    "按两次金键，再把蓝色圆片推到绿色目标区，然后把紫色圆片推到金色目标区，最后按红键",
    "把紫色圆片推到绿色目标区，再把紫色圆片推到金色目标区",
    "press the nearest key, then push the farthest puck to the nearest target, then press the farthest key",
    "按红键，再把蓝色圆片推到金色目标区，然后把紫色圆片推到绿色目标区，最后按红键",
)


def read_end(folder):
    with (folder / "audit.jsonl").open("rb") as f:
        for line in f:
            pass
    return json.loads(line)


def measure(folder, report):
    if not (
        report["replay_identical"]
        and report["hide_scene_name"]
        and report["error"] in (None, "goal_not_held")
    ):
        raise RuntimeError(("Protocol or process failure", report))
    end = read_end(folder)
    events = [json.loads(line) for line in (folder / "policy.stderr").read_text().splitlines()]
    stages = json.loads((folder / "model.json").read_text())["checkpoints"]
    activations = {touch["pair"][1]: touch["ticks"] for touch in end["touch_pairs"]}
    errors = []
    if report["success"]:
        times = [x["completed_at"] for x in end["checkpoints"]]
        if (
            end["passed"] != len(stages)
            or end["safety"]["violation_at"] != -1
            or end["bodies"]["tip"]["contacts"]
            or end["goal"]["held"] < 24
            or not all(a < b for a, b in zip([0] + times, times))
            or any(g.get("forbidden_contact_at", -1) >= 0 for g in end["checkpoints"])
        ):
            raise RuntimeError("Incorrect stage sequence, safety state or release")
        items = {s["contact"] for s in stages[::2]}
        if items != {item for item, ticks in activations.items() if ticks > 0}:
            raise RuntimeError(("Unexpected tool contacts", items, activations))
        for i, stage in enumerate(stages):
            if not stage.get("maintain"):
                continue
            body = end["bodies"][stage["link"]]
            error = math.dist(body["p"], stage["point"])
            if (
                not end["checkpoints"][i]["satisfied"]
                or body["contacts"] != ["deck"]
                or error > stage["radius"]
            ):
                raise RuntimeError("Puck not resting alone within its final target")
            errors.append(error)
    return dict(
        machine=report["machine"],
        seed=report["seed"],
        task=report["task"],
        post=report["post"],
        mode=report["mode"],
        success=report["success"],
        passed=report["passed"],
        stages=len(stages),
        tick=report["tick"],
        held=end["goal"]["held"],
        safety=end["safety"],
        contacts=activations,
        final_errors_m=errors,
        routes=[len(e["points"]) - 1 for e in events if e["event"] == "route"],
        replans=sum(e["event"] == "replan" for e in events),
        replay_identical=True,
        calibration_sha256=report["calibration_sha256"],
        actions_sha256=report["actions_sha256"],
        observations_sha256=report["observations_sha256"],
        last_event=events[-1],
    )


def swapped(kx, source, destination):
    run = subprocess.run(
        [
            kx,
            "robot",
            "run",
            destination / "model.json",
            "--script",
            source / "actions.jsonl",
            "--require-held",
        ],
        capture_output=True,
        timeout=30,
    )
    if run.returncode not in (0, 3):
        raise RuntimeError(("Tape rejected", run.returncode, run.stderr))
    end = json.loads(run.stdout.splitlines()[-1])
    return dict(
        success=run.returncode == 0, safety=end["safety"], passed=end["passed"], held=end["goal"]["held"]
    )


def evaluate(args, kind, seed):
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        parent = args.out if args.keep or seed == args.seed else Path(tmp)
        key = f"{kind}-{seed}"
        rows = {}

        def trial(name, task, post="fixed", mode="plan"):
            out = parent / (key + "-" + name)
            report = episode(kind, task, out, kx=args.kx, seed=seed, post=post, mode=mode)
            rows[name] = measure(out, report)
            return out

        if args.suite == "mix":
            trial("mix", TASKS[(seed - args.seed) % len(TASKS)])
        elif args.suite == "controls":
            for mode in ("plan", "direct", "hover"):
                trial(mode, route.DEFAULT, mode=mode)
        else:
            loose = trial("loose", route.DEFAULT, post="loose")
            bumped = trial("bumped", route.DEFAULT, post="bumped")
            with (
                (loose / "observations.jsonl").open("rb") as a,
                (bumped / "observations.jsonl").open("rb") as b,
            ):
                prefix = [a.readline() for _ in range(3)]
                if prefix != [b.readline() for _ in range(3)] or "scan" not in json.loads(prefix[-1]):
                    raise RuntimeError("Twin worlds distinguishable during first survey")
            rows["bumped"]["same_survey"] = True
            rows["bumped"]["old_tape"] = swapped(args.kx, loose, bumped)
        return list(rows.values())


def stats(rows):
    errors = [e for row in rows for e in row["final_errors_m"]]
    stats = dict(
        episodes=len(rows),
        successes=sum(row["success"] for row in rows),
        replays=sum(row["replay_identical"] for row in rows),
        safety_violations=sum(row["safety"]["violation_at"] >= 0 for row in rows),
        replans=sum(row["replans"] for row in rows),
        detours=sum(n > 1 for row in rows for n in row["routes"]),
        final_pucks=len(errors),
        median_error_m=statistics.median(errors) if errors else None,
        max_error_m=max(errors, default=None),
    )
    if "old_tape" in rows[0]:
        stats.update(
            same_survey=sum(r["same_survey"] for r in rows),
            old_tape_passed=sum(r["old_tape"]["success"] for r in rows),
            old_tape_violations=sum(r["old_tape"]["safety"]["violation_at"] >= 0 for r in rows),
        )
    return stats


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("suite", choices=("mix", "controls", "twins"))
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--seed", type=int, default=18000)
    p.add_argument("--episodes", type=int, default=8, help="Number of seeds per mechanism")
    p.add_argument("--jobs", type=int, default=3)
    p.add_argument(
        "--keep", action="store_true", help="Keep every transcript, beyond first seed and metrics"
    )
    a = p.parse_args()
    if not 0 <= a.seed <= 2147483648 - a.episodes or a.episodes < 1 or not 1 <= a.jobs <= 32:
        p.error("Check the seed range, episode count and workers")
    a.out.mkdir(parents=True)
    jobs = list(itertools.product(route.KINDS, range(a.seed, a.seed + a.episodes)))
    groups = {}
    with ThreadPoolExecutor(max_workers=a.jobs) as pool, (a.out / "results.jsonl").open("x") as log:
        for batch in pool.map(lambda pair: evaluate(a, *pair), jobs):
            for row in batch:
                name = row["mode"] if a.suite == "controls" else row["post"]
                groups.setdefault(name, []).append(row)
                log.write(json.dumps(row, ensure_ascii=False) + "\n")
            log.flush()
    summary = dict(
        suite=a.suite,
        seed=a.seed,
        episodes_per_machine=a.episodes,
        noise_mm=5,
        dropout=0.1,
        results={key: stats(rows) for key, rows in groups.items()},
        by_machine={
            k: {key: stats([r for r in rows if r["machine"] == k]) for key, rows in groups.items()}
            for k in route.KINDS
        },
    )
    (a.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary["results"]))


if __name__ == "__main__":
    main()
