"""Evaluate sensor-only identification, reuse and reversed motor controls in KX."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import itertools
import json
import math
from pathlib import Path
import statistics
import tempfile

from evaluate_route import TASKS, episode, measure, read_end, route, swapped

# The matched-polarity comparison needs one mechanically symmetric drive.
SYMMETRIC = ("plotter", "skew", "polar", "scara")


def inspect(folder, report):
    # All observations go to the policy. Truth is used only after its exit.
    row = measure(folder, dict(report, calibration_sha256=None))
    row.pop("calibration_sha256")
    events = [json.loads(line) for line in (folder / "policy.stderr").read_bytes().splitlines()]
    identity = report["identification"]
    evidence = [e for e in events if e["event"] == "validate"]
    marker_errors = []
    first = None
    with (folder / "observations.jsonl").open("rb") as sensor:
        for line in sensor:
            r = json.loads(line)
            if (
                r["scene"] != "episode"
                or set(r["drives"]) != {"j0", "j1", "j2"}
                or set(r["rays"]) != {"cam"}
            ):
                raise RuntimeError("Unmasked machine")
            if {
                "goal",
                "passed",
                "checkpoints",
                "touch_pairs",
                "bodies",
                "safety",
                "contact_impulses",
                "impulses_applied",
            } & r.keys():
                raise RuntimeError("Privileged observation")
            if "scan" in r and first is None:
                first = r["scan"]
    if first is None and row["success"]:
        raise RuntimeError("Missing initial image")
    ready = identity["ready_at"]
    if ready is not None:
        actual = {}
        with (folder / "audit.jsonl").open("rb") as data:
            for line in data:
                record = json.loads(line)
                if record["tick"] > ready:
                    break
                pos = record["bodies"]["tip"]["p"]
                actual[record["tick"]] = [pos[0], pos[2]]
                if record["passed"] or record["bodies"]["tip"]["contacts"]:
                    raise RuntimeError("Probe made premature contact")
        for e in evidence[-2:]:
            marker_errors.append(math.dist(e["predicted"], actual[e["tick"]]))
        if len(marker_errors) != 2 or max(identity["validation_m"][-2:]) > 0.026:
            raise RuntimeError("Unverified model in use")
        end = read_end(folder)
        if any(0 <= t["first_at"] <= ready for t in end["touch_pairs"]):
            raise RuntimeError("Named contact during probing")
    if row["success"] and report["policy_stop"] is None:
        if (
            ready is None
            or hashlib.sha256((folder / "experience.json").read_bytes()).hexdigest()
            != report["experience_sha256"]
        ):
            raise RuntimeError("Missing verified experience")
        if any(i["applied_at"] < 0 for i in read_end(folder).get("contact_impulses", [])):
            raise RuntimeError("Required disturbance did not occur")
    row.update(
        rig=report["rig"],
        wiring=report.get("wiring", 0),
        policy_stop=report["policy_stop"],
        held_out_errors_m=marker_errors,
        samples=sum(e["event"] == "sample" for e in events),
        prior_sha256=report.get("prior_sha256"),
        experience_sha256=report.get("experience_sha256"),
        reroutes=sum(e["event"] == "reroute" for e in events),
        **identity,
    )
    return row, first


def batch(args, kind, index):
    seed = args.seed + index
    rig = args.rig + index
    task = TASKS[index % len(TASKS)]
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        root = args.out if args.keep or not index else Path(tmp)
        rows = {}
        folders = {}
        images = {}

        def trial(
            label, instruction=task, layout=seed, mask=0, load=None, post="returning", machine=kind
        ):
            folder = folders[label] = root / f"{kind}-{seed}-{label}"
            report = episode(
                machine,
                instruction,
                folder,
                kx=args.kx,
                seed=layout,
                rig=rig,
                post=post,
                wiring=mask,
                discover=True,
                load=load,
            )
            row, images[label] = inspect(folder, report)
            rows[label] = row
            return folder

        if args.suite == "cold":
            trial("cold", mask=index % 8)
        elif args.suite == "twins":
            spec = route.machine(kind, seed, rig=rig)
            bit = next(1 << i for i, d in enumerate(spec["drives"]) if d["high"] == -d["low"])
            a = trial("original", instruction=TASKS[0], post="crossing")
            b = trial("reversed", instruction=TASKS[0], mask=bit, post="crossing")
            left, right = [json.loads((p / "model.json").read_bytes()) for p in (a, b)]
            # Compare the actual exported physical inputs after undoing the reversal.
            changed = []
            for da, db in zip(left["drives"], right["drives"]):
                if da["axis"] != db["axis"]:
                    changed.append(da["id"])
                    db["axis"] = [-x for x in db["axis"]]
            if left != right or len(changed) != 1:
                raise RuntimeError("Not a single-axis reversal")
            im1, im2 = images.values()
            for name, source, dest in [("original", b, a), ("reversed", a, b)]:
                rows[name].update(
                    axis=changed[0],
                    same_rgb=im1["rgb"] == im2["rgb"],
                    same_depth=im1["distances"] == im2["distances"],
                    swapped=swapped(args.kx, source, dest),
                )
        else:
            # Learn from a different scene and a single key. Neither the
            # layout, the task, nor the shuffled identifiers are in memory.
            source = trial("source", instruction="按红键", layout=seed + 100000, post="fixed")
            baseline = trial("fresh", mask=7)
            if (source / "experience.json").exists():
                other = trial("prior", mask=7, load=source / "experience.json")
                if (baseline / "model.json").read_bytes() != (
                    other / "model.json"
                ).read_bytes() or images["prior"] != images["fresh"]:
                    raise RuntimeError("Different target scene or initial observation")
                if rows["prior"]["prior_sha256"] != rows["source"]["experience_sha256"]:
                    raise RuntimeError("Experience did not originate in source round")
                if "scara" != kind:
                    different = {
                        "skew": "plotter",
                        "plotter": "skew",
                        "polar": "compass",
                        "compass": "polar",
                    }[kind]
                    trial("mismatch", mask=7, load=source / "experience.json", machine=different)
        return [dict(condition=label, source_machine=kind, **r) for label, r in rows.items()]


def stats(rows):
    errors = [e for r in rows for e in r["held_out_errors_m"]]
    ready = [r["ready_at"] for r in rows if r["ready_at"] is not None]
    out = dict(
        trials=len(rows),
        passed=sum(r["success"] for r in rows),
        completed=sum(r["success"] and not r["policy_stop"] for r in rows),
        violations=sum(r["safety"]["violation_at"] >= 0 for r in rows),
        reused=sum(r["reused"] for r in rows),
        discarded=sum(r["discarded"] for r in rows),
        verified_replays=sum(r["replay_identical"] for r in rows),
        median_ready_ticks=statistics.median(ready) if ready else None,
        predictions=len(errors),
        median_error_m=statistics.median(errors) if errors else None,
        max_error_m=max(errors, default=None),
        reroutes=sum(r["reroutes"] for r in rows),
    )
    if "swapped" in rows[0]:
        out.update(
            same_rgb=sum(r["same_rgb"] for r in rows),
            same_depth=sum(r["same_depth"] for r in rows),
            swapped_passed=sum(r["swapped"]["success"] for r in rows),
        )
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=["cold", "transfer", "twins"])
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=26000)
    parser.add_argument("--rig", type=int, default=4100)
    parser.add_argument("--episodes", type=int, default=4)
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    if not (
        1 <= args.jobs <= 32
        and 0 < args.episodes
        and 0 <= args.seed <= 2147483648 - args.episodes - 100000
        and 0 <= args.rig <= 2147483648 - args.episodes
    ):
        parser.error("Invalid seed range or worker count")
    machines = SYMMETRIC if args.suite == "twins" else route.TABLES
    args.out.mkdir(parents=True)
    groups = {}
    with (args.out / "results.jsonl").open("x") as f, ThreadPoolExecutor(args.jobs) as pool:
        jobs = itertools.product(machines, range(args.episodes))
        for result in pool.map(lambda job: batch(args, *job), jobs):
            for row in result:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
                groups.setdefault(row["condition"], []).append(row)
            f.flush()
    report = dict(
        suite=args.suite,
        seed=args.seed,
        rig=args.rig,
        episodes_per_machine=args.episodes,
        machines=machines,
        dropout=0.1,
        noise_mm=5,
        results={k: stats(rows) for k, rows in groups.items()},
        per_machine={
            k: {
                m: stats([row for row in rows if row["machine"] == m])
                for m in machines
                if any(row["machine"] == m for row in rows)
            }
            for k, rows in groups.items()
        },
    )
    (args.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report["results"]))


if __name__ == "__main__":
    main()
