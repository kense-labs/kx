"""Exercise dense replay, original command boundaries and process failures."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1]).resolve()
TOOLS = Path(__file__).resolve().parents[3] / "tools"
MODEL = dict(version=1, name="drop", tactile=["block", "floor"], bodies=[
    dict(id="floor", pos=[0, -.1, 0], half=[2, .1, 2]),
    dict(id="block", pos=[0, .8, 0], half=[.1]*3, dynamic=True, density=125)],
    rays=[dict(id="eye", link="floor", start=[0, 2, 0], axis=[0, -1, 0], range=5)],
    goal=dict(link="block", point=[0, .1, 0], radius=.02, hold=5))
SCAN = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
ONLY = ["--sensors-only", "--noise-mm", "3", "--dropout", "0.1", "--seed", "34"]


def tape(*commands):
    path = base / "source tape.jsonl"
    path.write_bytes(b"\r\n".join(json.dumps(c).encode() for c in commands))
    return path


def rows(file):
    return [json.loads(line) for line in file.read_bytes().splitlines()]


def run(name, actions, *extra, model=None, binary=KX, code=0, error=None):
    out = base / name
    cmd = [sys.executable, "-B", TOOLS / "robot_expand.py", model or base / "model.json", actions,
           "--out", out, "--kx", binary, *extra]
    p = subprocess.run(cmd, capture_output=True, timeout=12)
    assert p.returncode == code, (name, p.returncode, p.stderr[-600:], p.stdout[-400:])
    if code == 2:
        assert b"Traceback" not in p.stderr and not out.exists()
        if error:
            assert error.encode() in p.stderr, p.stderr
        return
    assert p.stdout == (out / "summary.json").read_bytes()
    report = json.loads(p.stdout)
    assert report["verified"] and report["kx_exit"] == code
    assert report["jsonl_bytes"] == sum(f.stat().st_size for f in out.glob("*.jsonl"))
    dense = (out / "observations.jsonl").read_bytes()
    original = (out / "original.jsonl").read_bytes()
    index = rows(out / "boundaries.jsonl")
    assert report["observations_sha256"] == hashlib.sha256(dense).hexdigest()
    assert report["original_sha256"] == hashlib.sha256(original).hexdigest()
    assert report["boundaries"] == len(index) == report["actions"] + 1
    observations = dense.splitlines(keepends=True)
    assert len(observations) == report["dense_actions"] + 1
    assert b"".join(observations[x["dense"]] for x in index) == original
    return out, report


def physical():
    full_onset = None
    path = tape(SCAN, dict(op="step", ticks=120), dict(op="observe"), SCAN, dict(op="step", ticks=3))
    for name, flags in [("full", []), ("limited", ONLY)]:
        reference = base / f"{name}.jsonl"
        raw = subprocess.check_output([KX, "robot", "run", base / "model.json", "--script", path, *flags])
        reference.write_bytes(raw)
        out, report = run(name, path, *flags, "--require-held", "--reference", reference)
        assert report["goal_held"] is (None if flags else True)
        assert report["tick"] == 123 and report["scans"] == 2 and report["reference_checked"]
        assert raw == (out / "original.jsonl").read_bytes()
        dense = rows(out / "observations.jsonl")
        assert [r["tick"] for r in dense] == [0, 0, *range(1, 121), 120, 120, 121, 122, 123]
        assert all(("bodies" in r) == (not flags) for r in dense)
        assert len(dense[1]["scan"]["rgb"]) == 128*96
        assert ("labels" in dense[1]["scan"]) == (not flags)
        onset = next(r["tick"] for r in dense if r["touch"]["block"]["contact"])
        assert 1 < onset < 120
        if flags:
            assert onset == full_onset
        else:
            full_onset = onset
            assert "floor" in dense[onset+1]["bodies"]["block"]["contacts"]
        event_file = out / "hits.jsonl"
        subprocess.run([sys.executable, TOOLS / "robot_sonify.py", out / "observations.jsonl",
                        "--touch", "block", "C5", "--out", out / "block.wav", "--events", event_file],
                       check=True, capture_output=True, timeout=8)
        assert rows(event_file)[0]["tick"] == onset
    print("ok complete and noisy RGB-D boundaries, every physical tick and sonification")

    # Semantically identical JSON with a different byte representation must fail.
    reference.write_bytes(raw.replace(b"\n", b" \n", 1))
    run("altered", path, *ONLY, "--reference", reference, code=2, error="reference_mismatch_0")
    reference.write_bytes(raw + b"\n")
    run("tail", path, *ONLY, "--reference", reference, code=2, error="boundary_count_mismatch")
    print("ok reference mismatch and extra rows are detected")


def cropped():
    # Take both views at the same tick. Noise and dropout must follow the
    # full image pixel coordinates, even at the right and bottom edges.
    depth = dict(op="scan", ray="eye", width=64, height=48)
    rgb_crop = dict(SCAN, crop=[56, 33, 16, 19])
    depth_crop = dict(depth, crop=[58, 43, 6, 5])
    path = tape(dict(op="step", ticks=7), SCAN, rgb_crop, dict(op="step", ticks=4),
                depth_crop, depth)
    for name, flags in [("crop-full", []), ("crop-limited", ONLY)]:
        ref = base / f"{name}.jsonl"
        ref.write_bytes(subprocess.check_output(
            [KX, "robot", "run", base / "model.json", "--script", path, *flags]))
        out, report = run(name, path, *flags, "--reference", ref)
        assert report["tick"] == 11 and report["scans"] == 4 and report["reference_checked"]
        assert [a for a in rows(out / "actions.jsonl") if "crop" in a] == [rgb_crop, depth_crop]
        shots = [r for r in rows(out / "observations.jsonl") if "scan" in r]
        assert [r["tick"] for r in shots] == [7, 7, 11, 11]
        for whole, part, action in [(shots[0]["scan"], shots[1]["scan"], rgb_crop),
                                    (shots[3]["scan"], shots[2]["scan"], depth_crop)]:
            x, y, w, h = action["crop"]
            assert part["crop"] == action["crop"] and "crop" not in whole
            assert all(part[k] == whole[k] for k in ("width", "height", "aspect", "fov_y", "ray"))
            assert ("rgb" in part) == action.get("rgb", False)
            assert ("ids" in part) == (not flags)
            for k in ("distances", "rgb", "ids"):
                if k in part:
                    assert part[k] == [whole[k][j*whole["width"] + i]
                                       for j in range(y, y+h) for i in range(x, x+w)]
    run("crop-bounds", tape(dict(SCAN, crop=[127, 0, 2, 1])), code=2, error="bad_crop")
    print("ok cropped RGB-D and depth match full frames at each original boundary")


def controls():
    path = tape(dict(op="step", ticks=5, set={"shoulder": -.5}), dict(op="observe"),
                dict(op="reset"), dict(op="step", ticks=3, set={"elbow": -.23}), dict(op="quit"))
    out, report = run("reset", path, "--require-held", model="arm", code=3)
    assert report["resets"] == 1 and report["ticks"] == 8 and report["tick"] == 3
    assert report["goal_held"] is False
    dense = rows(out / "observations.jsonl")
    assert [r["tick"] for r in dense] == [0, 1, 2, 3, 4, 5, 5, 0, 1, 2, 3]
    actions = rows(out / "actions.jsonl")
    assert [r.get("set") for r in actions if "set" in r] == [{"shoulder": -.5}, {"elbow": -.23}]
    assert actions[-1] == {"op": "quit"}
    _, optional = run("optional", path, model="arm")
    assert optional["goal_held"] is False and optional["kx_exit"] == 0
    run("aggregate", path, "--max-ticks", "7", model="arm", code=2, error="tick_limit")
    run("count", path, "--max-actions", "2", model="arm", code=2, error="action_limit")
    run("size", path, "--max-bytes", "1000", model="arm", code=2, error="byte_limit")
    for i, bad in enumerate([[dict(op="step", ticks=True)], [dict(op="step", ticks=2401)],
                             [dict(op="step", ticks=1, set={"ghost": 1})],
                             [dict(op="quit"), dict(op="observe")]]):
        run(f"bad-{i}", tape(*bad), code=2)
    _, empty = run("empty", tape())
    assert empty["boundaries"] == 1 and empty["ticks"] == 0
    print("ok target persistence, reset, quit, goal failure and budgets")


def failures():
    path = tape(dict(op="step", ticks=4))
    prior = (base / "full" / "summary.json").read_bytes()
    p = subprocess.run([sys.executable, "-B", TOOLS / "robot_expand.py", "arm", path,
                        "--kx", KX, "--out", base / "full"], capture_output=True, timeout=5)
    assert p.returncode == 2 and (base / "full" / "summary.json").read_bytes() == prior
    # Corrupt only the expanded process. Both passes must run a real KX replay.
    for i, (fault, expected) in enumerate([
            ("lines[2] = lines[1]", "unexpected_tick_2"),
            ("lines[-1] = b' ' + lines[-1]", "boundary_mismatch_1"),
            ("lines.pop()", "missing_observation_4"),
            ("lines.append(lines[-1])", "extra_observation"),
            ("lines[-1] = lines[-1].rstrip()", "incomplete_observation"),
            ("lines[1] = b'x' * 1100000", "observation_too_large"),
            ("result = 7", "kx_exit_7"),
            ("time.sleep(5)", "timeout"),
    ]):
        exe = base / "damaged replay"
        exe.write_text(f"""#!{sys.executable}
import sys, subprocess, time
lines = subprocess.check_output([{str(KX)!r}, *sys.argv[1:]]).splitlines(keepends=True)
result = 0
if sys.argv[sys.argv.index('--script')+1].endswith('actions.jsonl'):
    {fault}
sys.stdout.buffer.writelines(lines)
sys.exit(result)
""")
        exe.chmod(0o700)
        timeout = "1" if expected == "timeout" else "8"
        run(f"fault-{i}", path, "--timeout", timeout, binary=exe, code=2, error=expected)
    print("ok no overwrite, missed ticks, divergent boundaries, short writes, bad exit and timeout")


with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    (base / "model.json").write_text(json.dumps(MODEL))
    physical()
    cropped()
    controls()
    failures()
