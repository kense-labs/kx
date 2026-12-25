"""Paired depth-only servo trials on a new tool or wiring. Includes failed episodes."""

import argparse
from concurrent.futures import ProcessPoolExecutor
from copy import deepcopy
from importlib import import_module
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

from evaluate_pose import ROOT, SOURCE_FILES, sha
import robot_station
import robot_use_verify

MODES = ("active", "all", "v0", "reversed")


def versions():
    files = SOURCE_FILES + [
        "sim/robot/tests/evaluate_depth.py",
        "tools/robot_catalog.py",
        *(
            "sim/robot/examples/" + name + ".py"
            for name in (
                "depth_control",
                "bare_tools",
                "blind_tool",
                "pose_rig",
                "unseen_pose",
                "motion_rigs",
            )
        ),
    ]
    return {name: sha(ROOT / name) for name in files}


def reverse(scene):
    result = deepcopy(scene)
    for motor in result["drives"]:
        if motor["type"] != "weld":
            motor["axis"] = [-v for v in motor["axis"]]
    return result


def setup(path, kind, seed):
    scene = robot_station.station(kind, seed)
    module = import_module(robot_station.STATIONS[kind])
    moves = (module.elbow_angles if kind == "lathe" else module.angles)(seed)
    for name, model in (("model", scene), ("reverse", reverse(scene))):
        (path / (name + ".json")).write_text(json.dumps(model, indent=2) + "\n")
    tape = dict(op="step", set=moves, ticks=360)
    (path / "show.jsonl").write_text(json.dumps(tape) + "\n")


def tape_result(kx, model, tape):
    p = subprocess.run(
        [kx, "robot", "run", model, "--script", tape, "--require-held"],
        capture_output=True,
        timeout=30,
    )
    if p.returncode not in (0, 3):
        raise ValueError("invalid_tape")
    goal = json.loads(p.stdout.splitlines()[-1])["goal"]
    held = goal["success"] and goal["held"] >= goal["hold"]
    if held != (p.returncode == 0):
        raise ValueError("physical_grade_mismatch")
    return dict(
        physical=held,
        distance=goal["distance"],
        angle_error=goal["angle_error"],
        held=goal["held"],
    )


def run(path, kx, mode, seed):
    ref = path / "active/round-01/reference.json"
    flags = [path / "model.json", "--demonstration", path / "show.jsonl"]
    if mode == "reversed":
        flags = [path / "reverse.json", "--reference", ref]
    elif mode != "active":
        flags += ["--view", mode]
    folder = path / mode
    p = subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_use.py",
            *flags,
            "align by depth",
            "--kx",
            kx,
            "--seed",
            str(seed),
            "--noise-mm",
            "2",
            "--dropout",
            "0.05",
            "--out",
            folder,
        ],
        capture_output=True,
        timeout=110,
    )
    if p.returncode not in (0, 3) or p.stderr:
        raise RuntimeError((mode, seed, p.stdout[-500:], p.stderr[-400:]))
    return record(folder, kx, mode, ref)


def record(folder, kx, mode, ref):
    checked = robot_use_verify.verify(folder, kx)
    (row,) = json.loads((folder / "summary.json").read_bytes())["rounds"]
    ep = folder / "round-01"
    if not (
        row["method"] == "geometry"
        and checked["ok"]
        and checked["success"] == row["success"]
        and sha(ref) == sha(ep / "reference.json")
        and row["source"] == ("external" if mode == "reversed" else "demonstration")
    ):
        raise ValueError("bad_depth_trial")
    report = json.loads((ep / "summary.json").read_bytes())
    selections = []
    exposures = set()
    for line in (ep / "policy.stderr").read_bytes().splitlines():
        event = json.loads(line)
        if event["event"] == "select_views":
            selections.append(sorted(event["views"]))
        if event["event"] == "look":
            exposures.add(event["tick"])
    if mode == "v0" and (row["views"] != ["v0"] or row["scans"] != len(exposures)):
        raise ValueError("single_view_mismatch")
    if mode == "all" and row["scans"] != 3 * len(exposures):
        raise ValueError("all_views_mismatch")
    return dict(
        row,
        verified=True,
        physical=report["success"],
        exposures=len(exposures),
        changes=sum(a != b for a, b in zip(selections, selections[1:])),
        actions_hash=report["actions_sha256"],
        inputs=report["input_sha256"],
        observations=report["observations_sha256"],
        audit=sha(ep / "audit.jsonl"),
        events=sha(ep / "policy.stderr"),
    )


