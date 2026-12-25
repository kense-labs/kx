"""Real moving-surface calibration and sensor-only tracking through the agent CLI."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
EXAMPLES = ROOT / "sim/robot/examples"
sys.path.insert(0, str(EXAMPLES))
import belt_cell
import belt_policy


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
COLORS = ("red", "green", "blue")
POSITIONS = ("leftmost", "middle", "rightmost")


def surface(folder):
    path = folder / "surface.json"
    floor = dict(id="floor", pos=[0, -0.1, 0], half=[2, 0.1, 2], friction=1, surface_velocity=[1, 0, 0])
    box = dict(id="box", pos=[0, 0.1, 0], half=[0.1] * 3, dynamic=True, density=125, friction=1)

    def run(body, error=None, **fields):
        scene = dict(version=1, name="surface", bodies=[body, box], **fields)
        path.write_text(json.dumps(scene))
        p = subprocess.run(
            [KX, "robot", "run", path],
            capture_output=True,
            timeout=10,
            input=b'{"op":"step","ticks":120}\n',
        )
        assert p.returncode == (2 if error else 0), (body, error, p.stdout[-500:])
        row = json.loads(p.stdout.splitlines()[-1])
        if error:
            assert row["error"] == error
        else:
            assert row["drives"] == {} and row["tick"] == 120
            return row["bodies"]["box"]

    h = math.sqrt(0.5)
    yaw = [0, h, 0, h]
    shape = dict(floor, shapes=[dict(quat=yaw, half=floor["half"])])
    del shape["half"]
    for body, axis in [(floor, [1, 0, 0]), (dict(floor, quat=yaw), [0, 0, -1]), (shape, [1, 0, 0])]:
        end = run(body)
        assert math.dist(end["v"], axis) < 0.01 and end["contacts"] == ["floor"], end
        assert sum(p * d for p, d in zip(end["p"], axis)) > 0.8
    for fields in [
        dict(dynamic=True),
        dict(visual_only=True),
        *(dict(surface_velocity=v) for v in (1, True, None, "1", [1, 0], [30, 1, 0], [0, 0, -31])),
    ]:
        run(dict(floor, **fields), "bad_body")
    run(floor, "bad_drive", drives=[dict(id="override", type="belt", a="floor", axis=[1, 0, 0], high=1)])
    print(
        "ok fixed velocity is body-local, shape rotation independent, invalid surfaces and overrides rejected"
    )


def read_lines(path):
    return [json.loads(row) for row in path.read_bytes().splitlines()]


def policy_replay(directory, reference, estimate):
    """Replay decisions without any model, goal, contact, camera pose or body identity."""
    commands = iter(read_lines(directory / "actions.jsonl"))
    frames = iter(read_lines(directory / "observations.jsonl"))

    def request(**cmd):
        if cmd:
            assert cmd == next(commands)
            assert cmd["op"] in ("step", "scan") and cmd.get("set", {}).keys() <= {"push"}
        state = next(frames)
        assert state.keys() == {"v", "scene", "hz", "ok", "tick", "drives", "rays"} | (
            {"scan"} if cmd.get("op") == "scan" else set()
        )
        assert state["scene"] == "episode" and state["drives"].keys() == {"push"}
        assert state["rays"]["eye"].keys() == {"distance"}
        if "scan" in state:
            scan = state["scan"]
            keys = {"ray", "width", "height", "fov_y", "aspect", "rgb", "distances"}
            assert scan.keys() == (keys | {"crop"} if "crop" in cmd else keys)
        return state

    report = belt_policy.sort(request, reference, estimate_velocity=estimate)
    assert next(commands, None) is None and next(frames, None) is None
    assert json.loads(json.dumps(report)) == json.loads((directory / "policy.stderr").read_text())
    return report


def trial(folder, reference, seed, speed, spacing, *, estimate=True):
    scene = belt_cell.machine(reference, seed, speed, spacing)
    by_x = sorted((b["pos"][0], b["id"]) for b in scene["bodies"] if b["id"] in COLORS)
    target = reference if reference in COLORS else by_x[POSITIONS.index(reference)][1]
    name = f"{reference}-{seed}-{speed}-{spacing}-{estimate}"
    path, out = folder / (name + ".json"), folder / name
    path.write_text(json.dumps(scene))
    cmd = [
        sys.executable,
        "-B",
        ROOT / "tools/robot_agent.py",
        path,
        "--out",
        out,
        "--hide-scene-name",
        "--kx",
        KX,
        "--noise-mm",
        "5",
        "--dropout",
        ".12",
        "--seed",
        str(seed),
        "--",
        sys.executable,
        "-B",
        EXAMPLES / "belt_policy.py",
        reference,
    ]
    if not estimate:
        cmd.append("--no-velocity")
    p = subprocess.run(cmd, capture_output=True, timeout=20)
    assert p.returncode == (0 if estimate else 3), (name, p.stdout[-1500:], p.stderr[-500:])
    result = json.loads(p.stdout)
    assert result["replay_identical"] and result["success"] is estimate
    report = policy_replay(out, reference, estimate)
    assert report["reference"] == reference and report["target"] == target
    scans = [c for c in read_lines(out / "actions.jsonl") if c["op"] == "scan"]
    assert len(scans) >= 3 and ("crop" not in scans[0]) == (reference in POSITIONS)
    assert all(c["crop"][2] * c["crop"][3] < c["width"] * c["height"] for c in scans[1:])
    audit = read_lines(out / "audit.jsonl")
    truth = {row["tick"]: row["bodies"][target]["p"][0] for row in audit}
    for tick, x in report["samples"]:
        assert abs(truth[tick] - x) < 0.05, (name, tick, x, truth[tick])
    end = audit[-1]
    touches = {item["pair"][1]: item for item in end["touch_pairs"]}
    assert touches[target]["first_at"] > report["fire_tick"]
    if estimate:
        assert abs(report["speed_mps"] - speed) < 0.04, report
        assert end["safety"] == dict(pair=None, violation_at=-1) and end["passed"] == 4
        assert end["goal"]["held"] >= end["goal"]["hold"]
        assert "tray" in end["bodies"][target]["contacts"]
        for other in set(COLORS) - {target}:
            assert touches[other]["first_at"] == -1 and "belt" in end["bodies"][other]["contacts"]
    else:
        assert report["speed_mps"] is None and result["error"] == "goal_not_held"
        ram, wrong = end["safety"]["pair"]
        assert ram == "ram" and wrong != target
        assert end["safety"]["violation_at"] == touches[wrong]["first_at"] > touches[target]["last_at"]
    return report


def selection(folder):
    fast = trial(folder, "red", 0, 0.78, 0.88)
    late = trial(folder, "red", 0, 0.78, 0.88, estimate=False)
    assert fast["fire_tick"] < late["fire_tick"] and fast["samples"][0] == late["samples"][0]
    trial(folder, "green", 3, 0.4, 1.08)
    trial(folder, "blue", 8, 0.59, 0.98)
    for reference in POSITIONS:
        a = trial(folder, reference, 0, 0.78, 0.88)
        b = trial(folder, reference, 4, 0.4, 1.08)
        assert a["target"] != b["target"]
    print(
        "ok colour and position tracking, velocity and ground truth, exact replay and late return violation"
    )


def missing(folder):
    for reference in ("red", "middle"):
        model = folder / f"lost-{reference}.json"
        out = folder / f"lost-{reference}"
        model.write_text(json.dumps(belt_cell.machine(reference)))
        cmd = [
            sys.executable,
            "-B",
            ROOT / "tools/robot_agent.py",
            model,
            "--out",
            out,
            "--kx",
            KX,
            "--dropout",
            "1",
            "--hide-scene-name",
            "--",
            sys.executable,
            "-B",
            EXAMPLES / "belt_policy.py",
            reference,
        ]
        p = subprocess.run(cmd, capture_output=True, timeout=15)
        assert p.returncode == 3, (p.stdout[-500:], p.stderr[-500:])
        result = json.loads(p.stdout)
        assert result["error"] == "goal_not_held" and result["replay_identical"]
        assert 0 < result["tick"] <= 576 and result["scans"] >= 2
        report = json.loads((out / "policy.stderr").read_text())
        assert report["reference"] == reference and report["stop"]
        assert read_lines(out / "policy.log")[-1] == {"op": "done"}
        assert all("set" not in cmd for cmd in read_lines(out / "actions.jsonl"))
        for row in read_lines(out / "observations.jsonl"):
            if "scan" in row:
                assert set(row["scan"]["rgb"]) == set(row["scan"]["distances"]) == {None}
        end = read_lines(out / "audit.jsonl")[-1]
        assert end["passed"] == 0 and not end["goal"]["success"]
        assert all(hit["first_at"] == -1 for hit in end["touch_pairs"])
    print("ok complete dropout ends safely with done, no pusher commands, exact replay and failed audit")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        surface(Path(temp))
        selection(Path(temp))
        missing(Path(temp))
