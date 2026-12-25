"""Compare motion-aware and pre-push planning on matched KX contact disturbances."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import itertools
import json
from pathlib import Path
import statistics
import tempfile

from evaluate_route import TASKS, episode, measure, read_end, route


def readings(folder):
    return [json.loads(line) for line in (folder / "policy.stderr").read_bytes().splitlines()]


def motor_targets(folder):
    return [
        a for a in (folder / "actions.jsonl").read_bytes().splitlines() if json.loads(a)["op"] == "step"
    ]


def initial_prefix(folder, until):
    # Include the contact and the last observation before the disturbance.
    # A zero-time scan may follow the last motor command at this tick.
    prefix = []
    with (folder / "audit.jsonl").open("rb") as f:
        for line in f:
            r = json.loads(line)
            if r["tick"] > until:
                break
            if "scan" not in r:
                prefix.append(line)
    return prefix


def record(folder, report):
    row = measure(folder, report)
    end = read_end(folder)
    impacts = end.get("contact_impulses", [])
    events = readings(folder)
    pauses = [e["tick"] for e in events if e["event"] == "pause"]
    turns = [e["tick"] for e in events if e["event"] == "reroute"]
    totals = next((e for e in events if e["event"] == "monitor"), None)
    times = [e["applied_at"] for e in impacts]
    latencies = []
    if len(pauses) == len(times) and all(t >= 0 for t in times):
        latencies = [p - t for p, t in zip(pauses, times)]
    if row["success"] and (times and min(times) < 0 or row["safety"]["violation_at"] != -1):
        raise RuntimeError("Missing physical stimulus or unsafe result")
    model = json.loads((folder / "model.json").read_bytes())
    if len(impacts) != len(model.get("impulses", [])):
        raise RuntimeError("Missing event audit")
    for event in impacts:
        spec = model["impulses"][event["index"]]
        hit = next(x for x in end["touch_pairs"] if x["pair"] == spec["after_contact"])
        if event["triggered_at"] != hit["first_at"]:
            raise RuntimeError("External event not synchronized to contact")
        if event["applied_at"] >= 0 and event["applied_at"] != hit["first_at"] + spec["delay"]:
            raise RuntimeError("Wrong impulse delay")
    # Recompute the monitoring budget from the tape, including extra
    # samples for reacquisition. Do not trust the controller's own tally.
    elapsed = 0
    push = False
    frames = pixels = 0
    active = set(e["tick"] for e in events if e["event"] == "route")
    for cmd in map(json.loads, (folder / "actions.jsonl").read_bytes().splitlines()):
        if cmd["op"] == "step":
            elapsed += cmd["ticks"]
            if elapsed in active:
                push = True
            elif cmd["set"].get("tap") == 0:
                push = False
        elif push and cmd["op"] == "scan":
            frames += 1
            w, h = cmd.get("crop", [0, 0, cmd["width"], cmd["height"]])[2:]
            pixels += w * h
    if totals and (frames != totals["samples"] or pixels != totals["rays"]):
        raise RuntimeError("Image count or pixel count changed")
    row.update(
        applied=times,
        paused=pauses,
        resumed=turns,
        delays=latencies,
        recovered=bool(times)
        and len(turns) == len(times)
        and len(latencies) == len(times)
        and all(0 < d for d in latencies),
        retreats=sum(e["event"] == "backoff" for e in events),
        watch_frames=frames,
        watch_pixels=pixels,
    )
    return row


def pair(args, kind, seed):
    task = TASKS[(0, 1, 2, 4)[(seed - args.seed) % 4]]
    cases = []
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        parent = args.out if args.keep or seed == args.seed else Path(tmp)
        for post in args.posts:
            tests = {}
            for mode in ["watch"] if post == "loose" else ["plan", "watch"]:
                folder = parent / f"{kind}-{seed}-{post}-{mode}"
                result = episode(kind, task, folder, mode=mode, kx=args.kx, seed=seed, post=post)
                row = record(folder, result)
                tests[mode] = folder, row
                cases.append(row)
            if post != "loose":
                base, old = tests["plan"]
                now, new = tests["watch"]
                if (base / "model.json").read_bytes() != (now / "model.json").read_bytes():
                    raise RuntimeError("Model changed between policies")
                if old["applied"] and old["applied"][0] >= 0:
                    boundary = old["applied"][0]
                    same = initial_prefix(base, boundary) == initial_prefix(now, boundary)
                    if not same or boundary != new["applied"][0]:
                        raise RuntimeError(("Non-matching pre-impact motion", kind, seed, post))
                    new["identical_prefix"] = True
            if seed - args.seed < args.full:
                folder = parent / f"{kind}-{seed}-{post}-full"
                result = episode(kind, task, folder, mode="full", kx=args.kx, seed=seed, post=post)
                full = record(folder, result)
                now, new = tests["watch"]
                new["matches_full"] = motor_targets(folder) == motor_targets(now) and read_end(
                    folder
                ) == read_end(now)
                new["full_pixels"] = full["watch_pixels"]
    return cases


def stats(rows):
    delays = [x for r in rows for x in r["delays"]]
    out = dict(
        trials=len(rows),
        passed=sum(r["success"] for r in rows),
        violations=sum(r["safety"]["violation_at"] >= 0 for r in rows),
        replays=sum(r["replay_identical"] for r in rows),
    )
    if rows[0]["mode"] == "watch":
        full = [r for r in rows if "matches_full" in r]
        out.update(
            changes=sum(len(r["applied"]) for r in rows),
            pauses=sum(len(r["paused"]) for r in rows),
            turns=sum(len(r["resumed"]) for r in rows),
            backoffs=sum(r["retreats"] for r in rows),
            matched=sum(r.get("identical_prefix", False) for r in rows),
            median_delay_ticks=statistics.median(delays) if delays else None,
            max_delay_ticks=max(delays, default=None),
            verified_responses=sum(r["recovered"] for r in rows),
            full_trials=len(full),
            full_matches=sum(r["matches_full"] for r in full),
            window_pixels=sum(r["watch_pixels"] for r in full),
            full_pixels=sum(r["full_pixels"] for r in full),
        )
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=21000)
    parser.add_argument("--episodes", type=int, default=4, help="Number of seeds per mechanism")
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument(
        "--posts",
        nargs="+",
        choices=("loose", "crossing", "returning"),
        default=["loose", "crossing", "returning"],
    )
    parser.add_argument("--full", type=int, default=0, help="Also use full images for the first N seeds")
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    if (
        not 0 <= args.seed <= 2147483648 - args.episodes
        or not 1 <= args.episodes
        or not 1 <= args.jobs <= 32
        or not 0 <= args.full <= args.episodes
        or len(args.posts) != len(set(args.posts))
    ):
        parser.error("Invalid seed range, worker count or post list")
    args.out.mkdir(parents=True)
    inputs = itertools.product(route.KINDS, range(args.seed, args.seed + args.episodes))
    groups = {}
    with (args.out / "results.jsonl").open("x") as log, ThreadPoolExecutor(args.jobs) as pool:
        for batch in pool.map(lambda t: pair(args, *t), inputs):
            for row in batch:
                groups.setdefault(row["post"] + "-" + row["mode"], []).append(row)
                log.write(json.dumps(row, ensure_ascii=False) + "\n")
            log.flush()
    report = dict(
        seed=args.seed,
        episodes_per_machine=args.episodes,
        noise_mm=5,
        dropout=0.1,
        results={key: stats(rows) for key, rows in groups.items()},
    )
    (args.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report["results"]))


if __name__ == "__main__":
    main()
