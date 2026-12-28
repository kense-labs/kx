"""Run supplementary CBMC checks on the current UDP packet and fixed-step code."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from current_bmc import ROOT, common, digest, functions, require, unique


CASES = (
    ("input", "(k_u32)(cmd_g.move_x_g)", "(k_u32)(cmd_g.move_z_g)", "U1: signed wire bytes"),
    ("snapshot", "(k_i32)(t7)", "(k_u32)(t7)", "U2: signed snapshot round trip"),
    ("step", "(*st_g).pos_z_mm_g)))), 1099511628211LL", "(*st_g).pos_x_mm_g)))), 1099511628211LL",
     "U3: signed position update"),
)


def extract(code):
    parts = [common(code), '#define k_abort(code,file,line) __CPROVER_assert(0, "K runtime trap")']
    for ty in ("k_u64", "k_i32"):
        parts.append(unique(code, rf"^typedef [^;\n]+\b{ty} K_ALIGN1;"))
    parts.append(unique(code, r"^typedef struct \{\n    uint8_t \*top;\n\} k_stack;"))
    for ty in ("k_rhdr", "k_rref"):
        parts.append(unique(code, rf"^typedef struct .* {ty};"))
    for ty, label in (("InputCmd", "Cmd"), ("EntityState", "State"), ("Header", "Header")):
        decl = unique(code, rf"^typedef struct (net_udp_{ty}_\w+) \1;")
        name = decl.split()[2]
        parts.extend([decl, unique(code, rf"^struct {name} \{{\n(?:[^\n]*\n)*?^\}};"),
                      unique(code, rf"^typedef {name} \*r_{name} K_ALIGN1;"),
                      f"#define {label} {name}"])
    for macro in ("K_STACK_GAP", "k_add_u32"):
        parts.append(unique(code, rf"^#define {macro}\b.*"))
    for fn in ("k_mul_u64", "k_shl_u64", "k_shr_u64"):
        parts.append(unique(code, rf"^static uint64_t {fn}\(.*\}}"))
    names = re.findall(r"^static \w+ ((?:net_udp_\w+|clamp)_g[\d_]+)\([^;\n]*\);", code, re.M)
    for name in names:
        parts.append(unique(code, rf"^static \w+ {name}\([^;\n]*\);"))
    for name in names:
        prefix = name.split("_g")[0]
        parts.append(functions(code, prefix)[name])
    for fn in ("encode_input", "decode_input", "encode_snapshot", "decode_snapshot", "step_entity"):
        symbols = functions(code, "net_udp_" + fn)
        require(len(symbols) == 1, "ambiguous UDP probe")
        parts.append(f"#define {fn} {next(iter(symbols))}")
    return "\n".join(parts) + "\n"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, required=True)
    a = p.parse_args()
    work = a.out.resolve()
    work.mkdir(parents=True)
    k, cbmc, kissat = (shutil.which(t) for t in ("k", "cbmc", "kissat"))
    require(k and cbmc, "need k and cbmc")
    probe = work / "udp_probe.c"
    folder = ROOT / "verification"
    harness = folder / "udp_properties.c"
    sources = ("engine/domain/net_udp.k", "verification/udp_probe.k", "verification/udp_properties.c",
               "verification/current_bmc.py", "verification/verify_udp.py")
    start = {name: digest(ROOT / name) for name in sources}
    subprocess.run([k, "--stdlib", ROOT, "-O0", "--no-bce", "-o", probe,
                    folder / "udp_probe.k"], check=True, cwd=ROOT)
    header = extract(probe.read_text())
    rows = []
    for fn, old, new, target in CASES:
        require(header.count(old) == 1, "mutation not unique: " + fn)
        row = dict(name=fn)
        for mutant in (False, True):
            directory = work / (fn + ("-mutant" if mutant else ""))
            directory.mkdir()
            source = directory / "extracted.h"
            source.write_text(header.replace(old, new) if mutant else header)
            output = directory / "cbmc.log"
            solver = ["--external-sat-solver", kissat] if fn == "step" and kissat else []
            with output.open("wb") as stream:
                status = subprocess.run(
                    [cbmc, "-I.", harness, "--function", "check_" + fn,
                     "--unwinding-assertions", *solver],
                    cwd=directory, env=dict(os.environ, TMPDIR=str(directory)),
                    stdout=stream, stderr=subprocess.STDOUT, timeout=180,
                ).returncode
            log = output.read_text()
            require(not re.search(r"warning:|error:|no body for", log, re.I), "diagnostic: " + fn)
            if mutant:
                require(status == 10 and target + ": FAILURE" in log, "missed mutant: " + fn)
                row["mutant_caught"] = target
            else:
                require(status == 0 and "VERIFICATION SUCCESSFUL" in log, "failure: " + fn)
                require(target + ": SUCCESS" in log, "absent property: " + fn)
                row["properties"] = int(re.search(r"\*\* 0 of (\d+) failed", log)[1])
                row["header_sha256"] = digest(source)
        print(fn, "ok", flush=True)
        rows.append(row)
    require(start == {n: digest(ROOT / n) for n in sources}, "input changed")
    report = dict(scope="UDP packet round trips and one step", historical_gate_run=False,
                  inputs=start, probe_sha256=digest(probe), compiler_sha256=digest(Path(k)),
                  cbmc_sha256=digest(Path(cbmc)), checks=rows,
                  kissat_sha256=digest(Path(kissat)) if kissat else None)
    (work / "results.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
