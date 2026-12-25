"""Black-box workspace, observation and transfer checks for the oblique slides."""

import itertools
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import instructions
import panel
import panel_policy
import panel_skew
import route
import route_policy
import sensor_session


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
MAX_RIG = 2**31 - 1
VIEW = dict(op="scan", ray="eye", width=128, height=96, rgb=True)
SENSORS = ("--sensors-only", "--noise-mm", "5", "--dropout", ".1", "--seed", "3")


def run(model, commands, *options):
    tape = b"".join(json.dumps(c).encode() + b"\n" for c in commands)
    proc = subprocess.run(
        [KX, "robot", "run", model, *options], input=tape, capture_output=True, timeout=20
    )
    rows = proc.stdout.splitlines()
    assert proc.returncode == 0 and len(rows) == len(commands) + 1, proc.stdout[-300:]
    assert all(json.loads(line)["ok"] for line in rows)
    return rows


def workspace(root):
    for value in (-1, MAX_RIG + 1, True, 0.5):
        try:
            panel_skew.machine(rig=value)
        except ValueError:
            continue
        raise AssertionError(value)

    corners = list(itertools.product((-1.0, 1.0), (-0.62, 0.62)))
    rigs = (*range(16), 16, MAX_RIG)
    slopes = set()
    worst = 0
    for rig in rigs:
        scene = panel.machine("skew", rig=rig)
        assert scene == panel_skew.machine(rig=rig)
        model = root / f"table-{rig}.json"
        model.write_text(json.dumps(scene))
        axes = {d["b"]: d for d in scene["drives"]}
        first, second = axes["slider"], axes["boom"]
        assert {first["id"], second["id"]} == {"m0", "m1"}
        assert all(d["type"] == "slide" for d in axes.values())
        ex, _, ez = second["axis"]
        slopes.add(round(ex / ez, 6))
        assert 0.17 < abs(ex) < 0.31 and abs(ez) > 0.95
        # Analytic inverse only for the geometric fixture. The controllers
        # below never get the axes, home world coordinates or actual pose.
        commands = []
        points = [*corners, (0, panel.HOME)]
        for x, z in points:
            q2 = (z - panel.HOME) / ez
            q1 = (x - ex * q2) / first["axis"][0]
            assert first["low"] < q1 < first["high"] and second["low"] < q2 < second["high"]
            targets = {first["id"]: q1, second["id"]: q2}
            commands.append(dict(op="step", ticks=300, set=targets))
        rows = run(model, commands)
        for (x, z), row in zip(points, rows[1:]):
            bodies = json.loads(row)["bodies"]
            assert not any(bodies[k]["contacts"] for k in ("tip", "boom", "slider"))
            worst = max(worst, math.dist(bodies["tip"]["p"], [x, 0.56, z]))
    assert len(slopes) >= 4 and worst < 0.010, (slopes, worst)
    print(f"ok {len(rigs)} rigs, four corners and home, worst 3D error {worst*1000:.2f} mm")


def twins(root):
    probe = dict(op="step", ticks=160, set={"m1": -0.68})
    tests = [VIEW, probe, VIEW, dict(op="reset"), VIEW]
    a, b = [run(root / f"table-{rig}.json", tests, *SENSORS) for rig in (0, 1)]
    assert a[:2] == b[:2] == a[-2:] == b[-2:]
    points = [panel_policy.locate(json.loads(r[3])["scan"], panel_policy.TIP) for r in (a, b)]
    left, right = points
    assert left[0] < -0.17 and right[0] > 0.17 and abs(left[1] - right[1]) < 0.025
    print(f"ok identical initial sensors, same probe, {math.dist(*points):.3f} m visual separation")


