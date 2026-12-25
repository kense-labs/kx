"""Exercise a frozen servo setpoint through the native JSON and planner ports."""

import json
from pathlib import Path
import sys
import tempfile

from delay_test import KX, RESET, execute, fixture, rows, run, save, step, tape


def paired():
    scene = fixture()
    scene["drives"] = scene["drives"][:2]
    scene["rays"] = [dict(id="cam", link="rail", start=[0, 1, 0], axis=[0, -1, 0])]
    return scene


def trajectory(root):
    scene = paired()
    slide, hinge = scene["drives"]
    slide.update(delay_ticks=2, zero_shift=dict(tick=2, offset=.375),
                 command_hold=dict(tick=5, ticks=8))
    hinge.update(zero_shift=dict(tick=6, offset=-.25), command_hold=dict(tick=4, ticks=5))
    frozen = save(root / "frozen.json", scene)
    plain = save(root / "plain.json", paired())
    changes = {
        0: dict(set=dict(x=.875, hinge=.5)),
        3: dict(set=dict(x=-.75)),
        7: dict(set=dict(x=.125, hinge=-.875), effort=dict(x=3)),
        11: dict(set=dict(x=-.625)),
        12: dict(set=dict(x=.75)),
        13: dict(set=dict(x=0, hinge=0), effort=dict(x=12)),
    }
    # Independent physical tape. The slide freezes after saturation. Its
    # first two recovered targets come from requests written during the hold.
    slide_tape = [0]*2 + [1]*11 + [-.25, 1] + [.375]*33
    hinge_tape = [.5]*9 + [-1]*4 + [-.25]*35
    commands, reference, requests = [], [], [dict(x=0, hinge=0)]
    for t, (x, h) in enumerate(zip(slide_tape, hinge_tape)):
        action = step(**changes.get(t, {}))
        commands.append(action)
        requests.append({**requests[-1], **action.get("set", {})})
        reference.append(dict(action, set=dict(x=x, hinge=h)))
    ends = [0, 3, 7, 11, 12, 13, 48]
    grouped = [step(b-a, **changes[a]) for a, b in zip(ends, ends[1:])]
    for flags in ([], ["--sensors-only"]):
        raw = run(frozen, commands, *flags)
        actual = rows(raw)
        expected = rows(run(plain, reference, *flags))
        assert len(actual) == len(expected) == len(requests) == 49
        for t, (frame, control) in enumerate(zip(actual, expected)):
            for name, held, offset in (("x", 5 < t <= 13, .375 if t > 2 else 0),
                                       ("hinge", 4 < t <= 9, -.25 if t > 6 else 0)):
                d = control["drives"][name]
                if not flags:
                    d.update(applied_target=d["target"], zero_offset=offset, command_held=held)
                    if name == "x":
                        d["delay_ticks"] = 2
                    assert frame["drives"][name]["command_held"] is held
                d["target"] = requests[t][name]
            # Include every body and physical reading, also check sensor key sets.
            assert frame == control, (flags, t, frame["drives"], control["drives"])
        assert actual[13]["drives"]["x"]["position"] > actual[5]["drives"]["x"]["position"]
        assert round(actual[8]["drives"]["x"]["force"]) == 3
        rec = root / ("limited.jsonl" if flags else "audit.jsonl")
        coarse = run(frozen, grouped, *flags, "--record", rec)
        assert rows(coarse) == [actual[t] for t in ends]
        assert rec.read_bytes() == tape(grouped)
        assert run(frozen, [], *flags, "--script", rec) == coarse
        prefix = commands[:8]  # Both channels frozen, requests in flight.
        assert run(frozen, prefix + [RESET] + commands, *flags) == run(frozen, prefix, *flags) + raw
        if flags:
            sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
            sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
            from robot_port import Port
            port = Port([["x"], ["hinge"]])
            for line in raw.splitlines():
                assert set(json.loads(port.observation(line))) == {"v", "tick", "hz", "controls"}
    print("ok 48 ticks of equivalent body motion, effort, delay, clipping, shift, "
          "reset, grouping, recording and restricted ports")


