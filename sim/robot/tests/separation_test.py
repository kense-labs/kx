"""Contact regressions for separated child hulls and the 0.1 mm tolerance."""

import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile


KX = Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve()
PAIR = ["blue", "violet"]


def run(model, bodies, steps, *, event=False):
    scene = dict(
        version=1,
        name="separation",
        gravity=0,
        bodies=bodies,
        avoid_pairs=[PAIR],
        touch_pairs=[PAIR],
        tactile=PAIR,
    )
    if event:
        scene["impulses"] = [
            dict(after_contact=PAIR, delay=3, link="blue", impulse=[0, 0.01, 0])
        ]
    model.write_text(json.dumps(scene))
    tape = [dict(op="step", ticks=n) if n else dict(op="reset") for n in steps]
    raw = subprocess.check_output(
        [KX, "robot", "run", model],
        input=b"".join(json.dumps(c).encode() + b"\n" for c in tape),
        timeout=15,
    )
    observations = [json.loads(row) for row in raw.splitlines()]
    assert len(observations) == len(tape) + 1 and all(s["ok"] for s in observations)
    return observations


def compound(model):
    # Two rim segments from a real moving-puck replay. A third box expands
    # the parent's AABB across the second body but sits a metre above it.
    half = [0.024, 0.07, 0.034]
    a = dict(
        id="blue",
        pos=[-0.30139282, 0.32593632, -0.060827106],
        quat=[-9.367142e-05, -0.0050072856, -9.208389e-05, 0.9999875],
        dynamic=True,
        shapes=[
            dict(pos=[0.1091192, 0, -0.063], quat=[0, 0.2588190451, 0, 0.9659258263], half=half),
            dict(pos=[-0.3, 1, 0.4], half=[0.02] * 3),
        ],
    )
    b = dict(
        id="violet",
        pos=[-0.53667885, 0.32594258, 0.26794297],
        quat=[-4.5802448e-05, 4.855123e-09, 3.3845433e-06, 1],
        dynamic=True,
        shapes=[dict(pos=[-0.063, 0, -0.1091192], quat=[0, 0.8660254038, 0, 0.5], half=half)],
    )
    for bodies in ([a, b], [b, a]):
        initial, one, end, reset, replay = run(model, bodies, [1, 9, 0, 10], event=True)
        assert initial == reset and end == replay
        for row in (initial, one, end):
            assert row["safety"] == dict(violation_at=-1, pair=None)
            assert row["touch_pairs"][0]["first_at"] == -1
            assert row["contact_impulses"] == [dict(index=0, triggered_at=-1, applied_at=-1)]
            for name in PAIR:
                assert not row["bodies"][name]["contacts"]
                assert not row["touch"][name]["contact"]
    print("ok separated compound boxes, both orders, no phantom event, reset and split steps")


def boundaries(model):
    # Parallel diagonal bars have overlapping world AABBs on both sides
    # of the tolerance. Include a rounded proxy with a local offset, too.
    q = [0, math.sin(math.pi / 8), 0, math.cos(math.pi / 8)]
    for rounded in (False, True):
        for gap in (0, 0.00008, 0.00013, 0.022):
            delta = (0.06 + gap) / math.sqrt(2)
            bar = dict(id="blue", pos=[0, 0, 0], half=[0.03, 0.04, 0.22], quat=q, dynamic=True)
            other = dict(bar, id="violet", pos=[delta, 0, -delta])
            if rounded:
                other = dict(
                    id="violet",
                    pos=[delta, 0.2, -delta],
                    dynamic=True,
                    shapes=[dict(radius=0.03, pos=[0, -0.2, 0])],
                )
            initial, step = run(model, [bar, other], [1])
            expected = gap < 0.0001
            assert initial["safety"]["violation_at"] == (0 if expected else -1)
            assert step["touch_pairs"][0]["ticks"] == int(expected)
            for name, partner in (PAIR, PAIR[::-1]):
                assert step["bodies"][name]["contacts"] == ([partner] if expected else [])
                assert step["touch"][name]["contact"] == expected
    print("ok diagonal bars and offset sphere, 0 and 80 um count, 130 um and 22 mm do not")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "model.json"
        compound(path)
        boundaries(path)
