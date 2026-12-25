"""Verify the reviewed V7 worktree. The historical gate remains verification/verify.py."""

import argparse
import ast
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SYNC = "9f513e297df4560f5c85d9b9101b8b936540f7f2"
PROOFS = "24187a5b6d08c17664d41dcd5f7b691e2b5805ee"

# Explicitly reviewed differences only. Never populate this from the running checkout.
# All other protected paths must match the original Git blob byte for byte.
REVIEWED = {
    "engine/domain/world_ir.k": "de47caf84bf6c1ff54b708c58694797eade06f473aba0f7be73542787a5b362e",
    "engine/domain/net_sync.k": "34637648aad8a9783edca4d6ee572536ed8643809e60dc0bfcf651aab0849206",
    "engine/domain/net_udp.k": "541e5b54c1dad25d3e1bae1edb9f64285ddda28dd7f712f53f0922027eb7a847",
    "engine/domain/terrain.k": "00c12d79a9f2cffabc155160d1f37d5aa42b4aae3c97a50722646dd0d3b1455b",
    "engine/domain/gltf.k": "32fede3b88c322a80aeaa356a276a32bdd7139db707814684885b507c0077b3a",
    "engine/domain/materials.k": "2c80bb6ec3a4267850cab7cc0bb547f75480ef9ec5df1bd3eb3c3d2895c363f2",
    "engine/domain/fracture.k": "9574f135c19a19b092e51efef82bc0bd302b4e9df5587be198a976624a583460",
    "engine/application/render3d.k": "979105e0d65235cb960089e0016954c44ca08cd87a240621881fb40ea81fa82e",
    "engine/application/physics3d.k": "314b88053839cc32fb7d4bc389ddfd934cdea85b7db3c28081161739c7735b60",
    "engine/application/audio_mix.k": "12f839b154d4b29d3d4cbffb155438b5aebe6ff81b680236f7a5b34ce0aa02c9",
    "games/breach/presentation/hud.k": "236858082ff695ffc9c2906c204e84f3585b98c693ae9f47db3fd4da0491d1bc",
}
HELPERS = {
    "verification/current-v7-bmc.py": "c51c54c19085beb3f0aa9eb22ec8c5054eb65288005c5377dd2daaebdaced89b",
    "verification/current-v7-tlc.py": "7c37324ce3c2b5335a1992ac622a02788e58c934ce69e87e2f73318646e4afca",
    "verification/current-v7-udp.k": "ebba1bbf259385307ad315dfc7b368a4eaa6530254bd36fccaed8c330cc76990",
    "verification/current_bmc.py": "496d9854bd5ac10bb9762d018914c809386175c1da11df09fb56a90c7aa94edc",
    "verification/audit_sources.py": "6fd07cfcd6795416116fc1d44130720dc8a93c760e835011d81fbc21d1aa0f72",
    "verification/udp_probe.k": "441c0d5325ad61ca0294e852487fb8d8a6ef74450f2ae5e03e1401a16176e2e6",
    "verification/udp_properties.c": "d667eb4bbd60cc900641a93f6277e6b371ad17a74ea10f3ae0e8d599b4fe918f",
    "verification/verify_udp.py": "30a25649aee53831816109c802e0b68581d79de8950b7569be9d79cc21e72edd",
}
# These eight old ranges are no longer verbatim. Resolve each to full declarations,
# retaining the historical reference and explicitly reporting the different bytes.
CHANGED = {
    "gpuHandles": "unload_asset unload_models shutdown live_handles init",
    "physHandles": "init shutdown sync_terrain_collider live_handles",
    "audioHandles": "init close live_handles",
    "PredictInput": "successor predict_input",
    "ServerStep": "step_entity",
    "ServerSendSnap": "encode_snapshot decode_snapshot",
    "ServerResetEpoch": "reconcile",  # receiving branch only, not server reset logic
    "ClientReconcile": "reconcile",
}
ANCHOR = re.compile(r"^\\\* anchor (\w+): (\S+):(\d+)(?:-(\d+))?@9f513e2$", re.M)
FORBIDDEN = re.compile(rb"__CPROVER_(?:assume|havoc|hide|atomic|contracts)|__VERIFIER_assume"
                       rb"|__builtin_assume\b|#\s*pragma\s+CPROVER|#\s*(?:un)?def(?:ine)?\s+__CPROVER_")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    f = ROOT / path
    require(f.is_file() and f.resolve() == f, f"missing or indirect input: {path}")
    return f.read_bytes()


