#!/usr/bin/env python3
"""Check the domain gate against missing and inconsistent K compiler results."""

from verify_domain import proof_counts


def main():
    stats = "stats: functions=5 obligations=18 solver=builtin"
    summary = ("summary: compiler_proved=5 smt_verified=13 cached=13 counterexamples=0 "
               "vacuous=0 weak_spec=0 unknown=0 failed=0 assumed_ffi=0")
    valid = stats + "\n" + summary
    for newline in ("\n", "\r\n"):
        if proof_counts(valid.replace("\n", newline)) != (18, 5, 13, 13):
            raise SystemExit("valid domain proof counts were rejected")
    invalid = [
        "", stats, summary, summary + "\n" + stats, valid + "\n" + valid,
        valid + "\n" + stats, valid + "\n" + summary,
        valid.replace("functions=5", "functions=0"),
        valid.replace("builtin", "other"),
        valid.replace("18", "19"), valid.replace("18", "17"),
        valid.replace("cached=13", "cached=14"),
        stats.replace("18", "0") + "\n" + summary.replace("=5", "=0").replace("=13", "=0"),
        "SMT timeout\n" + valid, valid + "\n[SMT] timed out",
        valid + "\nunknown", valid + "\n[Counterexample]",
    ]
    for key in ("counterexamples", "vacuous", "weak_spec", "unknown", "failed", "assumed_ffi"):
        invalid.append(valid.replace(key + "=0", key + "=1"))
    for i, text in enumerate(invalid):
        try:
            proof_counts(text)
        except ValueError:
            continue
        raise SystemExit(f"invalid K proof summary accepted at case {i}")
    print(f"ok domain gate rejects {len(invalid)} invalid proof summaries")


if __name__ == "__main__":
    main()
