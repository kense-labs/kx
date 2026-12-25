"""Compare delayed actuators with independently shifted inputs through the real CLI."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from time import monotonic


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
EXPAND = Path(__file__).resolve().parents[3] / "tools/robot_expand.py"
DELAYS = dict(x=1, hinge=3, spin=5, belt=7, jet=120)
RESET = dict(op="reset")


def execute(*argv, data=b"", code=0):
    p = subprocess.run(argv, input=data, capture_output=True, timeout=30)
    assert p.returncode == code, (argv, p.stdout[-600:], p.stderr)
    return p.stdout


def save(path, scene):
    path.write_text(json.dumps(scene))
    return path


def tape(actions):
    return b"".join(json.dumps(a).encode()+b"\n" for a in actions)


def step(n=1, **options):
    return dict(op="step", ticks=n, **options)


def run(model, actions, *flags, code=0):
    return execute(KX, "robot", "run", model, *flags, data=tape(actions), code=code)


def rows(raw):
    return list(map(json.loads, raw.splitlines()))


def fixture():
    # Independent mechanisms, no shared moving bodies. Only the parcel is
    # supported by friction. The jet's 1 kg block is in ballistic flight.
    bodies = [dict(id="rail", pos=[0, 2, 0], half=[.1]*3),
              dict(id="deck", pos=[0, 0, -2], half=[2, .1, .5])]
    for name, pos in [("cart", [-2, 1, 0]), ("arm", [0, 1, 0]), ("wheel", [2, 1, 0]),
                      ("parcel", [0, .2, -2]), ("probe", [0, 1, 2])]:
        bodies.append(dict(id=name, pos=pos, half=[.1]*3, dynamic=True, density=125))
    drives = [dict(id="x", type="slide", a="rail", b="cart", axis=[1, 0, 0],
                   anchor=[-2, 1, 0], low=-1, high=1, effort=12),
              dict(id="hinge", type="hinge", a="rail", b="arm", axis=[0, 1, 0],
                   anchor=[0, 1, 0], low=-1, high=1, effort=.12),
              dict(id="spin", type="spin", a="rail", b="wheel", axis=[0, 1, 0],
                   anchor=[2, 1, 0], rate=3, effort=.12),
              dict(id="belt", type="belt", a="deck", axis=[1, 0, 0], high=1),
              dict(id="jet", type="thrust", a="probe", anchor=[0]*3, axis=[1, 0, 0], high=12)]
    return dict(version=1, name="delays", bodies=bodies, drives=drives, gravity=-9.81)


def delayed():
    scene = fixture()
    for d in scene["drives"]:
        d["delay_ticks"] = DELAYS[d["id"]]
    return scene


def timeline(root):
    slow = save(root / "slow.json", delayed())
    fast = save(root / "fast.json", fixture())
    # Multiple writes in flight. The cap must be effective immediately
    # even while a previous value is still passing through the delay.
    commands = [step(set=dict(x=.75, hinge=.5, spin=2, belt=.5, jet=12)),
                step(set=dict(jet=0), effort=dict(x=3)), step(set=dict(jet=6), effort=dict(x=0)),
                step(set=dict(jet=0), effort=dict(x=12)), step(7), step(1, set=dict(spin=-1, belt=-.5)),
                step(2, set=dict(x=-.5, hinge=-.75)), step(122)]
    dense, shifted = [], []
    requested = [dict.fromkeys(DELAYS, 0)]
    for command in commands:
        for n in range(command["ticks"]):
            row = dict(command, ticks=1) if n == 0 else step()
            dense.append(row)
            requested.append(dict(requested[-1], **row.get("set", {})))
            t = len(dense)
            effective = {k: requested[max(0, t-delay)][k] for k, delay in DELAYS.items()}
            shifted.append(dict(row, set=effective))
    for limited in (False, True):
        flags = ["--sensors-only"] if limited else []
        mode = "agent" if limited else "audit"
        rec = root / f"{mode}.jsonl"
        raw = run(slow, commands, *flags, "--record", rec)
        assert rec.read_bytes() == tape(commands)
        assert run(slow, [], *flags, "--script", rec) == raw
        ref = root / f"{mode}-reference.jsonl"
        ref.write_bytes(raw)
        out = root / mode
        report = execute(sys.executable, EXPAND, slow, rec, "--kx", KX, "--out", out,
                         "--reference", ref, *flags)
        assert json.loads(report)["verified"]
        actual = rows(run(slow, dense, *flags))
        reference = rows(run(fast, shifted, *flags))
        assert len(actual) == len(reference) == len(requested)
        for t, (observed, expected) in enumerate(zip(actual, reference)):
            for key, delay in DELAYS.items():
                drive = expected["drives"][key]
                applied = drive["target"]
                drive["target"] = requested[t][key]
                if not limited:
                    drive.update(delay_ticks=delay, applied_target=applied)
            # Includes the complete agent key set and every physical reading.
            assert observed == expected, (mode, t, observed, expected)
        if not limited:
            assert actual[1]["drives"]["x"]["position"] == 0
            assert [round(a["drives"]["x"]["force"]) for a in actual[2:5]] == [3, 0, 12]
            for key in ("hinge", "spin"):
                assert actual[DELAYS[key]]["drives"][key]["angle"] == 0
                assert actual[DELAYS[key]+1]["drives"][key]["angle"] > 0
            # Allow a small settling speed at the resting box/plane contact.
            assert abs(actual[7]["bodies"]["parcel"]["v"][0]) < .001
            assert actual[8]["bodies"]["parcel"]["v"][0] > .03
            assert [round(a["bodies"]["probe"]["v"][0], 5) for a in actual[120:124]] == [0, .1, .1, .15]
        # Reset with both delivered and pending samples. Neither can survive.
        prefix = commands[:4]
        expected = run(slow, [step(128)], *flags)
        assert run(slow, [*prefix, RESET, step(128)], *flags) == run(slow, prefix, *flags)+expected
        bad = step(9, set=dict(jet=10), effort=dict(x=13))
        mixed = rows(run(slow, [*prefix, bad, dict(op="observe"), step(121)], *flags, code=2))
        assert not mixed[-3]["ok"] and mixed[-2] == mixed[-4]
        assert mixed[-1] == rows(run(slow, [*prefix, step(121)], *flags))[-1]
    zero = fixture()
    for d in zero["drives"]:
        d["delay_ticks"] = 0
    explicit = save(root / "zero.json", zero)
    for flags in ([], ["--sensors-only"]):
        assert run(explicit, commands, *flags) == run(fast, commands, *flags)
    print("ok delay shifted controls for all five types, effort, recording, reset, dense replay, no metadata leak")


def planner(root):
    scene = fixture()
    scene["gravity"] = 0
    scene["goal"] = dict(link="cart", point=[-2, 1, 0], radius=.001, max_speed=.001, hold=12)
    model = save(root / "plan.json", scene)
    command = step(12, set=dict(x=.75))
    run(model, [command], "--require-held", code=3)
    scene["drives"][0]["delay_ticks"] = 12
    save(model, scene)
    template, record = root / "template.jsonl", root / "plan.jsonl"
    template.write_bytes(tape([command]))
    summary = json.loads(execute(KX, "robot", "plan", model, "--template", template, "--tune", "x",
                                 "--budget", "1", "--record", record))
    assert summary["verified"] and summary["baseline"]["held"] == 12 and summary["actions"] == [command]
    end = rows(run(model, [], "--script", record, "--require-held"))[-1]
    assert end["drives"]["x"]["applied_target"] == 0 and end["goal"]["held"] == 12
    assert "delay_ticks" not in end["drives"]["hinge"]
    run(model, [command, step()], "--require-held", code=3)
    print("ok delay planner, script verification, exact boundary and no-delay negative control")


def passive(root):
    scene = fixture()
    scene["gravity"] = 0
    scene["drives"] = scene["drives"][:2]
    for d in scene["drives"]:
        d.update(passive=True, effort=0)
    scene["impulses"] = [dict(tick=0, link="cart", impulse=[.5, 0, 0]),
                         dict(tick=0, link="arm", point=[0, 0, .1], impulse=[.05, 0, 0])]
    model = save(root / "passive.json", scene)
    state = rows(run(model, [step(30)]))[-1]["drives"]
    assert state["x"]["position"] > .12 and state["hinge"]["angle"] > .15, state
    assert state["x"]["force"] == state["hinge"]["torque"] == 0
    stopped = rows(run(model, [step(400)]))[-1]["drives"]
    for name, field in (("x", "position"), ("hinge", "angle")):
        assert abs(stopped[name][field]) <= 1.01
        for action in (step(set={name: 0}), step(effort={name: 0})):
            assert rows(run(model, [action], code=2))[-1]["error"] == "unknown_drive"
    assert rows(run(model, [step()], "--sensors-only"))[-1]["drives"] == {}
    print("ok unpowered limited slide and hinge, no motor response or agent access")


def reject(root):
    scene = fixture()
    x = scene["drives"][0]
    invalid = [dict(x, delay_ticks=v) for v in (-1, 1.5, 121, True, None, "2", [], {})]
    invalid += [dict(x, effort=0), dict(x, passive=True, effort=.0001),
                dict(x, passive=True, delay_ticks=0), dict(x, passive=True, effort=0, delay_ticks=1)]
    invalid += [dict(id="bad", type=k, a="rail", b="cart", delay_ticks=1) for k in ("weld", "suction")]
    for d in invalid:
        model = save(root / "bad.json", dict(scene, drives=[d]))
        assert json.loads(run(model, [], code=2))["error"] == "bad_drive", d
    for bad in (0, None, "false"):
        scene["bodies"][0]["contact_recycling"] = bad
        assert json.loads(run(save(root / "bad.json", scene), [], code=2))["error"] == "bad_body"
    print("ok delay and zero-effort model rejection")


def rolling(root):
    # A ball on a two-sided tilting fixture can otherwise keep using a
    # nearly horizontal cached normal even after the board rotates.
    for axis, direction, sign in (([0, 0, -1], 0, -1), ([1, 0, 0], 2, 1)):
        hinge = dict(id="tilt", type="hinge", a="base", b="table", axis=axis,
                     anchor=[0, .8, 0], low=-.18, high=.18, effort=250, constraint_hz=120)
        scene = dict(version=1, name="rolling", gravity=-9.81, drives=[hinge], bodies=[
            dict(id="base", pos=[0, 0, 0], half=[.1]*3),
            dict(id="table", pos=[0, .8, 0], half=[1, .05, .9], dynamic=True, density=70),
            dict(id="ball", pos=[.1, .95, .1], radius=.1, dynamic=True, density=122)])
        model = root / "rolling.json"
        actions = [step(60, set=dict(tilt=.03)), step(120, set=dict(tilt=-.03))]
        default = run(save(model, scene), actions)
        table, ball = scene["bodies"][1:]
        ball["contact_recycling"] = True
        assert run(save(model, scene), actions) == default
        ball["contact_recycling"] = False
        updated = run(save(model, scene), actions)
        for angle in (.003, .01, .03, -.03):
            at_rest, forward, reverse = rows(run(model, [step(60, set=dict(tilt=angle)),
                                                        step(120, set=dict(tilt=-angle))]))
            assert at_rest["bodies"]["ball"]["v"] == [0, 0, 0]
            for row, tilt in ((forward, angle), (reverse, -angle)):
                body = row["bodies"]["ball"]
                v = body["v"][direction]
                assert 2 < v / tilt < 4 and body["contacts"] == ["table"], body
                assert abs(v - sign*.1*body["omega"][2-direction]) < .001, body
        ball["contact_recycling"] = True
        table["contact_recycling"] = False
        assert run(save(model, scene), actions) == updated
    print("ok opt-out on either body, small tilts, rolling and reversal about two axes")


def enumerate_ticks(root):
    # A two-pulse input train spans several wraps on short delay lines.
    # Recheck with the opposite solver resolution to separate ticks from substeps.
    pulses = [0, 1, 0, .25, .5, 0] + [0]*120
    for substeps in (1, 32):
        for begin in (0, 64):
            scene = fixture()
            jet = scene["drives"][-1]
            names = {f"j{i}": i for i in range(begin, min(121, begin+64))}
            scene.update(gravity=0, substeps=substeps,
                         drives=[dict(jet, id=k, delay_ticks=n) for k, n in names.items()])
            model = save(root / "pulses.json", scene)
            trace = rows(run(model, [step(set=dict.fromkeys(names, x)) for x in pulses[1:]]))
            assert len(trace) == len(pulses)
            for t, frame in enumerate(trace):
                for key, delay in names.items():
                    d = frame["drives"][key]
                    assert d["target"] == pulses[t]
                    assert d.get("applied_target", d["target"]) == pulses[max(0, t-delay)], (t, d)
    print("ok all delays 0..120 at substeps 1 and 32")


def capacity(root):
    # Queue wraparound across 20 maximum-length actions at full capacity.
    scene = fixture()
    scene["gravity"] = 0
    jet = scene["drives"][-1]
    scene["drives"] = [dict(jet, id=f"j{i}", delay_ticks=120) for i in range(64)]
    model = save(root / "capacity.json", scene)
    cmd = step(1, set={f"j{i}": (i+1)/64 for i in range(64)})
    actions = [cmd, step(119), step(), step(set={k: 0 for k in cmd["set"]})] + [step(2400)]*20
    before = monotonic()
    trace = rows(run(model, actions))
    elapsed = monotonic()-before
    assert all(d["applied_target"] == 0 for d in trace[2]["drives"].values())
    assert {k: d["applied_target"] for k, d in trace[3]["drives"].items()} == cmd["set"]
    assert all(d["applied_target"] == 0 for d in trace[-1]["drives"].values())
    speed = sum(cmd["set"].values()) * 121 / 120  # 121 active ticks on a 1 kg probe
    assert abs(trace[-1]["bodies"]["probe"]["v"][0] - speed) < .001
    print(f"ok delay 64 channels × 120 ticks, {trace[-1]['tick']} physical ticks in {elapsed:.3f}s incl. CLI")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        timeline(root)
        planner(root)
        passive(root)
        reject(root)
        rolling(root)
        enumerate_ticks(root)
        capacity(root)
