"""Bind a fit-motion transfer to a verified parent, even when memories coincide."""

import os
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
TEXT = "align by depth"


def cli(root, tool, *args, code=0):
    p = subprocess.run(
        [sys.executable, "-B", ROOT / f"tools/robot_{tool}.py", *args, "--kx", KX],
        cwd=root,
        capture_output=True,
        timeout=150,
        env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(root)),
    )
    assert p.returncode == code, (p.returncode, tool, args, p.stdout[-800:], p.stderr[-320:])
    return json.loads(p.stdout)


def read(path):
    return json.loads(path.read_bytes())


def save(path, obj):
    path.write_text(json.dumps(obj, separators=(",", ":"), allow_nan=False) + "\n")


def prepare(root):
    cli(root, "station", "stamp", "--seed", "0", "--path", "3", "--out", "task")
    scene = read(root / "task/model.json")
    del scene["checkpoints"]
    save(root / "pose.json", scene)
    save(root / "pose-reference.json", read(root / "task/reference.json")["frames"][-1])
    scene["goal"]["radius"] += 0.01
    save(root / "wide.json", scene)


def record(root, name, *options, model="pose.json", code=0):
    return cli(
        root,
        "use",
        model,
        TEXT,
        "--reference",
        "pose-reference.json",
        "--seed",
        "1",
        "--out",
        name,
        *options,
        code=code,
    )


def proof(root, name, parent=None, *, code=0):
    options = ["--learn-from", parent] if parent else []
    return cli(root, "use_verify", name, *options, code=code)


def exercise(root):
    prepare(root)
    for name, model in (("source", "pose.json"), ("wide", "wide.json")):
        summary = record(root, name, "--fit-motion", model=model)
        assert summary["success"] and "parent_sha256" not in summary
        assert summary["rounds"][0]["motion_fit"]["historical"] == 0
    first, second = (root / name / "round-01" for name in ("source", "wide"))
    # The goal tolerance appears in the physical audit, never in agent data.
    for filename in ("input.jsonl", "actions.jsonl", "policy.log", "policy.stderr", "reference.json"):
        assert (first / filename).read_bytes() == (second / filename).read_bytes()
    assert (first / "audit.jsonl").read_bytes() != (second / "audit.jsonl").read_bytes()

    child = record(root, "child", "--fit-motion", "--learn-from", "source")
    alternate = record(root, "alternate", "--fit-motion", "--learn-from", "wide")
    assert child["success"] and child["rounds"][0]["motion_fit"]["historical"] == 4
    assert alternate["success"] and alternate["parent_sha256"] != child["parent_sha256"]
    digest = child["parent_sha256"]
    assert len(digest) == 64 and all(c in "0123456789abcdef" for c in digest)
    assert child == read(root / "child/summary.json")
    folder = root / "child/round-01"
    job = read(folder / "job.json")
    assert job.keys() == {"instruction", "reference", "fit_motion", "experience"}
    # Both verified sources supplied exactly the same experience. Binding
    # belongs to the host, not to the child policy or its anonymous stream.
    for filename in ("job.json", "input.jsonl", "policy.log", "actions.jsonl", "audit.jsonl"):
        raw = (folder / filename).read_bytes()
        assert raw == (root / "alternate/round-01" / filename).read_bytes()
        assert b"parent_sha256" not in raw and digest.encode() not in raw
    assert "parent_sha256" not in read(folder / "summary.json")
    (root / "source").rename(root / "moved")
    local = proof(root, "child")
    assert local["success"] and "parent_identical" not in local and "experience_identical" not in local
    explicit = proof(root, "child", "moved")
    assert explicit["success"] and explicit["parent_identical"] and explicit["experience_identical"]
    assert proof(root, "child", "wide", code=3)["error"] == "parent_record_mismatch"
    print("ok source relocation, identical experiences, distinct parents and unchanged policy data")

    summary_file = root / "child/summary.json"
    original = summary_file.read_bytes()
    try:
        for value in (None, "a" * 63, "A" * 64, True):
            altered = dict(child)
            if value is None:
                del altered["parent_sha256"]
            else:
                altered["parent_sha256"] = value
            save(summary_file, altered)
            assert proof(root, "child", code=2)["error"] == "invalid_parent_sha256"
        save(summary_file, dict(child, parent_sha256=alternate["parent_sha256"]))
        assert proof(root, "child", "moved", code=3)["error"] == "parent_record_mismatch"
    finally:
        summary_file.write_bytes(original)

    fail = record(root, "unverified", "--fit-motion", "--learn-from", "child", code=2)
    assert fail["detail"] == "missing_motion_samples" and not (root / "unverified").exists()
    legacy = record(root, "legacy", "--learn-from", "moved")
    assert legacy["success"] and "parent_sha256" not in legacy
    check = proof(root, "legacy", "moved")
    assert check["experience_identical"] and "parent_identical" not in check
    print("ok required digest, invalid replacements, incomplete surveys and legacy verification")


if __name__ == "__main__":
    with TemporaryDirectory() as temp:
        exercise(Path(temp))
