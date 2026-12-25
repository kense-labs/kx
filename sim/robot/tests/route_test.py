"""Black-box tests for motor transfer, language grounding and physical causality."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

from evaluate_route import TASKS, ROOT, measure, read_end, swapped

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
ROBOT = ROOT / "sim" / "robot"


def run(kind, task, folder, *options, code=0):
    command = [
        sys.executable,
        ROOT / "tools/robot_task.py",
        kind,
        task,
        "--kx",
        KX,
        "--out",
        folder,
        *options,
    ]
    trial = subprocess.run(command, capture_output=True, timeout=30)
    assert trial.returncode == code, (command, trial.stdout, trial.stderr)
    report = json.loads(trial.stdout)
    if code == 2:
        assert not report["success"] and not folder.exists()
        return
    assert report["success"] == (code == 0)
    assert (folder / "calibration.json").read_bytes() == (
        ROBOT / "calibrations" / (kind + ".json")
    ).read_bytes()
    for row in map(json.loads, (folder / "observations.jsonl").read_bytes().splitlines()):
        assert row["scene"] == "episode"
        assert (
            not {"bodies", "checkpoints", "goal", "impulses_applied", "safety", "touch_pairs", "passed"}
            & row.keys()
        )
    return measure(folder, report)


def check(base):
    plain, shifted = base / "plain", base / "shifted"
    before = run("scara", TASKS[0], plain, "--seed", "3", "--post", "loose", "--mode", "plan")
    after = run(
        "scara",
        "press red, then push the blue puck to the green target, then press gold",
        shifted,
        "--seed",
        "3",
        "--post",
        "bumped",
        "--mode",
        "plan",
    )
    assert before["routes"] == [1] and not before["replans"]
    assert after["routes"][0] > 1 and after["replans"] == 1 and after["passed"] == 6
    assert after["contacts"]["blue"] > 100 and after["contacts"]["violet"] == 0
    assert (shifted / "actions.jsonl").read_bytes() == (ROBOT / "tasks/route.jsonl").read_bytes()
    assert json.loads((shifted / "original-model.json").read_text()) == json.loads(
        (ROBOT / "scenes/route.json").read_text()
    )
    with (plain / "observations.jsonl").open() as a, (shifted / "observations.jsonl").open() as b:
        for _ in range(3):
            assert a.readline() == b.readline()
    old = swapped(KX, plain, shifted)
    assert not old["success"] and old["safety"]["pair"] == ["blue", "post"]
    print("ok displaced post, identical first survey, replanned sweep and failed tape swap")
    for mode in ("direct", "hover"):
        folder = base / mode
        r = run("scara", TASKS[0], folder, "--seed", "3", "--mode", mode, code=3)
        if mode == "direct":
            assert r["safety"]["pair"] == ["blue", "post"] and r["contacts"]["blue"] > 0
        else:
            assert r["contacts"]["blue"] == 0
            stationary = read_end(folder)["bodies"]["blue"]["p"]
            start = json.loads((folder / "audit.jsonl").read_bytes().splitlines()[0])["bodies"]["blue"][
                "p"
            ]
            assert max(abs(x - y) for x, y in zip(start, stationary)) < 0.003
    print("ok physical push, direct collision and raised tool controls")
    pair = run("plotter", TASKS[4], base / "both", "--seed", "82")
    assert pair["passed"] == 10 and len(pair["final_errors_m"]) == 2
    for i in (2, 3, 5, 6):
        run("polar", TASKS[i], base / f"polar-{i}", "--seed", str(16000 + i))
    run("polar", TASKS[0], base / "annulus", "--seed", "16001")
    print("ok repeated key, repeated puck, spatial references, opposite destinations and joint layouts")
    red = base / "red"
    run("scara", "按红键", red)
    tape = (red / "actions.jsonl").read_bytes()
    twice = subprocess.run(
        [KX, "robot", "run", red / "model.json", "--require-held"],
        input=tape * 2,
        capture_output=True,
        timeout=20,
    )
    end = json.loads(twice.stdout.splitlines()[-1])
    assert (
        twice.returncode == 3
        and end["safety"]["pair"] == ["tip", "red"]
        and end["goal"]["held"] == 0
        and end["goal"]["success"]
    )
    # A partial release and a second depression before the lift gate
    # both fall inside an allowed contact window. Count contact onsets.
    actions = tape.splitlines(keepends=True)
    press = next(i for i, row in enumerate(actions) if json.loads(row).get("set", {}).get("tap") == 0.23)
    actions[press + 1 : press + 1] = [b'{"op":"step","ticks":18,"set":{"tap":0}}\n', actions[press]]
    bounce = subprocess.run(
        [KX, "robot", "run", red / "model.json", "--require-held"],
        input=b"".join(actions),
        capture_output=True,
        timeout=20,
    )
    end = json.loads(bounce.stdout.splitlines()[-1])
    assert bounce.returncode == 3 and end["safety"]["pair"] == ["tip", "red"] and end["passed"] == 1
    run("scara", "按红键，再把红色圆片推到金色目标区", base / "wrong", code=2)
    run("scara", "按红键，再抓杯子", base / "partial", code=2)
    run("scara", "把蓝色圆片推到金色目标区，再把紫色圆片推到金色目标区", base / "occupied", code=2)
    run("scara", TASKS[0], base / "rig", "--rig", "7", code=2)
    blackout = run("scara", TASKS[0], base / "blind", "--dropout", "1", code=3)
    assert blackout["passed"] == 0 and blackout["tick"] == 72 and not any(blackout["contacts"].values())
    print(
        "ok extra touch after completion, unavailable objects, invalid suffix, missing calibration and blackout"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(tmp))
