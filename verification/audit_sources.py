"""Compare working files to the frozen source and proof manifests, without executing either."""

import argparse
import ast
import hashlib
import json
import os
import re
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = "10ef572d2bd890c308e3a69b28357866c80bd528"
PROOFS = "0bbeacdc6b9cfc3951bf492d428aba8340ecdf21"
# R1 through R8, in the order used by the frozen bmc-rules.md.
# Named K-level dependencies only (constants, record layouts and helpers).
RULES = [
    ("terrain", "cell_index", "GRID"),
    ("mesh_obj", "parse_face_index", "MAX_INDEX_VAL"),
    ("net_sync", "parse_i64_field", ""),
    ("net_sync", "valid_event", "Event EVT_RIFLE EVT_RESET MAX_COORD_MM"),
    ("gltf", "parse_u32_token", "MAX_U32_VAL"),
    (
        "net_udp",
        "decode_header",
        "Header read_u32_le HEADER_BYTES MAX_PACKET MAGIC PROTO_VER PKT_INPUT PKT_ACK_ONLY",
    ),
    (
        "gltf",
        "parse_glb_header",
        "GlbHeader read_u32_le GLB_MAX_BYTES GLB_MAGIC GLB_VER GLB_CHUNK_JSON GLB_CHUNK_BIN",
    ),
    (
        "culling",
        "select_lod",
        "MAX_HYS_MM THRESH_01_MM THRESH_12_MM THRESH_23_MM LOD_ULTRA LOD_HIGH LOD_MEDIUM LOD_FAR",
    ),
]
ANCHOR = re.compile(r"^\\\* anchor (\w+): (\S+):([0-9]+)(?:-([0-9]+))?@10ef572$", re.MULTILINE)


def git(*args):
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1")
    result = subprocess.run(
        ["git", *args], cwd=ROOT, env=env, capture_output=True, check=False, timeout=15
    )
    if result.returncode:
        raise ValueError(
            "Cannot read pinned history. Use a full Git clone. "
            + result.stderr.decode(errors="replace").strip()
        )
    return result.stdout


def baseline():
    paths = (
        git(
            "ls-tree",
            "-r",
            "--name-only",
            PROOFS,
            "--",
            "bmc",
            "specs/tla",
            "verification/verify.py",
            "verification/bmc-rules.md",
            "verification/bmc-rules.md.sha256",
        )
        .decode()
        .splitlines()
    )
    proofs = {p: git("cat-file", "blob", PROOFS + ":" + p) for p in paths}
    tree = ast.parse(proofs["verification/verify.py"])
    values = {
        node.targets[0].id: node.value
        for node in ast.walk(tree)
        if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
    }
    files = ast.literal_eval(values["verified_sources"])
    if (
        len(files) != 19
        or len(set(files)) != 19
        or ast.literal_eval(values["SYNC"]) != SOURCE
        or len(proofs) != 32
    ):
        raise ValueError("Unexpected proof manifest")
    sources = {p: git("cat-file", "blob", SOURCE + ":" + p) for p in files}
    return sources, proofs


def file_diff(path, old, new):
    result = {
        "path": path,
        "status": "same" if old == new else "changed",
        "source_sha256": hashlib.sha256(old).hexdigest(),
    }
    if old != new:
        result["current_sha256"] = hashlib.sha256(new).hexdigest()
    return result


def anchors(proofs, old, new):
    for spec, data in proofs.items():
        if not spec.endswith(".tla"):
            continue
        for name, path, a, b in ANCHOR.findall(data.decode()):
            first, last = int(a), int(b or a)
            prior = old[path].splitlines(True)
            current = new[path].splitlines(True)
            if not 1 <= first <= last <= len(prior):
                raise ValueError("Invalid frozen line range")
            block = prior[first - 1 : last]
            hits = [
                i + 1
                for i, line in enumerate(current)
                if line == block[0] and current[i : i + len(block)] == block
            ]
            if first in hits:
                status = "same"
            elif len(hits) == 1:
                status = "moved"
            else:
                status = "ambiguous" if hits else "changed"
            yield {
                "spec": spec,
                "name": name,
                "path": path,
                "source_lines": [first, last],
                "status": status,
                "current_starts": hits,
            }


def declaration(text, name):
    # These pinned declarations are one-line constants or multiline blocks
    # ending at column one. Preserve all bytes including the last newline.
    pattern = rb"^(fn|struct|let) " + name.encode() + rb"\b"
    hits = list(re.finditer(pattern, text, re.MULTILINE))
    if len(hits) != 1:
        return None
    match = hits[0]
    pos = match.start()
    if match[1] != b"let":
        end = re.search(rb"^}\r?$", text[pos:], re.MULTILINE)
        if not end:
            return None
        pos += end.end()
    newline = text.find(b"\n", pos)
    stop = len(text) if newline < 0 else newline + 1
    line = text.count(b"\n", 0, match.start()) + 1
    return text[match.start() : stop], line


