"""Pair unannounced impulses with frozen and closed-loop commands on the same world."""

import argparse
from concurrent.futures import ProcessPoolExecutor
import hashlib
import itertools
import json
from pathlib import Path
import random
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools"))
import robot_motion
from motion_policy import STEPS, encode
from motion_control import STEP


def episode(kx, path, kind, sensor, config):
    args = [
        sys.executable,
        ROOT / "tools/robot_motion.py",
        kind,
        "--sensor",
        sensor,
        "--kx",
        kx,
        "--out",
        path,
    ]
    for flag, value in config.items():
        args.extend(["--" + flag, str(value)])
    p = subprocess.run(args, capture_output=True, timeout=90)
    if p.returncode not in (0, 3):
        raise RuntimeError((args, p.stdout[-400:], p.stderr[-400:]))
    r = json.loads(p.stdout)
    if not r["replay_identical"]:
        raise RuntimeError("sensor replay diverged")
    return r


def steps(path):
    return [
        a for a in map(json.loads, (path / "actions.jsonl").read_bytes().splitlines()) if a["op"] == "step"
    ]


def first_difference(calm, closed):
    a, b = steps(calm), steps(closed)
    return next((i * STEP for i, (x, y) in enumerate(zip(a, b)) if x != y), None)


def outcome(r):
    g = r["goal"]
    return dict(
        held=r["success"],
        distance=g["distance"],
        ticks=g["held"],
        duration=r["tick"],
        actions_sha256=r["actions_sha256"],
        observations_sha256=r.get("observations_sha256"),
    )


def pair(kx, base, kind, sensor, config, kick):
    calm, closed, fixed = (base / x for x in ("calm", "closed", "open"))
    nominal = episode(kx, calm, kind, sensor, config)
    reactive = episode(kx, closed, kind, sensor, dict(config, kick=kick))
    fixed.mkdir()
    scene = (closed / "model.json").read_bytes()
    check = json.loads(scene)
    events = check.pop("impulses")
    assert check == json.loads((calm / "model.json").read_bytes())
    assert (closed / "reference.json").read_bytes() == (calm / "reference.json").read_bytes()
    first = first_difference(calm, closed)
    assert first is None or first > events[0]["tick"]
    tape = (calm / "actions.jsonl").read_bytes()
    assert hashlib.sha256(tape).hexdigest() == nominal["actions_sha256"]
    (fixed / "model.json").write_bytes(scene)
    (fixed / "actions.jsonl").write_bytes(tape)
    proc = subprocess.run(
        [kx, "robot", "run", fixed / "model.json", "--script", fixed / "actions.jsonl", "--require-held"],
        capture_output=True,
        timeout=30,
    )
    if proc.returncode not in (0, 3):
        raise RuntimeError(proc.stderr[-400:])
    (fixed / "audit.jsonl").write_bytes(proc.stdout)
    final = json.loads(proc.stdout.splitlines()[-1])
    assert final["tick"] == nominal["tick"]
    frozen = dict(
        success=proc.returncode == 0,
        tick=final["tick"],
        goal=final["goal"],
        actions_sha256=nominal["actions_sha256"],
    )
    dynamics = reactive.get("identification")
    return dict(
        kind=kind,
        sensor=sensor,
        **config,
        kick=kick,
        impulses=events,
        first_change_tick=first,
        model_sha256=hashlib.sha256(scene).hexdigest(),
        identification=dynamics,
        calm=outcome(nominal),
        closed=outcome(reactive),
        open=outcome(frozen),
    )


def case(args):
    kx, seed, kind, sensor = args
    rng = random.Random(seed)
    config = dict(
        seed=seed,
        **{k: rng.randrange(2**31) for k in ("rig", "wiring", "task", "view")},
        delay=rng.randrange(17),
    )
    with TemporaryDirectory() as tmp:
        return pair(kx, Path(tmp), kind, sensor, config, rng.uniform(0.24, 0.36))


def summarize(rows):
    def score(mode):
        errors = [r[mode]["distance"] for r in rows]
        return dict(
            held=sum(r[mode]["held"] for r in rows), median_m=statistics.median(errors), max_m=max(errors)
        )

    return dict(
        pairs=len(rows),
        changed=sum(r["first_change_tick"] is not None for r in rows),
        complete=sum(r["closed"]["duration"] == r["open"]["duration"] == STEP * STEPS for r in rows),
        **{mode: score(mode) for mode in ("calm", "open", "closed")},
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--start", type=int, default=81000)
    p.add_argument("--count", type=int, default=60)
    p.add_argument("--jobs", type=int, default=4)
    a = p.parse_args()
    if not (1 <= a.count <= 10000 and 0 <= a.start <= 2**31 - a.count and 1 <= a.jobs <= 64):
        p.error("invalid seed range or worker count")
    a.out.mkdir(parents=True, exist_ok=False)
    jobs = itertools.product(
        [a.kx], range(a.start, a.start + a.count), robot_motion.KINDS, robot_motion.SENSORS
    )
    rows = []
    with (a.out / "results.jsonl").open("w") as file, ProcessPoolExecutor(a.jobs) as pool:
        for result in pool.map(case, jobs):
            print(encode(result), file=file, flush=True)
            rows.append(result)
    groups = {
        f"{kind}-{sensor}": summarize([r for r in rows if r["kind"] == kind and r["sensor"] == sensor])
        for kind, sensor in itertools.product(robot_motion.KINDS, robot_motion.SENSORS)
    }
    summary = dict(
        start=a.start, count=a.count, noise_mm=2, dropout=0.05, groups=groups, total=summarize(rows)
    )
    (a.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(encode(summary["total"]))


if __name__ == "__main__":
    main()
