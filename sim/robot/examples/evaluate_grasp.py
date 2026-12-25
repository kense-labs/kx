"""Compare a sensor policy to its fixed demonstration in identical fresh worlds."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import dual_arm
import grasp
import printer_cell
import righting

TASKS = {"dual_arm": dual_arm, "gripper": grasp, "righting": righting, "printer_cell": printer_cell}
ROOT = Path(__file__).resolve().parents[1]


def evaluate(args, out):
    baseline = ROOT / "tasks" / (args.task + ".jsonl")
    trials = []
    for seed in range(args.seed, args.seed + args.episodes):
        case = out / f"{seed:03}"
        case.mkdir()
        row = dict(seed=seed, success=False)
        try:
            result = TASKS[args.task].experiment(
                args.kx, case, seed, args.noise_mm, args.dropout, False)
            result.pop("directory")
            row.update(result)
        except (RuntimeError, subprocess.CalledProcessError) as exc:
            # Retain the failed episode, including rejected grasps and missing data.
            row["reason"] = str(exc)
        control = subprocess.run([args.kx, "robot", "run", case / "model.json",
                                  "--script", baseline, "--require-held"],
                                 stdout=subprocess.PIPE, timeout=20)
        (case / "fixed.jsonl").write_bytes(control.stdout)
        if control.returncode not in (0, 3):
            control.check_returncode()
        row["fixed"] = control.returncode == 0
        trials.append(row)
    solved = [r for r in trials if r["success"]]
    report = dict(task=args.task, directory=str(out), trials=len(trials), solved=len(solved),
                  fixed_solved=sum(t["fixed"] for t in trials),
                  replays=sum(t["replay_identical"] for t in solved),
                  max_error_m=max((t["error_m"] for t in solved), default=None),
                  max_angle_rad=max((t["angle_error_rad"] for t in solved), default=None))
    if args.task == "dual_arm":
        active = [r for r in solved if r["views"]]
        report.update(inspections=len(active),
                      uncorrected_solved=sum(r["uncorrected"]["success"] for r in active),
                      turn_only_solved=sum(r["turn_only"]["success"] for r in active),
                      max_scan_error_rad=max((r["scan_error_rad"] for r in active), default=None),
                      max_corrected_rad=max((r["after_rad"] for r in active), default=None))
    (out / "results.json").write_text(json.dumps(trials, indent=2) + "\n")
    (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("task", choices=TASKS)
    parser.add_argument("--kx", default="./build/kx")
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--episodes", type=int, default=10)
    parser.add_argument("--noise-mm", type=float, default=2)
    parser.add_argument("--dropout", type=float, default=.05)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.episodes < 1 or args.seed < 0 or args.seed + args.episodes > 2**31:
        parser.error("Use at least one episode with all seeds between 0 and 2147483647")
    if not (0 <= args.noise_mm <= 1000 and 0 <= args.dropout <= 1):
        parser.error("Use noise in [0, 1000] mm and dropout in [0, 1]")
    if args.out:
        args.out.mkdir(parents=True)
    else:
        Path("build").mkdir(exist_ok=True)
        args.out = Path(tempfile.mkdtemp(prefix=f"{args.task}.", dir="build"))
    report = evaluate(args, args.out)
    print(json.dumps(report))
    if report["solved"] != report["trials"]:
        raise SystemExit(3)


if __name__ == "__main__":
    main()
