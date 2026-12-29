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

# A fixed, independent tree. Never derive the allowlist from HEAD or from
# the checkout being verified. V7 still owns the models, oracles and counts.
REVIEW = "4180418ddd2f5f22ca5a0c086a75e7811d0460f4"
REVIEWED = {
    "engine/domain/mesh_obj.k": "11c6b34516f8a1ae285fd0f66698a4d4b31416a0b138ede8c0c4999b75174608",
    "engine/domain/gltf.k": "6d76888c5a7269f82db560c78bea8b98b8f704760c3f1608d4dae5c4ea17cd69",
    # recv reserves one byte past MAX_PACKET in both OS receive modes,
    # rejects lengths outside 24..1200 and clears all outputs on failure.
    "engine/infrastructure/udp_transport.k": "bc000fee56e859392b581f4c4a4fd2e2be5eb0c5eb6661228936688722f2d697",
    # init embeds surface gradients in the PBR pipeline and contact-shadow
    # functions in the deferred pipeline. The managed front-to-back order
    # is confined to the visible box upload after the shadow draws.
    # Managed material init and single-layer upload reduce stored RGBA8
    # codes into a separate scratch texture before copying each mip.
    "engine/application/render3d.k": "cb416194233fbcdb6beef312a26a1a84d8513aa5bd288b1ef303695cdc4d3db7",
}
HELPERS = {
    # Pin shader modules in addition to the 26 historical source files.
    # GPU tests cover material mips, vertex AO, camera noise and the
    # format-dependent output transfer. These are outside the models.
    "engine/application/shaders_texgen.k": "f805d8858368da4dc0794d367fe1a32adb5241833b6a15ae20ed0999451d69f0",
    "engine/application/shaders_env.k": "d31ea10e26ff8986a3a02392da6190fa22835724eaef5f0c41224d8b817fa51e",
    "engine/application/shaders_post.k": "5341df9e4d72038a35c597b2bdac3e17b5acf6f1f04b5e60102478f131a1d679",
    "engine/application/shaders_pbr.k": "0634adb249f5565bd47798e19a3f2d6b6d2e9e80fe6717120c11b0bc52853b1e",
    "verification/current-v7-bmc.py": "77214edbd138875e4381f360dd6564adb5988c27263a1d4a9ab5c8d63e4572df",
    "verification/current-v7-tlc.py": "73c85c280eea2ee0286382b16af83f16a7c6df31d8ef8923245ec387cc827647",
    "verification/current-v7-udp.k": "ebba1bbf259385307ad315dfc7b368a4eaa6530254bd36fccaed8c330cc76990",
    "verification/current_bmc.py": "84ee36147cf31b9d54a5aea278d8a889ca383aeff40d2c85ba6cdf917b6e9e2c",
    "verification/audit_sources.py": "6fd07cfcd6795416116fc1d44130720dc8a93c760e835011d81fbc21d1aa0f72",
    "verification/udp_probe.k": "441c0d5325ad61ca0294e852487fb8d8a6ef74450f2ae5e03e1401a16176e2e6",
    "verification/udp_properties.c": "d667eb4bbd60cc900641a93f6277e6b371ad17a74ea10f3ae0e8d599b4fe918f",
    "verification/verify_udp.py": "da385549a41baadab42b7931027c65a326f48d6bc1064a3af443bc69043c3489",
}
# These old ranges are no longer verbatim. Resolve each to full declarations,
# retaining the historical reference and explicitly reporting the different bytes.
CHANGED = {
    "PrimeBarrel": "apply_damage",
    "BreakWeld": "mark_weld_broken",
    "CommitEvent": "commit",
    "ResetEpoch": "main",
    "doubleRelease": "release",
    "ResizeOrReset": "ensure_targets",
    "staleDeref": "validate_slot_gen",
    "AccessHandle": "validate_slot_gen",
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
    # Compare every regular blob and the exact directory inventory, including
    # newer models outside the V7 TLC plan. Unknown or indirect inputs fail.
    inventory = {}
    for row in git("ls-tree", "-r", REVIEW, "--", "bmc", "specs/tla").decode().splitlines():
        meta, name = row.split("\t", 1)
        mode, kind, blob = meta.split()
        require(mode in ("100644", "100755") and kind == "blob", "indirect archive entry: " + name)
        inventory[name] = blob
    require(sum(p.startswith("specs/tla/") for p in inventory) == 279, "invalid TLA+ inventory")
    for p, raw in proofs.items():
        if p in drifted:
            exact(p, read(p), sha(git("cat-file", "blob", REVIEW + ":" + p)))
            continue
        exact(p, read(p), sha(raw))
    # The archived harnesses use #include "extracted.h". In-source shadow files
    # would take priority over the freshly generated header passed via -I.
    for base in ("bmc", "specs/tla"):
        present = {str(f.relative_to(ROOT)) for f in (ROOT / base).rglob("*")
                   if (f.is_file() or f.is_symlink()) and "__pycache__" not in f.parts}
        expected = {p for p in inventory if p.startswith(base + "/")}
        require(present == expected, f"{base}: missing={sorted(expected-present)} extra={sorted(present-expected)}")
        for p in sorted(present):
            data = read(p)
            oid = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
            require(oid == inventory[p], "modified proof input: " + p)
    require(not os.path.lexists(ROOT / "verification/extracted.h"), "shadowed UDP header")
    tree = ast.parse(proofs["verification/verify.py"])
    values = {n.targets[0].id: ast.literal_eval(n.value) for n in ast.walk(tree)
              if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name)
              and n.targets[0].id in ("SYNC", "verified_sources")}
    files = values["verified_sources"]
    require(values["SYNC"] == SYNC and len(set(files)) == len(files) == 26, "unexpected V7 source manifest")
    old = {p: git("cat-file", "blob", SYNC + ":" + p) for p in files}
    new = {p: read(p) for p in files}
    baseline = {p: git("cat-file", "blob", REVIEW + ":" + p) for p in files}
    expected = {p: REVIEWED.get(p, sha(baseline[p])) for p in files}
    for p in files:
        exact(p, new[p], expected[p])
    require({p for p in files if baseline[p] != new[p]} == set(REVIEWED), "changed source set mismatch")
    targets = RULES + [
        ("scene_tree", "validate_slot_gen", ""),
        ("nav3d", "layer_cell_index", "MAX_CELLS MAX_LAYERS"),
        ("audio_bus", "can_route_bus", "MAX_BUSES"),
        ("undo_redo", "step_cursor", "MAX_HISTORY OP_COMMIT OP_CLEAR OP_UNDO OP_REDO"),
        ("nav3d", "layer_mask_allows", ""),
        ("world_ir", "parse_process_mode_code", ""),
    ]
    # R2: the sole approved change to the archived parser is checking the
    # accumulated value after each digit, including the final one. Verify it
    # independently of the file digest and keep all other declarations pinned.
    obj = "engine/domain/mesh_obj.k"
    guard = b"        if val > MAX_INDEX_VAL { return -1; }\n"
    digit = b"        val = val * 10 + (c - '0');\n"
    require(baseline[obj].count(guard + digit) == 1, "missing reviewed R2 guard")
    baseline[obj] = baseline[obj].replace(guard + digit, digit + guard)
    require(new[obj] == baseline[obj], "unexpected R2 parser change")
    # The parsers now delegate validation to checked helpers. Their current
    # declarations and full files must match REVIEW and CBMC extracts the
    # actual calls, including precondition traps.
    refactored = {"mesh_obj.parse_face_index", "mesh_obj.MAX_INDEX_VAL",
                  "net_sync.valid_event", "net_udp.decode_header",
                  "scene_tree.validate_slot_gen", "undo_redo.step_cursor"}
    observed = set()
    symbols = []
    for i, (module, name, deps) in enumerate(targets, 1):
        path = f"engine/domain/{module}.k"
        for key in [name, *deps.split()]:
            row = symbol(path, key, old, new)
            if row["status"] != "same":
                require(row["status"] == "changed" and symbol(path, key, baseline, new)["status"] == "same",
                        f"changed R{min(13, i)} declaration: {module}.{key}")
                observed.add(f"{module}.{key}")
            symbols.append(dict(row, rule=min(13, i), path=path, target=key == name))
    require(observed == refactored, "unexpected declaration changes")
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
                if key == "CommitEvent" and p.endswith("breach_server.k"):
                    names = ["main"]
            elif status == "moved":
                require(len(hits) == 1, "ambiguous moved anchor")
                # Some anchors describe a branch within a function.
                owners = re.findall(rb"^fn (\w+)\(", b"".join(current[:hits[0]]), re.M)
                require(owners, "unbound moved anchor: " + key)
                names = [owners[-1].decode()]
            bindings = []
            for fn in names:
                body, line = declaration(new[p], fn)
                prior = declaration(old[p], fn)
                bindings.append(dict(name=fn, lines=[line, line+len(body.splitlines())-1],
                                     same_body=bool(prior and prior[0] == body), sha256=sha(body)))
            refs.append(dict(spec=spec, anchor=key, path=p, source_lines=[start, end], status=status,
                             current_matches=hits, bindings=bindings))
    summary = Counter(item["status"] for item in refs)
    require(summary == {"same": 30, "moved": 46, "changed": 17} and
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
    return dict(source=SYNC, archive=PROOFS, source_files=expected, review=REVIEW, inventory=inventory,
                reviewed_changes=sorted(p for p in files if old[p] != new[p]),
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
    # Prefer explicit toolchain selections. macOS ships a java launcher stub.
    kani_bin = Path.home() / ".kani/kani-0.68.0/bin"
    if not shutil.which("kissat") and (kani_bin / "kissat").is_file():
        os.environ["PATH"] += os.pathsep + str(kani_bin)
    jdk = Path("/opt/homebrew/opt/openjdk@21/bin/java")
    if sys.platform == "darwin" and jdk.is_file():
        os.environ.setdefault("JAVA", str(jdk))
    tools = {}
    for tool, version in (("k", "k v0.9.3 "), ("cbmc", "6.11.0 "), ("kissat", "4.0.1")):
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
    require(summary == dict(rules=13, covers=76, instances=18, instance_covers=105, mutants_caught=18),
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
    print("PASS current V7: 13 rules, 76/76 covers, 18 generated instances, 18/18 mutants.")
    print("PASS UDP: 3 additional CBMC checks and 3/3 mutants. TLC: 14 configs, 25/25 mutants.")
    print("Historical gate not run. TLC checks archived abstractions, not K implementation equivalence.")
    print("Results:", output / "results.json")


if __name__ == "__main__":
    main()
