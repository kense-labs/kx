"""Check the Iris delivery state transitions compiled into the dedicated server."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import tempfile
import time

from current_bmc import ROOT, check_output, common, digest, require, run_solver, unique

HARNESS = ROOT / "verification/iris_properties.c"
PINS = {
    "verification/current_bmc.py": "84ee36147cf31b9d54a5aea278d8a889ca383aeff40d2c85ba6cdf917b6e9e2c",
    "engine/domain/net_iris.k": "e4e2269f2ceb0da52ce0c5c41644263ccdd26b39b6a2074748e762cf7d89601e",
    "engine/domain/net_iris_link.k": "204c8a0ca79c7dfd0dcac642ceb1b2ec1ff895e2d14e5876fdcadfe37e419485",
    "engine/domain/net_bitstream.k": "8dcea822710b61af83430a5e500295c0355cc33bf89ba6ad868dcff7bca52f24",
    "verification/iris_properties.c": "0a0a62f2d09eb795d4a7f04739a3824062c6ce332e9197f252270f62250f7d9e",
}
HEADER_SHA = "95a5f13c8b1abae10b3c19c93d3db7fca166c44998c0b6529143285229cd004d"

# Each entry runs on the unaltered call tree first, then on each of
# its one-site mutants. The specified assertion must fail on the mutant.
ACK = "I4: exact receipt match"
CASES = {
    "deadline": ("I1", 5, [
        ("fragment_expired", ">= (k_i64)(8)", ">= (k_i64)(7)", "I1: no early retirement or wrap")]),
    "rejoin": ("I2", 4, [
        ("generation_follows", "k_sub_u32((k_u32)(next_g), 1)", "k_sub_u32((k_u32)(next_g), 2)",
         "I2: one generation step without wrap or inherited negotiation")]),
    "barrier": ("I3", 3, [
        ("travel_ready", "t0 = 64;", "t0 = 63;", "I3: drain all 64 histories before travel")]),
    "initial": ("I4", 6, [
        ("accept_delivery_ack", "1400, k_at->file, k_at->line)])) == (k_i64)(conn_g)",
         "1400, k_at->file, k_at->line)])) <= (k_i64)(conn_g)", ACK)]),
    "initial_group": ("I4", 7, [
        ("accept_delivery_ack", "== (k_u32)(mask_g)", "<= (k_u32)(mask_g)", ACK)]),
    "ack": ("I4", 7, [
        ("link_matches_header", "== (k_u32)(generation_g)", "<= (k_u32)(generation_g)", ACK)]),
    "group": ("I4", 8, [
        ("accept_delivery_ack", "== (k_u32)((*pending_g).baseline_g)",
         "<= (k_u32)((*pending_g).baseline_g)", ACK)]),
    "retire": ("I5", 4, [
        ("retire_sequence", "(sequence_g)) <= (k_u32)", "(sequence_g)) < (k_u32)",
         "I5: no raw bypass, duplicate or stale generation")]),
    "fields": ("I6", 4, [
        ("reopen_link", "(*t8) = 15;", "(*t8) = 14;",
         "I6: rebuild all and only live fields for one connection"),
        ("retire_sequence", "].changed_after_send_g.e[", "].dirty_conn_g.e[",
         "I6: preserve post-send edits only for the ACK owner")]),
}

# The helper closure is discovered from the actual calls, not a hand-built
# substitute for the implementation. Pin the intended roots and check every
# transitively used definition and prototype for ambiguity.
ROOTS = ("owns_delivery", "can_retry", "mark_final_send", "exhausted", "close_link",
         "reopen_link", "travel_ready", "accept_delivery_ack", "ack_conn_sequence", "retire_sequence")
TYPES = ("vec3_g_f32", "vec4_g_f32", "net_iris_RepObject", "net_iris_Assembly",
         "net_bitstream_BitWriter", "net_iris_Delivery",
         "net_iris_ReplicationState")


def definitions(code):
    pattern = r"^static \w+ (\w+_g[\d_]+)\([^;\n]*\) \{\n(?:[^\n]*\n)*?^\}"
    by_name = {}
    for m in re.finditer(pattern, code, re.M):
        name = m[1]
        require(name not in by_name, "duplicate generated function: " + name)
        by_name[name] = m[0]

    def signature(line):
        return re.sub(r"\w+(?=,|\))", "", line)

    todo = []
    aliases = {}
    for fn in ROOTS:
        prefix = "net_iris_" + fn + "_g"
        names = [n for n in by_name if n.startswith(prefix) and re.fullmatch(r"[\d_]+", n[len(prefix):])]
        require(len(names) == 1, "missing or ambiguous " + fn)
        aliases[fn] = names[0]
        todo.append(names[0])
    closure = {}
    while todo:
        name = todo.pop()
        if name in closure:
            continue
        require(name in by_name, "missing generated helper: " + name)
        body = by_name[name]
        require(signature(unique(code, rf"^static \w+ {name}\([^;\n]*\);")) == signature(body.split(" {\n")[0]) + ";",
                "prototype mismatch: " + name)
        closure[name] = body
        todo.extend(sorted(set(re.findall(r"\b(\w+_g[\d_]+)\(", body))))
    return aliases, closure


def declarations(code):
    chunks = []
    for ty in TYPES:
        symbol = ty if ty.startswith("vec") else ty + r"_g[0-9]+"
        decl = unique(code, rf"^typedef struct ({symbol}) \1;")
        name = decl.split()[2]
        chunks.extend([decl, unique(code, rf"^struct {name} \{{\n(?:[^\n]*\n)*?^\}};")])
        if name.startswith("net_") and ty != "net_iris_ReplicationState":
            chunks.append(unique(code, rf"^typedef {name} \*r_{name} K_ALIGN1;"))
    for ty in ("k_i32", "r_b", "r_u32", "r_a64_i32", "r_a64_b", "r_a64_i64", "r_a64_u32",
               r"r_a256_net_iris_RepObject_g\d+"):
        chunks.append(unique(code, rf"^typedef [^;\n]+\b{ty} K_ALIGN1;"))
    for ty in ("a64_u32", "a64_b", "a64_i64", "a64_i32", "a1400_u8",
               r"a4_net_bitstream_BitWriter_g\d+", r"a256_net_iris_RepObject_g\d+"):
        chunks.append(unique(code, rf"^typedef struct \{{ [^\n]+ \}} {ty};"))
    chunks.sort(key=code.index)
    return chunks


def extract(code):
    aliases, bodies = definitions(code)
    parts = [common(code)]
    parts.extend(declarations(code))
    parts.append(unique(code, r"^typedef struct \{\n    uint8_t \*top;\n\} k_stack;"))
    for macro in ("K_STACK_GAP", "K_STACK", "k_sub_u32"):
        parts.append(unique(code, rf"^#define {macro}\b(?:.*\\\n)*.*"))
    parts.append(unique(code, r"^#define K_MEMSET\(d, v, n\) memset\(.*"))
    # The compiler splits the replication state into disjoint references.
    # Give each field its real backing type, including all 256 x 64 masks.
    state = unique(code, r"^struct net_iris_ReplicationState_g\d+ \{\n(?:[^\n]*\n)*?^\};")
    args = []
    for line in state.splitlines()[1:-1]:
        ref, field = line.strip(" ;").split()
        base = unique(code, rf"^typedef \w+ \*{ref} K_ALIGN1;").split()[1]
        parts.append(f"static {base} {field};")
        args.append("&" + field)
    parts.append("#define STATE_ARGS " + ", ".join(args))
    parts.append("static k_stack k_stks[2];")
    for ty in ("net_iris_Delivery", "net_bitstream_BitWriter"):
        symbol = unique(code, rf"^typedef struct ({ty}_g[0-9]+) \1;").split()[2]
        parts.append(f"typedef {symbol} {ty.rsplit('_', 1)[1]};")
    pages = unique(code, r"^typedef struct \{ net_bitstream_BitWriter_g\d+ e\[4\]; \} a4_net_bitstream_BitWriter_g\d+;")
    parts.append("typedef " + pages.split()[-1][:-1] + " Pages;")
    for name in sorted(bodies):
        parts.append(unique(code, rf"^static \w+ {name}\([^;\n]*\);"))
    for fn, symbol in aliases.items():
        parts.append(f"#define iris_{fn} {symbol}")
    return "\n".join(parts) + "\n", bodies


def field_step(bodies, reopening):
    """Derive the universally quantified row step of each full K loop.

    No replacement of either production loop. This supplies a second proof
    obligation on the exact body, with an arbitrary pre-state at the current
    index. Fail closed unless the only object reads/writes in the function
    are direct references to this same iteration's row.
    """
    label = "reopen_link" if reopening else "retire_sequence"
    function, = [v for k, v in bodies.items() if k.startswith("net_iris_" + label + "_g")]
    index, bound, conn = ("slot_g","t5","conn_g") if reopening else ("i_g","t8","conn_id_g")
    start = f"    {bound} = 256;\n    for (k_i64 {index} = 0; {index} < {bound}; {index}++) {{\n"
    require(function.count(start) == 1 and function.count("for (") == 1, "unexpected field loop")
    pre, rest = function.split(start)
    body, post = rest.split("\n    }\n", 1)
    require("(*rs_g.objs_g)" not in pre + post and "(rs_g.objs_g)" not in pre + post,
            "additional object effects")
    row = lambda ix: f"(*rs_g.objs_g).e[K_IDX((int64_t)({ix}), 256, k_at->file, k_at->line)]"
    if reopening:
        require(body.count("t9") == 2 and body.count("t9 = slot_g;") == 1 and
                body.index("t9 = slot_g;") < body.index(row("t9")), "unexpected row alias")
        body = body.replace(row("t9"), "(*row)")
    require(body.count(row(index)) == 2, "nonlocal field update")
    body = body.replace(row(index), "(*row)")
    require("rs_g" not in body and body.count("(*row)") == 2 + reopening and
            not re.search(r"\b(goto|break|continue|return|for|while)\b", body), "unsupported row effects")
    locals_ = "k_i64 t9;" if reopening else ""
    return (f"static void step_{label}(Object *row, k_i64 {index}, k_i64 {conn}, const k_loc *k_at) {{\n"
            f"    {locals_}\n{body}\n}}\n")


def header(prelude, bodies):
    obj, = re.findall(r"^typedef struct (net_iris_RepObject_g[0-9]+) ", prelude, re.M)
    return (prelude + "\n".join(bodies.values()) + "\n" + f"typedef {obj} Object;\n" +
            field_step(bodies, True) + field_step(bodies, False))


def mutate(bodies, mutation):
    fn, old, new, _ = mutation
    name, = [key for key in bodies if key.startswith(f"net_iris_{fn}_g")]
    require(old != new and bodies[name].count(old) == 1, "ambiguous mutation of " + name)
    return {**bodies, name: bodies[name].replace(old, new)}


def inputs():
    files = set(PINS) | {"k.kcl", "k.lock", "verification/verify_iris.py"}
    todo = ["tools/kx_server.k"]
    visited = set()
    while todo:
        path = todo.pop()
        if path in visited:
            continue
        visited.add(path)
        files.add(path)
        for module in re.findall(r"^import ((?:engine|tools)\.[\w.]+);", (ROOT / path).read_text(), re.M):
            todo.append(module.replace(".", "/") + ".k")
    require({"engine/domain/net_iris.k", "engine/domain/net_iris_link.k",
             "tools/kx_reconnect.k"} <= visited, "missing dedicated server sources")
    hashes = {}
    for name in sorted(files):
        path = ROOT / name
        require(path.is_file() and path.resolve() == path, "indirect input " + name)
        hashes[name] = digest(path)
        if name in PINS:
            require(hashes[name] == PINS[name], "unreviewed input " + name)
    require(not os.path.lexists(HARNESS.with_name("extracted.h")), "shadowed header")
    return hashes


def labels(case):
    rule, count, mutations = CASES[case]
    text = HARNESS.read_text()
    assertions = re.findall(rf'"({rule}: [^"]+)"', text)
    entry = "receipt" if rule == "I4" else "check_" + case
    body = unique(text, rf"^(?:static )?void {entry}\([^\n]*\) \{{\n(?:[^\n]*\n)*?^\}}")
    covers = re.findall(r'"(cover: [^"]+)"', body)
    inactive = []
    if rule == "I4":
        if case not in ("group", "initial_group"):
            inactive.append("cover: stale local baseline")
        if case not in ("ack", "group"):
            inactive.append("cover: prior generation with identical body")
    for label in inactive:
        covers.remove(label)
    require(len(set(covers + inactive)) == count + len(inactive) and
            len(covers) == count and
            len(set(assertions)) == len(assertions) > 0 and
            all(m[3] in assertions for m in mutations), "unexpected oracle inventory " + case)
    return assertions, covers, inactive


def check_log(case, status, log, mutation=None):
    rule = CASES[case][0]
    oracles, covers, inactive = labels(case)
    passed = check_output(log, status, covers, oracles, rule, mutation is not None)
    results = re.findall(r"^\[([^\n]+?)\] (?:line \d+ )?(.+): (SUCCESS|FAILURE)$", log, re.M)
    require(len({key for key, _, _ in results}) == len(results) and
            log.strip().endswith("VERIFICATION FAILED") and
            log.count("VERIFICATION FAILED") == 1 and
            not re.search(r"\b(?:timed out|timeout|unknown|inconclusive|aborted)\b", log, re.I),
            "incomplete or duplicate results")
    checks = [label for _, label, _ in results if label.startswith(rule + ": ")]
    require(sorted(checks) == sorted(oracles), "wrong assertions for " + case)
    # The shared ACK harness emits conditional cover assertions for all
    # layouts. A false guard produces SUCCESS, but proves no property.
    observed = [label for _, label, _ in results if label.startswith("cover:")]
    require(sorted(observed) == sorted(covers + inactive), "wrong cover inventory for " + case)
    if mutation is not None:
        failed = {label for _, label, verdict in results if verdict == "FAILURE"}
        require(mutation[3] in failed and failed <= set(covers + oracles),
                "wrong mutant or runtime failure " + case)
    return passed - sum(label.startswith("cover:") and verdict == "SUCCESS"
                        for _, label, verdict in results)


def solve(case, path):
    # Independent of V7's worker count. One private process group, one
    # solver, complete loops and explicit failures on all resource limits.
    cmd = ["cbmc", "-I.", "iris_properties.c", "--function", "check_" + case,
           "--unwind", "257", "--unwinding-assertions", "--slice-formula",
           "--max-field-sensitivity-array-size", "256", "--drop-unused-functions"]
    start = time.monotonic()
    peak = 0
    with (path / "cbmc.log").open("wb") as log:
        opts = dict(cwd=path, stdout=log, stderr=subprocess.STDOUT,
                    env=dict(os.environ, TMPDIR=str(path)))
        if os.name != "posix":
            return run_solver(cmd, timeout=180, **opts), None
        with subprocess.Popen(cmd, start_new_session=True, **opts) as child:
            try:
                while True:
                    remaining = 180 - (time.monotonic() - start)
                    if remaining <= 0:
                        raise subprocess.TimeoutExpired(cmd, 180)
                    try:
                        return child.wait(timeout=min(remaining, 0.5)), peak
                    except subprocess.TimeoutExpired:
                        rows = subprocess.check_output(
                            ["ps", "-Ao", "pgid=,rss="], text=True, timeout=5).splitlines()
                        rss = sum(int(row.split()[1]) for row in rows if row.split()[0] == str(child.pid))
                        peak = max(peak, rss * 1024)
                        require(peak <= 2400 * 1024 * 1024, "Iris solver exceeded 2400 MiB")
            finally:
                if child.poll() is None:
                    try:
                        os.killpg(child.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    child.wait()


def run_one(work, case, prelude, bodies, index, mutation):
    directory = work / case / ("original" if mutation is None else f"mutant-{index}")
    directory.mkdir(parents=True)
    shutil.copyfile(HARNESS, directory / HARNESS.name)
    source = directory / "extracted.h"
    source.write_text(header(prelude, bodies if mutation is None else mutate(bodies, mutation)))
    before = digest(source)
    start = time.monotonic()
    status, peak = solve(case, directory)
    elapsed = round(time.monotonic() - start, 3)
    require(digest(source) == before and digest(directory / HARNESS.name) == PINS["verification/iris_properties.c"],
            "solver inputs changed")
    log = directory / "cbmc.log"
    passed = check_log(case, status, log.read_text(), mutation)
    print("Iris", case, directory.name, f"{elapsed}s", flush=True)
    return dict(header=before, log=digest(log), elapsed=elapsed, sampled_peak_bytes=peak,
                exit=status, passed=passed, mutant_oracle=mutation[3] if mutation else None)


def generate(path):
    subprocess.run(["k", "--stdlib", ".", "-O0", "--no-bce", "--offline", "--locked",
                    "-o", path, "tools/kx_server.k"], cwd=ROOT, check=True, timeout=120)
    return path.read_text()



def negative_checks(prelude, bodies, log):
    # Exercise the result checker with the actual full CBMC transcript.
    # Each damaged case has to fail on its own.
    case = "deadline"
    mutation = CASES[case][2][0]
    oracles, covers, _ = labels(case)
    first = covers[0] + ": FAILURE"
    success = "K signed overflow: SUCCESS"
    require(first in log and success in log, "missing sentinel or auxiliary property")
    checks = [
        lambda: check_log(case, 0, log),
        lambda: check_log(case, 124, log),
        lambda: check_log(case, 10, log + "timeout\n"),
        lambda: check_log(case, 10, "WARNING: missing function\n" + log),
        lambda: check_log(case, 10, log.replace(first, "cover: unexpected: FAILURE")),
        lambda: check_log(case, 10, log.replace(first, "K runtime trap: FAILURE")),
        lambda: check_log(case, 10, log.replace(success, "cover: unexpected: SUCCESS", 1)),
        lambda: check_log(case, 10, log.replace(oracles[0], "missing assertion")),
        lambda: check_log(case, 10, log.split("** Results:")[0]),
        lambda: check_log(case, 10, log, mutation),
        lambda: check_log(case, 10, log + log),
        lambda: mutate(bodies, (mutation[0], "absent", "", mutation[3])),
    ]
    for keyword, replacement in (("t5 = 256;", "t5 = 255;"), ("t9 = slot_g;", "t9 = 0;")):
        altered = mutate(bodies, ("reopen_link", keyword, replacement, ""))
        checks.append(lambda b=altered: header(prelude, b))
    for index, test in enumerate(checks):
        try:
            test()
        except ValueError:
            continue
        raise ValueError(f"negative check {index} unexpectedly passed")
    return len(checks)


def main():
    initial = inputs()
    base = ROOT / "build/verification-iris"
    base.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="run.", dir=base))
    print("Iris logs:", work, flush=True)
    code = generate(work / "server.c")
    prelude, bodies = extract(code)
    expected = hashlib.sha256(header(prelude, bodies).encode()).hexdigest()
    require(expected == HEADER_SHA, "unreviewed generated Iris code: " + expected)
    results = {}
    for case, (rule, count, mutations) in CASES.items():
        original = run_one(work, case, prelude, bodies, 0, None)
        caught = [run_one(work, case, prelude, bodies, i, mutation)
                  for i, mutation in enumerate(mutations, 1)]
        _, witnesses, inactive = labels(case)
        results[case] = dict(rule=rule, witnesses=witnesses, inactive_covers=inactive,
                             original=original, mutants=caught)
    require(generate(work / "server.c") == code and initial == inputs(), "Iris inputs changed")
    negative = negative_checks(prelude, bodies, (work / "deadline/original/cbmc.log").read_text())
    totals = dict(properties=sum(row["original"]["passed"] for row in results.values()),
                  witnesses=sum(len(row["witnesses"]) for row in results.values()),
                  inactive_covers=sum(len(row["inactive_covers"]) for row in results.values()),
                  mutants=sum(len(row["mutants"]) for row in results.values()),
                  negative_checks=negative, cases=len(results), generated_functions=len(bodies))
    (work / "results.json").write_text(json.dumps(dict(inputs=initial, server=digest(work / "server.c"),
        cases=results, totals=totals), sort_keys=True, indent=2) + "\n")
    print("Iris PASS", json.dumps(totals, sort_keys=True), flush=True)


if __name__ == "__main__":
    main()
