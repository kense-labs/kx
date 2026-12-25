"""Cross-check KX load gates against independently sampled tactile forces."""
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()


def fixture():
    # 1 kg at rest under gravity. An upward impulse after tick 32 breaks
    # contact for longer than even the 120-sample window.
    return dict(version=1, name="load", bodies=[
        dict(id="floor", pos=[0, -.1, 0], half=[1, .1, 1]),
        dict(id="cube", pos=[0, .1, 0], half=[.1]*3, density=125, dynamic=True)],
        drives=[dict(id="push", type="thrust", a="cube", anchor=[0]*3, axis=[0, -1, 0], high=20)],
        tactile=["cube", "floor"],
        load_limits=[dict(link="cube", window=16, max_mean=8),
                     dict(link="floor", window=120, max_mean=1.5)],
        goal=dict(link="cube", point=[0, .1, 0], radius=.01, hold=2, max_speed=.01),
        impulses=[dict(tick=32, link="cube", impulse=[0, 9, 0])])


def step(n, **targets):
    return dict(op="step", ticks=n, set=targets)


def lines(actions):
    return "".join(json.dumps(row) + "\n" for row in actions).encode()


def run(model, actions, *opts, code=0, mode="run"):
    path.write_text(json.dumps(model))
    p = subprocess.run([KX, "robot", mode, path, *opts], input=lines(actions),
                       capture_output=True, timeout=20)
    assert p.returncode == code, (opts, p.stdout[-600:], p.stderr)
    return list(map(json.loads, p.stdout.splitlines()))


def f32(value):
    return struct.unpack("f", struct.pack("f", value))[0]


def reference():
    model = fixture()
    actions = [step(1)] * 160
    bare = model.copy()
    del bare["load_limits"]
    sample = run(bare, actions, "--sensors-only")
    # No privileged fields, even when the task fails during a long command.
    assert sample == run(model, actions, "--sensors-only", "--require-held", code=3)
    assert all("loads" not in s and "safety" not in s and "goal" not in s for s in sample)
    assert "loads" not in run(bare, [step(2)])[-1]
    trace = run(model, actions)
    assert len(trace) == len(sample) == 161
    for ix, limit in enumerate(model["load_limits"]):
        name, window = limit["link"], limit["window"]
        values = [f32(s["touch"][name]["force"]) for s in sample]
        assert values[0] == 0 and all(9.79 < f < 9.83 for f in values[1:33])
        assert not any(values[33:])
        peak, at, violation = 0, -1, -1
        for t, s in enumerate(trace):
            # Recompute from a fresh slice, with a fixed denominator even
            # at startup. KX uses a rolling buffer and an f64 accumulator.
            mean = f32(sum(values[max(0, t-window+1):t+1]) / window)
            if mean > peak:
                peak, at = mean, t
            if violation < 0 and mean > limit["max_mean"]:
                violation = t
            stats = s["loads"][ix]
            assert s["tick"] == t and all(stats[k] == v for k, v in limit.items())
            assert f32(stats["mean"]) == mean and f32(stats["peak_mean"]) == peak, (t, stats, mean)
            assert (stats["peak_at"], stats["violation_at"]) == (at, violation)
        assert mean == 0 and violation == (14, 19)[ix]
    for t, state in enumerate(trace):
        assert state["safety"] == dict(pair=None, violation_at=14 if t >= 14 else -1)
        assert state["goal"]["held"] == (t if t < 14 else 0)
        assert state["goal"]["success"] == (t >= 2)
    chunks = [13, 1, 5, 13, 1, 127]
    split = run(model, list(map(step, chunks)))
    assert split == [trace[sum(chunks[:i])] for i in range(len(split))]
    assert run(model, [step(160)]) == [trace[0], trace[-1]]
    # Reset while both windows still contain data and both limits have tripped.
    assert run(model, [step(24), dict(op="reset"), *actions]) == trace[:1] + [trace[24]] + trace
    print("ok loads 160 physical samples, rolling windows, zero padding, reset, split and hidden audit")


def acceptance():
    model = fixture()
    # The pose qualifies throughout. After overload, historical success
    # survives but the held test must fail even before the upward impulse.
    final = run(model, [step(30)], "--require-success")[-1]
    assert run(model, [step(30)], "--require-held", code=3)[-1] == final
    assert final["goal"]["completed_at"] == 2 and final["goal"]["held"] == 0
    gate = dict(model["goal"], id="wait", hold=14)
    blocked = dict(model, checkpoints=[gate])
    end = run(blocked, [step(30)], "--require-success", code=3)[-1]
    assert not end["passed"] and end["checkpoints"][0]["held"] == 0
    allowed = dict(blocked, load_limits=[dict(link="cube", window=16, max_mean=10)])
    end = run(allowed, [step(30)], "--require-held")[-1]
    assert end["passed"] == 1 and end["checkpoints"][0]["completed_at"] == 14
    # For a simultaneous pose overlap at tick 0 and subsequent overload,
    # preserve the first violation and still audit subsequent loads.
    pairs = dict(model, avoid_pairs=[["floor", "cube"]])
    end = run(pairs, [step(30)], "--require-held", code=3)[-1]
    assert end["safety"] == dict(violation_at=0, pair=["floor", "cube"])
    assert end["loads"] == final["loads"]
    print("ok loads historical success, final hold, checkpoint boundary and pair precedence")


def threshold_and_planner():
    model = fixture()
    limit = dict(link="cube", window=1, max_mean=1_000_000)
    actions = [step(30, push=1)]
    template = path.with_name("template.jsonl")
    template.write_bytes(lines(actions))
    high = run(dict(model, load_limits=[limit]), actions)[-1]["loads"][0]
    assert 10.79 < high["peak_mean"] < 10.83
    for cut, code in [(high["peak_mean"], 0), (high["peak_mean"] - .0001, 3), (0, 3)]:
        checked = dict(model, load_limits=[dict(limit, max_mean=cut)])
        s = run(checked, actions, "--require-held", code=code)[-1]
        report, = run(checked, [], "--template", template, "--budget", "1", mode="plan", code=code)
        assert report["verified"] and report["success"] == (code == 0)
        assert report["loads"] == s["loads"] and report["safety"] == s["safety"]
        assert report["best"]["held"] == s["goal"]["held"]
        assert (s["safety"]["violation_at"] >= 0) == (code != 0)
        if cut == 0:
            assert s["safety"]["violation_at"] == 1
    print("ok loads strict peak boundary, zero ceiling, planner and direct replay agree")


def invalid():
    model = fixture()
    entry = model["load_limits"][0]
    bad = [None, {}, [], [None], [{}], [entry, entry], [entry]*17,
           [dict(entry, extra=0)], [dict(entry, link="missing")]]
    for name, values in [("window", [0, -1, 121, True, 1.5, "1"]),
                         ("max_mean", [-1, 1000001, False, "2", None])]:
        bad += [[dict(entry, **{name: value})] for value in values]
    for spec in bad:
        row, = run(dict(model, load_limits=spec), [], code=2)
        assert row["error"] == "bad_load_limits", (spec, row)
    for sensors in [["cube"], ["floor"]]:
        row, = run(dict(model, tactile=sensors), [], code=2)
        assert row["error"] == "bad_load_limits"
    print("ok loads invalid model fields, missing sensors, duplicate links and numeric bounds")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "fixture.json"
        reference()
        acceptance()
        threshold_and_planner()
        invalid()
