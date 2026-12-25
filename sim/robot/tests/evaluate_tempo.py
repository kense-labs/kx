"""Test every tempo of Glass, sharing trials with identical feedback prefixes."""

import argparse
from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stdout
from fractions import Fraction
from hashlib import sha256
import io
import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import robot_rhythm as runner
import robot_rhythm_decisions as decisions


def reference(step):
    # Compute the teacher's targets independently from the fixed original.
    score = runner.recital.song()
    for e in score["events"]:
        for name in ("start", "stop"):
            t = e[name]
            e[name] = t + math.floor(Fraction((t - 72) * 10 * step, 2336) + Fraction(1, 2))
    score["end"] += step * 10
    return score


def test_machine(task):
    kx, kind, rig, wiring, folder = task
    base = Path(folder) / kind
    base.mkdir()
    # This is a tree of executions with shared prefixes. The teacher supplies
    # only one direction at a time. Never give a target score to the policy.
    pending = [(list(range(-29, 30)), None, None, [])]
    rows = []
    while pending:
        remaining, prev, direction, path = pending.pop(0)
        current = base / f"play-{len(rows):02d}"
        command = [kind, "--kx", kx, "--rig", str(rig), "--wiring", str(wiring), "--out", str(current)]
        if prev is not None:
            command.extend(["--respond", str(prev), "--feedback", direction])
        with redirect_stdout(io.StringIO()) as capture:
            code = runner.main(command)
        run = json.loads(capture.getvalue())
        if code or not run["success"]:
            raise RuntimeError((kind, path, run))
        decisions.verify(current)
        attempt = run["rounds"][-1]
        last = current / f"round-{run['attempts']:02d}"
        actual = runner.events_only(last / "observations.jsonl")
        heard = max(e["stop"] for e in actual["events"])
        faster = [n for n in remaining if heard < 2408 + 10 * n - 2]
        slower = [n for n in remaining if heard > 2408 + 10 * n + 2]
        match = [n for n in remaining if abs(heard - 2408 - 10 * n) <= 2]
        assert len(match) == 1
        step = match[0]
        assert json.loads((current / "program.json").read_bytes()) == reference(step)
        if faster:
            pending.append((faster, current, "整体太快", path + ["too fast"]))
        if slower:
            pending.append((slower, current, "整体太慢", path + ["too slow"]))
        # Grade against the adjacent tempo with the SAME end tick, isolating
        # event timing from early termination, rest length and physical pose.
        spec = json.loads((last / "model.json").read_bytes())
        alt = step + 1 if step < 29 else step - 1
        spec["score"]["events"] = reference(alt)["events"]
        changed = base / "other.json"
        changed.write_text(json.dumps(spec))
        trial = subprocess.run(
            [kx, "robot", "run", changed, "--script", last / "actions.jsonl", "--require-held"],
            capture_output=True,
            timeout=30,
        )
        final = json.loads(trial.stdout.splitlines()[-1])
        assert trial.returncode == 3 and not final["score"]["success"] and final["score"]["matched"] < 77
        assert attempt["score"]["matched"] == 77 and attempt["verified_timing"]
        rows.append(
            dict(
                kind=kind,
                rig=rig,
                wiring=wiring,
                step=step,
                history=path,
                last_release=heard,
                attempts=run["attempts"],
                matched=77,
                alternate=alt,
                alternate_matched=final["score"]["matched"],
                attempts_matched=[t["score"]["matched"] for t in run["rounds"]],
                audit_sha256=attempt["audit_sha256"],
                observations_sha256=attempt["observations_sha256"],
                actions_sha256=attempt["actions_sha256"],
                program_sha256=run["program_sha256"],
                alternate_sha256=sha256(trial.stdout).hexdigest(),
            )
        )
    assert sorted(row["step"] for row in rows) == list(range(-29, 30))
    return rows


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", required=True, type=Path)
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=False)
    with TemporaryDirectory() as temp, ProcessPoolExecutor(2) as pool:
        tasks = [(a.kx, "keys", 31, 7, temp), (a.kx, "press", 321, 88, temp)]
        rows = [r for group in pool.map(test_machine, tasks) for r in group]
    report = dict(
        tempos=59,
        mechanisms=2,
        performances=len(rows),
        attempts=sum(r["attempts"] for r in rows),
        alternate_rejected=len(rows),
        max_feedback=max(len(r["history"]) for r in rows),
        max_release_error=max(abs(2408 + r["step"] * 10 - r["last_release"]) for r in rows),
    )
    (a.out / "results.jsonl").write_text("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
    (a.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
