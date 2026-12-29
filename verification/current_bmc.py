"""Independently check every specialization of the K-generated C in this tree.

The archived verification/verify.py gate is separate and is never invoked or changed here.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess


def run_solver(command, *, timeout, **options):
    """Keep CBMC and its external SAT solver in one private process group."""
    if os.name != "posix":
        return subprocess.run(command, timeout=timeout, **options).returncode
    with subprocess.Popen(command, start_new_session=True, **options) as child:
        try:
            return child.wait(timeout=timeout)
        except BaseException:
            # A timeout is still an error. Never signal the caller's group.
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            child.wait()
            raise


ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = "0bbeacdc6b9cfc3951bf492d428aba8340ecdf21"
# Harness, generated symbol prefix, harness alias, unwind bound, cover count,
# exact fragment to mutate and its replacement. Mirrors the eight archived rules.
CHECKS = (
    ("terrain_index", "terrain_cell_index", "k_terrain_cell_index", 0, 5,
     "k_mul_i64((k_i64)(gz_g), 48,", "k_mul_i64((k_i64)(gz_g), 47,"),
    ("obj_parser", "mesh_obj_parse_face_index", "k_obj_parse_face_index", 12, 6,
     "k_sub_i64((k_i64)(val_g), 1,", "k_sub_i64((k_i64)(val_g), 0,"),
    ("net_parser", "net_sync_parse_i64_field", "k_net_parse_i64_field", 12, 5,
     "k_neg_i64(val_g, k_at->file, k_at->line)", "val_g"),
    ("event_valid", "net_sync_valid_event", "k_net_valid_event", 0, 6,
     "(ev_g.kind_g)) > (k_i64)(6)", "(ev_g.kind_g)) > (k_i64)(7)"),
    ("gltf_parser", "gltf_parse_u32_token", "k_gltf_parse_u32_token", 12, 6,
     "(k_i64)(val_g)) > (k_i64)(max_val_g)", "(k_i64)(val_g)) >= (k_i64)(max_val_g)"),
    ("udp_header", "net_udp_decode_header", "k_udp_decode_header", 46, 6,
     "(k_u32)(kind_g)) > (k_u32)(4)", "(k_u32)(kind_g)) > (k_u32)(5)"),
    ("glb_header", "gltf_parse_glb_header", "k_gltf_parse_glb_header", 50, 6,
     "(k_u32)(ver_g)) == (k_u32)(2)", "(k_u32)(ver_g)) == (k_u32)(3)"),
    ("lod_select", "culling_select_lod", "k_culling_select_lod", 0, 6,
     "(k_i64)(hys_mm_g)) > (k_i64)(5000)", "(k_i64)(hys_mm_g)) > (k_i64)(6000)"),
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs():
    frozen = ["verification/bmc-rules.md", "verification/bmc-rules.md.sha256",
              "verification/verify.py", "bmc/extract.py", *(f"bmc/{c[0]}.c" for c in CHECKS)]
    for name in frozen:
        data = subprocess.check_output(["git", "show", f"{ARCHIVE}:{name}"], cwd=ROOT)
        require(data == (ROOT / name).read_bytes(), "changed proof input: " + name)
    names = [*frozen, "verification/current_bmc.py"]
    names.extend(str(p.relative_to(ROOT)) for p in sorted((ROOT / "engine").rglob("*.k")))
    return {name: digest(ROOT / name) for name in names}


def unique(code, pattern):
    matches = {m.group() for m in re.finditer(pattern, code, re.M)}
    require(len(matches) == 1, f"expected one declaration: {pattern}")
    return matches.pop()


def functions(code, prefix):
    exp = rf"^static \w+ ({prefix}_g[\d_]+)\([^;\n]*\) \{{\n(?:[^\n]*\n)*?^\}}"
    found = {}
    for m in re.finditer(exp, code, re.M):
        name = m[1]
        require(name not in found or found[name] == m[0], "ambiguous body: " + name)
        found[name] = m[0]
    # Fail closed on changes to the code generator's naming or function layout.
    names = set(re.findall(rf"^static \w+ ({prefix}_\w+)\(", code, re.M))
    require(found and names == found.keys(), "unresolved generated functions: " + prefix)
    return found


def common(code):
    # Use the same checked arithmetic as the historical extraction, and use
    # the generated typedefs. Harnesses redirect each runtime trap to an assertion.
    parts = [
        "#define K_ALIGN1 __attribute__((aligned(1)))",
        unique(code, r"^typedef struct \{\n    const char \*file;\n    int line;\n\} k_loc;"),
        unique(code, r"^typedef struct \{ uint8_t \*data; int64_t len; \} sl_u8;"),
    ]
    for ty in ("k_i64", "k_u32", "r_i64"):
        parts.append(unique(code, rf"^typedef [^;\n]+\b{ty} K_ALIGN1;"))
    for macro in ("K_IDX", "k_sub_u8", "k_shl_u32", "k_shr_u32", "k_div_i64"):
        parts.append(unique(code, rf"^#define {macro}\((?:.*\\\n)*.*"))
    for fn in ("k_add_i64", "k_sub_i64", "k_mul_i64", "k_neg_i64"):
        parts.append(unique(code, rf"^static int64_t {fn}\([^;\n]*\) \{{\n(?:[^\n]*\n)*?^\}}"))
    return "\n".join(parts)


def header(code, body, prefix):
    parts = []
    for ty, alias in (("net_sync_Event", "k_net_event_t"), ("net_udp_Header", "k_udp_header_t"),
                      ("gltf_GlbHeader", "k_glb_header_t")):
        if ty + "_" in body:
            declaration = unique(code, rf"^typedef struct ({ty}_\w+) \1;\nstruct \1 \{{\n(?:[^\n]*\n)*?^\}};")
            parts.extend((declaration, "#define " + alias + " " + declaration.split()[2]))
    for helper in ("net_udp_read_u32_le", "gltf_read_u32_le"):
        if helper + "_" in body:
            table = functions(code, helper)
            called = set(re.findall(rf"\b({helper}_\w+)\(", body))
            require(len(called) == 1, "ambiguous helper")
            read = table[called.pop()]
            require(read.count("K_IDX(") >= 4, "unchecked helper")
            parts.append(read)
    minimum = {"mesh_obj_parse_face_index": 2, "net_sync_parse_i64_field": 4,
               "gltf_parse_u32_token": 4}
    require(body.count("K_IDX(") >= minimum.get(prefix, 0), "missing bounds checks")
    if prefix == "gltf_parse_glb_header":
        require("K_RANGE(" in body, "missing cast check")
    return "\n".join(parts)


def check_output(log, status, covers, rules, rule, mutant):
    # Coverage sentinels are deliberately *false* when there is a witness.
    # Count every result, including memory safety and unwinding obligations.
    outcomes = re.findall(r"^\[[^\n]+?\] (?:line \d+ )?(.+): (SUCCESS|FAILURE)$", log, re.M)
    counts = re.findall(r"^\*\* (\d+) of (\d+) failed ", log, re.M)
    failed = [p for p, verdict in outcomes if verdict == "FAILURE"]
    require(status == 10 and "VERIFICATION FAILED" in log, f"unexpected CBMC exit {status}")
    require(counts == [(str(len(failed)), str(len(outcomes)))], "incomplete property list")
    require(not re.search(r"warning:|error:|no body for", log, re.I), "diagnostics in CBMC log")
    if mutant:
        require(any(p.startswith(rule + ": ") for p in failed), "mutant missed " + rule)
    else:
        require(sorted(failed) == sorted(covers), f"unexpected failures or missed coverage: {failed}")
        passed = {p for p, verdict in outcomes if verdict == "SUCCESS"}
        require(set(rules) <= passed, "missing oracle or auxiliary property")
    return len(outcomes) - len(failed)


def run_one(job):
    index, check, symbol, body, prelude, work, cbmc, kissat = job
    harness, prefix, alias, unwind, ncover, old, new = check
    file = ROOT / "bmc" / (harness + ".c")
    text = file.read_text()
    covers = re.findall(r'"(cover: [^"]+)"', text)
    rule = f"R{index}"
    rules = re.findall(rf'"({rule}[a-z]?: [^"]+)"', text)
    require(len(covers) == ncover and any(s.startswith(rule + ": ") for s in rules), harness)
    require(body.count(old) == 1, "mutant fragment not unique: " + symbol)
    row = dict(rule=rule, harness=harness, symbol=symbol, unwind=unwind, covers=len(covers))
    for mutant in (False, True):
        directory = work / symbol / ("mutant" if mutant else "original")
        directory.mkdir(parents=True)
        target = body.replace(old, new) if mutant else body
        source = directory / "extracted.h"
        source.write_text(f"{prelude}\n{target}\n#define {alias} {symbol}\n")
        cmd = [cbmc, "-I.", str(file), "--function", "harness_" + harness, "--unwinding-assertions"]
        if unwind:
            cmd += ["--unwind", str(unwind)]
        if kissat and index in (3, 5, 6, 7):
            cmd += ["--external-sat-solver", kissat]
        output = directory / "cbmc.log"
        with output.open("wb") as f:
            status = run_solver(
                cmd, stdout=f, stderr=subprocess.STDOUT, cwd=directory,
                env=dict(os.environ, TMPDIR=str(directory)), timeout=600,
            )
        checked = check_output(output.read_text(), status, covers, rules, rule, mutant)
        row[directory.name + "_sha256"] = digest(source)
        if not mutant:
            row["properties_passed"] = checked
    row["mutant_caught"] = True
    print(rule, symbol, "ok", flush=True)
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--jobs", type=int, default=3)
    a = p.parse_args()
    work = a.out.resolve()
    work.mkdir(parents=True)
    k, cbmc, kissat = (shutil.which(t) for t in ("k", "cbmc", "kissat"))
    require(k and cbmc and a.jobs > 0, "need k, cbmc and positive jobs")
    start = inputs()
    probe = work / "probe.c"
    subprocess.run([k, "--stdlib", str(ROOT), "-O0", "--no-bce", "-o", probe,
                    "engine/tests/engine_tests.k"], check=True, cwd=ROOT)
    code = probe.read_text()
    runtime = common(code)
    jobs = []
    for i, check in enumerate(CHECKS, 1):
        for symbol, body in functions(code, check[1]).items():
            prelude = runtime + "\n" + header(code, body, check[1])
            jobs.append((i, check, symbol, body, prelude, work, cbmc, kissat))
    with ThreadPoolExecutor(a.jobs) as pool:
        rows = list(pool.map(run_one, jobs))
    require(inputs() == start, "source changed while checking")
    tools = {Path(t).name: dict(version=subprocess.check_output([t, "--version"], text=True).strip(),
                                sha256=digest(Path(t))) for t in (k, cbmc, kissat) if t}
    report = dict(scope="generated_c_only", historical_gate_run=False, compiler_input=start,
                  tools=tools, probe_sha256=digest(probe), checks=rows)
    (work / "results.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
