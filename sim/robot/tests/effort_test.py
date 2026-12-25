"""Exercise persistent motor ceilings using only the KX command line."""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
EXPAND = Path(__file__).resolve().parents[3] / "tools" / "robot_expand.py"


def execute(*argv, data=b"", code=0):
    p = subprocess.run(argv, input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (argv, p.stdout[-650:], p.stderr)
    return p.stdout


def tape(*actions):
    return "".join((a if isinstance(a, str) else json.dumps(a)) + "\n" for a in actions).encode()


def step(ticks, **fields):
    return dict(op="step", ticks=ticks, **fields)


def fixture():
    # Two independent 1 kg cubes, no gravity, no contact. Each motor
    # saturates well before approaching the speed or travel limits.
    slide = dict(id="x", type="slide", a="base", b="block", anchor=[.4, 0, 0],
                 axis=[1, 0, 0], low=-2, high=2, rate=2, effort=12)
    hinge = dict(slide, id="h", type="hinge", b="rotor", anchor=[-.4, 0, 0],
                 axis=[0, 1, 0], effort=.12)
    bodies = [dict(id="base", pos=[0, 0, 0], half=[.1]*3)]
    for joint in [slide, hinge]:
        bodies.append(dict(id=joint["b"], pos=joint["anchor"], half=[.1]*3,
                           dynamic=True, density=125))
    return dict(version=1, name="effort", gravity=0, bodies=bodies, drives=[slide, hinge],
                goal=dict(link="block", point=[.4, 0, 0], radius=.001, hold=2, max_speed=.001))


def dynamics(model):
    start = step(2, set=dict(x=1, h=1))
    data = tape(start, step(1, effort=dict(x=.6, h=.006)), step(1, effort=dict(x=0, h=0)),
                step(3), step(1, effort=dict(x=12)), step(1, effort=dict(h=.12)),
                dict(op="reset"), start)
    for limited in [False, True]:
        flags = ["--sensors-only"] if limited else []
        mode = "limited" if limited else "full"
        saved = model.with_name(mode+".jsonl")
        run = [KX, "robot", "run", model, *flags]
        raw = execute(*run, "--record", saved, data=data)
        assert saved.read_bytes() == data and execute(*run, "--script", saved) == raw
        states = list(map(json.loads, raw.splitlines()))
        drives = [s["drives"] for s in states]
        assert states[7:] == states[:2]
        assert all("effort" not in d for frame in drives[:2] for d in frame.values())
        assert [s["tick"] for s in states] == [0, 2, 3, 4, 7, 8, 9, 0, 2]
        for i, (force, torque) in enumerate([(12, .12), (.6, .006), (0, 0),
                                               (0, 0), (12, 0), (12, .12)], 1):
            for name, field, limit in [("x", "force", force), ("h", "torque", torque)]:
                obs = drives[i][name]
                assert obs["target"] == 1 and math.isclose(obs[field], limit, abs_tol=1e-6), obs
                if i > 1:
                    assert obs["effort"] == limit, obs
        # 0.6 N for 1/120 s adds exactly 0.005 m/s. A zero ceiling
        # removes motor acceleration but preserves momentum.
        assert abs(drives[2]["x"]["speed"] - .205) < 1e-5
        assert abs(drives[4]["x"]["speed"] - .205) < 1e-5
        assert .305 < drives[4]["h"]["speed"] < .309
        assert drives[4]["x"]["position"] > drives[2]["x"]["position"]
        ref = model.with_name(mode+"-ref.jsonl")
        ref.write_bytes(raw)
        out = model.with_name(mode)
        result = execute(sys.executable, EXPAND, model, saved, "--kx", KX, "--out", out,
                         "--reference", ref, *flags)
        assert json.loads(result)["verified"]
        assert (out / "original.jsonl").read_bytes() == raw
        expanded = list(map(json.loads, (out / "actions.jsonl").read_bytes().splitlines()))
        assert [i for i, a in enumerate(expanded) if "effort" in a] == [2, 3, 7, 8]
    print("ok effort force, torque, immediate reduction, independent hold, reset and dense replay")


def rejection(model):
    before = step(2, set=dict(x=1), effort=dict(x=3, h=.08))
    invalid = [step(4, set=dict(x=-1), effort=v) for v in
               [None, [], 3, {"h": True}, {"h": "0"}, {"x": -1e-10}, {"x": 12.00000001},
                {"x": 1, "h": .120000001}, {"x": 2, "unknown": 0}]]
    invalid += [step(4, set=dict(h=3), effort=dict(x=1)),
                '{"op":"step","ticks":1,"effort":{"x":2,"x":1}}',
                '{"op":"step","ticks":1,"effort":{},"effort":{"x":2}}',
                '{"op":"step","ticks":1,"effort":{"x":1e999}}',
                dict(op="reset", effort=dict(x=1))]
    after = [dict(op="observe"), step(3)]
    record = model.with_name("accepted.jsonl")
    run = [KX, "robot", "run", model]
    raw = execute(*run, "--record", record, data=tape(before, *invalid, *after), code=2)
    valid = tape(before, *after)
    assert record.read_bytes() == valid
    lines = raw.splitlines(keepends=True)
    assert len(lines) == len(invalid) + 4
    for failure in map(json.loads, lines[2:-2]):
        assert not failure["ok"] and failure["tick"] == 2, failure
    assert b"".join(lines[:2] + lines[-2:]) == execute(*run, data=valid)
    for preset, drive in [("arm", "tool_mount"), ("rover", "left"), ("conveyor", "belt_speed"),
                          ("gantry", "grip"), ("drone", "fl")]:
        bad = execute(KX, "robot", "run", preset, data=tape(step(1, effort={drive: 0})), code=2)
        assert json.loads(bad.splitlines()[-1])["error"] == "bad_effort_drive"
    print("ok effort atomic rejection, accepted-only recording, range, duplicates and drive types")


def planner(model):
    template = model.with_name("plan.jsonl")
    record = model.with_name("replay.jsonl")
    move = step(24, set=dict(x=1, h=1), effort=dict(x=0, h=.006))
    stop = step(6, effort=dict(h=0))
    template.write_bytes(tape(move, stop))
    plan = [KX, "robot", "plan", model, "--template", template, "--tune", "x", "--budget", "1"]
    report = json.loads(execute(*plan, "--record", record))
    actions = list(map(json.loads, record.read_bytes().splitlines()))
    assert report["verified"] and report["success"] and report["parameters"] == 1
    assert actions == report["actions"] == [move, dict(stop, set={})]
    run = [KX, "robot", "run", model, "--require-held"]
    states = list(map(json.loads, execute(*run, "--script", record).splitlines()))
    assert states[-1]["goal"]["held"] == report["baseline"]["held"] == 30
    assert states[-1]["drives"]["h"]["angle"] > 0
    execute(*run, data=tape(step(30, set=dict(x=1))), code=3)
    template.write_bytes(tape(move, step(1, effort=dict(h=.13))))
    assert json.loads(execute(*plan, code=2))["error"] == "bad_effort"
    assert json.loads(execute(*run, "--script", template, code=2).splitlines()[-1])["tick"] == 24
    print("ok effort fixed template limits, planner record, verified replay and negative control")


def loaded_gripper():
    original = Path(__file__).resolve().parents[1] / "tasks" / "gripper.jsonl"
    actions = list(map(json.loads, original.read_bytes().splitlines()))
    at = next(i+1 for i, row in enumerate(actions) if row.get("set", {}).get("jaw1"))
    run = [KX, "robot", "run", "gripper", "--sensors-only", "--require-held"]
    for force, code in [(20, 0), (2, 3)]:
        lower = step(1, effort=dict(jaw1=force, jaw2=force))
        raw = execute(*run, data=tape(*actions[:at], lower, *actions[at:]), code=code)
        states = list(map(json.loads, raw.splitlines()))
        for n in (1, 2):
            jaw, finger = f"jaw{n}", f"finger{n}"
            assert states[at]["touch"][finger]["contact"]
            assert abs(states[at]["drives"][jaw]["force"] - 22) < 1e-4
            assert abs(states[at+1]["drives"][jaw]["force"] - force) < 1e-4
            assert states[at+2]["touch"][finger]["contact"] == (code == 0)
    print("ok effort loaded finger reduction on the next tick, successful lift and slip control")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        model = Path(tmp) / "fixture.json"
        model.write_text(json.dumps(fixture()))
        dynamics(model)
        rejection(model)
        planner(model)
        loaded_gripper()
