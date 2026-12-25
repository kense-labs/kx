"""Scene-wide contact interlocks and independent contact histories via the robot CLI."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
SAFE = dict(violation_at=-1, pair=None)


def stats(a, b, first=-1, last=-1, total=0, longest=0):
    return dict(pair=[a, b], first_at=first, last_at=last, ticks=total, longest=longest)


def invoke(model, steps, *flags, code=0, op="run"):
    path.write_text(json.dumps(model))
    commands = [dict(op="step", ticks=n) if n else dict(op="reset") for n in steps]
    data = "".join(json.dumps(cmd)+"\n" for cmd in commands).encode()
    result = subprocess.run([KX, "robot", op, path, *flags], capture_output=True, input=data, timeout=15)
    assert result.returncode == code, (result.returncode, result.stderr, result.stdout[-500:])
    return result.stdout


def run(*args, **kwargs):
    return [json.loads(line) for line in invoke(*args, **kwargs).splitlines()]


def fixture():
    # A 1 kg tip touches the wall at ticks 5 and 15..18, away from the
    # stationary goal body. Neither contact is visible at the end of the move.
    tip = dict(id="tip", pos=[0, .35, 0], half=[.1]*3, dynamic=True, density=125)
    wall = dict(id="wall", pos=[0, 0, 0], half=[.1]*3)
    puck = dict(tip, id="puck", pos=[2, 0, 0])
    belt = dict(id="belt", type="belt", a="wall", axis=[1, 0, 0], high=1)
    events = [(0, -3.6), (5, 7.2), (10, -7.2), (15, 3.6), (18, 3.6), (23, -3.6)]
    return dict(version=1, name="pairs", gravity=0, bodies=[tip, wall, puck], drives=[belt],
                impulses=[dict(tick=t, link="tip", impulse=[0, y, 0]) for t, y in events],
                goal=dict(link="puck", point=puck["pos"], hold=5),
                avoid_pairs=[["puck", "wall"], ["wall", "tip"]],
                touch_pairs=[["tip", "wall"], ["puck", "tip"]])


def transient():
    scene = fixture()
    goal = scene["goal"]
    scene["checkpoints"] = [dict(goal, id="early", hold=2), dict(goal, id="deadline", hold=3)]
    dense = run(scene, [1]*32, "--require-success", code=3)
    assert len(dense) == 33 and dense[0]["safety"] == SAFE
    bad = dict(violation_at=5, pair=["wall", "tip"])
    for tick, state in enumerate(dense):
        expected = ["wall"] if tick in (5, 15, 16, 17, 18) else []
        assert state["bodies"]["tip"]["contacts"] == expected
        assert state["safety"] == (bad if tick >= 5 else SAFE)
        assert state["passed"] == int(tick >= 2)
        assert not state["goal"]["success"] and state["goal"]["held"] == 0
        assert state["checkpoints"][1]["held"] == (tick-2 if 2 < tick < 5 else 0)
    final = dense[-1]
    assert final["touch_pairs"] == [stats("tip", "wall", 5, 18, 5, 4), stats("puck", "tip")]
    assert run(scene, [32], "--require-held", code=3) == [dense[0], final]
    plan, = run(scene, [], "--budget", "1", op="plan", code=3)
    assert plan["verified"] and not plan["success"] and plan["safety"] == bad
    assert plan["touch_pairs"] == final["touch_pairs"]

    unguarded = dict(scene)
    del unguarded["avoid_pairs"]
    passed = run(unguarded, [32], "--require-held")[-1]
    assert "safety" not in passed and passed["passed"] == 2
    assert passed["touch_pairs"] == final["touch_pairs"] and passed["bodies"] == final["bodies"]
    plan, = run(unguarded, [], "--budget", "1", op="plan")
    assert plan["verified"] and plan["success"] and "safety" not in plan
    assert plan["touch_pairs"] == final["touch_pairs"]

    del unguarded["touch_pairs"]
    raw_tape = path.with_name("raw.jsonl")
    old_tape = path.with_name("old.jsonl")
    steps = [32, 0, 4, 1, 27]
    raw = invoke(scene, steps, "--record", raw_tape)
    assert [json.loads(row) for row in raw.splitlines()] == [dense[t] for t in (0, 32, 0, 4, 5, 32)]
    assert invoke(scene, [], "--script", raw_tape) == raw
    limited = invoke(unguarded, steps, "--sensors-only", "--record", old_tape)
    assert raw_tape.read_bytes() == old_tape.read_bytes()
    assert limited == invoke(scene, steps, "--sensors-only")
    assert all(key not in limited for key in (b"safety", b"touch_pairs", b"wall", b"violation_at"))
    print("ok scene-wide violation, checkpoint deadline, separated contacts, plan, reset and private replay")


def terminal():
    scene = fixture()
    # Hit on the last required tick. The unrelated puck never leaves its goal.
    end = run(scene, [32], "--require-success", code=3)[-1]
    assert end["goal"]["held"] == 0 and end["goal"]["completed_at"] == -1
    scene["goal"]["hold"] = 4
    _, before, bad, end = run(scene, [4, 1, 27], "--require-success")
    assert before["goal"]["held"] == 4 and before["safety"] == SAFE
    for row in (bad, end):
        assert row["goal"]["held"] == 0 and row["goal"]["success"]
        assert row["goal"]["completed_at"] == 4 and row["safety"]["violation_at"] == 5
    assert run(scene, [32], "--require-held", code=3)[-1] == end
    plan, = run(scene, [], "--budget", "1", op="plan", code=3)
    assert plan["verified"] and not plan["success"] and plan["best"]["held"] == 0
    del scene["goal"]
    unscored = run(scene, [32])[-1]
    assert unscored["goal"] is None and unscored["safety"] == end["safety"]
    assert unscored["touch_pairs"] == end["touch_pairs"]
    print("ok collision during the goal hold, after success and without a goal")


def exceptions():
    # The puck's stages define when the tip may contact the wall. Contact
    # occurs on 5 and 15..18. Each window ends exactly on its last contact.
    scene = fixture()
    pair = ["wall", "tip"]
    guard = {"pair": pair, "except": ["one", "two"]}
    scene["avoid_pairs"] = [["puck", "wall"], guard]
    scene["checkpoints"] = [
        dict(scene["goal"], id=name, hold=hold)
        for name, hold in (("approach", 4), ("one", 1), ("away", 9), ("two", 4))
    ]
    start, end, reset, again = run(scene, [32, 0, 32], "--require-held")
    assert start == reset and end == again and end["safety"] == SAFE
    assert [c["completed_at"] for c in end["checkpoints"]] == [4, 5, 14, 18]
    assert end["touch_pairs"][0] == stats("tip", "wall", 5, 18, 5, 4)
    assert run(scene, [1]*32, "--require-held")[-1] == end
    plan, = run(scene, [], "--budget", "1", op="plan")
    assert plan["verified"] and plan["success"] and plan["safety"] == SAFE
    limited = invoke(scene, [32], "--sensors-only")
    for allowed, tick, passed in ((["approach", "two"], 5, 1), (["one", "away"], 15, 3)):
        guard["except"] = allowed
        bad = run(scene, [32], "--require-held", code=3)[-1]
        assert bad["safety"] == dict(pair=pair, violation_at=tick) and bad["passed"] == passed
        assert invoke(scene, [32], "--sensors-only") == limited

    # No checkpoint is active on the way home. Contact persisting one tick
    # beyond the last exception invalidates the subsequent goal hold.
    guard["except"] = ["one", "two"]
    scene["checkpoints"][-1]["hold"] = 3
    _, release, late = run(scene, [17, 15], "--require-success", code=3)
    assert release["passed"] == 4 and release["safety"] == SAFE
    assert late["safety"] == dict(pair=pair, violation_at=18) and late["goal"]["held"] == 0
    plan, = run(scene, [], "--budget", "1", op="plan", code=3)
    assert plan["verified"] and not plan["success"] and plan["safety"] == late["safety"]

    # Exercise the last valid index and transition to passed == 16.
    names = [f"stage{i}" for i in range(16)]
    scene["checkpoints"] = [dict(scene["goal"], id=name, hold=1) for name in names]
    scene["checkpoints"][-1]["hold"] = 3
    guard["except"] = names
    assert run(scene, [32], "--require-held")[-1]["passed"] == 16
    for invalid in ({}, {"pair": pair}, {"except": names}, dict(guard, unknown=1),
                    {"pair": ["tip", "tip"], "except": names}):
        assert run(dict(scene, avoid_pairs=[invalid]), [], code=2)[0]["error"] == "bad_avoid_pairs"
    for value in (None, True, "stage0", [], [1], ["absent"], ["stage0", "stage0"], names + ["extra"]):
        bad = dict(scene, avoid_pairs=[{"pair": pair, "except": value}])
        assert run(bad, [], code=2)[0]["error"] == "bad_avoid_pairs"
    for duplicate in (pair, pair[::-1], {"pair": pair[::-1], "except": ["stage0"]}):
        bad = dict(scene, avoid_pairs=[guard, duplicate])
        assert run(bad, [], code=2)[0]["error"] == "bad_avoid_pairs"
    assert run(dict(scene, touch_pairs=[guard]), [], code=2)[0]["error"] == "bad_touch_pairs"
    assert run(dict(fixture(), avoid_pairs=[guard]), [], code=2)[0]["error"] == "bad_avoid_pairs"
    scene["bodies"][0]["pos"][1] = .2
    assert run(scene, [1])[0]["safety"] == dict(pair=pair, violation_at=0)
    print("ok checkpoint exceptions, final tick handoff, initial and final guards, 16 IDs and malformed lists")


def touch_limit():
    scene = fixture()
    # The first contact lasts one tick (5). The second lasts four ticks
    # (15..18) and crosses a checkpoint boundary while the bodies still touch.
    windows = [("press", 5), ("repeat", 10), ("release", 3)]
    scene["checkpoints"] = [dict(scene["goal"], id=name, hold=n) for name, n in windows]
    pair = ["tip", "wall"]
    guard = {"pair": pair, "except": [name for name, _ in windows]}
    scene["avoid_pairs"] = [guard]
    steps = [5, 9, 1, 1, 2, 14, 0, 32]
    raw = invoke(scene, steps, "--require-held")
    limited = invoke(scene, steps, "--sensors-only")
    for capacity in (2, 1000000):
        guard["max_touches"] = capacity
        assert invoke(scene, steps, "--require-held") == raw
    guard["max_touches"] = 1
    dense = run(scene, [1]*32, "--require-held", code=3)
    for tick, state in enumerate(dense):
        assert state["safety"] == (SAFE if tick < 15 else dict(violation_at=15, pair=pair))
    assert dense[14]["checkpoints"][1]["held"] == 9
    assert dense[15]["passed"] == 1 and dense[15]["checkpoints"][1]["held"] == 0
    assert dense[-1]["touch_pairs"][0] == stats("tip", "wall", 5, 18, 5, 4)
    assert run(scene, [32, 0, 32]) == [dense[0], dense[-1]] * 2
    assert invoke(scene, steps, "--sensors-only") == limited
    plan, = run(scene, [], "--budget", "1", op="plan", code=3)
    assert plan["verified"] and plan["safety"] == dense[-1]["safety"]
    del scene["touch_pairs"]
    scene["checkpoints"] = [dict(scene["goal"], id="press", hold=18)]
    guard["except"] = ["press"]
    end = run(scene, [32], "--require-held", code=3)[-1]
    assert end["safety"] == dense[-1]["safety"] and "touch_pairs" not in end
    for value in (0, -1, 1000001, 1.5, True, "1", None, [], {}):
        guard["max_touches"] = value
        assert run(scene, [], code=2)[0]["error"] == "bad_avoid_pairs"
    scene["avoid_pairs"] = [dict(pair=pair, max_touches=1)]
    assert run(scene, [], code=2)[0]["error"] == "bad_avoid_pairs"
    print("ok contact onsets within and across windows, continuous hold, reset, replay and strict limits")


def initial():
    # Two compound shapes at x=0 meet the tip simultaneously. A third at
    # x=-1 broadens the AABB but does not touch the puck.
    scene = fixture()
    del scene["impulses"]
    tip, wall, _ = scene["bodies"]
    tip["pos"][1] = .20005
    del wall["half"]
    wall["shapes"] = [dict(pos=[x, 0, 0], half=[.04, .1, .1]) for x in (-1, -.05, .05)]
    other = dict(id="base", pos=[0, 0, 0], half=[.1]*3)
    scene["bodies"].append(other)
    scene["avoid_pairs"] = [["base", "tip"], ["tip", "wall"]]
    scene["touch_pairs"] = [["tip", "wall"], ["base", "tip"]]
    start, end, reset = run(scene, [10, 0])
    assert reset == start and start["safety"] == dict(violation_at=0, pair=["base", "tip"])
    assert start["touch_pairs"] == [stats("tip", "wall", 0, 0), stats("base", "tip", 0, 0)]
    assert end["goal"]["held"] == 0 and end["safety"] == start["safety"]
    assert end["touch_pairs"] == [stats("tip", "wall", 0, 10, 10, 10), stats("base", "tip", 0, 10, 10, 10)]
    scene["avoid_pairs"].reverse()
    assert run(scene, [1])[0]["safety"] == dict(violation_at=0, pair=["tip", "wall"])
    tip["pos"][1] = .20015
    safe = run(scene, [10], "--require-held")[-1]
    assert safe["safety"] == SAFE and safe["touch_pairs"] == [stats("tip", "wall"), stats("base", "tip")]
    print("ok initial contacts, declaration-order tie, compound deduplication, 0.05 mm and 0.15 mm gaps")


def push():
    # The impulse is applied only to the sphere. Move the initial sphere
    # sideways in a second run, keeping the same impulse and free cylinder.
    tip = dict(id="tip", pos=[-.35, .1, 0], dynamic=True, radius=.1, density=3/(4*math.pi*.1**3))
    puck = dict(id="puck", pos=[0, .1, 0], dynamic=True, radius=.1, height=.2, density=1/(math.pi*.1**2*.2))
    wall = dict(id="wall", pos=[1.8, .1, 0], half=[.1, .5, 1])
    scene = dict(version=1, name="push", gravity=0, bodies=[tip, puck, wall],
                 avoid_pairs=[["tip", "wall"], ["puck", "wall"]], touch_pairs=[["tip", "puck"]],
                 impulses=[dict(tick=0, link="tip", impulse=[3.6, 0, 0])])
    start, contact, pushed = run(scene, [5, 55])
    assert contact["touch_pairs"] == [stats("tip", "puck", 5, 5, 1, 1)]
    assert contact["bodies"]["puck"]["p"] == start["bodies"]["puck"]["p"]
    assert pushed["safety"] == SAFE and pushed["touch_pairs"][0]["ticks"] >= 1
    distance = pushed["bodies"]["puck"]["p"][0]
    assert .80 < distance < .85 and run(scene, [60])[-1] == pushed
    tip["pos"][2] = .5
    missed = run(scene, [60])[-1]
    assert missed["safety"] == SAFE and missed["touch_pairs"] == [stats("tip", "puck")]
    assert missed["bodies"]["puck"]["p"] == start["bodies"]["puck"]["p"]
    print(f"ok sphere pushed a free cylinder {distance:.4f} m, offset control 0 m")


def validation():
    scene = fixture()
    names = [f"other{i}" for i in range(65)]
    scene["bodies"].extend(dict(id=name, pos=[i+4, 0, 0], half=[.1]*3) for i, name in enumerate(names))
    all_pairs = [["tip", name] for name in names]
    pair = ["tip", "wall"]
    for key in ("avoid_pairs", "touch_pairs"):
        for invalid in (None, False, {}, [], pair, [None], [[]], [["tip"]], [["tip", "wall", "puck"]],
                        [[1, "tip"]], [["tip", "tip"]], [["tip", "missing"]], [["wall", names[0]]],
                        [pair, pair], [pair, pair[::-1]], all_pairs):
            broken = dict(scene, **{key: invalid})
            assert run(broken, [], code=2)[0]["error"] == "bad_"+key, (key, invalid)
        scene[key] = all_pairs[:64]
    scene["touch_pairs"][-1] = pair
    end = run(scene, [32], "--require-held")[-1]
    assert end["safety"] == SAFE and len(end["touch_pairs"]) == 64
    assert end["touch_pairs"][-1] == stats("tip", "wall", 5, 18, 5, 4)
    print("ok 64 pairs in each list, rejected malformed, repeated, reversed, unknown, self and static pairs")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "model.json"
        transient()
        terminal()
        exceptions()
        touch_limit()
        initial()
        push()
        validation()
