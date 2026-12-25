"""Drive physical KX contacts, then check debounce, timing and passive returns."""
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
LIMIT = "--sensors-only"
HELD = "--require-held"
IDLE = dict(down=False, count=0, pressed_at=-1, released_at=-1)


def step(n, **targets):
    return dict(op="step", ticks=n, set=targets)


def tape(actions):
    return "".join(json.dumps(row) + "\n" for row in actions).encode()


def run(scene, actions, *opts, code=0, mode="run"):
    path.write_text(json.dumps(scene))
    p = subprocess.run([KX, "robot", mode, path, *opts], input=tape(actions),
                       capture_output=True, timeout=20)
    assert p.returncode == code, (p.returncode, p.stdout[-900:], p.stderr)
    return p.stdout


def rows(*args, **kwargs):
    return list(map(json.loads, run(*args, **kwargs).splitlines()))


def mechanism(n=1, pulses=(4,), kick=.55):
    # Free 1 kg plungers initially rest on one support. Short upward
    # impulses separate each plunger until gravity brings it back.
    scene = dict(version=1, name="timers", switches=[], tactile=[], impulses=[],
                 bodies=[dict(id="stop", pos=[0, 0, 0], half=[1+n*.4, .1, .4])],
                 goal=dict(link="plunger0", point=[0, .2, 0], radius=.5, max_speed=5, hold=2))
    for i in range(n):
        name = f"plunger{i}"
        scene["bodies"].append(dict(id=name, pos=[i*.4, .2, 0], dynamic=True, density=125, half=[.1]*3))
        scene["switches"].append(dict(id=f"k{i}", pair=[name, "stop"]))
        scene["tactile"].append(name)
    for t in pulses:
        scene["impulses"].extend(dict(tick=t, link=f"plunger{i}", impulse=[0, kick, 0]) for i in range(n))
    return scene


def note(start=2, stop=6, key="k0"):
    return dict(key=key, start=start, stop=stop)


def scored(scene, *events, end=10, tolerance=0):
    return dict(scene, score=dict(end=end, tolerance=tolerance, events=list(events)))


def bounce():
    for debounce, pulse in [(1, 4), (3, 1), (8, 15), (24, 26)]:
        scene = mechanism(pulses=[pulse], kick=.2)
        scene["switches"][0]["debounce"] = debounce
        trace = rows(scene, [step(1)]*48, LIMIT)
        # Reference uses the independent tactile contact stream. A press
        # requires the last N raw readings all down and a release all up.
        raw_contact = []
        expected = IDLE.copy()
        for s in trace:
            if s["tick"]:
                raw_contact.append(s["touch"]["plunger0"]["contact"])
                recent = raw_contact[-debounce:]
                if len(recent) == debounce and all(recent) and not expected["down"]:
                    expected.update(down=True, count=expected["count"]+1, pressed_at=s["tick"])
                if len(recent) == debounce and not any(recent) and expected["down"]:
                    expected.update(down=False, released_at=s["tick"])
            assert s["switches"] == {"k0": expected}, s
        assert raw_contact[0] and not raw_contact[pulse]
        assert expected["count"] == (2 if debounce == 1 else 1)
        assert (expected["released_at"] > 0) == (debounce == 1)
        assert trace[-1] == rows(scene, [step(48)], LIMIT)[-1]
    print("ok switch contact and separation chatter, first tick, debounce 1..24 and long step")


