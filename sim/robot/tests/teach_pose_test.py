"""Black-box creation, replay, sensor and negative checks for robot_teach_pose."""

import hashlib
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[3]
TEACH = ROOT / "tools" / "robot_teach_pose.py"
KX = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/kx").resolve(strict=True)


def line(item):
    return (json.dumps(item) + "\n").encode()


def teach(folder, *args, code=0):
    cmd = [sys.executable, "-B", TEACH, *args, "--kx", KX]
    result = subprocess.run(cmd, check=False, capture_output=True, cwd=folder, timeout=30)
    assert result.returncode == code, (cmd, result.stdout[:1000], result.stderr)
    report = json.loads(result.stdout)
    assert report["ok"] is (code == 0)
    return report


def exercise(tmp, kind):
    subprocess.run(
        [
            sys.executable,
            "-B",
            ROOT / "tools/robot_station.py",
            kind,
            "--seed",
            "3",
            "--demo",
            "--out",
            tmp,
        ],
        check=True,
        stdout=subprocess.PIPE,
    )
    scene = json.loads((tmp / "model.json").read_bytes())
    old_goal = scene.pop("goal")
    if kind == "lathe":
        scene["goal"] = dict(old_goal, point=[12, 12, 12])
    original = line(scene)
    (tmp / "input.json").write_bytes(original)
    step = json.loads((tmp / "show.jsonl").read_bytes())
    tape = line(dict(step, ticks=100)) + line({"op": "step", "ticks": 260})
    (tmp / "moves.jsonl").write_bytes(tape)
    args = ["input.json", "--tool", "tool", "--script", "moves.jsonl", "--out", "task"]
    report = teach(tmp, *args)
    task = tmp / "task"
    assert report["tick"] == 360 and report["held"] >= 60 and not report["idle_success"]
    assert (task / "original-model.json").read_bytes() == (tmp / "input.json").read_bytes() == original
    assert (task / "show.jsonl").read_bytes() == (tmp / "moves.jsonl").read_bytes() == tape
    source = json.loads((task / "source.json").read_bytes())
    assert report == dict(source, ok=True, verified=False)
    assert set(source["sha256"]) == {"original-model.json", "model.json", "show.jsonl", "reference.json"}
    for name, digest in source["sha256"].items():
        assert digest == hashlib.sha256((task / name).read_bytes()).hexdigest()
    audit = subprocess.check_output(
        [KX, "robot", "run", "model.json", "--script", "show.jsonl", "--require-held"], cwd=task
    )
    assert hashlib.sha256(audit).hexdigest() == source["audit_sha256"]
    last = json.loads(audit.splitlines()[-1])
    assert last["goal"]["held"] == report["held"] and last["goal"]["success"]
    body = last["bodies"]["tool"]
    expected = {
        "link": "tool",
        "point": body["p"],
        "quat": body["q"],
        "radius": 0.03,
        "angle_tolerance": 0.08,
        "max_speed": 0.05,
        "max_angular_speed": 0.1,
        "hold": 60,
    }
    assert json.loads((task / "model.json").read_bytes()) == dict(scene, goal=expected)
    views = json.loads((task / "reference.json").read_bytes())
    assert set(views) == {"v0", "v1", "v2"}
    scans = b"".join(line({"op": "scan", "ray": k, "width": 128, "height": 96}) for k in views)
    frames = subprocess.check_output(
        [KX, "robot", "run", "input.json", "--sensors-only"], cwd=tmp, input=tape + scans
    ).splitlines()
    for name, frame in zip(views, frames[-3:]):
        image = views[name]
        assert image.keys() == {"width", "height", "ray", "fov_y", "aspect", "distances"}
        assert image == json.loads(frame)["scan"] and len(image["distances"]) == 128 * 96
    assert teach(tmp, *args, code=2)["error"] == "output_exists"
    assert teach(tmp, "--verify", "task") == dict(report, verified=True)
    for name in ("show.jsonl", "model.json", "reference.json", "source.json"):
        path = task / name
        raw = path.read_bytes()
        # Still valid JSON, but the source must account for these exact bytes.
        path.write_bytes(b" " + raw)
        teach(tmp, "--verify", "task", code=3)
        path.write_bytes(raw)
    print("ok", kind, "physical tool pose, untouched model state, three depth exposures and provenance")

    if kind != "bench":
        return

    def reject(world=scene, commands=tape, tool="tool"):
        (tmp / "input.json").write_bytes(line(world))
        (tmp / "moves.jsonl").write_bytes(commands)
        fail = teach(
            tmp, "input.json", "--tool", tool, "--script", "moves.jsonl", "--out", "bad", code=2
        )
        assert not (tmp / "bad").exists()
        return fail["error"]

    assert reject(tool="missing") == reject(tool=scene["rays"][0]["link"]) == "need_dynamic_tool"
    assert reject(commands=tape + line({"op": "reset"})) == "invalid_demonstration"
    assert reject(commands=line(dict(step, ticks=1))) == "demonstration_too_short"
    # Slow at the endpoint, but the preceding 60 ticks include real motion.
    assert reject(commands=line(dict(step, ticks=70))) == "final_hold_not_met"
    assert (
        reject(commands=line({"op": "step", "ticks": 120}) + line(dict(step, ticks=2)))
        == "tool_still_moving"
    )
    assert reject(commands=line(dict(step, teleport=True))) == "rejected_demonstration"
    assert reject(dict(scene, rays=scene["rays"][:2])) == "missing_fixed_views"
    assert (
        reject(dict(scene, goal=old_goal, checkpoints=[dict(old_goal, id="prior")]))
        == "conflicting_task"
    )
    assert reject(dict(scene, score={})) == "invalid_model"
    reject(dict(scene, drives=scene["drives"][:-1]))
    (tmp / "input.json").write_bytes(original)
    (tmp / "moves.jsonl").write_bytes(line({"op": "step", "ticks": 360}))
    assert teach(tmp, *args[:-1], "rest")["idle_success"]
    print(
        "ok rejected reset, invalid tool, camera and task conflicts, moving or short final hold, idle control"
    )


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        for kind in ("bench", "lathe"):
            exercise(Path(tmp) / kind, kind)
