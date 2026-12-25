"""Exercise planning through the public CLI and replay in independent processes."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1]).resolve()
ROBOT = Path(__file__).resolve().parents[1]


def cli(*args, code=0):
    p = subprocess.run([KX, "robot", *map(str, args)], cwd=tmp, input="",
                       capture_output=True, timeout=30, text=True)
    assert p.returncode == code, (args, p.returncode, p.stdout[-300:], p.stderr)
    return [json.loads(line) for line in p.stdout.splitlines()]


def exercise(model, *goal, options=()):
    tape = tmp / "steps.jsonl"
    args = ["plan", model, *goal, *options]
    result, = cli(*args, "--record", tape)
    assert result["success"] and result["verified"] and 0 < result["rollouts"] <= 96
    assert result["best"]["distance"] < result["baseline"]["distance"]
    assert [json.loads(line) for line in tape.read_text().splitlines()] == result["actions"]
    assert [result] == cli(*args)
    error, = cli(*args, "--record", tape, code=2)
    assert error["error"] == "record_exists"
    end = cli("run", model, *goal, "--script", tape, "--require-held")[-1]
    g = end["goal"]
    assert g["point"] == result["point"] and end["tick"] == result["ticks"]
    assert g["success"] and g["held"] == result["best"]["held"] >= g["hold"]
    assert g["distance"] == result["best"]["distance"] <= g["radius"]
    speed = math.hypot(*end["bodies"][g["link"]]["v"])
    assert speed <= g["max_speed"] and abs(speed-result["best"]["speed"]) < 1e-6
    tape.unlink()
    print("ok plan", result["scene"], result["point"], result["rollouts"], "trials, m", g["distance"])
    return result


def check_tasks():
    exercise("arm")
    exercise("arm", "--goal", -1.9, 1.25, 0)
    exercise("arm", "--goal", .888697, .825999, 0)
    exercise("rover", "--goal", 0, .36, -1)
    # The stop is an explicit write to the same channels as the motion.
    edited = exercise("rover", "--goal", .7, .36, -.5, options=(
        "--template", ROBOT / "tasks/rover.jsonl", "--tune", "left@1,right@1"))
    assert edited["parameters"] == 2 and edited["actions"][1]["set"] == {"left": 0, "right": 0}
    template = ROBOT / "tasks/gantry.jsonl"
    edited = exercise("gantry", "--goal", .65, .2, 0,
                      options=("--template", template, "--tune", "rail_x"))
    assert edited["parameters"] == 1
    expected = [json.loads(line) for line in template.read_text().splitlines()]
    expected[2]["set"]["rail_x"] = edited["actions"][2]["set"]["rail_x"]
    assert edited["actions"] == expected
    # No built-in model, goal, or demonstration. Two non-axis-aligned joints.
    turntable = tmp / "turntable.json"
    subprocess.run([sys.executable, ROBOT.parents[1] / "tools/import_urdf.py",
                    "--cylinder-hull", ROBOT / "examples/tilted.urdf", "-o", turntable],
                   check=True, capture_output=True)
    exercise(turntable, "--reach", "barrel", -.125, .936, -.069)
    assert cli("plan", turntable, code=2)[0]["error"] == "missing_goal"
    assert cli("plan", turntable, "--reach", "base", 0, 0, 0, code=2)[0]["error"] == "bad_point"


def ordered_plan():
    spec = json.loads((ROBOT / "scenes/gantry.json").read_text())
    spec["checkpoints"] = [
        dict(id="lifted", link="parcel", point=[-1, 1.2, 0], radius=.15, attached="grip", hold=10),
        dict(id="placed", link="parcel", point=[.65, .2, 0], contact="floor",
             released=True, hold=5, maintain=True),
    ]
    source = tmp / "ordered.json"
    source.write_text(json.dumps(spec))
    result = exercise(source, "--goal", .65, .2, 0, options=(
        "--template", ROBOT / "tasks/gantry.jsonl", "--tune", "rail_x"))
    assert result["baseline"]["passed"] == 1 and result["best"]["passed"] == 2
    assert [c["id"] for c in result["checkpoints"]] == ["lifted", "placed"]
    first, last = [c["completed_at"] for c in result["checkpoints"]]
    assert 200 < first < 400 and 820 < last < result["ticks"]
    impossible = tmp / "too-short.jsonl"
    impossible.write_text('{"op":"step","ticks":40,"set":{"rail_x":0}}\n')
    error, = cli("plan", source, "--template", impossible, code=2)
    assert error["error"] == "plan_too_short"


def negatives():
    tape = tmp / "unsolved.jsonl"
    # Z is unreachable in the arm plane. Do not publish a false solution.
    for n in (1, 9):
        result, = cli("plan", "arm", "--goal", 1, 2, 3, "--budget", n, "--record", tape, code=3)
        assert result["verified"] and not result["success"] and result["rollouts"] == n
        assert result["best"]["distance"] > 2.9 and not tape.exists()
    # Passing through a qualifying state and leaving it is not a valid plan.
    template = tmp / "template.jsonl"
    template.write_text((ROBOT / "tasks/arm.jsonl").read_text() +
                        '{"op":"step","ticks":240,"set":{"shoulder":0,"elbow":0}}\n')
    g = cli("run", "arm", "--script", template, "--require-success")[-1]["goal"]
    assert g["success"] and g["held"] == 0
    cli("run", "arm", "--script", template, "--require-held", code=3)
    result, = cli("plan", "arm", "--template", template, "--budget", 1, code=3)
    assert not result["success"] and result["best"]["held"] == 0
    for args in [("--tune", "bad"), ("--tune", "shoulder,shoulder"), ("--tune", "elbow@0"),
                 ("--tune", "shoulder@2"), ("--tune", "tool_mount"), ("--budget", 0),
                 ("--budget", 513), ("--goal", 0, 1), ("--goal", 0, 1, 1001),
                 ("--reach", "tool", 0, 1, 0), ("--template", "missing"), ("--view",)]:
        assert cli("plan", "arm", *args, code=2)[0]["ok"] is False
    assert cli("plan", "gantry", "--tune", "grip", code=2)[0]["error"] == "bad_tune"
    for content, err in [
        ("", "empty_template"), ("{", "bad_json"), ('{"op":"reset"}', "bad_op"),
        ('{"op":"step","ticks":2,"set":{"elbow":0}}', "plan_too_short"),
        ('{"op":"step","ticks":120,"set":{"elbow":3}}', "bad_target"),
        ('{"op":"step","ticks":120,"set":{"elbow":0,"elbow":1}}', "duplicate_drive"),
        ('{"op":"step","ticks":120}', "no_parameters"),
        ('{"op":"step","ticks":2400}\n'*3, "plan_too_long"),
        ('{"op":"step","ticks":1,"set":{"elbow":0}}\n'*65, "too_many_parameters"),
    ]:
        template.write_text(content)
        error, = cli("plan", "arm", "--template", template, "--record", tape, code=2)
        assert error["error"] == err and not tape.exists(), error
    print("ok plan limits, unchanged inputs, unreachable goal, transient success and rejected templates")


with tempfile.TemporaryDirectory() as directory:
    tmp = Path(directory)
    check_tasks()
    ordered_plan()
    negatives()
