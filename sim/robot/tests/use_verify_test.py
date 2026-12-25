"""Relocated robot_use sessions, successful and failed physics, and corrupt archives."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import motion_vision
import novel_rig

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = ROOT / "tools/robot_use.py"
CHECK = ROOT / "tools/robot_use_verify.py"


def record(directory, model, instruction, *flags, success=True):
    original = directory.with_suffix(".original")
    p = subprocess.run([sys.executable, "-B", RUN, model, instruction, "--out", original,
                        "--kx", KX, *flags], capture_output=True, timeout=40)
    assert p.returncode == (0 if success else 3), (p.returncode, p.stdout[-600:], p.stderr[-600:])
    assert json.loads(p.stdout)["success"] == success
    shutil.copytree(original, directory)
    shutil.rmtree(original)


def check(directory, code=0, reason=None, success=True):
    p = subprocess.run([sys.executable, "-B", CHECK, ".", "--kx", KX], cwd=directory,
                       capture_output=True, timeout=30, env={})
    assert p.returncode == code and not p.stderr, (p.returncode, p.stdout[-400:], p.stderr[-400:])
    r = json.loads(p.stdout)
    assert r["ok"] == (code == 0)
    if not code:
        assert r["success"] == success and r["decisions_identical"] and r["replay_identical"] and r["audit_identical"]
    if reason:
        assert r["error"] == reason, r
    return r


def alter(directory, name, edit, reason, code=3):
    filename = directory / name
    raw = filename.read_bytes()
    try:
        if callable(edit):
            obj = json.loads(raw)
            edit(obj)
            filename.write_text(json.dumps(obj)+"\n")
        else:
            filename.write_bytes(edit)
        check(directory, code, reason)
    finally:
        filename.write_bytes(raw)


def visual(root):
    model = novel_rig.machine()
    motion_vision.mount(model)
    path = root/"machine.json"
    path.write_text(json.dumps(model))
    dest = root/"moved session"
    record(dest, path, "移到目标并停稳")
    path.unlink()
    r = dest/"round-01"
    before = {f: hashlib.sha256(f.read_bytes()).hexdigest() for f in dest.rglob("*") if f.is_file()}
    assert check(dest)["attempts"] == 1
    assert before == {f: hashlib.sha256(f.read_bytes()).hexdigest() for f in before}
    alter(dest, "summary.json", lambda s: s.update(success=False), "session_summary_mismatch")
    alter(dest, "summary.json", lambda s: s["rounds"][0].update(distance=10), "session_summary_mismatch")
    for name in ("actions_sha256", "input_sha256", "observations_sha256"):
        alter(dest, "round-01/summary.json", lambda s: s.update({name: "0"*64}), "round_summary_mismatch")
    alter(dest, "round-01/summary.json", lambda s: s.update(seed=187), "different_observations.jsonl")
    alter(dest, "round-01/summary.json", lambda s: s.update(dropout=-1), "invalid_sensor_settings", 2)
    alter(dest, "round-01/summary.json", lambda s: s["goal"].update(held=0), "round_summary_mismatch")
    alter(dest, "round-01/model.json", lambda s: s.update(gravity=-4), "original_model_mismatch")
    for name in ("audit.jsonl", "replay.jsonl"):
        raw = (r/name).read_bytes()
        alter(dest, "round-01/"+name, b" "+raw, "different_"+name)
    raw = (r/"actions.jsonl").read_bytes()
    alter(dest, "round-01/actions.jsonl", b" "+raw, "action_mismatch")
    # The first line is still a legal observation, and its projected input
    # is unaffected. Even with a matching digest it differs from fresh KX.
    observations = (r/"observations.jsonl").read_bytes()
    updated = b" "+observations
    (r/"observations.jsonl").write_bytes(updated)
    alter(dest, "round-01/summary.json",
          lambda s: s.update(observations_sha256=hashlib.sha256(updated).hexdigest()),
          "different_observations.jsonl")
    (r/"observations.jsonl").write_bytes(observations)
    # Never treat a symlink inside a session as the trusted model.
    (r/"model.json").rename(root/"outside.json")
    (r/"model.json").symlink_to(root/"outside.json")
    check(dest, 2)


def timing(root):
    session = root/"timing"
    record(session, "keys", "按节奏操作")
    count = check(session)["attempts"]
    assert count >= 2
    shutil.rmtree(session/f"round-{count:02d}")
    check(session, 3, "round_count_mismatch")
    single = root/"early"
    record(single, "keys", "按节奏操作", "--rounds", "1", success=False)
    assert check(single, success=False)["attempts"] == 1
    alter(single, "round-01/summary.json", lambda s: s.update(success=True), "round_summary_mismatch")
    (single/"summary.json").unlink()
    check(single, 2, "missing_file:summary.json")


def main():
    with TemporaryDirectory() as temp:
        root = Path(temp)
        visual(root)
        timing(root)
    print("ok robot_use physics, relocated and failed sessions, transcript and grade changes, missing rounds")


if __name__ == "__main__":
    main()