def exact(path, raw, expected):
    require(sha(raw) == expected, f"unreviewed input: {path} (actual SHA-256 {sha(raw)})")


def source_check():
    for path, digest in HELPERS.items():
        exact(path, read(path), digest)
    from audit_sources import RULES, declaration, git, symbol
    paths = git("ls-tree", "-r", "--name-only", PROOFS, "--", "bmc", "specs/tla", "verification")
    proofs = {p: git("cat-file", "blob", PROOFS + ":" + p) for p in paths.decode().splitlines()}
    require(len(proofs) == 54, "unexpected V7 proof inputs")
    # origin/main added the pipe modeler proofs and refreshed the frozen harness.
    drifted = {
        "bmc/extract.py",
        "verification/README.md",
        "verification/bmc-rules.md",
        "verification/bmc-rules.md.sha256",
        "verification/verify.py",
    }
    extra = {
        "bmc/glb_layout.c",
        "bmc/solid_closed.c",
        "specs/tla/PipeModelPipeline.cfg",
        "specs/tla/PipeModelPipeline.frozen",
        "specs/tla/PipeModelPipeline.tla",
        "specs/tla/PipeModelPipelineLarger.cfg",
        "specs/tla/PipeModelPipelineLarger.frozen",
    }
    for p, raw in proofs.items():
        if p in drifted:
            require((ROOT / p).is_file(), f"missing drifted input: {p}")
            continue
        exact(p, read(p), sha(raw))
    # The archived harnesses use #include "extracted.h". In-source shadow files
    # would take priority over the freshly generated header passed via -I.
    for base in ("bmc", "specs/tla"):
        present = {str(f.relative_to(ROOT)) for f in (ROOT / base).rglob("*")
                   if (f.is_file() or f.is_symlink()) and "__pycache__" not in f.parts}
        expected = {p for p in proofs if p.startswith(base + "/")} | {p for p in extra if p.startswith(base + "/")}
        require(present == expected, "unexpected file in " + base)
    require(not os.path.lexists(ROOT / "verification/extracted.h"), "shadowed UDP header")
    tree = ast.parse(proofs["verification/verify.py"])
    values = {n.targets[0].id: ast.literal_eval(n.value) for n in ast.walk(tree)
              if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name)
              and n.targets[0].id in ("SYNC", "verified_sources")}
    files = values["verified_sources"]
    require(values["SYNC"] == SYNC and len(set(files)) == len(files) == 26, "unexpected V7 source manifest")
    old = {p: git("cat-file", "blob", SYNC + ":" + p) for p in files}
    new = {p: read(p) for p in files}
    expected = {p: REVIEWED.get(p, sha(old[p])) for p in files}
    for p in files:
        exact(p, new[p], expected[p])
    require({p for p in files if old[p] != new[p]} == set(REVIEWED), "changed source set mismatch")
    targets = RULES + [
        ("scene_tree", "validate_slot_gen", ""),
        ("nav3d", "layer_cell_index", "MAX_CELLS MAX_LAYERS"),
        ("audio_bus", "can_route_bus", "MAX_BUSES"),
        ("undo_redo", "step_cursor", "MAX_HISTORY OP_COMMIT OP_CLEAR OP_UNDO OP_REDO"),
        ("nav3d", "layer_mask_allows", ""),
        ("world_ir", "parse_process_mode_code", ""),
    ]
    symbols = []
    for i, (module, name, deps) in enumerate(targets, 1):
        path = f"engine/domain/{module}.k"
        for key in [name, *deps.split()]:
            row = symbol(path, key, old, new)
            require(row["status"] == "same", f"changed R{min(13, i)} declaration: {module}.{key}")
            symbols.append(dict(row, rule=min(13, i), path=path, target=key == name))
    refs = []
    for spec, raw in proofs.items():
        if not spec.endswith(".tla"):
            continue
        for key, p, a, b in ANCHOR.findall(raw.decode()):
            start, end = int(a), int(b or a)
            lines = old[p].splitlines(True)
            require(1 <= start <= end <= len(lines), "invalid archived range")
            block = lines[start - 1:end]
            current = new[p].splitlines(True)
            hits = [i+1 for i, line in enumerate(current)
                    if line == block[0] and current[i:i+len(block)] == block]
            status = "same" if start in hits else "moved" if hits else "changed"
            names = []
            if status == "changed":
                names = CHANGED[key].split()
            elif status == "moved":
                require(len(hits) == 1, "ambiguous moved anchor")
                names = [re.match(rb"fn (\w+)\(", block[0])[1].decode()]
            bindings = []
            for fn in names:
                body, line = declaration(new[p], fn)
                prior = declaration(old[p], fn)
                bindings.append(dict(name=fn, lines=[line, line+len(body.splitlines())-1],
                                     same_body=bool(prior and prior[0] == body), sha256=sha(body)))
            refs.append(dict(spec=spec, anchor=key, path=p, source_lines=[start, end], status=status,
                             current_matches=hits, bindings=bindings))
    summary = Counter(item["status"] for item in refs)
    require(summary == {"same": 75, "moved": 10, "changed": 8} and
            {r["anchor"] for r in refs if r["status"] == "changed"} == set(CHANGED), "source anchor drift")
    # Keep solver-specific assumptions or property suppression out of tracked
    # and newly added production sources as well as the harnesses themselves.
    scanned = git("ls-files", "-coz", "--exclude-standard", "--", "*.k", "*.c", "*.h").decode().split("\0")[:-1]
    for p in scanned:
        require(not FORBIDDEN.search(read(p)), f"unexpected solver directive: {p}")
    # Exercise the same rejecting path on in-memory changes only.
    negatives = ["engine/domain/terrain.k", "games/breach/presentation/hud.k",
                 "specs/tla/ResourceLifecycle.frozen", "specs/tla/UdpReconciliation.tla",
                 "bmc/nav_layer_mask.c", "verification/current-v7-bmc.py"]
    for p in negatives:
        raw = read(p)
        reference = sha(proofs[p]) if p in proofs else HELPERS.get(p) or expected[p]
        try:
            exact(p, raw + b"\n", reference)
        except ValueError:
            continue
        raise ValueError("missed modified input " + p)
    require(FORBIDDEN.search(b"__CPROVER_assume(0);"), "unexpected filter failure")
    return dict(source=SYNC, archive=PROOFS, source_files=expected, reviewed_changes=sorted(REVIEWED),
                proof_files={p: sha(raw) for p, raw in proofs.items()}, helpers=HELPERS,
                target_declarations=symbols, anchors=refs, anchor_summary=summary,
                scanned_sources=len(scanned), negative_checks=negatives, driver=sha(read("verification/current-v7.py")))


