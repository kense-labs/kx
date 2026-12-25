"""Prove the KX acceptance functions, then challenge each frozen postcondition."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


SOURCE = Path("engine/domain/acceptance.k")
FREEZE = Path("sim/robot/tests/acceptance.freeze")
OUT = Path("build/robot-contracts")
CERT = OUT / "acceptance.cert"

# Change the implementation only. A failed build, an unrelated counterexample
# or a changed contract cannot count as detecting an implementation mistake.
MUTATIONS = [
    ("debounce.edge", "}, next == n;", "}, next > n;"),
    ("debounce.range", "if next == n { 0 }", "if next == n { n }"),
    ("debounce.clears", "if hit == down { 0 }", "if hit == down { pending }"),
    ("debounce.counts", "else { pending + 1 }", "else { pending }"),
    ("on_time.valid", "pressed >= start - slack", "pressed > start - slack"),
    ("on_time.valid", "pressed <= start + slack", "pressed < start + slack"),
    ("on_time.valid", "released >= stop - slack", "released > stop - slack"),
    ("on_time.valid", "released <= stop + slack", "released < stop + slack"),
    ("on_time.valid", "return released <= deadline && ", "return "),
    ("complete.invalid", "return tick >= deadline && ", "return "),
    ("complete.invalid", " && matched == total && ", " && "),
    ("complete.invalid", " && extra == 0 && ", " && "),
    ("complete.invalid", " && down == 0;", ";"),
    ("dwell.range", "held + 1 } else { 0 }", "held + 2 } else { 0 }"),
    ("dwell.pass", "held + 1 } else { 0 }", "held } else { 0 }"),
    ("dwell.progress", "held + 1 } else { 0 }", "held + 1 } else { held }"),
    ("completion.first", "held >= needed && previous < 0 {", "held > needed && previous < 0 {"),
    ("completion.history", "return held, previous;", "return held, -1;"),
    ("completion.gate", "return 0, -1;", "return held, -1;"),
    ("completion.cleared", "return 0, -1;", "return 0, previous;"),
]


def require(condition, message):
    if not condition:
        raise SystemExit(f"robot-contracts: {message}")


def verify(source, *options, status=0):
    proc = subprocess.run([sys.argv[1], "verify", source, "--no-cache", "--offline", *options],
                          capture_output=True, text=True, timeout=60)
    require(proc.returncode == status,
            f"{source} returned {proc.returncode}, expected {status}\n{proc.stderr}\n{proc.stdout}")
    if "--verify-cert" in options:
        return proc.stdout + proc.stderr
    result = json.loads(proc.stdout)
    require(result["ok"] == (status == 0) and result["solver"] == "builtin", proc.stdout)
    return result


def obligations(report):
    for fn in report["functions"]:
        require(fn["name"].startswith("acceptance::"), fn["name"])
        name = fn["name"].split("::")[1]
        for ob in fn["obligations"]:
            yield name + "." + ob.get("clause", ob["kind"]), ob


def prove():
    report = verify(SOURCE, "--json", "--check-freeze", FREEZE, "--proof-cert", CERT)
    info = report["summary"]
    require(info["freeze_ok"] and not report["escape_hatches"] and not report["assumed_ffi"], info)
    clauses = {key for key, _, _ in MUTATIONS}
    checks = {key.split(".")[0] + ".prove" for key in clauses}
    proven = set()
    for key, ob in obligations(report):
        if key in checks:
            require(ob["tier"] == "Compiler-Proved" and "nowrap" in ob["detail"], ob)
        else:
            require(ob["tier"] == "SMT-Verified" and ob["kind"] == "ensures" and not ob["cached"], ob)
        proven.add(key)
    require(proven == checks | clauses and info["compiler_proved"] == len(checks)
            and info["smt_verified"] == len(clauses), info)
    require("VERIFIED" in verify(SOURCE, "--verify-cert", CERT), "certificate rejected")
    (OUT / "proof.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"ok frozen contracts, {len(checks)} nowrap, {len(clauses)} postconditions, certificate verified")

    # A separate reachability check through the CLI catches orphaned helpers.
    # Do not fold its caller guards or foreign dependencies into the pure proof.
    app = verify("sim/robot/bin/kx.k", "--json", "--stdlib", ".", "--only", "acceptance")
    require(all(Path(fn["file"]).resolve() == SOURCE.resolve() for fn in app["functions"]),
            "unexpected acceptance module in kx")
    linked = {key for key, ob in obligations(app) if ob["kind"] != "requires"}
    require(linked == proven, f"different functions in kx: {linked ^ proven}")
    guards = sum(ob["tier"] == "Runtime-Guarded" for _, ob in obligations(app))
    print(f"ok kx uses the proved module ({guards} runtime guards, "
          f"{app['summary']['assumed_ffi']} FFI assumptions in the CLI context)")


def challenge(directory):
    original = SOURCE.read_text()
    mutant = directory / "acceptance.k"
    witnesses = []
    for target, old, new in MUTATIONS:
        require(original.count(old) == 1, f"ambiguous mutation: {old}")
        mutant.write_text(original.replace(old, new))
        report = verify(mutant, "--json", "--check-freeze", FREEZE, status=1)
        require(report["summary"]["freeze_ok"] and not report["escape_hatches"], target)
        evidence = [ob["detail"] for key, ob in obligations(report)
                    if key == target and ob["tier"] == "Counterexample"]
        require(len(evidence) == 1 and " = " in evidence[0], f"missing counterexample: {target}, {old}")
        witnesses.append(dict(clause=target, before=old, after=new, witness=evidence[0]))

    stale = verify(mutant, "--verify-cert", CERT, status=1)
    require("source_sha256 mismatch" in stale, stale)
    # Still provable, but would silently remove the supported n=24 case.
    mutant.write_text(original.replace("n <= 24", "n <= 23"))
    changed = verify(mutant, "--json", "--check-freeze", FREEZE, status=1)
    require(not changed["summary"]["freeze_ok"] and "acceptance::debounce" in changed["escape_hatches"],
            "changed precondition escaped the freeze")
    (OUT / "mutations.json").write_text(json.dumps(witnesses, indent=2) + "\n")
    print(f"ok {len(witnesses)} targeted counterexamples, stale certificate and changed domain rejected")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for old in (CERT, OUT / "proof.json", OUT / "mutations.json"):
        old.unlink(missing_ok=True)
    prove()
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        challenge(Path(tmp))
