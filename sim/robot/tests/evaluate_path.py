"""Evaluate three-stop depth imitation, memory and return-leg servo faults in paired trials."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import hashlib
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

from evaluate_pose import ROOT, SOURCE_FILES
import robot_station
import robot_use_verify


MODES = ("active", "fresh", "slipped")


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def versions():
    files = SOURCE_FILES + [
        "engine/domain/machine.k",
        "engine/application/robotics.k",
        "sim/robot/interfaces/model.k",
        "sim/robot/interfaces/protocol.k",
        "sim/robot/tests/evaluate_path.py",
        *(
            "tools/robot_" + name + ".py"
            for name in ("catalog", "path", "teach_pose", "teach_path", "motion")
        ),
        *(
            "sim/robot/examples/" + name + ".py"
            for name in (
                "bare_tools",
                "blind_tool",
                "pose_rig",
                "unseen_pose",
                "motion_rigs",
                "path_control",
                "depth_control",
                "path_rigs",
                "path_holdout",
            )
        ),
    ]
    return {name: sha(ROOT / name) for name in sorted(set(files))}


def enact(kx, model, commands):
    p = subprocess.run(
        [kx, "robot", "run", model, "--require-held"], input=commands, capture_output=True, timeout=90
    )
    if p.returncode not in (0, 3):
        raise RuntimeError(p.stderr[-500:])
    state = json.loads(p.stdout.splitlines()[-1])
    goal = state["goal"]
    held = goal["success"] and goal["held"] >= goal["hold"]
    if held != (p.returncode == 0):
        raise ValueError("invalid_physical_grade")
    return dict(
        physical=held,
        passed=state["passed"],
        distance=goal["distance"],
        angle_error=goal["angle_error"],
        held=goal["held"],
        tick=state["tick"],
    )


def fault(model, seed, active, target):
    scene = json.loads(model.read_bytes())
    drive = sorted((d for d in scene["drives"] if d["type"] != "weld"), key=lambda d: d["id"])[seed % 6]
    onset = active["arrivals"][1]["tick"] if len(active["arrivals"]) >= 2 else 8000
    drive["zero_shift"] = dict(tick=onset, offset=drive["high"] * (0.2 if (seed // 6) % 2 else -0.2))
    target.write_text(json.dumps(scene, separators=(",", ":")) + "\n")
    return dict(motor=drive["id"], **drive["zero_shift"])


def prefix(folder, onset):
    """Bind every action and every policy observation through the pre-fault tick."""
    digest = hashlib.sha256()
    tick = count = 0
    with (folder / "actions.jsonl").open("rb") as actions, (folder / "input.jsonl").open("rb") as inputs:
        digest.update(next(inputs))
        for data in actions:
            cmd = json.loads(data)
            tick += cmd.get("ticks", 0)
            if tick > onset:
                break
            digest.update(data)
            digest.update(next(inputs))
            count += 1
    return dict(count=count, sha256=digest.hexdigest())


def record(kx, folder, *, parent=None):
    verified = robot_use_verify.verify(folder, kx, parent=parent)
    summary = json.loads((folder / "summary.json").read_bytes())
    (row,) = summary["rounds"]
    ep = folder / "round-01"
    physical = json.loads((ep / "summary.json").read_bytes())["success"]
    events = Counter(json.loads(s)["event"] for s in (ep / "policy.stderr").read_bytes().splitlines())
    return dict(
        **row,
        physical=physical,
        verification=verified,
        events=events,
        sha256={
            f: sha(ep / f)
            for f in (
                "model.json",
                "input.jsonl",
                "actions.jsonl",
                "observations.jsonl",
                "policy.stderr",
                "audit.jsonl",
            )
        },
    )


def run(kx, path, seed, mode):
    model = path / ("slipped.json" if mode == "slipped" else "task/model.json")
    flags = ["--no-reuse"] if mode == "fresh" else []
    p = subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_use.py",
            model,
            "follow the depth path",
            "--kx",
            kx,
            "--seed",
            str(seed),
            "--noise-mm",
            "2",
            "--dropout",
            "0.05",
            "--reference",
            path / "task/reference.json",
            "--out",
            path / mode,
            *flags,
        ],
        capture_output=True,
        timeout=350,
    )
    if p.returncode not in (0, 3) or p.stderr:
        raise RuntimeError((mode, seed, p.stdout[-400:], p.stderr[-400:]))
    row = record(kx, path / mode)
    if row["success"] != (p.returncode == 0):
        raise ValueError("unexpected_exit_code")
    return row


def trial(args):
    kx, kind, seed = args
    with TemporaryDirectory() as tmp:
        path = Path(tmp)
        task = path / "task"
        source = robot_station.teach_path(kx, kind, seed, 3, task)
        show = (task / "show.jsonl").read_bytes()
        model = task / "model.json"
        row = dict(
            kind=kind,
            seed=seed,
            source=source,
            demonstration=enact(kx, model, show),
            shortcut=enact(kx, model, show.splitlines()[-1] + b"\n"),
        )
        row["active"] = run(kx, path, seed, "active")
        row["fault"] = fault(model, seed, row["active"], path / "slipped.json")
        active = path / "active/round-01"
        tape = b"".join(
            s
            for s in (active / "actions.jsonl").read_bytes().splitlines(True)
            if json.loads(s)["op"] == "step"
        )
        row["open_loop"] = enact(kx, path / "slipped.json", tape)
        for mode in ("fresh", "slipped"):
            row[mode] = run(kx, path, seed, mode)
        onset = row["fault"]["tick"]
        row["prefix"] = prefix(active, onset)
        if row["prefix"] != prefix(path / "slipped/round-01", onset):
            raise ValueError("unpaired_fault")
        return row


def summarize(rows):
    def group(sample):
        data = dict(n=len(sample))
        for mode in ("demonstration", "shortcut", "open_loop", *MODES):
            results = [r[mode] for r in sample]
            stats = dict(physical=sum(r["physical"] for r in results))
            if mode in MODES:
                stats.update(
                    success=sum(r["success"] for r in results),
                    verified=sum(r["verification"]["ok"] for r in results),
                    failures=[
                        dict(
                            seed=r["seed"], kind=r["kind"], error=r[mode]["error"], stop=r[mode]["stop"]
                        )
                        for r in sample
                        if not r[mode]["success"]
                    ],
                )
            data[mode] = stats
        paired = [r for r in sample if r["active"]["success"] and r["fresh"]["success"]]
        data["paired"] = dict(n=len(paired))
        for mode in ("active", "fresh"):
            stats = {}
            for key in ("ticks", "scans"):
                values = [r[mode][key] for r in paired]
                stats[key] = dict(total=sum(values), median=median(values) if values else None)
            data["paired"][mode] = stats
        data["recovered"] = sum(
            not r["open_loop"]["physical"] and r["slipped"]["success"] for r in sample
        )
        return data

    return dict(
        total=group(rows),
        by_kind={
            k: group([r for r in rows if r["kind"] == k]) for k in sorted({r["kind"] for r in rows})
        },
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--start", type=int, default=130800)
    p.add_argument("--count", type=int, default=12)
    a = p.parse_args()
    if a.jobs < 1 or a.count < 1 or a.start < 0:
        p.error("need positive jobs and count and nonnegative seed")
    a.out.mkdir(parents=True, exist_ok=False)
    kx = a.kx.resolve(strict=True)
    config = dict(
        sources=versions(),
        binary=sha(kx),
        start=a.start,
        count=a.count,
        rigs=robot_station.PATH_KINDS,
        modes=MODES,
        noise_mm=2,
        dropout=0.05,
        stops=3,
    )
    (a.out / "policy.json").write_text(json.dumps(config, indent=2) + "\n")
    rows = []
    cases = [
        (kx, kind, seed)
        for seed in range(a.start, a.start + a.count)
        for kind in robot_station.PATH_KINDS
    ]
    with (a.out / "results.jsonl").open("x") as dest, ProcessPoolExecutor(a.jobs) as pool:
        for row in pool.map(trial, cases):
            print(json.dumps(row, separators=(",", ":")), file=dest, flush=True)
            rows.append(row)
            print(len(rows), row["kind"], row["seed"], *(row[m]["success"] for m in MODES), flush=True)
    if config["sources"] != versions() or config["binary"] != sha(kx):
        raise ValueError("source_changed")
    stats = summarize(rows)
    (a.out / "summary.json").write_text(json.dumps(stats, indent=2) + "\n")
    print(json.dumps(stats["total"]))


if __name__ == "__main__":
    main()
