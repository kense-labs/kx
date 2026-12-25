"""Test exact CLI budget boundaries and patches at image edges."""

from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples"))
import depth_control as depth
import depth_evidence as evidence


def refuse(call, command):
    try:
        call(command)
    except ValueError as exc:
        assert str(exc) == "depth_budget"
    else:
        raise AssertionError("Over-budget command reached the adapter")


def budget(path):
    counts = []
    call = depth.bounded(counts.append, path)
    limit = 32000 * (8 if path else 1)
    for _ in range(limit // 1000):
        call(dict(op="step", ticks=1000))
    refuse(call, dict(op="step", ticks=1))
    count = 1100 * (8 if path else 1)
    for _ in range(count - len(counts)):
        call(dict(op="scan"))
    refuse(call, dict(op="scan"))
    assert len(counts) == count and sum(item.get("ticks", 0) for item in counts) == limit


def shapes():
    def image(*blocks):
        frame = {}
        for i, sites in enumerate(blocks):
            d = [None] * (128 * 96)
            for j in sites:
                d[j] = 1.2
            frame["v" + str(i)] = dict(distances=d)
        return frame

    base = image([], [], [])
    for expected, target in [
        (True, image([0, 1, 128, 129], [], [])),
        (True, image([0, 1, 128], [], [12287, 12286])),
        (False, image([0, 1, 128], [0], [])),
        (False, image([127, 128, 255, 256], [], [])),
    ]:
        assert evidence.conflicts(base, target) == expected
        assert evidence.conflicts(target, base) == expected
    full = image([0, 1, 128, 129], [], [])
    # A missing live hit can be dropout. A clean audit checks both directions.
    assert not evidence.conflicts(full, base, live=True)
    assert evidence.conflicts(base, full, live=True)
    assert not evidence.conflicts(image([0, 1, 128, 129], [], []), image([1, 2, 129, 130], [], []))


if __name__ == "__main__":
    for path in (False, True):
        budget(path)
    shapes()
    print("ok single/path budget boundaries and local depth patch support")