def symbol(path, name, old, new):
    source = declaration(old[path], name)
    if not source:
        raise ValueError("Missing frozen symbol " + path + " " + name)
    current = declaration(new[path], name)
    result = {"name": name, "source_line": source[1]}
    if not current:
        return dict(result, status="unresolved")
    return dict(result, current_line=current[1], status="same" if source[0] == current[0] else "changed")


def audit(root, sources, proofs):
    current = {}
    for p in [*sources, *proofs]:
        f = root / p
        if not f.is_file() or f.resolve() != f:
            raise ValueError("Missing or indirect input: " + p)
        current[p] = f.read_bytes()
    files = [file_diff(p, v, current[p]) for p, v in sources.items()]
    support = [file_diff(p, v, current[p]) for p, v in proofs.items()]
    refs = list(anchors(proofs, sources, current))
    if len(refs) != 50:
        raise ValueError("Expected 50 source anchors")
    rules = []
    for i, (module, name, deps) in enumerate(RULES, 1):
        p = f"engine/domain/{module}.k"
        rules.append(
            {
                "rule": "R" + str(i),
                "path": p,
                "target": symbol(p, name, sources, current),
                "dependencies": [symbol(p, d, sources, current) for d in deps.split()],
            }
        )

    def counts(items):
        return dict(Counter(x["status"] for x in items))

    summary = {
        "sources": counts(files),
        "proof_inputs": counts(support),
        "tla_anchors": counts(refs),
        "cbmc_targets": counts(r["target"] for r in rules),
        "cbmc_dependencies": counts(d for r in rules for d in r["dependencies"]),
    }
    return {
        "status": "same" if all(set(c) == {"same"} for c in summary.values()) else "different",
        "source_commit": SOURCE,
        "proof_commit": PROOFS,
        "summary": summary,
        "sources": files,
        "proof_inputs": support,
        "tla_anchors": refs,
        "cbmc": rules,
    }


def self_test(sources, proofs):
    def require(ok):
        if not ok:
            raise ValueError("Source audit self-test failed")

    with tempfile.TemporaryDirectory() as d:
        root = Path(d).resolve()
        for p, raw in {**sources, **proofs}.items():
            f = root / p
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(raw)

        def check():
            return audit(root, sources, proofs)

        require(check()["status"] == "same")
        terrain = "engine/domain/terrain.k"
        (root / terrain).write_bytes(sources[terrain].replace(b"= 48;", b"= 47;", 1))
        rule = check()["cbmc"][0]
        require(rule["dependencies"][0]["status"] == "changed" and rule["target"]["status"] == "same")
        (root / terrain).write_bytes(sources[terrain].replace(b"gz * GRID + gx", b"gz * GRID - gx", 1))
        require(check()["cbmc"][0]["target"]["status"] == "changed")
        (root / terrain).write_bytes(sources[terrain] * 2)
        require(check()["cbmc"][0]["target"]["status"] == "unresolved")
        (root / terrain).write_bytes(sources[terrain])
        p = "engine/domain/net_udp.k"
        (root / p).write_bytes(b"\n" + sources[p])
        require(check()["summary"]["tla_anchors"].get("moved") == 13)
        (root / p).write_bytes(sources[p].replace(b"st.tick += 1", b"st.tick += 2", 1))
        require(check()["summary"]["tla_anchors"].get("changed") == 1)
        (root / p).write_bytes(sources[p])
        (root / "specs/tla/UdpReconciliation.tla").write_bytes(b"")
        changed = check()["summary"]
        require(changed["proof_inputs"]["changed"] == 1 and sum(changed["tla_anchors"].values()) == 50)
        (root / p).unlink()
        try:
            check()
        except ValueError as exc:
            require(p in str(exc))
        else:
            raise ValueError("Missing input was accepted")
    return {"status": "self_test_ok"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    try:
        sources, proofs = baseline()
        report = self_test(sources, proofs) if args.self_test else audit(ROOT, sources, proofs)
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired) as exc:
        report = {"status": "error", "error": str(exc)}
    print(json.dumps({"formal_verification_run": False, **report}, indent=2, ensure_ascii=False))
    return {"same": 0, "self_test_ok": 0, "different": 1, "error": 2}[report["status"]]


if __name__ == "__main__":
    raise SystemExit(main())
