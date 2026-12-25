"""Bounded physical verification of KX switches and per-key timed acceptance."""
from collections import Counter
from itertools import groupby, product
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

# Each row specifies debounce lengths, number of physical samples, expected
# intervals per channel, deadline and tolerance. The first row tests repeats.
CASES = [
    ((1,), 8, ((1, 2), (3, 4)), 5, 1),
    ((2,), 8, ((2, 4),), 5, 1),
    ((3,), 8, ((3, 6),), 6, 0),
    ((1, 1), 5, ((1, 2),), 3, 1),
    ((1, 2), 5, ((2, 4),), 4, 1),
]
TAIL = 24
RESET = b'{"op":"reset"}\n'
LIMITED = {"v", "ok", "scene", "hz", "tick", "drives", "rays", "switches"}


def machine(debounce, events, deadline, tolerance):
    # Two independent 1 kg spheres, initially 2 mm above the support.
    scene = dict(version=1, name="switches", gravity=0, bodies=[
        dict(id="support", pos=[0, 0, 0], half=[1, .1, 1]),
        dict(id="rail", pos=[0, 2, 0], half=[.1]*3)],
        drives=[], switches=[], goal=dict(link="s0", point=[-.3, .2, 0],
                                         radius=.01, max_speed=.5, hold=2))
    for i, n in enumerate(debounce):
        p = [-.3 if i == 0 else .3, .202, 0]
        scene["bodies"].append(dict(id=f"s{i}", pos=p, radius=.1,
                                    density=750/math.pi, dynamic=True))
        scene["drives"].append(dict(id=f"m{i}", type="slide", a="rail", b=f"s{i}",
                                    anchor=p, axis=[0, 1, 0], low=-.1, high=.1, rate=1, effort=1000))
        scene["switches"].append(dict(id=f"k{i}", pair=[f"s{i}", "support"], debounce=n))
    # Reverse channel order within a chord to catch a global event cursor.
    notes = [dict(key=f"k{i}", start=start, stop=stop)
             for start, stop in events for i in reversed(range(len(debounce)))]
    scene["score"] = dict(end=deadline, tolerance=tolerance, events=notes)
    return scene


def moves(bits):
    previous = [0]*len(bits)
    for sample in zip(*bits):
        current = list(map(int, sample))
        # The slide travels 12/120 of its target error per tick. These
        # commands generate the desired forces, without writing body poses.
        yield tuple(round(-.002*(a+10*(b-a)), 6) for a, b in zip(previous, current))
        previous = current


def step(values, n):
    targets = {f"m{i}": v for i, v in enumerate(values)}
    return json.dumps(dict(op="step", ticks=n, set=targets), separators=(",", ":")).encode()+b"\n"


def reference(model, bits, tick):
    """Derive edges from maximal constant intervals, independently of KX."""
    program = model["score"]
    total = len(program["events"])
    matched = wrong = down = extra = 0
    sensors = {}
    for sensor, stream in zip(model["switches"], bits):
        key, n = sensor["id"], sensor["debounce"]
        presses, releases = [], []
        for run in re.finditer("1+|0+", stream[:tick]):
            if run.end()-run.start() < n:
                continue
            if run[0][0] == "1" and len(presses) == len(releases):
                presses.append(run.start()+n)
            elif run[0][0] == "0" and len(presses) > len(releases):
                releases.append(run.start()+n)
        active = len(presses) > len(releases)
        down += active
        sensors[key] = dict(down=active, count=len(presses),
                            pressed_at=presses[-1] if presses else -1,
                            released_at=releases[-1] if releases else -1)
        notes = [v for v in program["events"] if v["key"] == key]
        extra += max(0, len(presses)-len(notes))
        for press, release, note in zip(presses, releases, notes):
            error = max(abs(press-note["start"]), abs(release-note["stop"]))
            if error <= program["tolerance"] and release <= program["end"]:
                matched += 1
            else:
                wrong += 1
    success = tick >= program["end"] and matched == total and not (extra or down)
    return sensors, dict(success=success, matched=matched, total=total, down=down, wrong=wrong,
                         extra=extra, end=program["end"], tolerance=program["tolerance"])