def trial(args):
    kx, kind, seed = args
    with TemporaryDirectory() as tmp:
        path = Path(tmp)
        setup(path, kind, seed)
        tape = path / "show.jsonl"
        before = tape_result(kx, path / "model.json", tape)
        after = tape_result(kx, path / "reverse.json", tape)
        if not before["physical"]:
            raise ValueError(("unreachable_demo", kind, seed))
        trials = {mode: run(path, kx, mode, seed) for mode in MODES}
        return dict(
            kind=kind,
            seed=seed,
            original=before,
            copied=after,
            model=sha(path / "model.json"),
            rewired=sha(path / "reverse.json"),
            tape=sha(tape),
            reference=sha(path / "active/round-01/reference.json"),
            runs=trials,
        )


def summarize(rows):
    def group(sample):
        result = {
            "targets": len(sample),
            "demo": sum(r["original"]["physical"] for r in sample),
            "copied": sum(r["copied"]["physical"] for r in sample),
        }
        for mode in MODES:
            values = [r["runs"][mode] for r in sample]
            result[mode] = dict(
                passed=sum(v["success"] for v in values),
                physical=sum(v["physical"] for v in values),
                verified=sum(v["verified"] for v in values),
                switched=sum(bool(v["changes"]) for v in values),
                scans=sum(v["scans"] for v in values),
                ticks=sum(v["ticks"] for v in values),
                median_m=median(v["distance"] for v in values),
                median_rad=median(v["angle_error"] for v in values),
                failures=[
                    [r["kind"], r["seed"]]
                    for r in sample
                    if not r["runs"][mode]["success"]
                ],
            )
        return result

    return dict(
        combined=group(rows),
        by_kind={
            k: group([r for r in rows if r["kind"] == k])
            for k in sorted(set(r["kind"] for r in rows))
        },
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--kind", choices=robot_station.DEPTH_STATIONS)
    p.add_argument("--start", type=int, default=126700)
    p.add_argument("--count", type=int, default=20, help="Targets per tool station")
    p.add_argument("--jobs", type=int, default=4)
    a = p.parse_args()
    if not (
        1 <= a.jobs <= 32 and 1 <= a.count <= 5000 and 0 <= a.start <= 2**31 - a.count
    ):
        p.error("invalid bounds")
    kinds = (a.kind,) if a.kind else robot_station.DEPTH_STATIONS
    kx = a.kx.resolve(strict=True)
    frozen = versions()
    a.out.mkdir(parents=True, exist_ok=False)
    (a.out / "policy.json").write_text(json.dumps(frozen, indent=2) + "\n")
    tasks = [(kx, kind, s) for s in range(a.start, a.start + a.count) for kind in kinds]
    rows = []
    with ProcessPoolExecutor(a.jobs) as pool, (a.out / "results.jsonl").open("x") as f:
        for r in pool.map(trial, tasks):
            print(json.dumps(r, separators=(",", ":")), file=f, flush=True)
            print(
                r["kind"],
                r["seed"],
                [m for m in MODES if r["runs"][m]["success"]],
                flush=True,
            )
            rows.append(r)
    if versions() != frozen:
        raise ValueError("changed_sources")
    result = summarize(rows)
    (a.out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result["combined"]))


if __name__ == "__main__":
    main()
