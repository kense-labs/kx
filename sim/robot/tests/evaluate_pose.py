"""Paired view-selection trials. Every condition uses the same model, reference and noise seed."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_station
import robot_use_verify
from motion_policy import encode

MODES = ("active", "v0", "v1", "v2", "all")
SOURCE_FILES = [
    *(
        "tools/robot_" + x + ".py"
        for x in ("agent", "decisions", "port", "pose", "station", "use", "use_verify", "use_decisions")
    ),
    *(
        "sim/robot/examples/" + x + ".py"
        for x in ("pose_control", "pose_vision", "motion_vision", "motion_policy", "use_policy")
    ),
    "sim/robot/tests/evaluate_pose.py",
]


def sha(p):
    return sha256(p.read_bytes()).hexdigest()


def versions(kind):
    return {
        name: sha(ROOT / name)
        for name in SOURCE_FILES
        + ["sim/robot/examples/" + robot_station.STATIONS[kind] + ".py"]
        + (["sim/robot/examples/pose_rig.py"] if kind == "shutters" else [])
    }


def run(kx, model, directory, seed, mode):
    cmd = [
        sys.executable,
        "-B",
        ROOT / "tools/robot_use.py",
        model,
        "match the pose",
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
    if mode != "active":
        cmd += ["--view", mode]
    p = subprocess.run(cmd, capture_output=True, timeout=95)
    if p.returncode not in (0, 3) or p.stderr:
        raise RuntimeError((model, mode, p.returncode, p.stdout[-300:], p.stderr[-300:]))
    checked = robot_use_verify.verify(directory, kx)
    (row,) = json.loads(p.stdout)["rounds"]
    ep = directory / "round-01"
    if not (
        checked["ok"]
        and checked["success"] == row["success"] == (p.returncode == 0)
        and row["method"] == "spatial"
    ):
        raise ValueError("incomplete_trial")
    summary = json.loads((ep / "summary.json").read_bytes())
    events = list(map(json.loads, (ep / "policy.stderr").read_bytes().splitlines()))
    looks = [e for e in events if e["event"] == "look"]
    shifts = sum(a["view"] != b["view"] for a, b in zip(looks, looks[1:]))
    data = {
        k: row[k]
        for k in (
            "success",
            "ticks",
            "scans",
            "distance",
            "angle_error",
            "held",
            "views",
            "stop",
            "corrections",
        )
    }
    data.update(
        verified=True,
        physical=summary["success"],
        switches=shifts,
        exposures=len({e["tick"] for e in looks}),
        recoveries=sum(e["event"] == "recover" for e in events),
        actions=summary["actions_sha256"],
        observations=summary["observations_sha256"],
        inputs=summary["input_sha256"],
        audit=sha(ep / "audit.jsonl"),
        events=sha(ep / "policy.stderr"),
    )
    if mode in ("v0", "v1", "v2") and not set(row["views"]) <= {mode}:
        raise ValueError("unrequested_view")
    if mode == "all" and data["scans"] != 3 * data["exposures"]:
        raise ValueError("missing_view")
    return data, sha(ep / "reference.json")


def case(args):
    kx, kind, seed = args
    with TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        model = tmp / "input.json"
        model.write_text(encode(robot_station.station(kind, seed)) + "\n")
        trials = {}
        references = set()
        for mode in MODES:
            trials[mode], ref = run(kx, model, tmp / mode, seed, mode)
            references.add(ref)
        if len(references) != 1:
            raise ValueError("changed_reference")
        return dict(seed=seed, kind=kind, reference=references.pop(), model=sha(model), runs=trials)


def summarize(rows):
    def stats(records):
        def midpoint(key):
            return statistics.median([s[key] for s in records])

        return dict(
            total=len(records),
            passed=sum(r["success"] for r in records),
            physical=sum(r["physical"] for r in records),
            verified=sum(r["verified"] for r in records),
            median_ticks=midpoint("ticks"),
            median_distance_m=midpoint("distance"),
            median_angle_rad=midpoint("angle_error"),
            median_scans=midpoint("scans"),
            total_scans=sum(r["scans"] for r in records),
            switched=sum(bool(r["switches"]) for r in records),
            stops=dict(Counter(r["stop"] for r in records if r["stop"])),
        )

    trials = [r["runs"] for r in rows]
    oracle = [any(t[m]["success"] for m in ("v0", "v1", "v2")) for t in trials]
    return dict(
        start=rows[0]["seed"],
        kind=rows[0]["kind"],
        count=len(rows),
        noise_mm=2,
        dropout=0.05,
        groups={k: stats([t[k] for t in trials]) for k in MODES},
        any_single=sum(oracle),
        active_only=[r["seed"] for r, b in zip(rows, oracle) if r["runs"]["active"]["success"] and not b],
        active_failures=[r["seed"] for r in rows if not r["runs"]["active"]["success"]],
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("kind", choices=[k for k in robot_station.STATIONS if k not in robot_station.DEPTH_STATIONS])
    p.add_argument("--start", type=int, default=122200)
    p.add_argument("--count", type=int, default=30)
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
    p.add_argument("--jobs", type=int, default=5)
    a = p.parse_args()
    if not (0 <= a.start <= 2**31 - a.count and 1 <= a.count <= 5000 and 1 <= a.jobs <= 32):
        p.error("invalid bounds")
    frozen = versions(a.kind)
    kx = a.kx.resolve(strict=True)
    a.out.mkdir(exist_ok=False, parents=True)
    (a.out / "policy.json").write_text(encode(frozen) + "\n")
    rows = []
    with ProcessPoolExecutor(a.jobs) as pool, (a.out / "results.jsonl").open("x") as stream:
        for row in pool.map(case, ((kx, a.kind, n) for n in range(a.start, a.start + a.count))):
            print(encode(row), file=stream, flush=True)
            rows.append(row)
    if frozen != versions(a.kind):
        raise ValueError("changed_sources")
    result = summarize(rows)
    (a.out / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    print(encode(result))


if __name__ == "__main__":
    main()
