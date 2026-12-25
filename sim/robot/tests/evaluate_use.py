"""Compare autonomous control selection with fixed laws under a uniform visual interface."""

import argparse
from concurrent.futures import ProcessPoolExecutor
from collections import Counter
from hashlib import sha256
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
import motion_vision
from motion_policy import encode

RIGS = ("xy", "fivebar", "plate", "crane", "air", "novel", "roller")
SCRIPTS = ("use_policy", "response_control", "motion_control", "motion_vision", "motion_policy")
LAWS = ("auto", "position", "velocity", "acceleration")


def machine(kind, seed):
    rng = random.Random(seed)
    rig, wiring, task, view = (rng.randrange(2**31) for _ in range(4))
    delay = rng.randrange(13)
    if kind in robot_motion.KINDS:
        scene = robot_motion.machine(kind, rig, wiring, task, view, delay, 0, seed)
    else:
        if kind == "roller":
            import speed_rig

            scene = speed_rig.machine(rig, wiring, task)
        elif kind == "novel":
            import novel_rig

            scene = novel_rig.machine(rig, wiring, task)
        else:
            import servo_rigs

            scene = servo_rigs.machine(kind, rig, wiring, task)
        motion_vision.mount(scene, view)
        for drive in scene["drives"]:
            if drive["id"] in ("m0", "m1"):
                drive["delay_ticks"] = delay
    scene["name"] = "unknown"
    return scene, dict(rig=rig, wiring=wiring, task=task, view=view, delay=delay)


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def trial(kx, model, folder, seed, law):
    args = [
        sys.executable,
        ROOT / "tools/robot_use.py",
        model,
        "match the reference",
        "--kx",
        kx,
        "--seed",
        str(seed),
        "--out",
        folder,
    ]
    if law != "auto":
        args.extend(("--override", law))
    result = subprocess.run(args, capture_output=True, timeout=75)
    if result.returncode not in (0, 3):
        raise RuntimeError((result.stderr[-300:], result.stdout[-300:]))
    r = json.loads(result.stdout)["rounds"][0]
    if not r["replay_identical"] or r.get("method") != "visual":
        raise RuntimeError(r)
    episode = folder / "round-01"

    def lines(name):
        with (episode / name).open("rb") as f:
            return f.readlines()

    commands = [json.loads(a) for a in lines("policy.log")]
    order = [a for a in commands if a["op"] == "step"]
    assert all(a["set"].keys() == {"a", "b"} and a["ticks"] == 12 for a in order)
    assert json.loads(lines("input.jsonl")[0]) == dict(v=1, tick=0, hz=120, controls=["a", "b"])
    history = sha256()
    with (episode / "input.jsonl").open("rb") as f:
        for raw in f:
            state = json.loads(raw)
            assert state.keys() <= {"v", "tick", "hz", "controls", "scan"}
            if state["tick"] <= 372:
                history.update(raw)
    return dict(
        held=r["success"],
        ticks=r["held"],
        distance=r["distance"],
        duration=r["ticks"],
        stop=r["stop"],
        choice=r.get("choice"),
        applied=r.get("applied"),
        loss=r.get("loss"),
        reference=digest(episode / "reference.json"),
        probe_observations=history.hexdigest(),
        probe_commands=sha256(encode(order[:31]).encode()).hexdigest(),
        actions=digest(episode / "actions.jsonl"),
        input=digest(episode / "input.jsonl"),
    )


def case(args):
    kx, seed, kind, laws = args
    scene, config = machine(kind, seed)
    with TemporaryDirectory() as t:
        folder = Path(t)
        path = folder / "machine.json"
        path.write_text(encode(scene))
        records = {}
        for law in laws:
            records[law] = trial(kx, path, folder / law, seed, law)
        for key in ("reference", "probe_commands", "probe_observations", "choice"):
            assert len({r[key] for r in records.values()}) == 1
        return dict(kind=kind, seed=seed, config=config, model=digest(path), runs=records)


def summarize(rows):
    def stats(episodes):
        return dict(
            passed=sum(r["held"] for r in episodes),
            total=len(episodes),
            complete=sum(r["duration"] == 1560 for r in episodes),
            median_m=statistics.median(r["distance"] for r in episodes),
            choices=dict(Counter(r["choice"] or "none" for r in episodes)),
        )

    return {law: stats([r["runs"][law] for r in rows]) for law in rows[0]["runs"]}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--start", type=int, default=113000)
    p.add_argument("--count", type=int, default=60)
    p.add_argument("--rigs", nargs="+", choices=RIGS, default=RIGS)
    p.add_argument("--laws", nargs="+", choices=LAWS, default=LAWS)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--out", type=Path, required=True)
    a = p.parse_args()
    if not (
        1 <= a.jobs <= 64
        and 1 <= a.count <= 10000
        and 0 <= a.start <= 2**31 - a.count
        and len(set(a.rigs)) == len(a.rigs)
        and len(set(a.laws)) == len(a.laws)
    ):
        p.error("invalid or repeated parameter")
    a.out.mkdir(exist_ok=False, parents=True)
    frozen = {s: digest(robot_motion.EXAMPLES / (s + ".py")) for s in SCRIPTS}
    (a.out / "policy.json").write_text(encode(frozen) + "\n")
    jobs = itertools.product((a.kx,), range(a.start, a.start + a.count), a.rigs, (a.laws,))
    rows = []
    with (a.out / "results.jsonl").open("x") as stream, ProcessPoolExecutor(a.jobs) as pool:
        for result in pool.map(case, jobs):
            print(encode(result), file=stream, flush=True)
            rows.append(result)
    assert frozen == {s: digest(robot_motion.EXAMPLES / (s + ".py")) for s in SCRIPTS}
    groups = {k: summarize([r for r in rows if r["kind"] == k]) for k in a.rigs}
    report = dict(
        start=a.start, count=a.count, noise_mm=2, dropout=0.05, groups=groups, total=summarize(rows)
    )
    (a.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(encode(report["total"]))


if __name__ == "__main__":
    main()
