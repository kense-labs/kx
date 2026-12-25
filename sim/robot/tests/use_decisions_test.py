"""Exercise both sides of the robot_use port with recorded KX episodes and altered rounds."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = ROOT / "tools/robot_use.py"
CHECK = ROOT / "tools/robot_use_decisions.py"
FILES = ("job.json", "ports.json", "observations.jsonl", "actions.jsonl", "input.jsonl", "policy.log", "policy.stderr")


def verify(folder, code=0, reason=None):
    p = subprocess.run([sys.executable, "-B", CHECK, "."], cwd=folder, env={},
                       capture_output=True, timeout=20)
    assert p.returncode == code and not p.stderr, (p.returncode, p.stdout[-600:], p.stderr[-600:])
    result = json.loads(p.stdout)
    assert result["ok"] == (code == 0), result
    if reason:
        assert result["error"] == reason, result
    return result


def record(root, model, instruction, *flags, success=True):
    root.mkdir()
    summaries = []
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)/"original"
        p = subprocess.run([sys.executable, "-B", RUN, model, instruction, "--kx", KX, "--out", out, *flags],
                           capture_output=True, timeout=50)
        assert p.returncode == (0 if success else 3), (p.returncode, p.stdout[-600:], p.stderr[-600:])
        actual = json.loads(p.stdout)
        assert actual["success"] == success
        for src in sorted(out.glob("round-*")):
            dest = root/src.name
            dest.mkdir()
            for name in FILES:
                shutil.copyfile(src/name, dest/name)
            summaries.append(json.loads((src/"summary.json").read_bytes()))
    assert not out.exists()
    report = verify(root)
    assert report["count"] == len(summaries) == actual["attempts"]
    for i, row in enumerate(report["rounds"]):
        assert row["observations"] == row["actions"]+1
        assert row["port_identical"] and row["done"] and row["stderr_identical"]
        assert row["method"] == actual["rounds"][i].get("method")
        assert row["policy_stop"] == actual["rounds"][i]["stop"]
        for field in ("actions", "scans", "tick", "input_sha256", "observations_sha256", "actions_sha256"):
            assert row[field] == summaries[i][field], field
    return root/"round-01"


def change(folder, file, new, code, reason, *, session=False):
    path = folder/file
    original = path.read_bytes()
    try:
        path.write_bytes(new)
        verify(folder.parent if session else folder, code, reason)
    finally:
        path.write_bytes(original)


def edit(folder, file, index, transform, code, reason, *, session=False):
    lines = (folder/file).read_bytes().splitlines(keepends=True)
    row = json.loads(lines[index])
    transform(row)
    lines[index] = (json.dumps(row, separators=(",", ":"))+"\n").encode()
    change(folder, file, b"".join(lines), code, reason, session=session)


def challenge(folder):
    # This directory has no robot model or audit trace. Unrelated files
    # and names shadowing Python modules must not change the result.
    for name in ("model.json", "task.json", "summary.json", "audit.jsonl", "use_policy.py"):
        (folder/name).write_text("raise AssertionError('untrusted')")
    before = {p.name: p.read_bytes() for p in folder.iterdir()}
    verify(folder)
    raw = before["observations.jsonl"]
    inputs = before["input.jsonl"]
    assert raw != inputs and "drives" not in json.loads(inputs.splitlines()[0])
    edit(folder, "observations.jsonl", 0, lambda r: r.update(ok=False), 2, "invalid_observation")
    assert not (folder/"rejection.json").exists()
    edit(folder, "observations.jsonl", 0, lambda r: r.update(goal={}), 2, "unexpected_observation")
    edit(folder, "observations.jsonl", 0, lambda r: r.update(tick=False), 2, "invalid_observation")
    edit(folder, "observations.jsonl", 1, lambda r: r["scan"].update(eye=[0, 0, 0]), 2, "unexpected_observation")
    edit(folder, "observations.jsonl", 1, lambda r: r["drives"]["m0"].update(target=.1), 3, "target_mismatch")
    edit(folder, "observations.jsonl", 1, lambda r: r["drives"]["m0"].update(speed=2), 3, "changed_same_tick")
    edit(folder, "input.jsonl", 0, lambda r: r.update(drives={}), 3, "input_mismatch")
    edit(folder, "job.json", 0, lambda r: r["reference"]["scan"].update(aspect=2), 2, "invalid_reference")
    edit(folder, "ports.json", 0, lambda r: r.update(pairs=[["m0"], ["m0"]]), 2, "invalid_ports")
    edit(folder, "ports.json", 0, lambda r: r["pairs"].reverse(), 3, "action_mismatch")
    change(folder, "observations.jsonl", raw.rsplit(b"\n", 2)[0]+b"\n", 3, "missing_observation")
    change(folder, "input.jsonl", inputs[:-1], 2, "invalid_jsonl_line")
    replies = before["policy.log"]
    assert replies.endswith(b'{"op":"done"}\n')
    change(folder, "policy.log", replies.rsplit(b"\n", 2)[0]+b"\n", 3, "missing_done")
    for name, reason in (("policy.log", "policy_mismatch"), ("actions.jsonl", "action_mismatch"),
                         ("policy.stderr", "stderr_mismatch")):
        changed = b" "+before[name]
        change(folder, name, changed, 3, reason)
    for file, label in (("policy.log", "policy"), ("policy.stderr", "events"),
                        ("input.jsonl", "input"), ("observations.jsonl", "observations"),
                        ("actions.jsonl", "actions")):
        change(folder, file, before[file]+b"{}\n", 3, "extra_"+label)
    assert before == {p.name: p.read_bytes() for p in folder.iterdir()}


def chain(root):
    first = record(root, "keys", "按节奏操作")
    second = root/"round-02"
    assert second.exists() and verify(second)["count"] == 1
    assert (first/"input.jsonl").read_bytes() == (first/"observations.jsonl").read_bytes()
    edit(second, "job.json", 0, lambda j: j.pop("prior"), 3, "broken_memory_chain", session=True)
    edit(second, "job.json", 0, lambda j: j["prior"].update(probe=int(j["prior"]["probe"])),
         3, "broken_memory_chain", session=True)
    edit(second, "job.json", 0, lambda j: j.update(instruction="play the score"),
         3, "changed_job_or_ports", session=True)
    edit(first, "job.json", 0, lambda j: j.update(prior={}), 3, "unexpected_first_prior", session=True)
    edit(first, "policy.stderr", -2, lambda e: e.update(memory={}), 3, "stderr_mismatch", session=True)
    edit(first, "observations.jsonl", 0, lambda r: r["switches"]["k0"].update(count=100),
         2, "unexpected_observation")
    second.rename(root/"round-15")
    verify(root, 2, "invalid_round_sequence")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        plate = record(root/"motion", "plate", "移到目标并停稳")
        challenge(plate)
        air = record(root/"thrust", "air", "move to target")
        edit(air, "ports.json", 0, lambda p: p["pairs"][0].reverse(), 3, "action_mismatch")
        grip = record(root/"grip", "grip", "放到近盘")
        assert (grip/"input.jsonl").read_bytes() == (grip/"observations.jsonl").read_bytes()
        edit(grip, "observations.jsonl", 0, lambda r: r["wrench"]["wrist"].update(force=[0]),
             2, "invalid_wrench")
        lost = record(root/"lost", "plate", "移到目标并停稳", "--dropout", "1", success=False)
        assert verify(lost)["rounds"][0]["policy_stop"]
        refused = record(root/"refused", "gantry", "放到近盘", success=False)
        assert verify(refused)["rounds"][0]["policy_stop"] == "incompatible_interface"
        chain(root/"timed")
    print("ok robot_use offline port and decisions, paired motors, pass-through, early stop, memory chain and tampering")


if __name__ == "__main__":
    main()