def boundaries(root):
    scene = paired()
    x, h = scene["drives"]
    x.update(command_hold=dict(tick=0, ticks=1), zero_shift=dict(tick=0, offset=.25))
    h.update(command_hold=dict(tick=0, ticks=1_000_000_000))
    model = save(root / "edges.json", scene)
    first = step(set=dict(x=.25, hinge=.75))
    frames = rows(run(model, [first, step(), step(1200)]))
    assert [f["drives"]["x"]["applied_target"] for f in frames] == [0, 0, .5, .5]
    assert [f["drives"]["x"]["command_held"] for f in frames] == [False, True, False, False]
    assert frames[1]["drives"]["x"]["position"] == 0 < frames[2]["drives"]["x"]["position"]
    for f in frames[1:]:
        axis = f["drives"]["hinge"]
        assert axis["command_held"] and axis["target"] == .75
        assert axis["applied_target"] == axis["angle"] == 0
    invalid = step(10, command_hold=dict(tick=1, ticks=4), set=dict(x=-1))
    attempted = rows(run(model, [first, invalid, dict(op="observe"), step()], code=2))
    assert attempted[2]["error"] == "unknown_field"
    assert attempted[3:] == frames[1:3]
    print("ok tick-zero hold, single tick release, long outage and atomic command rejection")


def planner(root):
    scene = paired()
    scene["gravity"] = 0
    scene["goal"] = dict(link="cart", point=[-2, 1, 0], radius=.001, max_speed=.001, hold=12)
    model = save(root / "plan.json", scene)
    command = step(12, set=dict(x=.75))
    run(model, [command], "--require-held", code=3)
    scene["drives"][0].update(command_hold=dict(tick=0, ticks=12))
    save(model, scene)
    template, rec = root / "template.jsonl", root / "plan.jsonl"
    template.write_bytes(tape([command]))
    report = json.loads(execute(KX, "robot", "plan", model, "--template", template, "--tune", "x",
                                "--budget", "1", "--record", rec))
    assert report["verified"] and report["baseline"]["held"] == 12 and report["actions"] == [command]
    end = rows(run(model, [], "--script", rec, "--require-held"))[-1]
    assert end["drives"]["x"]["command_held"] and end["goal"]["held"] == 12
    assert not {"command_held", "applied_target"} & end["drives"]["hinge"].keys()
    run(model, [command, step()], "--require-held", code=3)
    print("ok hold-only model, planner and exact require-held boundary with negative control")


def validation(root):
    scene = fixture()
    x = scene["drives"][0]
    valid = dict(tick=1_000_000_000, ticks=1_000_000_000)
    model = root / "validate.json"
    invalid = [None, True, 1, [], {}, dict(tick=1), dict(ticks=1), dict(valid, extra=1)]
    for field in ("tick", "ticks"):
        for bad in (True, "1", 1.0, 1.25, -1, 1_000_000_001, None, {}, []):
            invalid.append(dict(valid, **{field: bad}))
    invalid.append(dict(tick=0, ticks=0))
    drives = [dict(x, command_hold=value) for value in invalid]
    drives += [dict(d, command_hold=valid, passive=True) for d in scene["drives"][:2]]
    drives += [dict(d, command_hold=valid) for d in scene["drives"][2:]]
    drives += [dict(id="fixed", type=k, a="rail", b="cart", command_hold=valid)
               for k in ("weld", "suction")]
    for drive in drives:
        save(model, dict(scene, drives=[drive]))
        assert json.loads(run(model, [], code=2))["error"] == "bad_drive", drive
    save(model, dict(scene, drives=[dict(x, command_hold=valid)]))
    execute(KX, "robot", "describe", model)
    text = model.read_text()
    for bad in ('"tick":1,"tick":2', '"tick":1e0'):
        model.write_text(text.replace('"tick": 1000000000', bad))
        assert json.loads(run(model, [], code=2))["error"] == "bad_drive"
    print(f"ok maximum duration and onset, {len(drives)+2} invalid hold declarations rejected")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        for test in (trajectory, boundaries, planner, validation):
            test(Path(d))
