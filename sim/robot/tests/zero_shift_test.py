"""A slipped servo reference must be indistinguishable from the equivalent physical command."""

from copy import deepcopy
from pathlib import Path
import tempfile

from delay_test import KX, execute, rows, fixture, step, save, run, RESET


def trajectory(root):
    changed = fixture()
    x, h = changed["drives"][:2]
    x.update(delay_ticks=3, zero_shift=dict(tick=4, offset=0.375))
    h.update(zero_shift=dict(tick=7, offset=-0.25))
    subject = save(root / "shift.json", changed)
    control = save(root / "command.json", fixture())
    schedule = {
        0: dict(x=0.25, hinge=0.5),
        2: dict(x=0.875),
        5: dict(hinge=-0.875),
        13: dict(x=-0.125, hinge=0.125),
    }
    held = dict(x=0, hinge=0)
    queue = [0] * 3
    motion, reference = [], []
    for tick in range(48):
        update = schedule.get(tick, {})
        held.update(update)
        queue.append(held["x"])
        x = min(1.0, queue.pop(0) + (0.375 if tick >= 4 else 0))
        h = max(-1.0, held["hinge"] - (0.25 if tick >= 7 else 0))
        motion.append(step(set=update))
        reference.append(step(set=dict(x=x, hinge=h)))
    expected = rows(run(control, reference))
    frames = rows(run(subject, motion + [RESET] + motion))
    assert frames[:49] == frames[49:]
    limited = rows(run(subject, motion, "--sensors-only"))
    for t, (f, c, s) in enumerate(zip(frames, expected, limited)):
        assert f["bodies"] == c["bodies"]
        for k, offset in (
            ("x", 0.375 if t > 4 else 0),
            ("hinge", -0.25 if t > 7 else 0),
        ):
            d = f["drives"][k]
            assert d["applied_target"] == c["drives"][k]["target"]
            assert d["zero_offset"] == offset
            assert s["drives"][k]["target"] == d["target"]
            assert (
                not {"zero_offset", "applied_target", "delay_ticks"}
                & s["drives"][k].keys()
            )
    grouped = [step(b - a, set=schedule[a]) for a, b in zip(schedule, [2, 5, 13, 48])]
    assert rows(run(subject, grouped)) == [frames[t] for t in (0, 2, 5, 13, 48)]
    print(
        "ok 48 shift ticks, mechanical limits, delayed targets, motion equivalence, grouping and reset"
    )


def reject(root):
    scene = fixture()
    for i, value in enumerate(
        [
            None,
            1,
            {},
            dict(offset=0.5),
            dict(tick=2),
            dict(tick=-1, offset=0.25),
            dict(tick=0.5, offset=0.25),
            dict(tick=True, offset=0.25),
            dict(tick=1, offset=0),
            dict(tick=1, offset=-2.1),
            dict(tick=1000000001, offset=0.25),
            dict(tick=2, offset=False),
            dict(tick=0, offset=1, unknown=True),
        ]
    ):
        bad = deepcopy(scene)
        bad["drives"][0].update(zero_shift=value)
        execute(KX, "robot", "describe", save(root / "bad.json", bad), code=2)
    for j in (0, 2, 3, 4):
        bad = deepcopy(scene)
        bad["drives"][j].update(zero_shift=dict(tick=0, offset=0.25))
        if j == 0:
            bad["drives"][j].update(passive=True, effort=0)
        execute(KX, "robot", "describe", save(root / "bad.json", bad), code=2)
    for low, high, offset, code in [
        (-0.35, 0.45, 0.8, 0),
        (-0.35, 0.45, -0.8, 0),
        (-0.1, 0.2, 0.300000001, 2),
        (-0.1, 0.2, -0.300000001, 2),
    ]:
        model = fixture()
        model["drives"][0].update(
            low=low, high=high, zero_shift=dict(tick=2, offset=offset)
        )
        execute(KX, "robot", "describe", save(root / "bound.json", model), code=code)
    scene["drives"][0].update(zero_shift=dict(tick=0, offset=-0.25))
    f = rows(run(save(root / "zero.json", scene), [step()]))
    assert (
        f[0]["drives"]["x"]["zero_offset"] == 0
        and f[1]["drives"]["x"]["applied_target"] == -0.25
    )
    print(
        "ok tick-zero onset and 17 malformed or incompatible shift declarations rejected"
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as d:
        trajectory(Path(d))
        reject(Path(d))
