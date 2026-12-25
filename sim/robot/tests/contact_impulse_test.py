"""Check first-contact scheduling against independent absolute-time KX replays."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
CONTACT = ["tip", "pad"]
OBSERVE = dict(op="observe")
RESET = dict(op="reset")
SCAN = dict(op="scan", ray="eye", width=3, height=3, rgb=True)


def step(n, **values):
    return dict(op="step", ticks=n, set=values)


def event(delay, impulse, **kwargs):
    return dict(after_contact=CONTACT, delay=delay, link="post", impulse=impulse, **kwargs)


def status(index, triggered=-1, applied=-1):
    return dict(index=index, triggered_at=triggered, applied_at=applied)


def fixture(*events):
    return dict(
        version=1,
        name="contact",
        gravity=0,
        bodies=[
            dict(id="tip", pos=[0, 0.35, 0], half=[0.1] * 3, density=125, dynamic=True),
            dict(id="pad", pos=[0, 0, 0], half=[0.1] * 3),
            dict(id="other", pos=[-4, 0, 0], half=[0.1] * 3),
            dict(id="post", pos=[4, 0, 0], half=[0.5] * 3, density=1, dynamic=True),
        ],
        tactile=["tip"],
        imus=[dict(id="imu", link="post")],
        rays=[dict(id="eye", link="pad", start=[0, 2, 0], axis=[0, -1, 0], range=3)],
        impulses=list(events),
    )


def invoke(scene, actions, *args, code=0):
    model.write_text(json.dumps(scene))
    data = b"".join(json.dumps(command).encode() + b"\n" for command in actions)
    p = subprocess.run([KX, "robot", "run", model, *args], input=data, capture_output=True, timeout=20)
    assert p.returncode == code, (p.returncode, p.stderr, p.stdout[-500:])
    return p.stdout


def run(*args, **kwargs):
    return [json.loads(row) for row in invoke(*args, **kwargs).splitlines()]


def controlled():
    # One tick of 432 N propels a 1 kg tip toward the pad. Starting later
    # must shift both timestamps. Withholding the drive means no impulse.
    scene = fixture(event(0, [2, 0, 0]))
    scene["bodies"][0]["pos"][1] = 0.33875
    scene["drives"] = [
        dict(id="press", type="thrust", a="tip", anchor=[0] * 3, axis=[0, -1, 0], high=432)
    ]
    press = [step(1, press=432), step(4, press=0)]
    untouched = run(scene, [step(2400)])[-1]
    assert untouched["impulses_applied"] == 0 and untouched["contact_impulses"] == [status(0)]
    commands = [*press, OBSERVE, SCAN, step(1), step(1)]
    for pause in (0, 17):
        rows = run(scene, ([step(pause)] if pause else []) + commands)
        before, hit, observed, scanned, applied, after = rows[-6:]
        t = 5 + pause
        assert before["contact_impulses"] == [status(0)]
        assert hit["tick"] == t and hit["touch"]["tip"]["contact"]
        assert hit == observed and scanned["contact_impulses"] == hit["contact_impulses"] == [
            status(0, t)
        ]
        assert hit["impulses_applied"] == 0 and hit["bodies"]["post"]["v"] == [0, 0, 0]
        assert applied["contact_impulses"] == [status(0, t, t)] and applied["tick"] == t + 1
        assert applied["bodies"]["post"]["v"] == [2, 0, 0]
        assert applied["imu"]["imu"]["specific_force"] == [240, 0, 0]
        assert after["imu"]["imu"]["specific_force"] == [0, 0, 0]

    no_events = dict(scene, impulses=[])
    limited = ("--sensors-only", "--noise-mm", "2", "--dropout", "0.05", "--seed", "42")
    assert invoke(scene, commands[:-2], *limited) == invoke(no_events, commands[:-2], *limited)
    raw = invoke(scene, commands, *limited)
    for key in (
        b"contact_impulses",
        b"impulses_applied",
        b"triggered_at",
        b"applied_at",
        b"post",
        b"pad",
    ):
        assert key not in raw
    assert json.loads(raw.splitlines()[-2])["imu"]["imu"]["specific_force"] == [240, 0, 0]
    # Trigger metadata and external disturbances are not writable commands.
    fake = [
        dict(step(1), impulses=scene["impulses"]),
        dict(OBSERVE, triggered_at=0),
        dict(SCAN, after_contact=CONTACT),
        dict(op="impulse", link="post", impulse=[1, 0, 0]),
    ]
    rows = run(scene, [*fake, OBSERVE], *limited, code=2)
    assert rows[0] == rows[-1] and all(not v["ok"] and v["tick"] == 0 for v in rows[1:-1])
    print(
        "ok delayed motor start, no contact, zero delay, optical sampling, IMU, limited observations and commands"
    )


def mixed():
    # Contact only at t=5, then again from 15. No second application.
    # The untriggered first entry must not hold up the rest of the array.
    motions = [
        dict(tick=t, link="tip", impulse=[0, y, 0])
        for t, y in ((0, -3.6), (5, 7.2), (10, -7.2), (15, 3.6))
    ]
    missing = dict(event(0, [5, 0, 0]), after_contact=["tip", "other"])
    scene = fixture(
        missing,
        event(36, [0, 2, 0]),
        motions[0],
        dict(event(0, [1, 0, 0]), after_contact=CONTACT[::-1]),
        motions[1],
        motions[2],
        event(10, [0, 0, 0.5]),
        motions[3],
    )
    scene["touch_pairs"] = [CONTACT]
    control = dict(
        scene,
        impulses=[
            motions[0],
            dict(tick=5, link="post", impulse=[1, 0, 0]),
            motions[1],
            motions[2],
            dict(tick=15, link="post", impulse=[0, 0, 0.5]),
            motions[3],
            dict(tick=41, link="post", impulse=[0, 2, 0]),
        ],
    )
    steps = [step(1)] * 60
    trace = run(scene, steps)
    absolute = run(control, steps)
    assert len(trace) == len(absolute) == 61
    for t, (state, baseline) in enumerate(zip(trace, absolute)):
        triggered = 5 if t >= 5 else -1
        expected = [
            status(0),
            status(1, triggered, 41 if t > 41 else -1),
            status(3, triggered, 5 if t > 5 else -1),
            status(6, triggered, 15 if t > 15 else -1),
        ]
        assert state["contact_impulses"] == expected
        assert {k: v for k, v in state.items() if k != "contact_impulses"} == baseline
    assert trace[5]["touch"]["tip"]["contact"] and not trace[6]["touch"]["tip"]["contact"]
    assert trace[15]["touch"]["tip"]["contact"] and trace[-1]["impulses_applied"] == 7
    assert trace[-1]["bodies"]["post"]["v"] == [1, 2, 0.5]
    tape = model.with_suffix(".jsonl")
    sequence = [step(5), RESET, step(41), step(19), RESET, step(60)]
    raw = invoke(scene, sequence, "--record", tape)
    assert raw == invoke(scene, [], "--script", tape)
    assert [json.loads(line) for line in raw.splitlines()] == [
        trace[t] for t in (0, 5, 0, 41, 60, 0, 60)
    ]
    assert invoke(scene, steps, "--sensors-only") == invoke(control, steps, "--sensors-only")
    print(
        "ok interleaved and reversed pairs, repeated contact, absolute control, long steps, reset and replay"
    )


def initial_and_order():
    # A local +X lever arm rotates to +Y. The 1 kg cube has Izz = 1/6.
    scene = fixture(event(0, [1, 0, 0], point=[0.25, 0, 0]))
    scene["bodies"][0]["pos"][1] = 0.2
    h = math.sqrt(0.5)
    scene["bodies"][-1]["quat"] = [0, 0, h, h]
    start, next_tick, reset = run(scene, [step(1), RESET])
    assert start == reset and start["contact_impulses"] == [status(0, 0)]
    assert next_tick["contact_impulses"] == [status(0, 0, 0)]
    assert abs(next_tick["bodies"]["post"]["omega"][2] + 1.5) < 0.002
    # A tiny kick between two cancelling impulses is rounded away in f32.
    # This distinguishes declaration order from grouping by scheduling mode.
    plus = dict(link="post", tick=0, impulse=[128, 0, 0])
    minus = dict(plus, impulse=[-128, 0, 0])
    tiny = event(0, [0.000001, 0, 0])
    for seq, residual in (([plus, tiny, minus], 0), ([plus, minus, tiny], 0.000001)):
        end = run(dict(scene, impulses=seq), [step(1)])[-1]
        assert end["impulses_applied"] == 3
        assert abs(end["bodies"]["post"]["v"][0] - residual) < 1e-9
    print("ok initial pose, local lever arm, reset and mixed same-tick declaration order")


def bounds():
    rel = event(0, [1 / 256, 0, 0])
    scene = fixture(*([rel] * 256))
    scene["bodies"][0]["pos"][1] = 0.2
    end = run(scene, [step(2)])[-1]
    assert end["impulses_applied"] == 256 and end["bodies"]["post"]["v"] == [1, 0, 0]
    assert end["contact_impulses"] == [status(i, 0, 0) for i in range(256)]
    far = run(dict(scene, impulses=[dict(rel, delay=10**9)]), [step(100)])[-1]
    assert far["contact_impulses"] == [status(0, 0)]
    fixed = dict(tick=2, link="post", impulse=[0, 1, 0])
    scene["bodies"].append(dict(id="paint", pos=[2, 0, 0], half=[0.1] * 3, visual_only=True))
    invalid = [[dict(rel, delay=value)] for value in (-1, 0.5, 10**9 + 1, True, None, "2")]
    invalid += [
        [dict(rel, after_contact=value)]
        for value in (
            None,
            [],
            "pad",
            ["tip"],
            ["tip", "tip"],
            ["tip", "missing"],
            ["pad", "other"],
            ["tip", "paint"],
            [0, "pad"],
            ["tip", "pad", "post"],
            {"pair": CONTACT},
        )
    ]
    invalid += [
        [dict(rel, tick=0)],
        [dict(fixed, delay=0)],
        [dict(rel, link="pad")],
        [dict(rel, unknown=1)],
        [dict(rel, point=[0, 0])],
        [dict(rel, impulse=[1, 0])],
        [{k: v for k, v in rel.items() if k != "delay"}],
        [fixed, rel, dict(fixed, tick=1)],
    ]
    for events in invalid:
        assert run(dict(scene, impulses=events), [], code=2)[0]["error"] == "bad_impulse", events
    assert (
        run(dict(scene, impulses=[fixed] + [rel] * 256), [], code=2)[0]["error"] == "bad_impulse_count"
    )
    print("ok 256 events, delay range, invalid pair, target, mixed syntax and absolute ordering")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        model = Path(directory) / "model.json"
        controlled()
        mixed()
        initial_and_order()
        bounds()