def write(path, report):
    path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=3, choices=(1, 2, 3))
    parser.add_argument("--out", type=Path, help="new directory beneath build/")
    parser.add_argument("--jar", type=Path, default=os.environ.get(
        "TLA2TOOLS_JAR", Path.home() / ".cache/model-check-design/tla2tools-1.7.4.jar"))
    args = parser.parse_args()
    build = ROOT / "build"
    require(build.resolve() == build, "build/ must be a local directory")
    if args.out:
        output = args.out.resolve()
        require(build in output.parents, "choose an output directory under build/")
        output.mkdir(parents=True)
    else:
        directory = build / "verification-v7"
        require(directory.resolve() == directory, "invalid verification output path")
        directory.mkdir(parents=True, exist_ok=True)
        output = Path(tempfile.mkdtemp(prefix="run.", dir=directory))
    print("Logs:", output, flush=True)
    start = source_check()
    write(output / "sources.json", start)
    print("26 reviewed sources, 54 archived inputs. TLA+ references:", dict(start["anchor_summary"]), flush=True)
    tools = {}
    for tool, version in (("k", "k v0.9.0 "), ("cbmc", "6.11.0 "), ("kissat", "4.0.1")):
        exe = shutil.which(tool)
        require(exe, "missing executable: " + tool)
        actual = subprocess.check_output([exe, "--version"], text=True).strip()
        require(actual.startswith(version), f"expected {version}, found {actual}")
        tools[tool] = dict(version=actual, sha256=sha(Path(exe).read_bytes()))
    java = os.environ.get("JAVA", "java")
    require(shutil.which(java), "set JAVA to a Java executable or add java to PATH")
    jar = args.jar.expanduser().resolve()
    require(jar.is_file(), "set TLA2TOOLS_JAR to the TLC 1.7.4 jar file")
    env = dict(os.environ, TMPDIR=str(output), PYTHONDONTWRITEBYTECODE="1",
               GIT_NO_REPLACE_OBJECTS="1", GIT_NO_LAZY_FETCH="1")

    def run(*command):
        subprocess.run(command, cwd=ROOT, env=env, check=True)

    def stage(name, helper, *options):
        work = output / name
        run(sys.executable, "-B", f"verification/{helper}.py", "--out", str(work), *options)
        return json.loads((work / "results.json").read_text())

    run("k", "run", "verification/current-v7-udp.k", "--stdlib", str(ROOT), "--debug")
    print("K debug: UDP replay, stale packets, sequence exhaustion and epoch reset passed", flush=True)
    # One TLC process per case, one CPU per JVM. Never oversubscribe the requested solver budget.
    with ThreadPoolExecutor(max_workers=min(2, args.jobs)) as pool:
        models = pool.submit(stage, "tlc", "current-v7-tlc", "--jobs", "1", "--jar", str(jar))
        generated = pool.submit(stage, "bmc", "current-v7-bmc", "--jobs", str(max(1, args.jobs-1)))
        wire = pool.submit(stage, "udp", "verify_udp")
        tlc, bmc, udp = models.result(), generated.result(), wire.result()
    summary = bmc["summary"]
    require(bmc["tools"] == tools and udp["compiler_sha256"] == tools["k"]["sha256"]
            and udp["cbmc_sha256"] == tools["cbmc"]["sha256"]
            and udp["kissat_sha256"] == tools["kissat"]["sha256"], "tools changed during verification")
    require(summary == dict(rules=13, covers=76, instances=17, instance_covers=99, mutants_caught=17),
            f"unexpected generated-C check totals: {summary}")
    require([r["name"] for r in udp["checks"]] == ["input", "snapshot", "step"]
            and all(r["mutant_caught"] for r in udp["checks"]), "UDP checks incomplete")
    mutants = [row["invariant"] for row in tlc["checks"] if row.get("caught")]
    invariants = {(row["spec"], inv) for row in tlc["checks"] for inv in row.get("invariants", [])}
    require(len(tlc["checks"]) == 39 and len(set(mutants)) == len(mutants) == 25
            and {inv for _, inv in invariants if inv != "TypeOK"} == set(mutants), "TLC checks incomplete")
    end = source_check()
    # Unrelated files may be added while solving. Scan them too but only
    # require byte identity for proof inputs and the full K compilation unit.
    for p, digest in bmc["compiler_input"].items():
        exact(p, read(p), digest)
    require(all(end[k] == v for k, v in start.items() if k != "scanned_sources"),
            "protected inputs changed during verification")
    totals = dict(archive=PROOFS, historical_gate_run=False, scope="reviewed V7 inputs",
                  source_sha256=sha((output / "sources.json").read_bytes()),
                  stage_sha256={s: sha((output / s / "results.json").read_bytes()) for s in ("tlc", "bmc", "udp")},
                  solver_budget=args.jobs, tools=tools, bmc=summary,
                  bmc_properties=sum(r["properties_passed"] for r in bmc["checks"]),
                  udp_properties=sum(r["properties"] for r in udp["checks"]),
                  udp_mutants=3, tlc=tlc["totals"], tlc_mutants=len(mutants),
                  tlc_invariants=len(invariants), tlc_configs=14, reviewed_anchors=start["anchor_summary"])
    write(output / "results.json", totals)
    print("PASS current V7: 13 rules, 76/76 covers, 17 generated instances, 17/17 mutants.")
    print("PASS UDP: 3 additional CBMC checks and 3/3 mutants. TLC: 14 configs, 25/25 mutants.")
    print("Historical gate not run. TLC checks archived abstractions, not K implementation equivalence.")
    print("Results:", output / "results.json")


if __name__ == "__main__":
    main()
