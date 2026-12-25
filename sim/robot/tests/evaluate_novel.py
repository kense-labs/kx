"""Paired evaluations on rewired machines with three previously unseen physical goals."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import json
from math import dist
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

import evaluate_retarget as lab
from evaluate_retarget import ROOT, load, save, sha
import robot_agent
import robot_decisions
import robot_station
import rewire

KINDS = ("stamp", "indexer", "rail", "swivel")
MODES = ("source", "cold", "conventional", "live", "prior")
HISTORY = ("conventional", "prior")
FIT = ("live", "prior")
PAIRS = (
    ("cold", "prior"),
    ("live", "prior"),
    ("conventional", "prior"),
    ("cold", "conventional"),
    ("cold", "live"),
)
SENSORS = dict(noise_mm=2, dropout=0.05)
OFFSET = 1000


def versions():
    files = lab.versions()
    for name in (
        "sim/robot/tests/evaluate_novel.py",
        *(
            f"sim/robot/examples/{m}.py"
            for m in ("depth_motion", "depth_evidence", "depth_alias", "novel_holdout", "switch_trace")
        ),
    ):
        files[name] = sha(ROOT / name)
    return dict(sorted(files.items()))


def prepare(path, kx, kind, seed):
    row = dict(kind=kind, seed=seed)
    row["task"] = robot_station.teach_path(kx, kind, seed, 3, path / "task", 0)
    row["next"] = robot_station.teach_path(kx, kind, seed, 3, path / "next", 2)
    old = load(path / "task/model.json")
    new = load(path / "next/model.json")
    raw = "original-model.json"
    if row["task"]["sha256"][raw] != row["next"]["sha256"][raw]:
        raise ValueError("machine_changed")
    changed, row["key"] = rewire.change(new, seed)
    save(path / "changed.json", changed)
    row["changed_sha256"] = sha(path / "changed.json")

    # Preserve the actual teacher measurements for an independent separation check.
    source = [*old["checkpoints"], old["goal"]]
    target = [*new["checkpoints"], new["goal"]]
    home = next(b["pos"] for b in old["bodies"] if b["id"] == "tool")
    matrix = [[dist(a["point"], b["point"]) for a in source] for b in target]
    within = [dist(b["point"], a["point"]) for i, b in enumerate(target) for a in target[:i]]
    row["evidence"] = dict(
        source=source,
        target=target,
        home=home,
        target_to_source=matrix,
        min_source=min(map(min, matrix)),
        min_within=min(within),
        min_home=min(dist(b["point"], home) for b in target),
    )
    if any(
        dist(b["point"], a["point"]) <= a["radius"] + b["radius"]
        for i, b in enumerate(target)
        for a in source + target[:i]
    ) or set(row["task"]["frame_sha256"]).intersection(row["next"]["frame_sha256"]):
        raise ValueError("indistinct_targets")
    return row


def timeline(ep, row):
    # Bill the initial survey separately. All scans and elapsed ticks still
    # enter the paired totals, including fallback work and interrupted legs.
    events = [json.loads(line) for line in (ep / "policy.stderr").read_bytes().splitlines()]
    segments = [dict(index=0, choice="setup", start=0, scans=0)]
    for e in events:
        if e["event"] == "waypoint":
            segments.append(dict(index=e["index"], choice=e["choice"], start=e["tick"], scans=0))
        if e["event"] == "look":
            segments[-1]["scans"] += 1
    for i, s in enumerate(segments):
        end = segments[i + 1]["start"] if i + 1 < len(segments) else row["ticks"]
        s["ticks"] = end - s["start"]
    if sum(s["scans"] for s in segments) != row["scans"]:
        raise ValueError("unaccounted_scan")
    row.update(
        metadata=[e for e in events if e["event"] != "look"],
        segments=segments,
        transfer="transfer" in row["route"],
        recall="recall" in row["route"],
        predictions=row["route"].count("predict"),
    )


def run(path, kx, mode, seed, key):
    source = mode == "source"
    task = path / ("task" if source else "next")
    model = task / "model.json" if source else path / "changed.json"
    parent = path / "source" if mode in HISTORY else None
    flags = ["--fit-motion"] if mode in FIT else []
    if parent:
        flags.extend(["--learn-from", parent])
    sensor_seed = seed if source else seed + OFFSET
    cmd = [
        sys.executable,
        "-B",
        ROOT / "tools/robot_use.py",
        model,
        "follow the depth path",
        "--reference",
        task / "reference.json",
        "--out",
        path / mode,
        "--kx",
        kx,
        "--seed",
        str(sensor_seed),
        "--noise-mm",
        str(SENSORS["noise_mm"]),
        "--dropout",
        str(SENSORS["dropout"]),
        *flags,
    ]
    p = subprocess.run(cmd, capture_output=True, timeout=480)
    if p.returncode not in (0, 3) or p.stderr:
        raise ValueError("runner_exit_" + str(p.returncode))
    row = lab.study.record(kx, path / mode, parent=parent)
    check = row["verification"]
    ep = path / mode / "round-01"
    sensors = load(ep / "summary.json")
    job = load(ep / "job.json")
    if not (
        check["ok"]
        and check["success"] == row["success"] == (p.returncode == 0)
        and json.loads(p.stdout) == load(path / mode / "summary.json")
        and all(sensors[k] == v for k, v in dict(SENSORS, seed=sensor_seed).items())
        and job.get("fit_motion", False) == (mode in FIT)
        and ("experience" in job) == bool(parent)
        and (not parent or check["experience_identical"])
        and (mode != "prior" or check["parent_identical"])
        and row["method"] == "sequence"
        and (not row["success"] or mode not in FIT or "motion_fit" in row)
    ):
        raise ValueError("inconsistent_episode")
    row["sensor_seed"] = sensor_seed
    row["sha256"].update({f: sha(ep / f) for f in ("job.json", "policy.log", "ports.json")})
    if parent:
        row["match"] = row.get("experience", {}).get("mapping") == key
    timeline(ep, row)
    return row


def case(path, kx, kind, seed):
    row = prepare(path, kx, kind, seed)
    row["unavailable"] = {}
    for mode in MODES:
        if mode in HISTORY and not row["source"]["success"]:
            row[mode] = None
            row["unavailable"][mode] = "source_failed"
            continue
        try:
            result = run(path, kx, mode, seed, row["key"])
        except (
            robot_agent.Failure,
            robot_decisions.Mismatch,
            robot_decisions.Invalid,
            ValueError,
            KeyError,
            AttributeError,
            subprocess.TimeoutExpired,
        ) as exc:
            # An invalid run must be counted, but may not enter any successful pair.
            result = dict(
                success=False,
                physical=None,
                verification=dict(ok=False),
                error="unverified",
                stop=None,
                reason="timeout" if isinstance(exc, subprocess.TimeoutExpired) else str(exc),
            )
        row[mode] = result
    return row


def trial(args):
    kx, kind, seed, keep = args
    if keep is not None:
        keep.mkdir(parents=True)
        return case(keep, kx, kind, seed)
    with TemporaryDirectory() as d:
        return case(Path(d), kx, kind, seed)


def paired(rows, before, after):
    eligible = [(r[before], r[after]) for r in rows if r[before] and r[after]]
    both = [(a, b) for a, b in eligible if a["success"] and b["success"]]
    stats = dict(
        attempted=len(eligible),
        pairs=len(both),
        before_only=sum(a["success"] and not b["success"] for a, b in eligible),
        after_only=sum(b["success"] and not a["success"] for a, b in eligible),
        neither=sum(not (a["success"] or b["success"]) for a, b in eligible),
    )
    for field in ("ticks", "scans"):
        changes = [b[field] - a[field] for a, b in both]
        stats[field] = dict(
            before=sum(a[field] for a, b in both),
            after=sum(b[field] for a, b in both),
            saved=sum(d < 0 for d in changes),
            tied=changes.count(0),
            increased=sum(d > 0 for d in changes),
            median_change=median(changes) if both else None,
        )
    return stats


def summarize(rows):
    def group(sample):
        stats = dict(
            n=len(sample),
            separation={
                k: min(r["evidence"][k] for r in sample)
                for k in ("min_source", "min_within", "min_home")
            },
        )
        for mode in MODES:
            runs = [r[mode] for r in sample if r[mode]]
            s = stats[mode] = dict(
                attempted=len(runs),
                verified=sum(x["verification"]["ok"] for x in runs),
                success=sum(x["success"] for x in runs),
                physical=sum(x["physical"] is True for x in runs),
                transfer=sum(bool(x.get("transfer")) for x in runs),
                recall=sum(bool(x.get("recall")) for x in runs),
                contrast=sum("contrast" in x.get("route", []) for x in runs),
                predicted=sum(x.get("predictions", 0) for x in runs),
                stops=dict(Counter(x["stop"] for x in runs if x["stop"])),
                failed=[
                    [r["kind"], r["seed"], r[mode]["stop"] or r[mode]["error"]]
                    for r in sample
                    if r[mode] and not r[mode]["success"]
                ],
                unavailable=[[r["kind"], r["seed"]] for r in sample if not r[mode]],
            )
            if mode in HISTORY:
                s["correct"] = sum(bool(x.get("match")) for x in runs)
                s["discarded"] = sum("discard" in x.get("experience", {}) for x in runs)
                s["parents_verified"] = sum(
                    x["verification"].get("experience_identical", False) for x in runs
                )
            if mode in FIT:
                fits = [x["motion_fit"] for x in runs if "motion_fit" in x]
                s["fit"] = dict(
                    fitted=len(fits),
                    live=sum(f["live"] for f in fits),
                    historical=sum(f["historical"] for f in fits),
                )
        stats["paired"] = {a + "_vs_" + b: paired(sample, a, b) for a, b in PAIRS}
        return stats

    return dict(
        total=group(rows),
        by_kind={
            k: group([r for r in rows if r["kind"] == k]) for k in sorted({r["kind"] for r in rows})
        },
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument("--start", type=int, default=135200)
    parser.add_argument("--count", type=int, default=10)
    parser.add_argument("--kinds", choices=KINDS, nargs="+", default=KINDS)
    parser.add_argument(
        "--keep-first", action="store_true", help="Save all five sessions of the first seed per rig"
    )
    a = parser.parse_args()
    if a.jobs < 1 or a.count < 1 or not 0 <= a.start < a.start + a.count <= 2**31 - OFFSET:
        parser.error("invalid range")
    if len(set(a.kinds)) != len(a.kinds):
        parser.error("duplicate kind")
    kx = a.kx.resolve(strict=True)
    out = a.out.resolve()
    out.mkdir(parents=True)
    cfg = dict(
        sources=versions(),
        binary=sha(kx),
        start=a.start,
        count=a.count,
        kinds=a.kinds,
        modes=MODES,
        source_variant=0,
        target_variant=2,
        seed_offset=OFFSET,
        pairs=PAIRS,
        fit_motion=FIT,
        learn_from=HISTORY,
        **SENSORS,
    )
    save(out / "policy.json", cfg)
    cases = [
        (kx, k, seed, out / "cases" / k if a.keep_first and seed == a.start else None)
        for seed in range(a.start, a.start + a.count)
        for k in a.kinds
    ]
    rows = []
    with (out / "results.jsonl").open("x") as stream, ProcessPoolExecutor(a.jobs) as pool:
        for r in pool.map(trial, cases):
            print(json.dumps(r, separators=(",", ":"), allow_nan=False), file=stream, flush=True)
            rows.append(r)
            print(
                len(rows),
                r["kind"],
                r["seed"],
                *(
                    "unavailable" if not r[m] else r[m]["stop"] or r[m]["error"] or r[m]["success"]
                    for m in MODES
                ),
                flush=True,
            )
    if cfg["sources"] != versions() or cfg["binary"] != sha(kx):
        raise ValueError("source_changed")
    stats = summarize(rows)
    save(out / "summary.json", stats)
    print(json.dumps(stats["total"]))
    return int(any(stats["total"][m]["verified"] != stats["total"][m]["attempted"] for m in MODES))


if __name__ == "__main__":
    sys.exit(main())
