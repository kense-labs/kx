"""Black-box test of timed KX dwell extraction, checkpoint scoring and clean depth replay."""

import hashlib
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
TEACH = ROOT / "tools/robot_teach_path.py"
RIG = ROOT / "sim/robot/examples/path_rigs.py"
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)


def lines(items):
    return b"".join((json.dumps(x, separators=(",", ":")) + "\n").encode() for x in items)


def teach(tmp, *args, code=0):
    p = subprocess.run(
        [sys.executable, "-B", TEACH, *args, "--kx", KX],
        check=False,
        cwd=tmp,
        capture_output=True,
        timeout=30,
    )
    assert p.returncode == code, (args, p.returncode, p.stdout[:1000], p.stderr)
    obj = json.loads(p.stdout)
    assert obj.get("ok", obj.get("success")) is (code == 0)
    return obj


def replay(tmp, commands, *args, code=0):
    p = subprocess.run(
        [KX, "robot", "run", "model.json", *args],
        check=False,
        cwd=tmp,
        input=lines(commands),
        capture_output=True,
        timeout=30,
    )
    assert p.returncode == code, (p.returncode, p.stdout[-500:], p.stderr)
    return list(map(json.loads, p.stdout.splitlines()))


def verify_task(folder, report, original, tape):
    task = json.loads((folder / "model.json").read_bytes())
    ref = json.loads((folder / "reference.json").read_bytes())
    assert ref.keys() == {"v", "frames"} and ref["v"] == 1
    stops = report["at"]
    assert len(ref["frames"]) == len(stops)
    assert len(report["held"]) == len(stops) and min(report["held"]) >= 60
    assert (folder / "original-model.json").read_bytes() == original
    assert (folder / "show.jsonl").read_bytes() == tape
    meta = json.loads((folder / "source.json").read_bytes())
    assert dict(meta, ok=True, verified=False) == report
    for name, digest in meta["sha256"].items():
        assert digest == hashlib.sha256((folder / name).read_bytes()).hexdigest()
    assert [hashlib.sha256(lines([f])).hexdigest() for f in ref["frames"]] == meta["frame_sha256"]
    assert dict(json.loads(original), goal=task["goal"], checkpoints=task["checkpoints"]) == task
    assert [c["id"] for c in task["checkpoints"]] == [f"path{i}" for i in range(1, len(stops))]
    audit = subprocess.check_output(
        [KX, "robot", "run", "model.json", "--script", "show.jsonl", "--require-held"], cwd=folder
    )
    assert hashlib.sha256(audit).hexdigest() == meta["audit_sha256"]
    last = json.loads(audit.splitlines()[-1])
    assert last["passed"] == len(stops) - 1 and last["goal"]["held"] >= 60
    done = [c["completed_at"] for c in last["checkpoints"]] + [last["goal"]["completed_at"]]
    assert done == report["completed_at"] and all(0 <= d <= t for d, t in zip(done, stops))

    # Independent continuous replay. Split in place, resume each motor at its
    # held effort and target, and take live measurements between the pieces.
    commands, indices = [], []
    tick = 0
    for step in map(json.loads, tape.splitlines()):
        end = tick + step["ticks"]
        current = step
        for target in stops:
            if tick < target <= end:
                commands.append(dict(current, ticks=target - tick))
                indices.append(len(commands))
                commands.extend(
                    {"op": "scan", "ray": v, "width": 128, "height": 96} for v in ("v0", "v1", "v2")
                )
                tick = target
                current = {"op": "step"}
        if tick < end:
            commands.append(dict(current, ticks=end - tick))
        tick = end
    truth = replay(folder, commands, "--require-held")
    sensor = replay(folder, commands, "--sensors-only")
    targets = task["checkpoints"] + [task["goal"]]
    for i, n in enumerate(indices):
        assert truth[n]["tick"] == stops[i]
        body = truth[n]["bodies"]["tool"]
        actual = targets[i].copy()
        actual.pop("id", None)
        assert actual == {
            "link": "tool",
            "point": body["p"],
            "quat": body["q"],
            "radius": 0.03,
            "angle_tolerance": 0.08,
            "max_speed": 0.05,
            "max_angular_speed": 0.1,
            "hold": 60,
        }
        expected = {row["scan"]["ray"]: row["scan"] for row in sensor[n + 1 : n + 4]}
        assert ref["frames"][i] == expected and set(expected) == {"v0", "v1", "v2"}
        for image in expected.values():
            assert image.keys() == {"width", "height", "fov_y", "aspect", "ray", "distances"}
            assert len(image["distances"]) == 128 * 96
    assert teach(folder, "--verify", ".") == dict(report, verified=True)


