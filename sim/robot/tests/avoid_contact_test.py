"""An accidental touch can last one tick inside a long, otherwise valid move."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
GOAL = dict(link="tip", point=[0, .56, 0], hold=2, radius=.01, max_speed=.01)
PRESS = dict(GOAL, id="press", contact=["red"], exclusive=True, contact_until="finish")
FINISH = dict(GOAL, id="finish")
GUARDED = dict(PRESS, avoid_contact=["gold", "blue"])


def scene(*stages):
    # In zero gravity a 1 kg probe travels 30 mm per tick. It touches blue
    # on tick 5 only, reverses, touches red on 17 and comes to rest there.
    def box(name, pos, **kwargs):
        return dict(id=name, pos=pos, half=[.1]*3, **kwargs)

    return dict(version=1, name="gate", gravity=0, goal=GOAL, checkpoints=stages,
                bodies=[box("tip", [0, .35, 0], dynamic=True, density=125),
                        box("blue", [0, 0, 0]), box("red", [0, .76, 0]), box("gold", [1, 0, 0])],
                impulses=[dict(tick=t, link="tip", impulse=[0, impulse, 0])
                          for t, impulse in ((0, -3.6), (5, 7.2), (17, -3.6))],
                tactile=["tip"], drives=[dict(id="slide", type="belt", a="red", axis=[1, 0, 0], high=1)])


def invoke(model, steps, *args, op="run", code=0):
    path.write_text(json.dumps(model))
    commands = [dict(op="step", ticks=n) if n else dict(op="reset") for n in steps]
    data = "".join(json.dumps(row)+"\n" for row in commands).encode()
    p = subprocess.run([KX, "robot", op, path, *args], capture_output=True, input=data, timeout=15)
    assert p.returncode == code, (p.returncode, p.stderr, p.stdout[-600:])
    return p.stdout


def run(*args, **kwargs):
    return [json.loads(line) for line in invoke(*args, **kwargs).splitlines()]


def transient():
    blocked = scene(GUARDED, FINISH)
    plain = scene(PRESS, FINISH)
    dense = run(blocked, [1]*32, "--require-success", code=3)
    assert len(dense) == 33
    for tick, state in enumerate(dense):
        c = state["checkpoints"][0]
        contacts = ["blue"] if tick == 5 else ["red"] if tick >= 17 else []
        assert state["bodies"]["tip"]["contacts"] == contacts
        assert c["forbidden_contact_at"] == (-1 if tick < 5 else 5)
        assert c["held"] == state["passed"] == 0 and c["completed_at"] == -1
        assert c["contact_lost_at"] == -1 and not state["goal"]["success"]
    assert dense[5]["touch"]["tip"] == dict(contact=True, force=0)
    assert dense[-1]["checkpoints"][0]["satisfied"]  # Current conditions, separate from the latch.
    assert run(blocked, [32], "--require-held", code=3) == [dense[0], dense[-1]]
    end = run(plain, [32], "--require-held")[-1]
    assert end["bodies"] == dense[-1]["bodies"] and end["passed"] == 2
    assert all("forbidden_contact_at" not in c for c in end["checkpoints"])
    clean = scene(dict(PRESS, contact="red", avoid_contact=["gold"]), FINISH)
    assert run(clean, [32], "--require-held")[-1]["checkpoints"][0]["forbidden_contact_at"] == -1

    tape = path.with_name("accepted.jsonl")
    control = path.with_name("plain.jsonl")
    commands = [32, 0, 4, 1, 27]
    raw = invoke(blocked, commands, "--record", tape)
    assert [json.loads(line) for line in raw.splitlines()] == [dense[t] for t in (0, 32, 0, 4, 5, 32)]
    assert invoke(blocked, [], "--script", tape) == raw
    limited = invoke(plain, commands, "--sensors-only", "--record", control)
    assert tape.read_bytes() == control.read_bytes()
    assert invoke(blocked, commands, "--sensors-only") == limited
    assert all(key not in limited for key in (b"forbidden", b"checkpoints", b"goal", b"blue", b"press"))
    plan, = run(blocked, [], "--budget", "1", op="plan", code=3)
    assert plan["verified"] and not plan["success"]
    assert plan["checkpoints"][0]["forbidden_contact_at"] == 5
    assert "forbidden_contact_at" not in plan["checkpoints"][1]
    print("ok one bad tick before the correct key, first-stage planning, reset, private sensors and replay")


def boundaries():
    def stage(name, hold, **kw):
        return dict(id=name, link="tip", point=[0, .35, 0], radius=2, max_speed=10, hold=hold, **kw)

    # Violation at the last tick of the hold and at the very first active tick.
    guard = stage("guard", 5, avoid_contact=["blue", "red"])
    before, hit, later = run(scene(guard), [4, 1, 27])[1:]
    assert before["checkpoints"][0]["held"] == 4
    assert not hit["checkpoints"][0]["satisfied"] and hit["checkpoints"][0]["held"] == 0
    assert later["checkpoints"][0]["forbidden_contact_at"] == 5 and later["passed"] == 0
    first = run(scene(stage("wait", 4), guard), [32])[-1]
    assert first["passed"] == 1 and first["checkpoints"][1]["forbidden_contact_at"] == 5
    # The same touch just before or just after the active interval is harmless.
    for stages, index in [([dict(guard, hold=4)], 0), ([stage("wait", 5), guard], 1)]:
        end = run(scene(*stages), [32], "--require-held")[-1]
        assert end["checkpoints"][index]["forbidden_contact_at"] == -1

    # A maintained stage can interrupt the final hold, but its historical
    # pass is unchanged and the goal's timer may restart.
    maintained = scene(dict(guard, hold=2, maintain=True))
    maintained["goal"] = dict(GOAL, radius=2, max_speed=10, hold=3)
    early, touch, recovered = run(maintained, [4, 1, 3], "--require-held")[1:]
    assert early["goal"]["held"] == 2 and touch["goal"]["held"] == 0
    assert recovered["goal"]["completed_at"] == 8
    assert recovered["checkpoints"][0]["forbidden_contact_at"] == -1

    # Losing the previous required contact and violating the current guard
    # are independent failures, even when both happen within one command.
    start = stage("first", 1, contact="blue", contact_until="last")
    last = stage("last", 20, avoid_contact=["red"])
    a, b = run(scene(start, last), [32])[-1]["checkpoints"]
    assert a["contact_lost_at"] == 6 and b["forbidden_contact_at"] == 17
    print("ok first and final active ticks, repeated contacts, adjacent stages and contact_until")


def validation():
    model = scene(GUARDED, FINISH)
    names = [f"other{i}" for i in range(17)]
    model["bodies"].extend(dict(id=name, pos=[i+3, 0, 0], half=[.1]*3) for i, name in enumerate(names))
    for avoid in ([], "blue", None, False, [0], ["missing"], ["tip"], ["blue", "blue"],
                  ["gold", "red"], names):
        model["checkpoints"] = [dict(PRESS, avoid_contact=avoid), FINISH]
        assert run(model, [], code=2)[0]["error"] == "bad_checkpoint", avoid
    model["checkpoints"] = [dict(PRESS, contact="red", avoid_contact=["red"]), FINISH]
    assert run(model, [], code=2)[0]["error"] == "bad_checkpoint"
    model["checkpoints"] = [dict(PRESS, avoid_contact=names[:16]), FINISH]
    run(model, [32], "--require-held")
    model["goal"] = dict(GOAL, avoid_contact=["gold"])
    assert run(model, [], code=2)[0]["error"] == "bad_goal"
    print("ok 16 distinct bodies, rejected bad names, duplicates, conflicting lists and invalid types")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "gate.json"
        transient()
        boundaries()
        validation()