def timing():
    scene = scored(mechanism(), note())
    moves = [step(1), step(1), dict(op="observe"), step(3), step(1), step(3), step(1)]
    trace = rows(scene, moves, HELD)
    assert trace[0]["switches"]["k0"] == IDLE
    assert trace[1]["switches"]["k0"] == IDLE
    assert trace[2] == trace[3] and trace[2]["switches"]["k0"]["down"]
    assert trace[4]["switches"]["k0"]["down"] and trace[4]["score"]["down"] == 1
    assert trace[5]["score"]["matched"] == 1 and not trace[5]["score"]["success"]
    assert trace[-2]["goal"]["held"] == 0 and not trace[-2]["goal"]["success"]
    end = trace[-1]
    assert end["goal"]["completed_at"] == 10 and end["goal"]["held"] == 10
    assert end["score"] == dict(success=True, matched=1, total=1, extra=0, wrong=0,
                                down=0, end=10, tolerance=0)
    assert rows(scene, [step(10)], HELD)[-1] == end
    assert rows(scene, [step(9)], HELD, code=3)[-1] == trace[-2]
    # The plunger lands again after the deadline. The additional press
    # invalidates even a previously successful score.
    for flag in [HELD, "--require-success"]:
        extra = rows(scene, [step(10), step(20)], flag, code=3)[-1]
        assert extra["score"]["extra"] == 1 and extra["score"]["down"] == 1
        assert not extra["goal"]["success"] and extra["goal"]["completed_at"] == -1
    reset = rows(scene, [step(30), dict(op="reset"), *moves], HELD)
    assert reset[2:] == trace
    reset = rows(scene, [step(1), dict(op="reset"), step(1)])
    assert reset[:2] == reset[2:]
    assert run(scene, moves, LIMIT) == run(mechanism(), moves, LIMIT)
    # Inclusive tolerances apply independently to the start and stop.
    assert rows(scored(mechanism(), note(3, 5), tolerance=1), [step(10)], HELD)[-1]["score"]["success"]
    for event in [note(4, 6), note(2, 8)]:
        missed = rows(scored(mechanism(), event, tolerance=1), [step(10)], HELD, code=3)[-1]
        assert missed["score"]["wrong"] == 1 and missed["score"]["extra"] == 0
    # A release after end cannot rescue a still-held note within tolerance.
    late = scored(mechanism(), note(2, 5), end=5, tolerance=2)
    _, held, closed = rows(late, [step(5), step(1)], HELD, code=3)
    assert held["score"]["down"] == 1 and closed["score"]["wrong"] == 1
    assert closed["score"]["matched"] == closed["goal"]["held"] == 0
    # Correct music still needs the independent physical goal.
    failed = dict(scene, goal=dict(scene["goal"], point=[3, 3, 3]))
    end = rows(failed, [step(10)], HELD, code=3)[-1]
    assert end["score"]["success"] and not end["goal"]["success"]
    print("ok switch hard deadline, reset, timing bounds, scoring revocation and hidden score")


def chords():
    scene = mechanism(2, [4, 36])
    # Derive the second start from a separate unscored observation so
    # the test does not hardcode a floating-point impact time.
    early = rows(scene, [step(30)], LIMIT)[-1]["switches"]
    again = early["k0"]["pressed_at"]
    assert again == early["k1"]["pressed_at"] and 6 < again < 36
    notes = [note(2, 6, "k1"), note(), note(again, 38), note(again, 38, "k1")]
    score = scored(scene, *notes, end=42)
    full = rows(score, [step(42)], HELD)[-1]
    assert full["score"]["matched"] == 4 and full["score"]["success"]
    # Two complete edges per channel disappear from the last-edge
    # summary, but an incorrect first note must still be counted.
    wrong = scored(scene, note(1, 6, "k1"), *notes[1:], end=42)
    end = rows(wrong, [step(42)], HELD, code=3)[-1]
    assert end["switches"] == full["switches"] and end["score"]["wrong"] == 1
    assert end["score"]["matched"] == 3 and end["score"]["extra"] == 0
    extra = scored(scene, *notes[:-1], end=42)
    end = rows(extra, [step(42)], HELD, code=3)[-1]
    assert end["score"]["extra"] == 1 and end["score"]["down"] == 0
    missing = scored(scene, *notes, note(39, 41), end=42)
    end = rows(missing, [step(42)], HELD, code=3)[-1]
    assert end["score"]["matched"] == 4 and end["score"]["total"] == 5
    print("ok switch chords, repeated keys and missed, wrong or extra closed notes")


def full_capacity():
    # 32 physical switches, eight complete press/release cycles per
    # switch, all between two wire observations. Read the reference
    # edges in smaller blocks, then verify one batched command.
    pulses = list(range(4, 252, 32))
    scene = mechanism(32, pulses)
    end = pulses[-1]+4
    expected = []
    for count, s in enumerate(rows(scene, [step(8)] + [step(32)]*7, LIMIT)[1:], 1):
        for key, v in s["switches"].items():
            assert v["count"] == count and not v["down"]
            expected.append(note(v["pressed_at"], v["released_at"], key))
    expected.sort(key=lambda v: v["start"])
    assert len(expected) == 256
    model = scored(scene, *expected, end=end)
    started = time.perf_counter()
    final = rows(model, [step(end)], HELD)[-1]
    elapsed = time.perf_counter()-started
    assert final["score"]["success"] and final["score"]["matched"] == 256
    assert "events" not in final["score"] and len(final["switches"]) == 32
    print(f"ok switch capacity: 32 simultaneous keys, 256 notes, {end} ticks in {elapsed:.3f}s incl. CLI")


