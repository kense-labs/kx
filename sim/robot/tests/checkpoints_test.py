"""Black-box checks of ordered task progress through the KX robot CLI."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def cli(*args, commands=(), code=0):
    lines = "".join(json.dumps(command) + "\n" for command in commands)
    p = subprocess.run([kx, "robot", *args], cwd=tmp, input=lines, text=True,
                       capture_output=True, timeout=20)
    assert p.returncode == code, (args, p.returncode, p.stdout[-500:], p.stderr)
    return p.stdout


def run(spec, commands, *flags, code=0):
    model = tmp / "model.json"
    model.write_text(json.dumps(spec))
    text = cli("run", model, *flags, commands=commands, code=code)
    rows = [json.loads(line) for line in text.splitlines()]
    assert rows and all(r["ok"] and r["v"] == 1 for r in rows)
    for state in rows:
        completed = [c["completed_at"] >= 0 for c in state["checkpoints"]]
        assert completed == [i < state["passed"] for i in range(len(completed))]
    return rows


def step(ticks, **controls):
    return dict(op="step", ticks=ticks, set=controls)


def stage(name, hold, **options):
    return dict(id=name, link="cube", point=[0, 1, 0], hold=hold, **options)


def fixture(*stages):
    cube = dict(id="cube", dynamic=True, pos=[0, 1, 0], half=[0.5]*3, density=1)
    goal = dict(link="cube", point=cube["pos"], hold=2, max_speed=2, radius=0.1)
    return dict(version=1, name="timing", gravity=0, bodies=[cube], goal=goal, checkpoints=stages)


def order():
    # Every point is already satisfied at tick zero. Only the active one can count.
    scene = fixture(stage("first", 2), stage("second", 3))
    rows = run(scene, [step(1)]*7, "--require-held")
    for t, state in enumerate(rows):
        assert state["tick"] == t and state["passed"] == (t >= 2) + (t >= 5)
        for i, (name, start, end) in enumerate([("first", 0, 2), ("second", 2, 5)]):
            c = state["checkpoints"][i]
            assert c["id"] == name and c["link"] == "cube" and c["satisfied"]
            assert c["hold"] == end - start and c["held"] == max(0, min(t, end) - start)
            assert c["completed_at"] == (end if t >= end else -1)
        goal = state["goal"]
        assert goal["held"] == max(0, t - 5) and goal["success"] == (t == 7)
        assert goal["completed_at"] == (7 if t == 7 else -1)
    assert run(scene, [step(6)], "--require-held", code=3)[-1] == rows[6]
    actions = [step(2), {"op": "observe"}, step(5), {"op": "reset"}, step(7)]
    tape = tmp / "timing.jsonl"
    recorded = run(scene, actions, "--record", tape, "--require-held")
    assert recorded == [rows[0], rows[2], rows[2], rows[7], rows[0], rows[7]]
    assert run(scene, [], "--script", tape, "--require-held") == recorded
    blocked = fixture(dict(stage("missing", 1), point=[2, 1, 0]), stage("later", 1))
    end = run(blocked, [step(50)], "--require-success", code=3)[-1]
    assert end["passed"] == end["goal"]["held"] == 0 and not end["goal"]["success"]
    assert end["checkpoints"][1]["satisfied"] and end["checkpoints"][1]["held"] == 0
    full = fixture(*(stage(f"s{i}", 1) for i in range(16)))
    last = run(full, [step(18)], "--require-held")[-1]
    assert last["passed"] == 16 and last["goal"]["completed_at"] == 18
    assert [c["completed_at"] for c in last["checkpoints"]] == list(range(1, 17))
    print("ok ordered holds, no skipping, 16 checkpoints, reset and replay")


def disturb(scene, tick):
    # A single one-tick speed excursion. The 1 kg cube moves 1/120 m and
    # stays inside the final goal's separate radius and speed gates throughout.
    scene["impulses"] = [dict(link="cube", tick=tick, impulse=[1, 0, 0]),
                         dict(link="cube", tick=tick + 1, impulse=[-1, 0, 0])]
    return scene


def holds():
    broken = disturb(fixture(stage("slow", 3, max_speed=0.25)), 2)
    trace = run(broken, [step(1)]*8, "--require-held")
    assert [r["checkpoints"][0]["held"] for r in trace] == [0, 1, 2, 0, 1, 2, 3, 3, 3]
    assert trace[-1]["checkpoints"][0]["completed_at"] == 6
    assert trace[-1]["goal"]["completed_at"] == 8

    keep = disturb(fixture(stage("slow", 1, max_speed=0.25, maintain=True)), 3)
    trace = run(keep, [step(1)]*6, "--require-held")
    assert [r["goal"]["held"] for r in trace] == [0, 0, 1, 2, 0, 1, 2]
    assert not trace[4]["checkpoints"][0]["satisfied"]
    assert all(r["passed"] == 1 and r["checkpoints"][0]["completed_at"] == 1 for r in trace[1:])
    assert all(r["goal"]["success"] and r["goal"]["completed_at"] == 3 for r in trace[3:])
    assert run(keep, [step(4)], "--require-success")[-1] == trace[4]
    assert run(keep, [step(4)], "--require-held", code=3)[-1] == trace[4]
    assert run(keep, [step(5)], "--require-held", code=3)[-1] == trace[5]
    ordinary = disturb(fixture(stage("slow", 1, max_speed=0.25)), 3)
    end = run(ordinary, [step(4)], "--require-held")[-1]
    assert end["goal"]["held"] == 3 and not end["checkpoints"][0]["satisfied"]
    print("ok interrupted hold, maintained state, goal latch and --require-held")


def gantry():
    scene = json.loads(cli("describe", "gantry"))
    base = dict(link="parcel", max_speed=0.1, radius=0.12, hold=4)
    scene["checkpoints"] = [
        dict(base, id="grasp", point=[-1, 0.2, 0], attached="grip"),
        dict(base, id="lifted", point=[-1, 1.22, 0], attached="grip"),
        dict(base, id="touch", point=[1, 0.2, 0], contact="floor"),
        dict(base, id="drop", point=[1, 0.2, 0], released=True, maintain=True),
    ]
    # The grip is commanded on before it can reach the parcel.
    actions = [step(100, grip=1), step(200, lift=1.04), step(200, lift=0),
               step(240, rail_x=2), step(180, lift=1), step(200, grip=0, lift=0)]
    tape = tmp / "gantry.jsonl"
    states = run(scene, actions, "--record", tape, "--require-held")
    assert [s["passed"] for s in states] == [0, 0, 1, 2, 2, 2, 4]
    assert not states[1]["drives"]["grip"]["attached"] and not states[1]["checkpoints"][0]["satisfied"]
    assert states[2]["drives"]["grip"]["attached"] and states[2]["checkpoints"][0]["satisfied"]
    low, end = states[-2:]
    assert low["goal"]["distance"] < 0.12 and low["drives"]["grip"]["attached"]
    assert "floor" not in low["bodies"]["parcel"]["contacts"]
    assert not low["checkpoints"][2]["satisfied"] and not low["checkpoints"][3]["satisfied"]
    assert "floor" in end["bodies"]["parcel"]["contacts"] and not end["drives"]["grip"]["attached"]
    assert [c["satisfied"] for c in end["checkpoints"]] == [False, False, True, True]
    passed_at = [c["completed_at"] for c in end["checkpoints"]]
    assert passed_at[0] > 100 and all(b >= a + 4 for a, b in zip(passed_at, passed_at[1:]))
    assert end["goal"]["completed_at"] >= passed_at[-1] + end["goal"]["hold"]
    assert run(scene, [], "--script", tape, "--require-held") == states
    assert run(scene, actions + [{"op": "reset"}] + actions) == states + states
    print("ok gantry attached, lifted, contact, released, passed", end["passed"], "at", passed_at)


def reject():
    scene = json.loads(cli("describe", "gantry"))
    valid = dict(id="grasp", link="parcel", point=[-1, 0.2, 0])
    bad = [
        None, {}, [], [dict(valid, id=f"c{i}") for i in range(17)], [valid, valid], [None],
        [{k: v for k, v in valid.items() if k != "id"}],
        [{k: v for k, v in valid.items() if k != "link"}],
        [{k: v for k, v in valid.items() if k != "point"}],
    ]
    for patch in (dict(id="bad id"), dict(link="floor"), dict(link="absent"), dict(point=[0, 1]),
                  dict(hold=0), dict(hold=1.5), dict(radius=0), dict(max_speed=-1),
                  dict(maintain=1), dict(released=0), dict(attached="rail_x"), dict(attached="none"),
                  dict(attached="grip", link="cup"), dict(attached="grip", released=True),
                  dict(contact="parcel"), dict(contact="unknown"), dict(unknown=True)):
        bad.append([dict(valid, **patch)])
    no_goal = dict(scene, checkpoints=[valid])
    del no_goal["goal"]
    model = tmp / "invalid.json"
    for spec in [no_goal] + [dict(scene, checkpoints=c) for c in bad]:
        model.write_text(json.dumps(spec))
        err = json.loads(cli("run", model, code=2))
        assert not err["ok"] and err["error"].startswith("bad_checkpoint"), err
    print("ok rejected", len(bad) + 1, "invalid checkpoint models")


def continuous():
    # A brief lift occurs entirely inside one long action. The box settles
    # in exactly the required place and contacts the floor again before EOF.
    floor = dict(id="floor", pos=[0, -.1, 0], half=[2, .1, 2])
    box = dict(id="load", dynamic=True, pos=[0, .1, 0], half=[.1]*3, density=125)
    belt = dict(id="belt", type="belt", a="floor", axis=[1, 0, 0], high=1)
    goal = dict(link="load", point=box["pos"], hold=8)
    pickup = dict(goal, id="start", contact="floor", exclusive=True, contact_until="finish")
    finish = dict(goal, id="finish", hold=72)
    scene = dict(name="scale", version=1, bodies=[floor, box], drives=[belt],
                 goal=goal, checkpoints=[pickup, finish],
                 impulses=[dict(tick=24, link="load", impulse=[0, 1.5, 0])])
    step = dict(op="step", ticks=240)
    plain = dict(scene, checkpoints=[dict(goal, id="start", contact="floor"), finish])
    run(plain, [step], "--require-held")
    start, end = run(scene, [step], "--require-success", code=3)
    assert end["passed"] == 1 and end["checkpoints"][0]["satisfied"]
    assert end["checkpoints"][1]["satisfied"] and end["checkpoints"][1]["held"] == 0
    broken = end["checkpoints"][0]["contact_lost_at"]
    assert 24 <= broken < 30 and start["checkpoints"][0]["contact_lost_at"] == -1
    assert run(scene, [dict(op="step", ticks=1)] * 240)[-1] == end
    assert run(scene, [step, dict(op="reset"), step]) == [start, end, start, end]
    plan = json.loads(cli("plan", tmp/"model.json", "--budget", "1", code=3))
    assert plan["verified"] and plan["checkpoints"][0]["contact_lost_at"] == broken
    assert not plan["success"]
    # Both the first and final holding intervals are checked. The limit
    # expires once the destination has been passed.
    later = dict(scene, impulses=[dict(tick=90, link="load", impulse=[0, 1.5, 0])])
    assert run(later, [step], "--require-held")[-1]["checkpoints"][0]["contact_lost_at"] == -1
    stacked = dict(scene, impulses=[], bodies=[floor, box, dict(box, id="extra", pos=[0, .3, 0])])
    assert run(stacked, [step])[-1]["passed"] == 0
    both = dict(pickup, contact=["floor", "extra"])
    run(dict(stacked, checkpoints=[both, finish]), [step], "--require-held")
    for invalid in [dict(pickup, contact_until="start"), dict(pickup, contact_until="absent"),
                    dict(pickup, contact_until=1), dict(pickup, exclusive=1),
                    dict(goal, id="start", exclusive=True), dict(goal, id="start", contact_until="finish")]:
        path = tmp/"invalid.json"
        path.write_text(json.dumps(dict(scene, checkpoints=[invalid, finish])))
        assert json.loads(cli("run", path, code=2))["error"] == "bad_checkpoint"
    print("ok contact continuity, transient lift at tick", broken, "reset, planning, release and exact supports")
    contact_deadline(scene)
    contact_tolerance(floor)
    new_contact_at_deadline(scene)


def contact_deadline(scene):
    # Start holds for 8 ticks and finish for 72. Keep the destination's
    # speed and position gates open so only contact can reject the last tick.
    pickup, finish = scene["checkpoints"]
    scene = dict(scene, drives=[], tactile=["load", "floor"],
                 checkpoints=[pickup, dict(finish, max_speed=10, radius=.1)])
    commands = [step(79), step(1), step(1), step(240)]
    for tick in (79, 80):
        model = dict(scene, impulses=[dict(tick=tick, link="load", impulse=[0, 1.5, 0])])
        _, before, deadline, after, end = run(model, commands)
        assert before["tick"] == 79 and before["checkpoints"][1]["held"] == 71
        assert before["bodies"]["load"]["contacts"] == ["floor"]
        assert all(t["contact"] for t in before["touch"].values())
        assert deadline["tick"] == 80 and deadline["checkpoints"][1]["satisfied"]
        airborne = deadline if tick == 79 else after
        load = airborne["bodies"]["load"]
        assert airborne["tick"] == tick + 1 and load["p"][1] > .11
        assert load["contacts"] == [], (airborne["tick"], load["p"][1], load["contacts"])
        for sensor in ("load", "floor"):
            assert airborne["touch"][sensor] == {"contact": False, "force": 0}
        limited = cli("run", tmp / "model.json", "--sensors-only", commands=[step(tick + 1)])
        assert json.loads(limited.splitlines()[-1])["touch"] == airborne["touch"]
        assert end["bodies"]["load"]["contacts"] == ["floor"]
        if tick == 79:
            for state in (deadline, after, end):
                assert state["passed"] == 1 and state["checkpoints"][0]["contact_lost_at"] == 80
                assert state["checkpoints"][1]["held"] == 0 and not state["goal"]["success"]
            assert run(model, [step(end["tick"])], "--require-held", code=3)[-1] == end
        else:
            assert deadline["bodies"]["load"]["contacts"] == ["floor"]
            assert all(t["contact"] for t in deadline["touch"].values())
            for state in (deadline, after, end):
                assert state["passed"] == 2 and state["checkpoints"][0]["contact_lost_at"] == -1
                assert state["checkpoints"][1]["completed_at"] == 80
            assert run(model, [step(end["tick"])], "--require-held")[-1] == end
    print("ok floor contact and touch through tick 80, release at tick 81")


def contact_tolerance(floor):
    # Zero gravity keeps the separation fixed. Only the second part of each
    # compound can reach the floor. The cylinder lies on its curved side.
    q = 2**-0.5
    feet = [dict(half=[.06, .12, .06], quat=[0, 0, q, q]),
            dict(radius=.06), dict(radius=.06, height=.24, quat=[q, 0, 0, q])]
    for foot in feet:
        for gap, expected in ((.00005, True), (.00015, False)):
            load = dict(id="load", dynamic=True, pos=[0, .1 + gap, 0], quat=[0, q, 0, q],
                        shapes=[dict(half=[.04]*3), dict(foot, pos=[-.2, -.04, 0])])
            goal = dict(link="load", point=load["pos"], hold=1)
            scene = dict(version=1, name="tolerance", gravity=0, bodies=[load, floor], goal=goal,
                         checkpoints=[dict(goal, id="supported", contact="floor")], tactile=["floor", "load"])
            state = run(scene, [step(1)])[1]
            assert state["bodies"]["load"]["contacts"] == (["floor"] if expected else [])
            assert state["checkpoints"][0]["satisfied"] == expected == (state["passed"] == 1)
            for sensor in scene["tactile"]:
                assert state["touch"][sensor]["contact"] == expected
    print("ok 0.05 and 0.15 mm gaps on rotated compound boxes, spheres and cylinders")


def new_contact_at_deadline(scene):
    # A 1 kg striker travels 30 mm across a 25 mm gap on the last tick.
    # The pair is outside the solver's speculative range at the start.
    floor, load = scene["bodies"]
    striker = dict(load, id="striker", pos=[.225, .12, 0])
    impact = dict(tick=79, link="striker", impulse=[-3.6, 0, 0])
    goal = dict(scene["goal"], max_speed=10, radius=2)
    model = dict(scene, gravity=0, bodies=[floor, load, striker], drives=[], goal=goal,
                 tactile=["striker"], impulses=[impact])
    _, before, deadline, end = run(model, [step(79), step(1), step(25)])
    assert before["checkpoints"][1]["held"] == 71 and not before["touch"]["striker"]["contact"]
    bodies = deadline["bodies"]
    assert deadline["tick"] == 80 and bodies["striker"]["p"][0] - bodies["load"]["p"][0] < .2
    assert set(bodies["load"]["contacts"]) == {"floor", "striker"}, bodies["load"]["contacts"]
    assert bodies["striker"]["contacts"] == ["load"] and deadline["touch"]["striker"]["contact"]
    assert deadline["checkpoints"][1]["satisfied"] and not deadline["checkpoints"][0]["satisfied"]
    for state in (deadline, end):
        assert state["passed"] == 1 and state["checkpoints"][0]["contact_lost_at"] == 80
    assert run(model, [step(end["tick"])], "--require-held", code=3)[-1] == end
    pickup, finish = model["checkpoints"]
    shared = dict(model, checkpoints=[dict(pickup, exclusive=False), finish])
    control = run(shared, [step(end["tick"])], "--require-held")[-1]
    assert control["checkpoints"][1]["completed_at"] == 80 and control["bodies"] == end["bodies"]
    print("ok exclusive contact interrupted by a new collision on the final tick")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    kx = parser.parse_args().kx.resolve()
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        order()
        holds()
        gantry()
        reject()
        continuous()