def transfer(root, rig):
    memory = {}
    for seed in (0, 1):
        folder = root / f"learn-{rig}-{seed}"
        folder.mkdir()
        board = panel.machine("skew", seed, panel.ORDER, rig)
        _, audit = sensor_session.evaluate(
            KX, folder, board, lambda r: panel_policy.run(r, panel.ORDER, memory), seed, 5, 0.1, False
        )
        assert audit[-1]["passed"] == 8
        assert all(c["forbidden_contact_at"] == -1 for c in audit[-1]["checkpoints"])

    folder = root / f"route-{rig}"
    folder.mkdir()
    scene = route.machine("skew", 3, rig=rig, post="returning")
    events = []

    def note(event, tick, **info):
        events.append((event, tick))

    def controller(request):
        route_policy.run(request, instructions.compile_task(route.DEFAULT), memory, note)

    frozen = json.dumps(memory)
    _, audit = sensor_session.evaluate(KX, folder, scene, controller, 3, 5, 0.1, False)
    assert json.dumps(memory) == frozen
    end = audit[-1]
    assert end["passed"] == 6 and end["safety"]["violation_at"] == -1
    assert end["goal"]["held"] >= 24 and end["bodies"]["blue"]["contacts"] == ["deck"]
    touches = {p["pair"][1]: p for p in end["touch_pairs"]}
    assert touches["blue"]["ticks"] > 100 and not touches["violet"]["ticks"]
    impacts = [e["applied_at"] for e in end["contact_impulses"]]
    pauses = [t for e, t in events if e == "pause"]
    turns = [t for e, t in events if e == "reroute"]
    hit = touches["blue"]["first_at"]
    assert len(impacts) == len(pauses) == len(turns) == 2
    assert 0 < hit < impacts[0] < pauses[0] < turns[0] < impacts[1] < pauses[1] < turns[1]
    print(f"ok rig {rig}, two learned boards, six transfer gates and two detours, tick {end['tick']}")
    return folder


def discover(root):
    # Start a new controller process with anonymous drives and no learned file.
    out = root / "discover"
    trial = subprocess.run(
        [
            sys.executable,
            Path(__file__).resolve().parents[3] / "tools" / "robot_task.py",
            "skew",
            route.DEFAULT,
            "--discover",
            "--rig", "15",
            "--seed", "3",
            "--post", "returning",
            "--out", out,
            "--kx", KX,
        ],
        capture_output=True,
        timeout=30,
    )
    assert trial.returncode == 0, (trial.stdout[-800:], trial.stderr[-400:])
    report = json.loads(trial.stdout)
    assert report["passed"] == 6 and report["replay_identical"] and report["policy_stop"] is None
    assert not (out / "calibration.json").exists()
    with (out / "observations.jsonl").open("rb") as source:
        first = json.loads(source.readline())
    assert first["scene"] == "episode" and set(first["drives"]) == {"j0", "j1", "j2"}
    assert not any("axis" in d for d in first["drives"].values())
    # Compare the policy's inferred displacement vectors to the fixture only
    # after policy termination. No physical model is sent to the controller.
    drives = {d["id"]: d for d in json.loads((out / "model.json").read_bytes())["drives"]}
    log = [json.loads(x) for x in (out / "policy.stderr").read_bytes().splitlines()]
    axes = next(e for e in log if e["event"] == "axes")
    fit = next(e for e in log if e["event"] == "fit")
    assert drives[axes["tap"]]["b"] == "tip"
    assert set(axes["planar"]) == set(drives) - {axes["tap"]}
    for i, name in enumerate(axes["planar"], 1):
        predicted = [w[i] for w in fit["weights"]]
        assert math.dist(predicted, drives[name]["axis"][::2]) < 0.02
    print(f"ok anonymous discovery, measured axes agree, visual RMS {fit['rms']*1000:.2f} mm")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        workspace(root)
        twins(root)
        runs = {rig: transfer(root, rig) for rig in (0, 1, 15, MAX_RIG)}
        # Preserve the action tape and layout, changing only the rail direction.
        trial = subprocess.run(
            [
                KX,
                "robot",
                "run",
                runs[1] / "model.json",
                "--script",
                runs[0] / "actions.jsonl",
                "--require-held",
            ],
            capture_output=True,
            timeout=20,
        )
        end = json.loads(trial.stdout.splitlines()[-1])
        assert trial.returncode == 3 and end["passed"] == 0 and not end["goal"]["held"]
        print("ok replaying rig 0 actions on the mirrored rail fails the first gate")
        discover(root)


if __name__ == "__main__":
    main()
