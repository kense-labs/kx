"""Exercise leg feedback with restricted observations and independent KX scoring."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import leg_policy as legs


CLI = [sys.argv[1] if len(sys.argv) > 1 else "./build/kx", "robot"]
NOISE = ["--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed", "71"]


def simulate(work, model, task, distance=None, stop=None):
    script = work / "steps.jsonl"
    prefix = [*CLI, "run", model]
    observations, commands, events = [], [], []
    with subprocess.Popen([*prefix, *NOISE], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def read():
            raw = proc.stdout.readline()
            observations.append(raw)
            frame = json.loads(raw)
            assert frame["ok"] and not {"bodies", "goal", "passed", "checkpoints"} & frame.keys()
            frame.pop("scene", None)
            return frame

        initial = read()

        def request(**action):
            if not action:
                return initial
            assert action["op"] in ("step", "scan") and len(commands) < 400
            raw = (json.dumps(action, allow_nan=False) + "\n").encode()
            commands.append(raw)
            proc.stdin.write(raw)
            proc.stdin.flush()
            return read()

        try:
            method = legs.choose(initial, task)
            assert method == {"stand": "rise", "walk": "trot"}[task]
            assert legs.choose(initial, "stand" if task == "walk" else "walk") is None
            assert legs.choose(dict(initial, rays={}), task) is None
            try:
                legs.run(request, events.append, method, distance)
            except ValueError as error:
                assert stop == str(error), error
            else:
                assert stop is None and events[-1]["event"] == "settled"
        finally:
            proc.stdin.close()
            assert proc.wait(timeout=5) == 0

    script.write_bytes(b"".join(commands))
    replay = subprocess.check_output([*prefix, *NOISE, "--script", script], timeout=10)
    assert replay == b"".join(observations)
    # Only the evaluator sees the true pose, collision identities and task score.
    audit = subprocess.check_output([*prefix, "--script", script], timeout=10)
    end = json.loads(audit.splitlines()[-1])
    if end["goal"]["success"]:
        assert end["goal"]["held"] >= 120
        assert all("floor" in end["bodies"][leg + "_foot"]["contacts"] for leg in legs.walk.LEGS)
    return end, events


def floor_test():
    scan = dict(width=16, height=12, fov_y=0.96, aspect=1.6, distances=[])
    for i in range(192):
        x = (2 * (i % 16 + 0.5) / 16 - 1) * math.tan(0.48) * 1.6
        z = (2 * (i // 16 + 0.5) / 12 - 1) * math.tan(0.48)
        depth = 0.52 / (1 - 0.02 * x + 0.01 * z)
        scan["distances"].append(None if i % 19 == 0 else depth * math.hypot(1, x, z))
    assert math.dist(legs.floor(scan), [0.52, 0.02, -0.01]) < 1e-8
    assert legs.gait(1, 0.02, -0.01, 0.09, 6) != legs.gait(1, 0, 0, 0.09, 6)
    try:
        legs.floor(dict(scan, distances=[None] * 192))
    except ValueError as error:
        assert str(error) == "ground_lost"
    else:
        raise AssertionError("missing depth must not yield a ground plane")


def main():
    floor_test()
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        stand, events = simulate(work, "quadruped", "stand")
        assert stand["goal"]["success"] and stand["goal"]["distance"] < 0.01
        assert events[-1]["clearance"] - events[0]["clearance"] > 0.30
        base, _ = simulate(work, "walker", "walk")
        assert base["goal"]["success"]
        model = json.loads(subprocess.check_output([*CLI, "describe", "walker"]))
        assert legs.instrument({"name": "quadruped"}) == {"name": "quadruped"}
        goal = dict(model["goal"])
        legs.instrument(model)
        legs.instrument(model)
        assert len(model["ranges"]) == 1 and goal == model["goal"]
        path = work / "walker.json"
        path.write_text(json.dumps(model))
        default, events = simulate(work, path, "walk")
        assert default["goal"]["success"] and sum(e.get("error") is not None for e in events) >= 5
        # A different command does not alter the independent preset goal.
        for target in (0.4, 1.0, 2.0):
            other, _ = simulate(work, path, "walk", target)
            assert not other["goal"]["success"] and other["goal"]["point"][0] == 1.5
            assert math.dist(other["bodies"]["trunk"]["p"], (target, 0.61, 0)) < 0.06
        for body in model["bodies"]:
            if body["id"].endswith("_foot"):
                body["friction"] = 0.1
        path.write_text(json.dumps(model))
        adapted, events = simulate(work, path, "walk")
        assert adapted["goal"]["success"]
        assert len({r["stride"] for r in events if r["event"] == "stride"}) >= 3
        plain = dict(model)
        del plain["ranges"]
        path.write_text(json.dumps(plain))
        fixed, _ = simulate(work, path, "walk")
        assert not fixed["goal"]["success"] and fixed["goal"]["distance"] > adapted["goal"]["distance"]
        for body in model["bodies"]:
            if body["id"].endswith("_foot"):
                body["friction"] = 0
        path.write_text(json.dumps(model))
        stalled, _ = simulate(work, path, "walk", stop="no_progress")
        assert stalled["tick"] < 500 and not stalled["goal"]["success"]
        print("ok leg control, stand %.2f mm, walk %.2f mm, low traction %.2f -> %.2f mm" % tuple(
            r["goal"]["distance"] * 1000 for r in (stand, default, fixed, adapted)
        ))


if __name__ == "__main__":
    main()
