"""Recompute decisions after deleting the simulation, scoring and replay files."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
TASK = ROOT / "tools/robot_task.py"
CHECK = ROOT / "tools/robot_decisions.py"
REQUIRED = {"task.json", "actions.jsonl", "observations.jsonl", "policy.stderr"}


def record(folder, kind, text, seed, *options, success=True):
    folder.mkdir()
    with tempfile.TemporaryDirectory() as temp:
        out = Path(temp) / "record"
        p = subprocess.run([sys.executable, "-B", TASK, kind, text, "--discover", "--seed", str(seed),
                            "--kx", KX, "--out", out, *options], capture_output=True, timeout=45)
        assert p.returncode == (0 if success else 3), (p.stdout[-600:], p.stderr[-300:])
        summary = json.loads(p.stdout)
        assert summary["success"] == success and summary["replay_identical"]
        program = json.loads((out / "task.json").read_bytes())["program"]
        (folder / "task.json").write_text(json.dumps(dict(program=program)))
        for filename in (REQUIRED-{"task.json"}) | {"prior.json", "experience.json"}:
            if (out / filename).is_file():
                shutil.copyfile(out / filename, folder / filename)
    assert not out.exists()
    return summary


def verify(path, code=0, error=None):
    # The caller's working directory is the stripped recording itself.
    p = subprocess.run([sys.executable, "-B", CHECK, "."], cwd=path, capture_output=True, timeout=15)
    assert p.returncode == code and not p.stderr, (code, p.returncode, p.stdout[-400:], p.stderr[-400:])
    row = json.loads(p.stdout)
    assert row["ok"] == (code == 0)
    if error is not None:
        assert row["error"] == error, row
    return row


def alter(path, file, replacement, code, reason):
    dest = path / file
    before = dest.read_bytes()
    try:
        dest.write_bytes(replacement)
        return verify(path, code, reason)
    finally:
        dest.write_bytes(before)


def episodes(root):
    cold, warm, belt, stopped = [root / label for label in ("cold", "warm", "belt", "stopped")]
    a = record(cold, "compass", "按红键", 3)
    b = record(warm, "compass", "按金键", 4, "--wiring", "7", "--load", cold / "experience.json")
    c = record(belt, "belt_cell", "sort the red block", 3)
    d = record(stopped, "belt_cell", "sort the middle block", 3, "--dropout", "1", success=False)
    assert b["identification"]["reused"] and d["policy_stop"]
    for path, original in ((cold, a), (warm, b), (belt, c), (stopped, d)):
        expected = set(REQUIRED)
        if path == warm:
            expected.add("prior.json")
        if path in (cold, warm):
            expected.add("experience.json")
        before = {p.name: p.read_bytes() for p in path.iterdir()}
        assert before.keys() == expected
        result = verify(path)
        assert result["actions"] == original["actions"] == result["observations"]-1
        assert result["tick"] == original["tick"] and result["done"] and result["stderr_identical"]
        assert result["prior"] == (path == warm) and result["experience_checked"] == (path in (cold, warm))
        assert before == {p.name: p.read_bytes() for p in path.iterdir()}
    print("ok model-free decision replay, changed wiring and prior, conveyor, stopped policy and no mutations")

    # An optional expected file is an oracle, never an input to the child.
    experience = cold / "experience.json"
    data = experience.read_bytes()
    alter(cold, experience.name, data+b" ", 3, "experience_mismatch")
    experience.unlink()
    assert not verify(cold)["experience_checked"]
    alter(warm, "prior.json", b'{"version":1}', 2, "invalid_prior")
    alter(belt, "policy.stderr", b"", 3, "stderr_mismatch")
    print("ok diagnostics and generated experience checked byte for byte, invalid prior rejected")
    return belt


def mutations(belt):
    actions = (belt / "actions.jsonl").read_bytes().splitlines(keepends=True)
    observations = (belt / "observations.jsonl").read_bytes().splitlines(keepends=True)
    first = json.loads(actions[0])
    first["width"] -= 1
    altered = json.dumps(first).encode()+b"\n"+b"".join(actions[1:])
    mismatch = alter(belt, "actions.jsonl", altered, 3, "action_mismatch")
    assert mismatch["actions"] == 0 and mismatch["observations"] == 1
    alter(belt, "actions.jsonl", b" "+b"".join(actions), 3, "action_mismatch")
    alter(belt, "actions.jsonl", b"".join(actions[:-1]), 3, "missing_action")
    alter(belt, "actions.jsonl", b"".join(actions)+b'{"op":"done"}\n', 3, "extra_actions")
    alter(belt, "observations.jsonl", b"".join(observations[:-1]), 3, "missing_observation")
    alter(belt, "observations.jsonl", b"".join(observations+[observations[-1]]), 3, "extra_observations")

    # A well-formed first scan with complete dropout must change the next
    # decision. The recorded action is never sent to the policy.
    missing = json.loads(observations[1])
    for name in ("rgb", "distances"):
        missing["scan"][name] = [None]*len(missing["scan"][name])
    changed = observations[0]+json.dumps(missing).encode()+b"\n"+b"".join(observations[2:])
    mismatch = alter(belt, "observations.jsonl", changed, 3, "action_mismatch")
    assert mismatch["actions"] == 1 and mismatch["observations"] == 2
    print("ok action tampering, sensor perturbation, missing and excess observations or actions")


def malformed(belt):
    first = json.loads((belt / "observations.jsonl").read_bytes().splitlines()[0])
    for field in (dict(tick=3), dict(bodies={}), dict(scene="private"), dict(drives={})):
        raw = json.dumps(dict(first, **field)).encode()+b"\n"
        error = "invalid_drives" if "drives" in field else "invalid_observation"
        alter(belt, "observations.jsonl", raw, 2, error)
    alter(belt, "observations.jsonl", b'{"a":1,"a":2}\n', 2, "observation_bad_json")
    alter(belt, "observations.jsonl", b"x"*(2**20+1)+b"\n", 2, "invalid_jsonl_line")
    alter(belt, "observations.jsonl", b'{"ok":true}', 2, "invalid_jsonl_line")
    alter(belt, "task.json", b'{"program":[{"op":"reset"}]}', 2, "unknown_operation at action 1")
    # Only local source files may be copied to the fresh working directory.
    (belt / "work_policy.py").write_text("raise AssertionError('not a trusted script')\n")
    (belt / "model.json").write_text("not a model")
    task = json.loads((belt / "task.json").read_bytes())
    task.update(machine="wrong", task="different", seed=-1, rig="unknown", summary={"success": False})
    assert alter(belt, "task.json", json.dumps(task).encode(), 0, None)["ok"]
    (belt / "experience.json").symlink_to("task.json")
    verify(belt, 2)
    (belt / "experience.json").unlink()
    os.mkfifo(belt / "experience.json")
    verify(belt, 2, "invalid_file:experience.json")
    print("ok strict anonymous sensor schema, invalid program, bounded records and untrusted files ignored")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        episode = episodes(Path(directory))
        mutations(episode)
        malformed(episode)