def verify(model, stream, tick, full, limited):
    row, hidden = json.loads(full), json.loads(limited)
    # Establish actual motion and support contacts separately from the
    # switch channels. All generated trajectories stay inside the pose goal.
    for i, bits in enumerate(stream):
        hit = tick > 0 and bits[tick-1] == "1"
        body = row["bodies"][f"s{i}"]
        if (abs(body["p"][1]-(.2 if hit else .202)) > .00002
                or body["contacts"] != (["support"] if hit else [])
                or math.hypot(*body["v"]) > .5):
            raise AssertionError((stream, tick, body))
    switches, score = reference(model, stream, tick)
    goal = row["goal"]
    expected_goal = (True, tick, score["end"]) if score["success"] else (False, 0, -1)
    if (row["tick"] != tick or row["hz"] != 120 or not row["ok"]
            or row["switches"] != switches or row["score"] != score
            or (goal["success"], goal["held"], goal["completed_at"]) != expected_goal
            or hidden.keys() != LIMITED or any(hidden[k] != row[k] for k in LIMITED)):
        raise AssertionError((stream, tick, switches, score, row, hidden))
    return score


def invoke(cli, data, code=0):
    p = subprocess.run(cli, input=data, capture_output=True, timeout=30)
    if p.returncode != code:
        raise AssertionError((cli, p.returncode, code, p.stdout[-500:], p.stderr[-500:]))
    return p.stdout.splitlines()


def batch(cli, folder, model, histories, counts, examples):
    single, grouped = bytearray(), bytearray()
    boundaries = []
    for i, bits in enumerate(histories):
        if i:
            single.extend(RESET)
            grouped.extend(RESET)
        tick = 0
        ends = {0}
        for target, group in groupby(moves(bits)):
            n = len(list(group))
            single.extend(step(target, 1)*n)
            grouped.extend(step(target, n))
            tick += n
            ends.add(tick)
        # Hold the final input level. A partly debounced press can still
        # produce a late extra edge inside this one long command.
        tail = step([-.002*int(line[-1]) for line in bits], TAIL)
        single.extend(tail)
        grouped.extend(tail)
        ends.add(tick+TAIL)
        boundaries.append(ends)
    full = iter(invoke(cli, single))
    hidden = iter(invoke([*cli, "--sensors-only"], single))
    tape = folder / "grouped.jsonl"
    tape.write_bytes(grouped)
    replay = iter(invoke([*cli, "--script", tape], b""))
    for bits, ends in zip(histories, boundaries):
        n = len(bits[0])
        stream = tuple(v + v[-1]*TAIL for v in bits)
        succeeded = False
        for tick in [*range(n+1), n+TAIL]:
            actual = next(full)
            score = verify(model, stream, tick, actual, next(hidden))
            if tick in ends:
                assert next(replay) == actual
                counts["boundaries"] += 1
            counts["observations"] += 1
            if 0 < tick <= n:
                counts["prefixes"] += 1
            if score["success"]:
                succeeded = True
        counts["histories"] += 1
        counts["passes"] += score["success"]
        if succeeded and not score["success"]:
            counts["revoked"] += 1
            examples.setdefault("revoked", stream)
        if score["success"]:
            examples.setdefault("valid", stream)
    assert next(full, None) is next(hidden, None) is next(replay, None) is None


def main(exe, folder):
    path = folder / "model.json"
    cli = [exe, "robot", "run", path]
    counts = Counter()
    for debounce, n, events, end, tolerance in CASES:
        scene = machine(debounce, events, end, tolerance)
        path.write_text(json.dumps(scene))
        histories = list(product((format(i, f"0{n}b") for i in range(2**n)), repeat=len(debounce)))
        examples = {}
        for first in range(0, len(histories), 64):
            batch(cli, folder, scene, histories[first:first+64], counts, examples)
        assert "valid" in examples
        for label, bits in examples.items():
            data = b"".join(step(v, 1) for v in moves(bits))
            for option in ("--require-success", "--require-held"):
                invoke([*cli, option], data, 0 if label == "valid" else 3)
    assert counts["histories"] == 2816 and counts["prefixes"] == 16384
    assert counts["passes"] > 0 and counts["revoked"] > 0
    print("ok bounded switches", json.dumps(counts, sort_keys=True))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        main(Path(sys.argv[1] if len(sys.argv) > 1 else "./build/kx").resolve(), Path(tmp))
