"""Paired controller transfer across KX sessions with reassigned and reversed servos."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

import evaluate_path as study
from evaluate_path import ROOT, sha, enact, prefix
import robot_port
import robot_pose
import robot_station
import robot_use_verify
import depth_memory
import rewire

KINDS = ("indexer", "stamp", "rail")
MODES = ("source", "restart", "transfer", "alternate", "adapted", "brief", "held")
TRANSFER = ("transfer", "adapted")
DURATIONS = {"brief": 450, "held": 60000}


def versions():
    files = study.versions()
    for name in (
        "sim/robot/tests/evaluate_retarget.py",
        "sim/robot/examples/depth_memory.py",
        "sim/robot/examples/rewire.py",
        "sim/robot/examples/variable_rigs.py",
        "sim/robot/examples/variable_holdout.py",
    ):
        files[name] = sha(ROOT / name)
    return files


def save(file, value):
    with file.open("x") as f:
        print(json.dumps(value, separators=(",", ":"), allow_nan=False), file=f)


def load(path):
    return json.loads(path.read_bytes())


def run(path, kx, mode, seed):
    alt = mode in ("alternate", "adapted")
    task = path / ("next" if alt else "task")
    model = path / ("changed.json" if alt else "rewired.json")
    if mode == "source":
        model = task / "model.json"
    if mode in DURATIONS:
        model = path / (mode + ".json")
    flags = ["--learn-from", path / "source"] if mode in TRANSFER else []
    p = subprocess.run(
        [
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
            "--noise-mm",
            "2",
            "--dropout",
            "0.05",
            "--seed",
            str(seed if mode == "source" else seed + 1000),
            *flags,
        ],
        capture_output=True,
        timeout=480,
    )
    if p.returncode not in (0, 3) or p.stderr:
        raise RuntimeError((mode, seed, p.stdout[-300:], p.stderr[-300:]))
    row = study.record(kx, path / mode)
    if row["success"] != (p.returncode == 0):
        raise ValueError("invalid_exit")
    return row


def motor_tape(kx, model, episode):
    """Repeat normalized commands. The new servo on a port can have different units."""
    adapter = robot_port.Port(robot_pose.ports(load(model), depth_only=True), depth_only=True)
    frame = subprocess.run(
        [kx, "robot", "run", model, "--sensors-only"],
        input=b"",
        capture_output=True,
        timeout=30,
        check=True,
    )
    adapter.observation(frame.stdout.splitlines()[0])
    with (episode / "policy.log").open("rb") as policy:
        return b"".join(adapter.command(s) for s in policy if json.loads(s)["op"] == "step")


def raw_replay(kx, model, commands):
    """The same numeric physical setpoints may be outside the new limits."""
    r = subprocess.run(
        [kx, "robot", "run", model, "--require-held"], input=commands, capture_output=True, timeout=90
    )
    # Interactive KX continues consuming the tape after a rejected action.
    # Never grade the last line as though the entire program was accepted.
    lines = r.stdout.splitlines()
    if len(lines) != len(commands.splitlines()) + 1:
        raise ValueError("invalid_raw_replay_length")
    state = json.loads(lines[-1])
    if r.returncode not in (0, 3):
        failures = [s for s in map(json.loads, lines) if s.get("ok") is not True]
        if r.returncode != 2 or not failures or any(s.get("error") != "bad_target" for s in failures):
            raise RuntimeError((r.returncode, r.stderr[-300:], r.stdout[-180:]))
        return dict(rejected=True, reason="bad_target", tick=failures[0]["tick"], invalid=len(failures))
    return dict(rejected=False, physical=r.returncode == 0, tick=state["tick"])


def case(path, kx, kind, seed):
    row = dict(kind=kind, seed=seed)
    for variant, task, out in ((0, "task", "rewired"), (1, "next", "changed")):
        row[task] = robot_station.teach_path(kx, kind, seed, 3, path / task, variant)
        scene = load(path / task / "model.json")
        model, key = rewire.change(scene, seed)
        if variant and key != row["key"]:
            raise ValueError("mismatched_wiring")
        row["key"] = key
        save(path / (out + ".json"), model)
    row["source"] = run(path, kx, "source", seed)
    parent = row["source"]["success"]
    if parent:
        memory = robot_use_verify.verify(path / "source", kx, collect="depth")
        row["memory"] = depth_memory.fingerprint(memory)
        steps = b"".join(
            s
            for s in (path / "source/round-01/actions.jsonl").read_bytes().splitlines(True)
            if json.loads(s)["op"] == "step"
        )
        ep = path / "source/round-01"
        if motor_tape(kx, path / "task/model.json", ep) != steps:
            raise ValueError("original_control_tape_changed")
        row["physical_tape"] = raw_replay(kx, path / "rewired.json", steps)
        row["open_loop"] = enact(kx, path / "rewired.json", motor_tape(kx, path / "rewired.json", ep))
    for mode in ("restart", "transfer", "alternate", "adapted"):
        if mode in TRANSFER and not parent:
            row[mode] = None
            continue
        result = row[mode] = run(path, kx, mode, seed)
        if mode in TRANSFER and result["experience"]["sha256"] != row["memory"]:
            raise ValueError("wrong_parent")
    visits = row["restart"]["arrivals"]
    onset = visits[1]["tick"] if len(visits) > 1 else 8000
    row["onset"] = onset
    row["prefix"] = prefix(path / "restart/round-01", onset)
    for mode, duration in DURATIONS.items():
        model, _ = rewire.change(load(path / "task/model.json"), seed, hold=(1, onset, duration))
        save(path / (mode + ".json"), model)
        result = row[mode] = run(path, kx, mode, seed)
        if row["prefix"] != prefix(path / mode / "round-01", onset):
            raise ValueError("different_prefault_input")
    return row


def trial(args):
    kx, kind, seed, keep = args
    if keep is not None:
        keep.mkdir(parents=True)
        return case(keep, kx, kind, seed)
    with TemporaryDirectory() as d:
        return case(Path(d), kx, kind, seed)


def paired(rows, before, after):
    subset = [r for r in rows if r[before]["success"] and r[after] and r[after]["success"]]
    data = dict(pairs=len(subset))
    for field in ("ticks", "scans"):
        cold = [r[before][field] for r in subset]
        warm = [r[after][field] for r in subset]
        data[field] = dict(
            cold=sum(cold),
            warm=sum(warm),
            saved=sum(x > y for x, y in zip(cold, warm)),
            median_change=median([y - x for x, y in zip(cold, warm)]) if subset else None,
        )
    return data


def summarize(rows):
    def group(sample):
        data = dict(
            n=len(sample),
            out_of_range=sum(r.get("physical_tape", {}).get("rejected", False) for r in sample),
            open_loop=sum(bool(r.get("open_loop", {}).get("physical")) for r in sample),
        )
        for mode in MODES:
            runs = [r[mode] for r in sample if r[mode]]
            stats = data[mode] = dict(
                attempted=len(runs),
                verified=sum(x["verification"]["ok"] for x in runs),
                success=sum(x["success"] for x in runs),
                physical=sum(x["physical"] for x in runs),
                stops=dict(Counter(x["stop"] for x in runs if x["stop"])),
                failed=[
                    (r["kind"], r["seed"], r[mode]["stop"] or r[mode]["error"])
                    for r in sample
                    if r[mode] and not r[mode]["success"] and mode != "held"
                ],
            )
            if mode in TRANSFER:
                stats["correct"] = sum(
                    bool(r[mode] and r[mode]["experience"].get("mapping") == r["key"]) for r in sample
                )
                stats["discarded"] = sum("discard" in x["experience"] for x in runs)
                stats["recall"] = sum("transfer" in x["route"] for x in runs)
            if mode in DURATIONS:
                stops = [
                    r[mode]["ticks"] - r["onset"]
                    for r in sample
                    if r[mode]["stop"] == "no_visible_response"
                ]
                stats.update(
                    rechecked=sum("responses" in x for x in runs),
                    detected=sum(
                        any(t["port"] == "a" and t["changed"] < 4 for t in x.get("responses", []))
                        for x in runs
                        if x["stop"] == "no_visible_response"
                    ),
                    latency=median(stops) if stops else None,
                    worst_delay=max(stops, default=None),
                )
        data["same"] = paired(sample, "restart", "transfer")
        data["changed"] = paired(sample, "alternate", "adapted")
        return data

    return dict(
        total=group(rows),
        by_kind={kind: group([r for r in rows if r["kind"] == kind]) for kind in KINDS},
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--start", type=int, default=134100)
    p.add_argument("--count", type=int, default=10)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--keep-first", action="store_true", help="Keep the first seven sessions per rig")
    a = p.parse_args()
    if a.jobs < 1 or a.count < 1 or not 0 <= a.start < a.start + a.count <= 2**31 - 1000:
        p.error("invalid range")
    a.out.mkdir(parents=True)
    kx = a.kx.resolve(strict=True)
    config = dict(
        sources=versions(),
        binary=sha(kx),
        start=a.start,
        count=a.count,
        kinds=KINDS,
        modes=MODES,
        noise_mm=2,
        dropout=0.05,
        durations=DURATIONS,
        seed_offset=1000,
    )
    save(a.out / "policy.json", config)
    cases = [
        (kx, k, s, a.out / "cases" / k if a.keep_first and s == a.start else None)
        for s in range(a.start, a.start + a.count)
        for k in KINDS
    ]
    rows = []
    with (a.out / "results.jsonl").open("x") as dest, ProcessPoolExecutor(a.jobs) as pool:
        for r in pool.map(trial, cases):
            print(json.dumps(r, separators=(",", ":"), allow_nan=False), file=dest, flush=True)
            rows.append(r)
            print(
                len(rows),
                r["kind"],
                r["seed"],
                *(("unavailable" if not r[m] else r[m]["stop"] or r[m]["success"]) for m in MODES),
                flush=True,
            )
    if config["sources"] != versions() or config["binary"] != sha(kx):
        raise ValueError("source_changed")
    stats = summarize(rows)
    save(a.out / "summary.json", stats)
    print(json.dumps(stats["total"]))


if __name__ == "__main__":
    main()
