"""Measure sensor-only motor learning with independent KX runs on matched panels."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
import random
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "examples"
sys.path.insert(0, str(EXAMPLES))
import panel

POLICY = EXAMPLES / "panel_policy.py"
TOOLS = ROOT.parents[1] / "tools"
MACHINES = ("plotter", "polar", "scara")


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def save(p, v):
    p.write_text(json.dumps(v, indent=2, allow_nan=False) + "\n")


def instruction(seed):
    return random.Random(seed ^ 4130).sample(list(panel.PALETTE), 5)


def measure(out, order, report):
    # The controller has exited. Confirm ordered physical contacts and releases
    # independently, without using its own distance or success estimates.
    gates = report["checkpoints"]
    if report["passed"] != 2 * len(order) or report["goal"]["held"] < report["goal"]["hold"]:
        raise RuntimeError("Incomplete panel sequence")
    if any(g["forbidden_contact_at"] != -1 for g in gates):
        raise RuntimeError("Forbidden contact")
    contacts = []
    active = False
    with (out / "audit.jsonl").open() as f:
        for line in f:
            state = json.loads(line)
            tip = state["bodies"]["tip"]
            hit = tip["contacts"]
            if hit and not active:
                name = order[len(contacts)]
                if hit != [name] or state["touch"]["tip"]["force"] < 2:
                    raise RuntimeError(("Wrong contact", hit, name))
                x, _, z = state["bodies"][name]["p"]
                contacts.append(
                    dict(
                        key=name,
                        tick=state["tick"],
                        force_n=state["touch"]["tip"]["force"],
                        error_m=math.dist(tip["p"], [x, 0.355, z]),
                    )
                )
            active = bool(hit)
    if active or len(contacts) != len(order) or any(c["error_m"] > 0.067 for c in contacts):
        raise RuntimeError("Incorrect stroke count, release or position")
    return contacts


def trial(args, case, kind, seed, rig, attempts=9, load=None, fixed=False, practice=False, keep=False):
    order = instruction(seed)
    scene = panel.machine(kind, seed, order, rig)
    with tempfile.TemporaryDirectory(dir=args.out) as tmp:
        folder = Path(tmp)
        src = folder / "panel.json"
        save(src, scene)
        out = args.out / case if (keep or args.keep) else folder / "run"
        runner = TOOLS / ("robot_practice.py" if practice else "robot_agent.py")
        flags = ["--rounds", "8"] if practice else []
        policy = [sys.executable, POLICY, *order, "--attempts", str(attempts)]
        if load:
            policy.extend(["--load", load])
        if fixed:
            policy.append("--fixed")
        if not practice:
            policy.extend(["--save", out / "memory.json"])
        command = [
            sys.executable,
            runner,
            src,
            "--out",
            out,
            "--kx",
            args.kx,
            "--hide-scene-name",
            "--seed",
            str(seed),
            "--noise-mm",
            "5",
            "--dropout",
            "0.1",
            *flags,
            "--",
            *policy,
        ]
        result = subprocess.run(command, capture_output=True, timeout=180)
        if result.returncode not in (0, 3):
            raise RuntimeError((case, result.returncode, result.stdout[-500:], result.stderr[-500:]))
        info = json.loads(result.stdout)
        report = info
        folder = out
        if practice:
            if not all(r["accepted"] and r["replay_identical"] for r in info["rounds"]):
                raise RuntimeError(("Unverified practice", case, info))
            folder = out / f"round-{info['attempts']:02}"
            report = json.loads((folder / "summary.json").read_text())
        if (
            not report["replay_identical"]
            or not report["hide_scene_name"]
            or report["error"] not in (None, "goal_not_held")
        ):
            raise RuntimeError(("Invalid trial", case, report))
        if fixed and digest(load) != digest(out / "memory.json"):
            raise RuntimeError("Fixed learner modified its weights")
        row = dict(
            case=case,
            machine=kind,
            seed=seed,
            rig=rig,
            order=order,
            success=report["success"],
            tick=report["tick"],
            passed=report["passed"],
            scans=report["scans"],
            replay_identical=True,
            actions_sha256=report["actions_sha256"],
            observations_sha256=report["observations_sha256"],
            memory_sha256=digest(out / "memory.json"),
            held=report["goal"]["held"],
        )
        if report["success"]:
            row["contacts"] = measure(folder, order, report)
        else:
            row["detail"] = (folder / "policy.stderr").read_text().splitlines()[-1]
        if practice:
            row["progress"] = [r["passed"] for r in info["rounds"]]
            row["round_ticks"] = [r["tick"] for r in info["rounds"]]
            row["rounds"] = info["attempts"]
        return row


def train(args, kind):
    # Fit on distinct board layouts, then copy the same frozen model to every
    # transfer trial. Keep training outputs separate from the test population.
    records = []
    model = None
    for seed in range(8):
        case = f"train-{kind}-{seed}"
        row = trial(args, case, kind, seed, 0, load=model, keep=True)
        if not row["success"]:
            raise RuntimeError(("Training failed", row))
        records.append(row)
        model = args.out / case / "memory.json"
    return records, model


def evaluate(args, kind, seed, trained):
    prefix = f"{kind}-{seed}"
    keep = seed == args.seed
    if args.suite == "transfer":
        return [
            trial(args, prefix + "-cold", kind, seed, 0, attempts=1, keep=keep),
            trial(
                args,
                prefix + "-fixed",
                kind,
                seed,
                0,
                attempts=1,
                load=trained[kind],
                fixed=True,
                keep=keep,
            ),
        ]
    practice = args.suite == "practice"
    return [
        trial(
            args, prefix, kind, seed, seed, attempts=1 if practice else 9, practice=practice, keep=keep
        )
    ]


def stats(rows):
    hits = [h for row in rows for h in row.get("contacts", [])]
    summary = dict(
        jobs=len(rows),
        successes=sum(r["success"] for r in rows),
        replays=sum(r["replay_identical"] for r in rows),
        max_press_error_m=max((h["error_m"] for h in hits), default=None),
        contacts=len(hits),
        median_ticks=statistics.median(r["tick"] for r in rows),
        median_scans=statistics.median(r["scans"] for r in rows),
    )
    if "progress" in rows[0]:
        summary.update(
            first_pass=sum(r["progress"][0] == 2 * len(r["order"]) for r in rows),
            median_rounds=statistics.median(r["rounds"] for r in rows),
            replays=sum(r["rounds"] for r in rows),
        )
    return summary


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("suite", choices=("generalize", "transfer", "practice"))
    p.add_argument("--machine", choices=MACHINES)
    p.add_argument("--out", type=Path)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--seed", type=int, default=8100)
    p.add_argument("--episodes", type=int, default=10, help="Number of test panels per machine")
    p.add_argument("--workers", type=int, default=1)
    p.add_argument("--keep", action="store_true", help="Retain every trace instead of one per condition")
    args = p.parse_args()
    if not 0 <= args.seed < args.seed + args.episodes <= 2**31 or not 1 <= args.workers <= 8:
        p.error("Invalid seed range or workers")
    if args.suite == "transfer" and args.seed < 8:
        p.error("Seeds 0 to 7 are reserved for learning")
    if args.out:
        args.out.mkdir(parents=True)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix="panel.", dir="build"))
    programs = [
        POLICY,
        EXAMPLES / "panel.py",
        EXAMPLES / "panel_scara.py",
        TOOLS / "robot_agent.py",
        Path(args.kx),
    ]
    if args.suite == "practice":
        programs.append(TOOLS / "robot_practice.py")
    hashes = {p.name: digest(p) for p in programs}
    kinds = [args.machine] if args.machine else list(MACHINES)
    training = []
    models = {}
    if args.suite == "transfer":
        for kind in kinds:
            records, models[kind] = train(args, kind)
            training.extend(records)
        save(args.out / "training.json", training)
    cases = [(k, s) for s in range(args.seed, args.seed + args.episodes) for k in kinds]
    with ThreadPoolExecutor(args.workers) as pool:
        rows = [
            r for batch in pool.map(lambda pair: evaluate(args, *pair, models), cases) for r in batch
        ]
    if hashes != {p.name: digest(p) for p in programs}:
        raise RuntimeError("Program changed during evaluation")
    summary = dict(
        suite=args.suite,
        seed=args.seed,
        episodes=args.episodes,
        noise_mm=5,
        dropout=0.1,
        sha256=hashes,
        training_jobs=len(training),
        results={},
    )
    for kind in kinds:
        group = [r for r in rows if r["machine"] == kind]
        if args.suite == "transfer":
            summary["results"][kind] = {
                label: stats([r for r in group if r["case"].endswith(label)])
                for label in ("cold", "fixed")
            }
        else:
            summary["results"][kind] = stats(group)
    save(args.out / "results.json", rows)
    save(args.out / "summary.json", summary)
    print(json.dumps(dict(directory=str(args.out), **summary)))


if __name__ == "__main__":
    main()
