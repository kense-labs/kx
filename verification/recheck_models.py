"""Replay archived TLC models and mutations, without claiming current K anchoring."""

import argparse
import ast
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = "0bbeacdc6b9cfc3951bf492d428aba8340ecdf21"
TLA_JAR = "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"


def require(check, reason):
    if not check:
        raise ValueError(reason)


def archived(name):
    raw = subprocess.check_output(["git", "show", f"{ARCHIVE}:{name}"], cwd=ROOT)
    require(raw == (ROOT / name).read_bytes(), "changed model or proof input: " + name)
    return raw


def plan():
    # Read data only. No importing, rewriting or executing the historical verifier.
    tree = ast.parse(archived("verification/verify.py"))
    fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "verify_tla")
    targets = {n.targets[0].id: ast.literal_eval(n.value) for n in fn.body if isinstance(n, ast.Assign)}
    specs = [(spec, cfg, None) for spec, configs in targets["specs"] for cfg in configs]
    mutants = [(spec, cfg, (line, old, new, inv)) for spec, cfg, line, old, new, inv in targets["mutants"]]
    require(len(specs) == 8 and len(mutants) == 15, "unexpected model count")
    return sorted(specs, key=lambda x: "SyncLarger" not in x[1]) + mutants


def execute(case, work, java, jar):
    spec, cfg, mutation = case
    config = Path(cfg)
    dest = work / (config.stem if not mutation else "mutant-" + mutation[3])
    dest.mkdir()
    raw = archived(spec)
    params = archived(cfg)
    manifest = archived(str(config.with_suffix(".frozen"))).decode()
    row = dict(spec=spec, config=cfg, model_sha256=hashlib.sha256(raw).hexdigest(),
               config_sha256=hashlib.sha256(params).hexdigest())
    if mutation:
        number, old, new, invariant = mutation
        lines = raw.decode().splitlines(keepends=True)
        require(lines[number - 1].count(old) == 1, "mutation target missing")
        lines[number - 1] = lines[number - 1].replace(old, new)
        raw = "".join(lines).encode()
        row.update(invariant=invariant, line=number, mutant_sha256=hashlib.sha256(raw).hexdigest())
    (dest / Path(spec).name).write_bytes(raw)
    (dest / config.name).write_bytes(params)
    cmd = [
        java, "-XX:+UseParallelGC", "-Xmx1400m", f"-Djava.io.tmpdir={dest}",
        "-cp", jar, "tlc2.TLC", "-workers", "1", "-fp", "0", "-seed", "42",
        "-coverage", "1", "-config", config.name, Path(spec).name,
    ]
    with (dest / "tlc.log").open("wb") as log:
        code = subprocess.run(cmd, cwd=dest, stdout=log, stderr=subprocess.STDOUT, timeout=600).returncode
    log = (dest / "tlc.log").read_text()
    if mutation:
        require(code != 0 and f"Invariant {invariant} is violated." in log, "missed " + invariant)
        row["caught"] = True
    else:
        require(code == 0 and "Model checking completed. No error has been found." in log, str(dest))
        counts = re.findall(r"(\d+) states generated, (\d+) distinct states found, (\d+) states left on queue\.", log)
        require(len(counts) == 1 and int(counts[0][2]) == 0, "incomplete state graph")
        row["generated"], row["distinct"], row["pending"] = map(int, counts[0])
        row["depth"] = int(re.search(r"depth of the complete state graph search is (\d+)", log)[1])
        enabled = {k: int(v) for k, v in re.findall(r"^<(\w+) line .+?>: \d+:(\d+)$", log, re.M)}
        require(all(enabled.get(a) for a in re.findall(r"^action (\w+)$", manifest, re.M)),
                "unreached archived action")
        row["enabled"] = enabled
        row["invariants"] = re.findall(r"^inv \w+ (\w+)$", manifest, re.M)
        require(row["invariants"] and all(f"<{inv} line" in log for inv in row["invariants"]),
                "missing invariant coverage")
    print(dest.name, "ok", flush=True)
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--jar", type=Path, required=True)
    p.add_argument("--java", default=os.environ.get("JAVA", "java"))
    p.add_argument("--jobs", type=int, default=3)
    a = p.parse_args()
    java = str(Path(shutil.which(a.java) or a.java).resolve(strict=True))
    jar = a.jar.resolve(strict=True)
    require(hashlib.sha256(jar.read_bytes()).hexdigest() == TLA_JAR, "unexpected TLC 1.7.4 binary")
    cases = plan()
    work = a.out.resolve()
    work.mkdir(parents=True)
    with ThreadPoolExecutor(a.jobs) as pool:
        checks = list(pool.map(lambda case: execute(case, work, java, jar), cases))
    report = dict(scope="archived_models_only", historical_gate_run=False, current_anchors_checked=False,
                  archive=ARCHIVE, jar_sha256=TLA_JAR,
                  java=subprocess.check_output([java, "-version"], stderr=subprocess.STDOUT, text=True).strip(),
                  checks=checks)
    (work / "results.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
