"""Exercise the public depth-path commands, independent audits and zero-shift recovery."""

import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
TOOLS = ROOT / "tools"
RIG = ROOT / "sim/robot/examples/path_rigs.py"
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)
EN = "follow the depth path"
ZH = "按示范依次对齐工具"
VIEWS = {"v0", "v1", "v2"}
OFFSET = 0.18


def cli(tmp, script, *args, code=0):
    p = subprocess.run(
        [sys.executable, "-B", TOOLS / script, *args, "--kx", tmp / "kx"],
        cwd=tmp,
        env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1", TMPDIR=str(tmp)),
        timeout=120,
        check=False,
        capture_output=True,
    )
    assert p.returncode == code, (script, p.returncode, p.stdout[-900:], p.stderr[-500:])
    return json.loads(p.stdout)


def negative_inputs(tmp):
    def reject(*options):
        r = cli(tmp, "robot_use.py", "model.json", EN, "--out", "bad", *options, code=2)
        assert not r["success"] and not (tmp / "bad").exists()
        return r["detail"]

    assert reject() == "path_reference_required"
    reject("--demonstration", "absent.jsonl")
    reject("--view", "v0", "--reference", "reference.json")
    ref = json.loads((tmp / "reference.json").read_bytes())
    frame = ref["frames"].pop()
    (tmp / "bad-ref.json").write_text(json.dumps(ref))
    assert reject("--reference", "bad-ref.json") == "path_goals_mismatch"
    ref["frames"].append(frame)
    frame["v1"]["rgb"] = [0] * 12288
    (tmp / "bad-ref.json").write_text(json.dumps(ref))
    assert reject("--reference", "bad-ref.json") == "invalid_pose_view"
    print("ok missing reference, incompatible options, wrong frame count and RGB rejected")


def check_policy(folder, row, phrase, cold):
    # Only the public job and the projected input are visible to this policy.
    job = json.loads((folder / "job.json").read_bytes())
    expected = {"instruction": phrase, "reference": json.loads((folder / "reference.json").read_bytes())}
    if cold:
        expected["no_reuse"] = True
    assert job == expected and job["reference"].keys() == {"v", "frames"}
    assert (
        hashlib.sha256((folder / "reference.json").read_bytes()).hexdigest() == row["reference_sha256"]
    )
    for frame in job["reference"]["frames"]:
        assert frame.keys() == VIEWS
        for scan in frame.values():
            assert scan.keys() == {"width", "height", "fov_y", "aspect", "ray", "distances"}
    shots = 0
    with (folder / "input.jsonl").open("rb") as stream:
        for raw in stream:
            state = json.loads(raw)
            keys = {"v", "hz", "tick", "controls"}
            assert state["controls"] == list("abcdef")
            if "scan" in state:
                keys.add("scan")
                scan = state["scan"]
                assert scan.keys() == {"width", "height", "fov_y", "aspect", "ray", "distances"}
                assert scan["ray"] in VIEWS and (scan["width"], scan["height"]) == (128, 96)
                assert len(scan["distances"]) == 128 * 96
                shots += 1
            assert state.keys() == keys
    assert shots == row["scans"] and shots > 0
    events = [json.loads(s) for s in (folder / "policy.stderr").read_bytes().splitlines()]
    visits = [e for e in events if e["event"] == "waypoint"]
    assert [e["choice"] for e in visits] == row["route"]
    assert [e["source"] for e in visits] == [None, None, None if cold else 1]
    assert [e["tick"] for e in events if e["event"] == "arrived"] == [r["tick"] for r in row["arrivals"]]
    return events


def record(tmp, name, model="model.json", *, cold=False):
    phrase = EN if cold else ZH
    flags = ["--no-reuse"] if cold else []
    result = cli(
        tmp, "robot_use.py", model, phrase, "--reference", "reference.json", "--out", name, *flags
    )
    assert result == json.loads((tmp / name / "summary.json").read_bytes())
    assert result["success"] and result["attempts"] == 1
    row = result["rounds"][0]
    assert row["method"] == "sequence" and row["replay_identical"] and not row["stop"]
    assert row["route"] == (["start", "neutral", "neutral"] if cold else ["start", "predict", "recall"])
    assert row["path_length"] == len(row["arrivals"]) == 3 and row["passed"] == 2 and row["held"] >= 60
    previous = 0
    for index, visit in enumerate(row["arrivals"], 1):
        assert visit["index"] == index and previous < visit["tick"]
        assert 0 <= visit["completed_at"] <= visit["tick"]
        assert visit["held"] == 60 and visit["physical"] and visit["departed"] and visit["matched"]
        assert visit["distance"] <= 0.03 and visit["angle_error"] <= 0.08
        assert visit["views"].keys() == VIEWS
        for image in visit["views"].values():
            assert image["expected"] >= 24 and image["matched"] >= 0.85 * image["expected"]
            assert 0 <= image["error"] <= 0.008
        previous = visit["tick"]
    assert previous == row["ticks"]
    events = check_policy(tmp / name / "round-01", row, phrase, cold)
    return row, events


