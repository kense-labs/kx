"""Exercise offline grip decision replay with KX recordings and altered traces."""

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = ROOT / "tools/robot_grip.py"
CHECK = ROOT / "tools/robot_grip_decisions.py"


def verify(folder, code=0, reason=None):
    run = subprocess.run(
        [sys.executable, "-B", CHECK, "."], cwd=folder, check=False, capture_output=True, timeout=10
    )
    assert run.returncode == code and not run.stderr, (run.returncode, run.stdout, run.stderr)
    row = json.loads(run.stdout)
    assert row["ok"] == (code == 0), row
    if reason:
        assert row["error"] == reason, row
    return row


def record(folder, *args, success=True):
    folder.mkdir()
    with tempfile.TemporaryDirectory(dir=folder.parent) as tmp:
        out = Path(tmp) / "run"
        run = subprocess.run(
            [
                sys.executable,
                "-B",
                RUN,
                "near",
                "--kx",
                KX,
                "--condition",
                "slick",
                "--seed",
                "7",
                "--view",
                "7",
                "--out",
                out,
                *args,
            ],
            check=False,
            capture_output=True,
            timeout=30,
        )
        assert run.returncode == (0 if success else 3), (run.stdout[-600:], run.stderr[-600:])
        summary = json.loads(run.stdout)
        assert summary["success"] == success and summary["replay_identical"]
        task = json.loads((out / "task.json").read_bytes())
        stripped = {k: task[k] for k in ("destination", "mode", "max_effort")}
        (folder / "task.json").write_text(json.dumps(stripped))
        for name in ("actions.jsonl", "observations.jsonl", "policy.stderr"):
            shutil.copyfile(out / name, folder / name)
        first_full = (out / "audit.jsonl").read_bytes().splitlines(keepends=True)[0]
    assert not out.exists()
    before = {p.name: p.read_bytes() for p in folder.iterdir()}
    result = verify(folder)
    assert result["done"] and result["stderr_identical"]
    assert result["observations"] == result["actions"] + 1
    for key in ("actions", "tick", "observations_sha256", "actions_sha256"):
        assert result[key] == summary[key], key
    assert before == {p.name: p.read_bytes() for p in folder.iterdir()}
    return result, first_full


def replace(folder, name, data, code, reason=None):
    path = folder / name
    old = path.read_bytes()
    try:
        path.write_bytes(data)
        return verify(folder, code, reason)
    finally:
        path.write_bytes(old)


def challenge(folder, full):
    task = json.loads((folder / "task.json").read_bytes())
    # Only destination, mode and the operator cap are relevant to the policy.
    (folder / "model.json").write_text("not a scene")
    (folder / "grip_policy.py").write_text("raise AssertionError('untrusted script')")
    extra = {**task, "view": -1, "family": "nonsense", "condition": {}, "seed": [], "success": False}
    replace(folder, "task.json", json.dumps(extra).encode(), 0)
    for key, value in (("destination", "far"), ("mode", "light"), ("max_effort", 8)):
        replace(folder, "task.json", json.dumps({**task, key: value}).encode(), 3, "action_mismatch")
    for value in (None, False, 3, 41, "40"):
        replace(folder, "task.json", json.dumps({**task, "max_effort": value}).encode(), 2, "invalid_task")
    actions = (folder / "actions.jsonl").read_bytes()
    replace(folder, "actions.jsonl", actions.replace(b'"ticks":96', b'"ticks":95', 1), 3, "action_mismatch")
    replace(folder, "actions.jsonl", b"".join(actions.splitlines(keepends=True)[:-1]), 3, "missing_action")
    replace(folder, "actions.jsonl", actions + b'{"op":"done"}\n', 3, "extra_actions")
    notes = (folder / "policy.stderr").read_bytes()
    replace(folder, "policy.stderr", notes.replace(b'"probe"', b'"dock"', 1), 3, "stderr_mismatch")
    replace(folder, "policy.stderr", notes + b"{}\n", 3, "extra_events")
    replace(folder, "policy.stderr", notes[:-1], 2, "invalid_jsonl_line")
    obs = (folder / "observations.jsonl").read_bytes()
    rows = obs.splitlines(keepends=True)
    replace(folder, "observations.jsonl", full, 2, "invalid_observation")
    replace(folder, "observations.jsonl", b"".join(rows[:-1]), 3, "missing_observation")
    replace(folder, "observations.jsonl", obs + rows[-1], 3, "extra_observations")
    replace(folder, "observations.jsonl", b'{"ok":true,"ok":false}\n', 2, "observation_bad_json")
    replace(folder, "observations.jsonl", b"x" * (2**20 + 1) + b"\n", 2, "invalid_jsonl_line")

    def alter(i, change, code, reason):
        row = json.loads(rows[i])
        change(row)
        changed = rows.copy()
        changed[i] = json.dumps(row).encode() + b"\n"
        replace(folder, "observations.jsonl", b"".join(changed), code, reason)

    alter(0, lambda r: r.update(scene="grip"), 2, "invalid_observation")
    alter(0, lambda r: r["touch"]["finger1"].update(link="piece"), 2, "invalid_touch")
    alter(1, lambda r: r["wrench"]["wrist"].update(force=[1, 2]), 2, "invalid_wrench")
    alter(1, lambda r: r["drives"]["x"].update(target=1), 3, "target_mismatch")
    scan = next(i for i, row in enumerate(rows) if b'"scan"' in row)
    alter(scan, lambda r: r["scan"].update(eye=[0, 0, 0]), 2, "invalid_scan")
    alter(scan, lambda r: r["scan"].update(distances=[None] * (128 * 96)), 3, "stderr_mismatch")
    effort = next(i for i, row in enumerate(rows) if b'"effort"' in row)
    alter(effort, lambda r: r["drives"]["jaw1"].update(effort=5), 3, "effort_mismatch")
    verify(folder)


def main():
    work = ROOT / "build/view-lab"
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        folder = Path(tmp) / "stripped"
        result, full = record(folder)
        assert result["events"][:5] == ["locate", "probe", "adjust", "probe", "dock"], result
        assert result["policy_stop"] is None
        stopped, _ = record(Path(tmp) / "stop", "--max-effort", "8", success=False)
        assert stopped["events"][-1] == "stop" and stopped["policy_stop"]
        challenge(folder, full)
    print("ok grip decisions including effort adjustment, operator stop, no model and altered logs")


if __name__ == "__main__":
    main()
