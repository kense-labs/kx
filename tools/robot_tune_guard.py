"""Calibrate both simulated jaw speed limits on recorded placement tasks."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import json
import math
from pathlib import Path
import subprocess
import sys

import robot_teach_arrange as teach
import robot_use_verify as verify
import guard_audit

ROOT = Path(__file__).resolve().parents[1]
INSTRUCTION = "先试提再按示范摆放工件"
RATES = (0.08, 0.10, 0.12, 0.15, 0.20)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def same(actual, expected, label):
    require(
        verify.decisions.canonical(actual) == verify.decisions.canonical(expected),
        label,
    )


def configure(scene, speed):
    """Change only the two velocity limits, never increase a motor rating."""
    guard_audit.validate(scene)
    require(
        type(speed) in (int, float) and math.isfinite(speed) and speed > 0,
        "invalid_rate",
    )
    result = deepcopy(scene)
    for drive in result["drives"]:
        if drive["id"] in ("jaw1", "jaw2"):
            require(speed <= drive["rate"], "exceeds_original_rate")
            drive["rate"] = speed
    return result


def model(path):
    return teach.small_json(path, 262144)


def trial(kx, root, ref, seed, task, run):
    index, world, blocked, rate_id, speed = task
    folder = root / f"rate-{rate_id:02d}" / f"case-{index:02d}"
    session = folder / "run"
    scene = configure(world, speed)
    if run:
        folder.mkdir(parents=True)
        teach.save(folder / "model.json", scene)
        result = subprocess.run(
            [
                sys.executable,
                "-B",
                ROOT / "tools/robot_use.py",
                folder / "model.json",
                INSTRUCTION,
                "--reference",
                root / "reference.json",
                "--seed",
                str(seed),
                "--kx",
                kx,
                "--out",
                session,
            ],
            capture_output=True,
            timeout=120,
        )
        require(result.returncode in (0, 3), f"failed_trial_{rate_id}_{index}")
    proof = verify.verify(session, kx)
    round_dir = session / "round-01"
    same(model(folder / "model.json"), scene, "modified_input")
    same(model(round_dir / "original-model.json"), scene, "modified_trial")
    job = teach.small_json(round_dir / "job.json", verify.decisions.MAX_JOB)
    same(job, dict(instruction=INSTRUCTION, reference=ref), "changed_lesson")
    source = teach.small_json(round_dir / "summary.json", 1 << 20)
    same(
        [source["seed"], source["noise_mm"], source["dropout"]],
        [seed, 2.0, 0.05],
        "changed_sensors",
    )
    (row,) = teach.small_json(session / "summary.json", 1 << 20)["rounds"]
    require(proof["ok"] and row["success"] == proof["success"], "unverified_trial")
    audit = row["guard"]
    attempts = audit["attempts"]
    if blocked is None:
        passed = row["success"] and audit["success"] and bool(audit["transfers"])
    else:
        passed = bool(
            not row["success"]
            and row["stop"] == "lift_refused"
            and audit["clean_stop"]
            and attempts
            and attempts[-1]["piece"] == blocked
            and attempts[-1]["outcome"] == "returned"
        )
    return dict(
        case=index,
        rate_m_s=speed,
        accepted=passed,
        success=row["success"],
        stop=row["stop"],
        peak_n=audit["peak_force_n"],
        mean_12_max_n=audit["max_mean_12_n"],
        ticks=row["ticks"],
        evidence=audit["frames_sha256"],
    )


def choose(rows, rates):
    scores = []
    for speed in rates:
        subset = [r for r in rows if r["rate_m_s"] == speed]
        require(subset, "missing_rate")
        scores.append(
            dict(
                rate_m_s=speed,
                eligible=all(r["accepted"] for r in subset),
                max_peak_n=max(r["peak_n"] for r in subset),
                max_mean_12_n=max(r["mean_12_max_n"] for r in subset),
                total_ticks=sum(r["ticks"] for r in subset),
            )
        )
    qualified = [r for r in scores if r["eligible"]]
    winner = (
        min(
            qualified,
            key=lambda r: (r["max_peak_n"], r["max_mean_12_n"], r["total_ticks"]),
        )
        if qualified
        else None
    )
    return dict(
        selected_m_s=winner["rate_m_s"] if winner else None, scores=scores, rows=rows
    )


def study(kx, root, jobs, *, fit=None, demo=None):
    if fit:
        source = [(path, None) for path in fit.complete] + [
            (Path(p), name) for p, name in fit.refuse
        ]
        require(1 <= len(source) <= 8, "expected_one_to_eight_cases")
        worlds = [model(path) for path, _ in source]
        spec = dict(
            seed=fit.seed, rates=fit.rates, blocked=[name for _, name in source]
        )
    else:
        spec = teach.small_json(root / "settings.json", 4096)
        require(
            set(spec) == {"seed", "rates", "blocked"}
            and isinstance(spec["blocked"], list)
            and 1 <= len(spec["blocked"]) <= 8,
            "invalid_settings",
        )
        worlds = [
            model(root / f"world-{i:02d}.json") for i in range(len(spec["blocked"]))
        ]
    seed, rates, blocked = spec["seed"], spec["rates"], spec["blocked"]
    require(type(seed) is int and 0 <= seed < 2**31, "invalid_seed")
    require(
        isinstance(rates, list)
        and 1 <= len(rates) <= 8
        and len(rates) == len(set(rates)),
        "invalid_rates",
    )
    require(
        None in blocked and all(b is None or b in guard_audit.PARTS for b in blocked),
        "invalid_expectations",
    )
    tasks = [
        (i, world, blocked[i], j, rate)
        for j, rate in enumerate(rates)
        for i, world in enumerate(worlds)
    ]
    for _, scene, _, _, speed in tasks:
        configure(scene, speed)
    ref = teach.verified_reference(kx, demo) if demo else None
    if fit:
        root.mkdir(parents=True, exist_ok=False)
        teach.save(root / "reference.json", ref)
        teach.save(root / "settings.json", spec)
        for i, world in enumerate(worlds):
            teach.save(root / f"world-{i:02d}.json", world)
    else:
        local = teach.robot_arrange.validate(
            teach.small_json(root / "reference.json", teach.robot_arrange.MAX_LESSON)
        )
        if ref is not None:
            same(local, ref, "unexpected_demonstration")
        ref = local
    with ThreadPoolExecutor(jobs) as workers:
        rows = list(
            workers.map(lambda t: trial(kx, root, ref, seed, t, bool(fit)), tasks)
        )
    outcome = choose(rows, rates)
    if fit:
        teach.save(root / "calibration.json", outcome)
    else:
        same(
            teach.small_json(root / "calibration.json", 1 << 20),
            outcome,
            "calibration_mismatch",
        )
    return dict(
        ok=True,
        selected_m_s=outcome["selected_m_s"],
        verified=len(rows),
        demonstration_checked=bool(demo),
        scores=outcome["scores"],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="op", required=True)
    for action in ("fit", "verify", "apply"):
        p = commands.add_parser(action)
        p.add_argument("--kx", type=Path, default=ROOT / "build/kx")
        p.add_argument("--jobs", type=int, choices=range(1, 5), default=2)
        p.add_argument("--demonstration", type=Path, required=action == "fit")
        if action == "fit":
            p.add_argument(
                "--complete", type=Path, action="append", required=True, metavar="MODEL"
            )
            p.add_argument(
                "--refuse",
                action="append",
                nargs=2,
                metavar=("MODEL", "PART"),
                default=[],
            )
            p.add_argument(
                "--rates",
                type=float,
                nargs="+",
                default=list(RATES),
                help="jaw rate caps in m/s",
            )
            p.add_argument("--seed", type=int, default=0)
        else:
            p.add_argument("directory", type=Path)
        if action == "apply":
            p.add_argument("model", type=Path)
        if action != "verify":
            p.add_argument("--out", type=Path, required=True)
    a = parser.parse_args()
    try:
        fit = a.op == "fit"
        summary = study(
            a.kx.resolve(strict=True),
            a.out if fit else a.directory,
            a.jobs,
            fit=a if fit else None,
            demo=a.demonstration,
        )
        if a.op == "apply":
            require(summary["selected_m_s"] is not None, "no_qualified_rate")
            teach.save(a.out, configure(model(a.model), summary["selected_m_s"]))
            summary["model"] = str(a.out)
        print(json.dumps(summary, allow_nan=False))
        return 0 if summary["selected_m_s"] is not None else 3
    except (
        KeyError,
        ValueError,
        RuntimeError,
        TypeError,
        OSError,
        ArithmeticError,
        IndexError,
        AttributeError,
        RecursionError,
        subprocess.SubprocessError,
        teach.robot_agent.Failure,
        teach.trace.Invalid,
        teach.trace.Mismatch,
    ) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
        return 2


if __name__ == "__main__":
    sys.exit(main())
