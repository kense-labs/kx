"""Matched learning, timing transfer, imitation and fixed-action controls."""

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import robot_rhythm as runner
import robot_rhythm_decisions as decisions


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def run(kx, root, kind, rig, wiring, phase, *options):
    d = root / kind / phase
    command = [
        kind,
        "--rig",
        str(rig),
        "--wiring",
        str(wiring),
        "--out",
        str(d),
        "--kx",
        kx,
        "--rounds",
        "6",
        *map(str, options),
    ]
    with redirect_stdout(io.StringIO()) as buf:
        code = runner.main(command)
    s = json.loads(buf.getvalue())
    if code not in (0, 3) or s["error"] not in (None, "goal_not_held"):
        raise RuntimeError((command, s))
    offline = decisions.verify(d)
    assert offline["ok"] and offline["program_sha256"] == s["program_sha256"] == s["target_sha256"]
    history = []
    for attempt, check in zip(s["rounds"], offline["rounds"]):
        assert attempt["accepted"] and attempt["verified_timing"] and attempt["replay_identical"]
        assert attempt["score"] == check["judged_against_program"]
        assert attempt["memory_sha256"] == check["memory_sha256"]
        history.append(
            {
                k: attempt[k]
                for k in (
                    "success",
                    "mode",
                    "tick",
                    "actions",
                    "score",
                    "input_sha256",
                    "memory_sha256",
                    "actions_sha256",
                    "observations_sha256",
                    "audit_sha256",
                )
            }
        )
    assert len(history) == s["attempts"] == len(offline["rounds"])
    last = d / f"round-{len(history):02d}"
    assert s["success"] == history[-1]["success"] == (code == 0)
    errors = json.loads((last / "timing.json").read_bytes())["errors"]
    return dict(
        phase=phase,
        kind=kind,
        rig=rig,
        wiring=wiring,
        history=history,
        success=s["success"],
        attempts=len(history),
        program_sha256=s["program_sha256"],
        memory_sha256=s["memory_sha256"],
        model_sha256=s["model_sha256"],
        median_error_ticks=median(abs(x) for pair in errors for x in pair if x is not None),
        max_error_ticks=max(abs(x) for pair in errors for x in pair if x is not None),
    ), last


def fixed(kx, trial, source):
    row, final = trial
    tape = source / "actions.jsonl"
    model = final / "model.json"
    proc = subprocess.run(
        [kx, "robot", "run", model, "--script", tape, "--require-held"], capture_output=True, timeout=30
    )
    assert proc.returncode in (0, 3)
    last = json.loads(proc.stdout.splitlines()[-1])
    assert last["ok"] and digest(model) == row["model_sha256"]
    return dict(
        kind=row["kind"],
        phase="fixed",
        rig=row["rig"],
        wiring=row["wiring"],
        model_sha256=digest(model),
        actions_sha256=digest(tape),
        audit_sha256=sha256(proc.stdout).hexdigest(),
        score=last["score"],
        success=proc.returncode == 0,
    )


def paired(job):
    kx, seed = job
    rows = []
    with TemporaryDirectory() as temp:
        root = Path(temp)
        pairs = {"keys": (seed, seed + 10000), "press": (seed + 20000, seed + 30000)}
        learned = {}
        for kind, (rig, wiring) in pairs.items():
            learned[kind] = run(kx, root, kind, rig, wiring, "learn")
            rows.append(learned[kind][0])
        for kind, (rig, wiring) in pairs.items():
            other = learned["press" if kind == "keys" else "keys"]
            cycle = ["--pattern", seed]
            fresh = run(kx, root, kind, rig, wiring, "fresh", *cycle)
            warm = run(
                kx, root, kind, rig, wiring, "reuse", *cycle, "--load", root / kind / "learn/memory.json"
            )
            wrong = run(
                kx, root, kind, rig, wiring, "wrong", *cycle, "--load", other[1].parent / "memory.json"
            )
            for r in (fresh, warm, wrong):
                assert r[0]["model_sha256"] == fresh[0]["model_sha256"]
                assert (
                    r[0]["program_sha256"]
                    == fresh[0]["program_sha256"]
                    != learned[kind][0]["program_sha256"]
                )
            assert warm[0]["history"][0]["input_sha256"] == learned[kind][0]["memory_sha256"]
            assert wrong[0]["history"][0]["input_sha256"] == other[0]["memory_sha256"]
            imitate = run(
                kx, root, kind, rig, wiring, "imitate", "--imitate", other[1] / "observations.jsonl"
            )
            control = fixed(kx, imitate, other[1])
            assert control["actions_sha256"] == other[0]["history"][-1]["actions_sha256"]
            rows.extend([fresh[0], warm[0], wrong[0], imitate[0], control])
    return [dict(seed=seed, **r) for r in rows]


def summary(rows):
    if "history" not in rows[0]:
        return dict(
            n=len(rows),
            success=sum(r["success"] for r in rows),
            notes=sum(r["score"]["matched"] for r in rows),
        )
    return dict(
        n=len(rows),
        success=sum(r["success"] for r in rows),
        first_pass=sum(r["history"][0]["success"] for r in rows),
        attempts=sum(r["attempts"] for r in rows),
        distribution=dict(sorted(Counter(r["attempts"] for r in rows).items())),
        median_attempts=median(r["attempts"] for r in rows),
        first_matched=sum(r["history"][0]["score"]["matched"] for r in rows),
        final_matched=sum(r["history"][-1]["score"]["matched"] for r in rows),
        events=sum(r["history"][-1]["score"]["total"] for r in rows),
        max_error_ticks=max(r["max_error_ticks"] for r in rows),
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--kx", default="./build/kx")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--first", type=int, default=52000)
    p.add_argument("--layouts", type=int, default=60)
    p.add_argument("--jobs", type=int, default=2)
    a = p.parse_args()
    if not (1 <= a.jobs <= 32 and 1 <= a.layouts <= 10000 and 0 <= a.first <= 2**31 - 30000 - a.layouts):
        p.error("Invalid seed or worker count")
    a.out.mkdir(parents=True, exist_ok=False)
    rows = []
    with ProcessPoolExecutor(a.jobs) as pool, (a.out / "results.jsonl").open("x") as stream:
        for group in pool.map(paired, [(a.kx, seed) for seed in range(a.first, a.first + a.layouts)]):
            for r in group:
                print(json.dumps(r, separators=(",", ":")), file=stream)
                rows.append(r)
            stream.flush()
    report = dict(first=a.first, layouts=a.layouts, phases={})
    for phase in ("learn", "fresh", "reuse", "wrong", "imitate", "fixed"):
        subset = [r for r in rows if r["phase"] == phase]
        report["phases"][phase] = dict(total=summary(subset))
        for kind in ("keys", "press"):
            report["phases"][phase][kind] = summary([r for r in subset if r["kind"] == kind])
    report["runs"] = sum(r.get("attempts", 1) for r in rows)
    (a.out / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