def planner():
    # A real upward actuator, with no scripted external impulses.
    scene = scored(mechanism(pulses=[]), note())
    scene["drives"] = [dict(type="thrust", id="push", a="plunger0", axis=[0, 1, 0],
                            anchor=[0, 0, 0], high=25)]
    moves = [step(4), step(6, push=25)]
    plan = path.with_name("template.jsonl")
    saved = path.with_name("planned.jsonl")
    plan.write_bytes(tape(moves))
    flags = ["--template", plan, "--budget", "1"]
    result, = rows(scene, [], *flags, "--record", saved, mode="plan")
    check = rows(scene, [], "--script", saved, HELD)[-1]
    assert result["verified"] and result["success"] and result["score"] == check["score"]
    mismatch = scored(scene, note(2, 7))
    result, = rows(mismatch, [], *flags, mode="plan", code=3)
    assert result["score"]["wrong"] == 1 and not result["success"]
    plan.write_bytes(tape([step(9, push=0)]))
    assert rows(scene, [], *flags, mode="plan", code=2)[0]["error"] == "plan_too_short"
    print("ok switch planner template, replay verification and wrong timing")


def passive():
    for kind, field in [("slide", "position"), ("hinge", "angle")]:
        scene = dict(version=1, name="return", gravity=0, bodies=[
            dict(id="base", pos=[1, 0, 0], half=[.1]*3),
            dict(id="pad", pos=[0, 0, 0], half=[.1]*3, density=125, dynamic=True)],
            goal=dict(link="pad", point=[0, 0, 0]),
            impulses=[dict(tick=0, link="pad", point=[0, 0, .08], impulse=[.15, 0, 0])])
        motor = dict(id="back", type=kind, a="base", b="pad", anchor=[0]*3,
                     axis=[1, 0, 0] if kind == "slide" else [0, 1, 0], low=-1, high=1,
                     effort=.5 if kind == "slide" else .1, passive=True)
        scene["drives"] = [motor]
        moves = [step(8), step(240)]
        trace = rows(scene, moves)
        assert trace[1]["drives"]["back"]["passive"] and trace[1]["drives"]["back"]["target"] == 0
        assert trace[1]["drives"]["back"][field] > .001
        assert abs(trace[-1]["drives"]["back"][field]) < .0001
        assert all(s["drives"] == {} for s in rows(scene, moves, LIMIT))
        bad = [step(1, back=0), dict(step(1), effort={"back": 0}), dict(step(1), switches={})]
        result = rows(scene, [moves[0], *bad, moves[1]], code=2)
        assert all(not row["ok"] and row["tick"] == 8 for row in result[2:-1])
        assert result[-1] == trace[-1]
        assert rows(scene, [], "--tune", "back", mode="plan", code=2)[0]["error"] == "bad_tune"
        script = path.with_name("bad.jsonl")
        script.write_bytes(tape(bad))
        assert rows(scene, [], "--script", script, code=2)[-1]["error"] == "unknown_drive"
        motor["passive"] = 1
        assert rows(scene, [], code=2)[0]["error"] == "bad_drive"
    print("ok switch passive slide and hinge return, hidden drives, atomic and script rejection")


def invalid():
    scene = mechanism(2)
    first, second = scene["switches"]
    for items in [[], None, {}, [first]*33, [None], [dict(first, id="bad?")], [first, dict(second, id="k0")],
                  [first, dict(second, pair=first["pair"][::-1])], [dict(first, pair=["stop", "stop"])],
                  [dict(first, pair=["stop", "missing"])], [dict(first, extra=1)],
                  *[[dict(first, debounce=n)] for n in [None, 0, 25, 2.5, True]]]:
        assert rows(dict(scene, switches=items), [], code=2)[0]["error"] in ("bad_switch", "bad_switch_count")
    spec = scored(scene, note())["score"]
    problems = [None, {}, dict(spec, meta={}), dict(spec, events=[note()]*257)]
    for k, values in [("end", [True, 5, 1000001, 10.0]), ("tolerance", [-1, 11, False, .1])]:
        problems += [dict(spec, **{k: value}) for value in values]
    for events in [[], [None], [note(0, 4)], [note(3, 3)], [note(5, 3)], [note(1, 11)],
                   [note(key="ghost")], [note(3, 7), note(2, 6, "k1")], [note(), note(6, 9)],
                   [note(), note(5, 8)], [dict(note(), other=1)], [note(True, 4)]]:
        problems.append(dict(spec, events=events))
    for bad in problems:
        assert rows(dict(scene, score=bad), [], code=2)[0]["error"] == "bad_score"
    for field in ["goal", "switches"]:
        broken = deepcopy(scene)
        del broken[field]
        assert rows(dict(broken, score=spec), [], code=2)[0]["error"] == "bad_score"
    print("ok switch model validation, malformed pairs, counts, overlapping and unordered notes")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "switches.json"
        bounce()
        timing()
        chords()
        full_capacity()
        planner()
        passive()
        invalid()
