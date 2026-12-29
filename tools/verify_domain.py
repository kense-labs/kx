#!/usr/bin/env python3
"""Verify every K domain module serially and account for each proof obligation."""

import argparse
import re
import subprocess
import sys
from pathlib import Path


STATS = re.compile(r"stats: functions=(\d+) obligations=(\d+) solver=builtin")
SUMMARY = re.compile(
    r"summary: compiler_proved=(\d+) smt_verified=(\d+) cached=(\d+) "
    r"counterexamples=0 vacuous=0 weak_spec=0 unknown=0 failed=0 assumed_ffi=0"
)


def proof_counts(output):
    lines = [line.strip() for line in output.splitlines()]
    stats = [line for line in lines if line.startswith("stats:")]
    summaries = [line for line in lines if line.startswith("summary:")]
    if len(stats) != 1 or len(summaries) != 1:
        raise ValueError("expected exactly one K stats and summary pair")
    counts = STATS.fullmatch(stats[0])
    proof = SUMMARY.fullmatch(summaries[0])
    if not counts or not proof or lines.index(stats[0]) > lines.index(summaries[0]):
        raise ValueError("missing, invalid or failing K proof counts")
    functions, total = map(int, counts.groups())
    compiled, verified, cached = map(int, proof.groups())
    if not functions or not total or total != compiled + verified or cached > verified:
        raise ValueError("empty or inconsistent proof accounting")
    # A timeout diagnostic must stay fatal even if a compiler also printed a summary.
    if re.search(r"\b(?:timeout|timed out|counterexample|vacuous|weak_spec|unknown)\b",
                 "\n".join(line for line in lines if line != summaries[0] and not line.startswith("fn ")),
                 re.IGNORECASE):
        raise ValueError("unresolved proof diagnostic")
    return total, compiled, verified, cached


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", default="k")
    args = parser.parse_args()
    modules = sorted(Path("engine/domain").rglob("*.k"))
    if not modules:
        raise SystemExit("no engine/domain K modules")
    totals = [0] * 4
    for path in modules:
        name = path.as_posix()
        print(f"==> k verify {name}", flush=True)
        result = subprocess.run(
            [args.compiler, "verify", name, "--solver", "builtin", "--stats",
             "--offline", "--locked", "--stdlib", "."],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        sys.stdout.buffer.write(result.stdout)
        sys.stdout.buffer.flush()
        if result.returncode:
            raise SystemExit(f"k verify {name} exited {result.returncode}")
        try:
            counts = proof_counts(result.stdout.decode("utf-8"))
        except ValueError as exc:
            raise SystemExit(f"{name}: {exc}") from exc
        totals = [a + b for a, b in zip(totals, counts)]
    print(f"verified {len(modules)} engine/domain modules, {totals[0]} obligations "
          f"({totals[1]} compiler proofs, {totals[2]} SMT, {totals[3]} cached)")


if __name__ == "__main__":
    main()