def audit(tmp, name):
    report = cli(tmp, "robot_use_verify.py", name)
    assert report["ok"] and report["success"] and report["decisions_identical"]
    assert report["audit_identical"] and report["replay_identical"]


def tamper(tmp):
    audit(tmp, "active")
    root = tmp / "active"
    # Change just the initial anonymized packet, leaving the raw sensor record intact.
    with (root / "round-01/input.jsonl").open("r+b") as stream:
        first = stream.readline()
        altered = first.replace(b'"a"', b'"z"', 1)
        assert altered != first
        stream.seek(0)
        stream.write(altered)
        stream.flush()
        bad = cli(tmp, "robot_use_verify.py", "active", code=3)
        assert not bad["ok"] and bad["error"] == "input_mismatch"
        stream.seek(0)
        stream.write(first)
    path = root / "summary.json"
    row = json.loads(path.read_bytes())
    row["rounds"][0]["arrivals"][1]["held"] = 59
    path.write_text(json.dumps(row))
    bad = cli(tmp, "robot_use_verify.py", "active", code=3)
    assert not bad["ok"] and bad["error"] == "session_summary_mismatch"
    print("ok active A-B-A and full verification, altered input and intermediate hold rejected")


def no_reuse(tmp, active):
    row, events = record(tmp, "cold", cold=True)
    audit(tmp, "cold")
    assert all(not any(e["motors"]) for e in events if e["event"] == "start")
    assert row["ticks"] > active["ticks"] and row["scans"] > active["scans"]
    print("ok --no-reuse independently reacquires all three targets")


def shifted(tmp, active):
    model = json.loads((tmp / "model.json").read_bytes())
    drive = next(d for d in model["drives"] if d["id"] == "m0")
    t = active["arrivals"][1]["tick"]
    drive["zero_shift"] = {"tick": t + 1, "offset": OFFSET}
    (tmp / "slipped.json").write_text(json.dumps(model))
    row, events = record(tmp, "slip", "slipped.json")
    audit(tmp, "slip")
    assert row["arrivals"][:2] == active["arrivals"][:2]
    first = [e for e in events if e["event"] == "confirm" and e["index"] == 1][-1]
    start = next(e for e in events if e["event"] == "start" and e["index"] == 3)
    finish = [e for e in events if e["event"] == "confirm" and e["index"] == 3][-1]
    assert start["motors"] == first["motors"] and start["gap"] > finish["gap"]
    assert any(e["event"] == "adjust" and e["index"] == 3 for e in events)
    correction = (start["motors"][0] - finish["motors"][0]) * drive["high"]
    assert math.isclose(correction, OFFSET, abs_tol=0.04)
    folder = tmp / "slip/round-01"
    with (folder / "observations.jsonl").open("rb") as stream:
        assert all(b'"zero_offset"' not in raw and b'"applied_target"' not in raw for raw in stream)
    with (folder / "audit.jsonl").open("rb") as stream:
        initial = json.loads(next(stream))
        for raw in stream:
            pass
        final = json.loads(raw)
    assert initial["drives"]["m0"]["zero_offset"] == 0
    assert math.isclose(final["drives"]["m0"]["zero_offset"], OFFSET, abs_tol=1e-6)
    print("ok hidden m0 zero shift after B, recalled A corrected using depth feedback")


def main(tmp):
    shutil.copy2(KX, tmp / "kx")
    subprocess.run(
        [sys.executable, "-B", RIG, "lathe", "--seed", "0", "--out", tmp / "input"], check=True
    )
    cli(
        tmp,
        "robot_teach_path.py",
        "input/model.json",
        "--script",
        "input/show.jsonl",
        "--tool",
        "tool",
        "--out",
        "task",
    )
    for name in ("model.json", "reference.json"):
        (tmp / "task" / name).rename(tmp / name)
    # Each public control call must work without the demonstration, sampling
    # times or source manifests anywhere in the test directory.
    shutil.rmtree(tmp / "input")
    shutil.rmtree(tmp / "task")
    negative_inputs(tmp)
    active, _ = record(tmp, "active")
    with ThreadPoolExecutor(max_workers=3) as pool:
        cases = [
            pool.submit(tamper, tmp),
            pool.submit(shifted, tmp, active),
            pool.submit(no_reuse, tmp, active),
        ]
        for case in cases:
            case.result()


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        main(Path(work))
