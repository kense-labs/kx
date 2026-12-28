"""Independently run the 13 archived V7 harnesses on the current K-generated C.

No invocation or substitution of the historical make verify gate. Fail closed on
drift of proof inputs, incomplete extraction, partial property results, missed
coverage or a mutant that does not break its designated oracle.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

from current_bmc import (CHECKS as FIRST_EIGHT, ROOT, check_output, common, digest,
                         functions, header, require, unique)

ARCHIVE = "24187a5b6d08c17664d41dcd5f7b691e2b5805ee"
ENTRY = "engine/tests/engine_tests.k"
# The R13 harness calls both the mask predicate and the string parser.
MASK = "nav3d_layer_mask_allows"
# K 0.9.3 factors some checks into production helpers. Include their exact
# generated bodies in each specialization, including runtime contract traps.
HELPERS = {
    2: ("mesh_obj_resolve_obj_index",),
    4: ("net_sync_checked_event_kind", "net_sync_checked_coord_mm"),
    6: ("net_udp_checked_packet_len", "net_udp_expected_payload_len"),
    9: ("scene_tree_checked_slot_index",),
}
CHECKS = FIRST_EIGHT[:3] + (
    (*FIRST_EIGHT[3][:5], "(kind_g)) > (k_i64)(6)", "(kind_g)) > (k_i64)(7)"),
    *FIRST_EIGHT[4:],
    ("scene_slot_valid", "scene_tree_validate_slot_gen", "k_scene_validate_slot_gen", 0, 6,
     "(slot_gen_g)) == (k_u32)(gen_g)", "(slot_gen_g)) >= (k_u32)(gen_g)"),
    ("nav_cell_index", "nav3d_layer_cell_index", "k_nav3d_layer_cell_index", 0, 6,
     "(num_layers_g)) > (k_i64)(2)", "(num_layers_g)) > (k_i64)(3)"),
    ("audio_bus_send", "audio_bus_can_route_bus", "k_audio_can_route_bus", 18, 6,
     "(idx_g)) <= (k_i64)(0)", "(idx_g)) < (k_i64)(0)"),
    ("undo_cursor", "undo_redo_step_cursor", "k_undo_step_cursor", 0, 6,
     "result_0_g_4 = k_add_i64((k_i64)(cursor_g), 1, k_at->file, k_at->line)", "result_0_g_4 = count_g"),
    ("nav_layer_mask", "world_ir_parse_process_mode_code", "k_world_ir_parse_process_mode", 14, 6,
     "t31 = 2;", "t31 = 3;"),
)


def inputs():
    frozen = ["verification/bmc-rules.md", "verification/bmc-rules.md.sha256",
              "verification/verify.py", "bmc/extract.py", *(f"bmc/{c[0]}.c" for c in CHECKS)]
    for name in frozen:
        data = subprocess.check_output(["git", "cat-file", "blob", f"{ARCHIVE}:{name}"], cwd=ROOT,
                                       env=dict(os.environ, GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1"))
        if name in frozen[:4]:
            # These four metadata/extractor files changed in the pipe-modeler
            # revision. The original thirteen C harnesses remain byte-identical.
            data = subprocess.check_output(["git", "cat-file", "blob",
                "4180418ddd2f5f22ca5a0c086a75e7811d0460f4:" + name], cwd=ROOT,
                env=dict(os.environ, GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1"))
        require(data == (ROOT / name).read_bytes(), "changed proof input: " + name)
    require(digest(ROOT / frozen[0]) == (ROOT / frozen[1]).read_text().split()[0], "rule hash mismatch")
    # Only the engine test compilation unit is in scope. Also regenerate the
    # whole translation unit after solving and compare it byte for byte.
    names = set(frozen + ["verification/current_bmc.py", "verification/current-v7-bmc.py",
                          "k.kcl", "k.lock"])
    todo = [ENTRY]
    while todo:
        src = todo.pop()
        if src not in names:
            names.add(src)
            todo += [mod.replace(".", "/") + ".k" for mod in
                     re.findall(r"^import (engine\.[.\w]+);", (ROOT/src).read_text(), re.M)]
    return {name: digest(ROOT / name) for name in sorted(names)}


def instances(code):
    runtime = common(code) + "\n" + unique(code, r"^typedef struct \{ k_i64 \*data; int64_t len; \} sl_i64;")
    for i, spec in enumerate(CHECKS, 1):
        _, prefix, _, _, _, old, _ = spec
        for symbol, body in functions(code, prefix).items():
            helpers = []
            for prefix_name in HELPERS.get(i, ()):
                calls = set(re.findall(rf"\b({prefix_name}_g[\d_]+)\(", body))
                require(len(calls) == 1, "missing or ambiguous helper: " + prefix_name)
                helpers.append(functions(code, prefix_name)[calls.pop()])
            body = "\n".join([*helpers, body])
            require(body.count(old) == 1, "missing or ambiguous mutation site: " + symbol)
            require(body.count("K_IDX(") >= {11: 1, 13: 40}.get(i, 0), "unchecked slice in " + symbol)
            prelude = runtime + "\n" + header(code, body, prefix)
            prelude += '\n#define k_abort(code,file,line) __CPROVER_assert(0, "K runtime trap")'
            if i == 13:
                for mask, impl in functions(code, MASK).items():
                    yield i, spec, symbol, body, prelude + f"\n{impl}\n#define k_nav3d_layer_mask_allows {mask}", mask
            else:
                yield i, spec, symbol, body, prelude, None


def verify(job, work, cbmc, kissat):
    index, spec, symbol, body, prelude, mask = job
    name, _, alias, unwind, expected, old, new = spec
    rule = f"R{index}"
    harness = ROOT / "bmc" / (name + ".c")
    text = harness.read_text()
    covers = re.findall(r'"(cover: [^"]+)"', text)
    oracles = re.findall(rf'"({rule}[a-z]?: [^"]+)"', text)
    require(len(set(covers)) == len(covers) == expected and
            any(s.startswith(rule + ": ") for s in oracles), name)
    case = symbol + ("+" + mask if mask else "")
    row = dict(rule=rule, harness=name, symbol=symbol, mask=mask, covers=expected, unwind=unwind,
               body_sha256=hashlib.sha256(body.encode()).hexdigest(), oracles=oracles)
    for mutant in (False, True):
        path = work / case / ("mutant" if mutant else "original")
        path.mkdir(parents=True)
        target = body.replace(old, new) if mutant else body
        source = path / "extracted.h"
        source.write_text(f"{prelude}\n{target}\n#define {alias} {symbol}\n")
        command = [cbmc, "-I.", str(harness), "--function", "harness_" + name, "--unwinding-assertions"]
        if unwind:
            command += ["--unwind", str(unwind)]
        if index in (3, 5, 6, 7, 10, 11, 13):
            command += ["--external-sat-solver", kissat]
        log = path / "cbmc.log"
        with log.open("wb") as output:
            rc = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT, cwd=path, timeout=600,
                                env=dict(os.environ, TMPDIR=str(path))).returncode
        checked = check_output(log.read_text(), rc, covers, oracles, rule, mutant)
        row[path.name + "_sha256"] = digest(source)
        if not mutant:
            row["properties_passed"] = checked
    row["mutant_caught"] = True
    print(rule, case, "ok", flush=True)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=3)
    a = parser.parse_args()
    work = a.out.resolve()
    require(1 <= a.jobs <= 3 and (ROOT / "build").resolve() in work.parents, "choose a new build/ directory and 1..3 jobs")
    work.mkdir(parents=True)
    k, cbmc, kissat = (shutil.which(t) for t in ("k", "cbmc", "kissat"))
    require(k and cbmc and kissat, "need k, cbmc and kissat")
    start = inputs()
    probe = work / "probe.c"
    command = [k, "--stdlib", str(ROOT), "-O0", "--no-bce", "-o", str(probe), ENTRY]
    env = dict(os.environ, TMPDIR=str(work))
    subprocess.run(command, check=True, cwd=ROOT, env=env)
    original = digest(probe)
    jobs = list(instances(probe.read_text()))
    require({j[0] for j in jobs} == set(range(1, 14)), "missing rules")
    # Start the longest SAT jobs early, without changing the result order.
    order = sorted(jobs, key=lambda j: j[0] not in (5, 11, 3, 10))
    with ThreadPoolExecutor(a.jobs) as pool:
        checks = list(pool.map(lambda j: verify(j, work, cbmc, kissat), order))
    subprocess.run(command, check=True, cwd=ROOT, env=env)
    end = inputs()
    drift = [p for p in sorted(set(start) | set(end)) if start.get(p) != end.get(p)]
    require(not drift, f"compiler inputs changed during check: {drift}")
    require(digest(probe) == original, "regenerated C changed during check")
    checks.sort(key=lambda item: (int(item["rule"][1:]), item["symbol"]))
    tools = {Path(t).name: dict(version=subprocess.check_output([t, "--version"], text=True).strip(),
                                sha256=digest(Path(t))) for t in (k, cbmc, kissat)}
    summary = dict(rules=len(CHECKS), covers=sum(c[4] for c in CHECKS), instances=len(checks),
                   instance_covers=sum(row["covers"] for row in checks),
                   mutants_caught=sum(row["mutant_caught"] for row in checks))
    report = dict(scope="current_generated_c_only", historical_gate_run=False, archive=ARCHIVE, tools=tools,
                  compiler_input=start, probe_sha256=original, summary=summary, checks=checks)
    (work / "results.json").write_text(json.dumps(report, indent=2) + "\n")
    print(summary)


if __name__ == "__main__":
    main()
