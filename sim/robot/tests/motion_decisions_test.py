"""Check offline motion decisions with real, stripped and corrupted KX episodes."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
RUN = ROOT / "tools/robot_motion.py"
CHECK = ROOT / "tools/robot_motion_decisions.py"


def check(folder, code=0, reason=None):
    result = subprocess.run([sys.executable, "-B", CHECK, "."], cwd=folder, env={},
                            capture_output=True, timeout=15)
    assert result.returncode == code and not result.stderr, (result.returncode, result.stdout, result.stderr)
    report = json.loads(result.stdout)
    assert report["ok"] == (code == 0), report
    if reason:
        assert report["error"] == reason, report
    return report


def record(directory, kind, sensor, *flags, success=True):
    directory.mkdir()
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "capture"
        p = subprocess.run([sys.executable, "-B", RUN, kind, "--sensor", sensor, "--kx", KX,
                            "--out", out, *flags], capture_output=True, timeout=45)
        assert p.returncode == (0 if success else 3), (p.stdout[-600:], p.stderr[-600:])
        summary = json.loads(p.stdout)
        assert summary["success"] == success and summary["replay_identical"]
        for name in ("actions.jsonl", "observations.jsonl", "policy.stderr", "reference.json", "experience.json"):
            if (out / name).is_file():
                (directory / name).write_bytes((out / name).read_bytes())
        with (out / "audit.jsonl").open("rb") as audit:
            full = audit.readline()
    assert not out.exists()
    before = {p.name: p.read_bytes() for p in directory.iterdir()}
    replay = check(directory)
    assert replay["sensor"] == sensor and replay["stderr_identical"] and replay["done"]
    assert replay["observations"] == replay["actions"] + 1
    assert replay["reference_sha256"] == hashlib.sha256(before["reference.json"]).hexdigest()
    for field in ("actions", "actions_sha256", "observations_sha256", "policy_stop", "scans", "tick"):
        assert replay[field] == summary[field], field
    assert replay["experience_checked"] == ("experience.json" in before)
    assert before == {p.name: p.read_bytes() for p in directory.iterdir()}
    return replay, full


def altered(folder, name, data, code, reason):
    path = folder / name
    original = path.read_bytes() if path.exists() else None
    try:
        if data is None:
            path.unlink()
        else:
            path.write_bytes(data)
        check(folder, code, reason)
    finally:
        if original is None:
            path.unlink()
        else:
            path.write_bytes(original)


def edit(folder, index, change, code, reason):
    lines = (folder / "observations.jsonl").read_bytes().splitlines(keepends=True)
    row = json.loads(lines[index])
    change(row)
    lines[index] = json.dumps(row).encode()+b"\n"
    altered(folder, "observations.jsonl", b"".join(lines), code, reason)


def challenge(folder, full):
    # These unrelated files must never supply model information or code.
    for name in ("model.json", "task.json", "audit.jsonl", "summary.json", "motion_policy.py"):
        (folder / name).write_text("raise AssertionError('must not be loaded')")
    check(folder)
    actions = (folder / "actions.jsonl").read_bytes()
    altered(folder, "actions.jsonl", actions.replace(b'"ticks":12', b'"ticks":11', 1), 3, "action_mismatch")
    altered(folder, "actions.jsonl", actions.rsplit(b"\n", 2)[0]+b"\n", 3, "missing_action")
    altered(folder, "actions.jsonl", actions+b'{"op":"done"}\n', 3, "extra_actions")
    log = (folder / "policy.stderr").read_bytes()
    altered(folder, "policy.stderr", log.replace(b'"probe"', b'"track"', 1), 3, "stderr_mismatch")
    altered(folder, "policy.stderr", log+b"{}\n", 3, "extra_events")
    altered(folder, "policy.stderr", log[:-1], 2, "invalid_jsonl_line")
    altered(folder, "experience.json", None, 3, "experience_mismatch")
    altered(folder, "experience.json", b"{}\n", 3, "experience_mismatch")
    obs = (folder / "observations.jsonl").read_bytes()
    altered(folder, "observations.jsonl", full, 2, "invalid_observation")
    altered(folder, "observations.jsonl", obs.rsplit(b"\n", 2)[0]+b"\n", 3, "missing_observation")
    altered(folder, "observations.jsonl", obs+b"{}\n", 3, "extra_observations")
    altered(folder, "observations.jsonl", b'{"ok":true,"ok":false}\n', 2, "observation_bad_json")
    altered(folder, "observations.jsonl", b"x"*(2**20+1)+b"\n", 2, "invalid_jsonl_line")
    edit(folder, 0, lambda r: r.update(scene="plate"), 2, "invalid_observation")
    edit(folder, 0, lambda r: r.update(tick=False), 2, "invalid_observation")
    edit(folder, 1, lambda r: r["drives"]["m0"].update(delay_ticks=8), 2, "invalid_drive")
    edit(folder, 1, lambda r: r["drives"]["m0"].update(max=42), 2, "changed_drive")
    edit(folder, 1, lambda r: r["drives"]["m0"].update(target=.1), 3, "target_mismatch")
    edit(folder, 1, lambda r: r["drives"]["m0"].update(target=1e-10), 3, "target_mismatch")
    edit(folder, 1, lambda r: r["ranges"]["r0"].update(anchor=[0, 0, 0]), 2, "invalid_ranges")
    edit(folder, 1, lambda r: r["ranges"]["r0"].update(distance=True), 2, "invalid_distance")
    edit(folder, 1, lambda r: r.update(ranges={f"r{i}": {"distance": None} for i in range(32)}),
         3, "stderr_mismatch")
    ref = json.loads((folder / "reference.json").read_bytes())
    altered(folder, "reference.json", json.dumps(dict(ref, goal={})).encode(), 2, "invalid_reference")
    ref["ranges"]["r0"]["distance"] = 0.25
    altered(folder, "reference.json", json.dumps(ref).encode(), 3, "stderr_mismatch")
    check(folder)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        vision, ranges, lost = (Path(tmp)/s for s in ("camera", "anchors", "lost"))
        camera, _ = record(vision, "plate", "vision", "--kick", ".28")
        assert camera["scans"] and camera["experience_checked"] and camera["policy_stop"] == "horizon"
        edit(vision, 0, lambda r: r["rays"]["cam"].update(hit="payload"), 2, "invalid_rays")
        edit(vision, 1, lambda r: r["drives"]["m0"].update(speed=1), 3, "changed_same_tick")
        edit(vision, 1, lambda r: r["scan"].update(eye=[1, 2, 3]), 2, "invalid_scan")
        edit(vision, 1, lambda r: r["scan"]["rgb"].pop(), 2, "invalid_scan")
        edit(vision, 3, lambda r: r["scan"].update(crop=[0, 0, 1, 1]), 2, "invalid_scan")
        ref = json.loads((vision / "reference.json").read_bytes())
        ref["scan"]["aspect"] = 1
        altered(vision, "reference.json", json.dumps(ref).encode(), 2, "invalid_scan")
        delayed, full = record(ranges, "air", "ranges", "--kick", ".28", "--delay", "8")
        assert not delayed["scans"] and delayed["experience_checked"] and delayed["policy_stop"] == "horizon"
        challenge(ranges, full)
        stopped, _ = record(lost, "plate", "ranges", "--dropout", "1", success=False)
        assert stopped["policy_stop"] == "missing_range_pairs" and not stopped["experience_checked"]
        altered(lost, "experience.json", b"{}\n", 3, "experience_mismatch")
    print("ok motion decisions from sensors only, crops, ranges, delay, full dropout and altered logs")


if __name__ == "__main__":
    main()
