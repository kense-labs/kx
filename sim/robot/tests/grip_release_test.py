"""Replay the built-in grip demo with three physically executed release errors."""
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
FINGERS = {"finger1", "finger2"}


def robot(*args, data=b"", code=0):
    p = subprocess.run([KX, "robot", *args], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (args, p.returncode, p.stdout[-850:], p.stderr)
    if args[0] == "describe":
        return json.loads(p.stdout)
    return list(map(json.loads, p.stdout.splitlines()))


def step(ticks, **targets):
    return dict(op="step", ticks=ticks, set=targets)


def settled(state):
    goal = state["goal"]
    assert state["bodies"]["piece"]["contacts"] == ["tray"]
    assert goal["distance"] < goal["radius"]
    assert goal["angle_error"] < goal["angle_tolerance"]
    assert goal["angular_speed"] < goal["max_angular_speed"]


def rejected(folder, model, actions, stage):
    # Keep the complete physical history. The comparison model changes
    # only the rule under test and must accept the very same actions.
    data = "".join(json.dumps(a) + "\n" for a in actions).encode()
    rows = robot("run", "grip", "--require-held", data=data, code=3)
    last = rows[-1]
    settled(last)
    assert last["goal"]["held"] == 0
    assert all(limit["violation_at"] < 0 for limit in last["loads"])
    control = deepcopy(model)
    if stage == "placed":
        def regrasp_guard(pair):
            return isinstance(pair, dict) and any(set(pair["pair"]) == {f, "piece"} for f in FINGERS)

        pairs = control["avoid_pairs"]
        control["avoid_pairs"] = [p for p in pairs if not regrasp_guard(p)]
        assert len(control["avoid_pairs"]) == len(pairs) - 2
    else:
        checkpoint = next(c for c in control["checkpoints"] if c["id"] == stage)
        del checkpoint["contact_until"]
        assert last["safety"] == dict(violation_at=-1, pair=None)
        assert not last["goal"]["success"]
    variant = folder / (stage + ".json")
    variant.write_text(json.dumps(control))
    reference = robot("run", variant, "--require-held", data=data)
    assert reference[-1]["goal"]["held"] >= last["goal"]["hold"]
    assert len(rows) == len(reference) == len(actions) + 1
    for actual, expected in zip(rows, reference):
        assert actual["tick"] == expected["tick"]
        assert actual["bodies"] == expected["bodies"], actual["tick"]
    return rows


def check(folder):
    model = robot("describe", "grip")
    saved = folder / "demo.jsonl"
    demo = robot("demo", "grip", "--require-held", "--record", saved)
    actions = list(map(json.loads, saved.read_bytes().splitlines()))
    assert len(demo) == len(actions) + 1
    end = demo[-1]
    assert [c["id"] for c in end["checkpoints"]] == ["pinch", "lift", "dock", "land", "placed"]
    assert end["passed"] == 5 and end["goal"]["held"] >= end["goal"]["hold"]
    assert end["safety"]["violation_at"] == -1
    settled(end)
    release = next(i for i, a in enumerate(actions) if a.get("set") == {"jaw1": 0, "jaw2": 0})
    # Observation i describes the state immediately before action i.
    dock = next(i for i, s in enumerate(demo)
                if s["passed"] == 3 and abs(s["drives"]["lower"]["speed"]) < .001)
    landed = demo[release]
    assert landed["passed"] == 4
    assert set(landed["bodies"]["piece"]["contacts"]) == FINGERS | {"tray"}
    assert demo[release+1]["passed"] == 5
    tail = actions[release:]

    # Go back to full lift before opening. The workpiece lands in the
    # correct place, but the fingers lose it before the tray supports it.
    rows = rejected(folder, model, actions[:dock] + [step(230, lower=0)] + tail, "dock")
    raised, final = rows[dock+1], rows[-1]
    assert set(raised["bodies"]["piece"]["contacts"]) == FINGERS
    assert raised["bodies"]["piece"]["p"][1] - final["goal"]["point"][1] > .6
    assert final["passed"] == 3
    lost = final["checkpoints"][2]["contact_lost_at"]
    assert raised["tick"] < lost <= rows[dock+2]["tick"]

    # Lift slightly after the tray first bears the load. Both fingers
    # retain contact, and only the tray contact is broken.
    lower = landed["drives"]["lower"]["target"]
    rows = rejected(folder, model, actions[:release] + [step(100, lower=lower-.04)] + tail, "land")
    raised, final = rows[release+1], rows[-1]
    assert set(raised["bodies"]["piece"]["contacts"]) == FINGERS
    assert raised["bodies"]["piece"]["p"][1] - final["goal"]["point"][1] > .015
    assert final["passed"] == 4 and final["checkpoints"][2]["contact_lost_at"] == -1
    lost = final["checkpoints"][3]["contact_lost_at"]
    assert landed["tick"] < lost <= raised["tick"]

    # Reclose gently after placement, then open and retract again.
    # This run has already earned historical success before the regrasp.
    jaw = {k: landed["drives"][k]["target"] for k in ("jaw1", "jaw2")}
    close = dict(step(200, **jaw), effort=dict(jaw1=4, jaw2=4))
    rows = rejected(folder, model, actions[:release+1] + [close] + tail, "placed")
    before, squeezed, final = rows[release+1], rows[release+2], rows[-1]
    assert before["goal"]["held"] >= before["goal"]["hold"]
    assert before["bodies"]["piece"]["contacts"] == ["tray"]
    assert set(squeezed["bodies"]["piece"]["contacts"]) == FINGERS | {"tray"}
    assert final["passed"] == 5 and final["goal"]["success"]
    safety = final["safety"]
    assert before["tick"] < safety["violation_at"] <= squeezed["tick"]
    assert set(safety["pair"]) in [{"piece", f} for f in FINGERS]
    print("ok grip release: demo, high drop, broken tray support and regrasp with matched controls")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory))