def exercise(tmp, kind):
    subprocess.run([sys.executable, "-B", RIG, kind, "--seed", "0", "--out", tmp], check=True)
    scene = json.loads((tmp / "model.json").read_bytes())
    a, b, c = map(json.loads, (tmp / "show.jsonl").read_bytes().splitlines())
    if kind == "lathe":
        scene["goal"] = {"link": "tool", "point": [8, 8, 8]}
    original = lines([scene])
    (tmp / "input.json").write_bytes(original)
    base = ["input.json", "--tool", "tool", "--script", "moves.jsonl", "--out"]
    tape = lines([a, b, c])
    (tmp / "moves.jsonl").write_bytes(tape)
    report = teach(tmp, *base, "auto")
    assert report["at"] == [360, 720, 1080] and report["selection"] == "auto"
    verify_task(tmp / "auto", report, original, tape)
    assert teach(tmp, *base, "auto", code=2)["error"] == "output_exists"
    # The final position repeats the first. Reaching just A cannot pass B.
    skipped = replay(tmp / "auto", [dict(c, ticks=1080)], "--require-held", code=3)[-1]
    assert skipped["passed"] == 1 and not skipped["goal"]["success"]
    assert skipped["goal"]["distance"] < 0.03
    print("ok", kind, "auto A-B-A with real hold, end-only rejected")
    if kind != "bench":
        return

    def fail(commands, *flags, model=original):
        (tmp / "moves.jsonl").write_bytes(lines(commands))
        (tmp / "input.json").write_bytes(model)
        row = teach(tmp, *base, "bad", *flags, code=2)
        assert not (tmp / "bad").exists()
        return row["error"]

    assert fail([a]) == "need_two_distinct_dwells"
    assert fail([a, c]) == "need_two_distinct_dwells"
    assert fail([a, b, c], "--at", "180,360,720,1080") == "repeated_pose"
    assert fail([a, b, c], "--at", "70,700,1080") == "sample_not_held"
    assert fail([a, b, c], "--at", "365,1080") == "tool_still_moving"
    assert fail([a, b, dict(c, ticks=4)]) == "tool_still_moving"
    assert fail([a, {"op": "reset"}, b]) == "invalid_demonstration"
    for invalid in (
        "1080",
        "360,720",
        "360,720,1081",
        "720,360,1080",
        "359,360,1080",
        "240,480.5,1080",
        "180,240,360,480,600,720,840,960,1080",
    ):
        fail([a, b, c], "--at", invalid)
    assert fail([a, b, c], model=(tmp / "auto" / "model.json").read_bytes()) == "conflicting_task"
    assert fail([a, b, c], model=lines([dict(scene, rays=scene["rays"][:2])])) == "missing_fixed_views"
    assert fail([a, b] * 4 + [a]) == "too_many_dwells_use_at"
    (tmp / "input.json").write_bytes(original)
    for count in (2, 8):
        (tmp / "moves.jsonl").write_bytes(lines([a, b] * (count // 2)))
        sized = teach(tmp, *base, f"size-{count}")
        assert len(sized["at"]) == len(sized["completed_at"]) == count
    assert (tmp / "size-8" / "reference.json").stat().st_size > 1 << 20

    actuator = scene["drives"][0]
    a["effort"] = {actuator["id"]: actuator["effort"] * 0.8}
    # Partial set, an interrupted approach, and two adjacent pauses at A.
    b["set"] = {k: v for k, v in b["set"].items() if v != a["set"][k]}
    holds = [dict(a, ticks=20), {"op": "step", "ticks": 190}, {"op": "step", "ticks": 150}, b, c]
    (tmp / "moves.jsonl").write_bytes(lines(holds))
    assert teach(tmp, *base, "paused")["at"] == [360, 720, 1080]
    tape = lines([a, b, c])
    (tmp / "moves.jsonl").write_bytes(tape)
    report = teach(tmp, *base, "cuts", "--at", "245,606,1080")
    assert report["at"] == [245, 606, 1080] and report["selection"] == "explicit"
    verify_task(tmp / "cuts", report, original, tape)
    for name in ("model.json", "show.jsonl", "original-model.json", "reference.json", "source.json"):
        path = tmp / "cuts" / name
        original_bytes = path.read_bytes()
        if name == "reference.json":
            obj = json.loads(original_bytes)
            obj["frames"][:2] = reversed(obj["frames"][:2])
            path.write_bytes(lines([obj]))
        else:
            path.write_bytes(b" " + original_bytes)
        teach(tmp, "--verify", "cuts", code=3)
        path.write_bytes(original_bytes)
    print(
        "ok cut inside a step, held effort and partial set, merged pauses, timing and integrity failures"
    )


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        for kind in ("bench", "lathe"):
            exercise(Path(work) / kind, kind)
