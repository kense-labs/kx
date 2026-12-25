"""Exhaust short physical contact histories against an interval-based reference."""
import argparse
from collections import Counter
from itertools import groupby, product
import json
import math
from pathlib import Path
import re
import subprocess
import tempfile


STAGES = ("first", "second", "third")
ALL = frozenset(STAGES)
RESET = b'{"op":"reset"}\n'


def fixture(rules, initial=False):
    """One independently driven 1 kg sphere per guarded pair, over a common floor."""
    bodies = [dict(id="floor", pos=[0, 0, 0], half=[1, .1, 1]),
              dict(id="base", pos=[0, 2, 0], half=[.1]*3)]
    drives, guards, tracked = [], [], []
    # Changing the priority of avoid_pairs must not reorder bodies or sensors.
    for name in sorted(rules):
        pos = [-.3 if name == "a" else .3, .2 if initial else .202, 0]
        bodies.append(dict(id=name, pos=pos, radius=.1, density=750/math.pi, dynamic=True))
        drives.append(dict(id=name, type="slide", a="base", b=name, axis=[0, 1, 0],
                           anchor=pos, low=-.1, high=.1, rate=1, effort=1000))
        tracked.append([name, "floor"])
    for name, (allowed, limit) in rules.items():
        pair = ["floor", name]
        guard = {"pair": pair, "except": sorted(allowed)} if allowed else pair
        if limit is not None:
            guard["max_touches"] = limit
        guards.append(guard)
    # All stages are always in range. Only a safety violation can halt progress.
    goal = dict(link="a", point=[-.3, .2, 0], radius=.01, max_speed=.5, hold=1)
    return dict(version=1, name="pairs", gravity=0, bodies=bodies, drives=drives, goal=goal,
                checkpoints=[dict(goal, id=stage, hold=2) for stage in STAGES],
                avoid_pairs=guards, touch_pairs=tracked)


def controls(history):
    # At 120 Hz the unsaturated slide travels 1/10 of its target error per tick.
    previous = dict.fromkeys(history, 0)
    for tick in range(len(history["a"])):
        targets = {}
        for name, bits in history.items():
            now = int(bits[tick])
            targets[name] = -.002 * (previous[name] + 10*(now-previous[name]))
            previous[name] = now
        yield targets


def step(targets, ticks=1):
    return json.dumps(dict(op="step", ticks=ticks, set=targets), separators=(",", ":")).encode()+b"\n"


def intervals(bits):
    """Closed 1-based intervals, obtained from the whole trace, not a rolling counter."""
    return [(m.start()+1, m.end()) for m in re.finditer("1+", bits)]


def violation(history, rules):
    # Until the first violation, each checkpoint occupies exactly two ticks.
    # A completed checkpoint still owns its last tick. No exception after tick 6.
    candidates = []
    for name, (allowed, limit) in rules.items():
        bits = history[name]
        windows = {t for i, stage in enumerate(STAGES) if stage in allowed for t in (2*i+1, 2*i+2)}
        forbidden = {t for t, bit in enumerate(bits, 1) if bit == "1"} - windows
        runs = intervals(bits)
        if limit is not None and len(runs) > limit:
            over = runs[limit][0]
            if not forbidden or over < min(forbidden):
                candidates.append((over, name, "over_limit"))
                continue
        if forbidden:
            candidates.append((min(forbidden), name, "outside_window"))
    if not candidates:
        return None, None, "safe", False
    # Equal times are resolved in avoid_pairs declaration order.
    first = min(candidates, key=lambda row: row[0])
    return (*first, sum(row[0] == first[0] for row in candidates) > 1)


def check(raw, history, tick, first, culprit):
    row = json.loads(raw)
    failed = first is not None and first <= tick
    expected = dict(violation_at=first if failed else -1, pair=["floor", culprit] if failed else None)
    if not row.get("ok") or row["hz"] != 120 or row["tick"] != tick or row["safety"] != expected:
        raise AssertionError(f"expected safety {expected}, got {row}")
    stats = []
    for name, trace in history.items():
        bits = trace[:tick]
        body = row["bodies"][name]
        hit = bits.endswith("1")
        center = [-.3 if name == "a" else .3, .2 if hit else .202, 0]
        if (not math.dist(body["p"], center) < 1e-6 or not math.hypot(*body["v"]) < .5
                or body["contacts"] != (["floor"] if hit else [])):
            raise AssertionError(f"wrong physical stimulus for {name} {body}")
        runs = intervals(bits)
        stats.append(dict(pair=[name, "floor"], first_at=runs[0][0] if runs else -1,
                          last_at=runs[-1][1] if runs else -1, ticks=bits.count("1"),
                          longest=max((end-start+1 for start, end in runs), default=0)))
    if row["touch_pairs"] != stats:
        raise AssertionError(f"expected {stats}, got {row['touch_pairs']}")

    safe_ticks = first-1 if failed else tick
    passed = min(3, safe_ticks//2)
    stages = [(2, end) if safe_ticks >= end else
              (int(not failed and tick == end-1), -1) for end in (2, 4, 6)]
    actual = [(c["held"], c["completed_at"]) for c in row["checkpoints"]]
    if row["passed"] != passed or actual != stages:
        raise AssertionError(f"expected stages {passed, stages}, got {row['passed'], actual}")
    goal = row["goal"]
    completed = safe_ticks >= 7
    result = (0 if failed else max(0, tick-6), 7 if completed else -1, completed)
    if (goal["held"], goal["completed_at"], goal["success"]) != result:
        raise AssertionError(f"expected goal {result}, got {goal}")


def invoke(cli, tape=b"", code=0):
    p = subprocess.run(cli, input=tape, capture_output=True, timeout=15)
    if p.returncode != code:
        raise AssertionError(f"{cli} expected exit {code}, got {p.returncode} {p.stderr[-500:]} {p.stdout[-500:]}")
    return p.stdout.splitlines(keepends=True)


def verify(cli, model, rules, ticks, counts):
    model.write_text(json.dumps(fixture(rules)))
    words = [format(i, f"0{ticks}b") for i in range(2**ticks)]
    histories = [dict(zip(sorted(rules), traces)) for traces in product(words, repeat=len(rules))]
    single, grouped = bytearray(), bytearray()
    ends = []
    for history in histories:
        stops = set()
        tick = 0
        for targets, group in groupby(controls(history)):
            n = len(list(group))
            single.extend(step(targets)*n)
            grouped.extend(step(targets, n))
            tick += n
            stops.add(tick)
            counts["merged_commands"] += int(n > 1)
        ends.append(stops)
        single.extend(RESET)
        grouped.extend(RESET)

    tape = model.with_suffix(".jsonl")
    tape.write_bytes(grouped)
    dense = iter(invoke(cli, single))
    compact = iter(invoke([*cli, "--script", tape]))
    initial = next(dense)
    check(initial, histories[0], 0, None, None)
    if next(compact) != initial:
        raise AssertionError("Initial observations diverged")
    for history, stops in zip(histories, ends):
        first, culprit, outcome, tie = violation(history, rules)
        try:
            for t in range(1, ticks+1):
                raw = next(dense)
                check(raw, history, t, first, culprit)
                if t in stops and next(compact) != raw:
                    raise AssertionError("Grouped replay diverged")
            if next(dense) != initial or next(compact) != initial:
                raise AssertionError("Reset did not restore initial state")
        except (AssertionError, StopIteration) as exc:
            raise AssertionError(f"rules={rules}, traces={history}, tick={t}: {exc}") from exc
        counts["cases"] += 1
        counts["steps"] += ticks
        counts[outcome] += 1
        counts["simultaneous"] += int(tie)
        counts["after_success"] += int(first == 8)
    if next(dense, None) is not None or next(compact, None) is not None:
        raise AssertionError("Unexpected extra observations")


def boundaries(cli, model):
    rules = {"a": (ALL, 1)}
    model.write_text(json.dumps(fixture(rules, initial=True)))
    start, end, reset = map(json.loads, invoke([*cli, "--require-success"], step({}, 8)+RESET, code=3))
    for row in (start, end, reset):
        n = row["tick"]
        if (row["safety"] != dict(violation_at=0, pair=["floor", "a"]) or row["passed"] != 0
                or row["touch_pairs"] != [dict(pair=["a", "floor"], first_at=0, last_at=n, ticks=n, longest=n)]):
            raise AssertionError(f"Unexpected initial contact accounting {row}")
    if end["tick"] != 8 or start != reset:
        raise AssertionError("Initial contact did not survive reset")
    model.write_text(json.dumps(fixture(rules)))
    for bits, success, held in [("11111100", 0, 0), ("10100000", 3, 3), ("00000001", 0, 3)]:
        tape = b"".join(step(targets) for targets in controls({"a": bits}))
        before = invoke([*cli, "--require-success"], tape, success)
        after = invoke([*cli, "--require-held"], tape, held)
        if before != after:
            raise AssertionError(f"Terminal checks changed the trajectory for {bits}")


def handoff(cli, model):
    # First waits indefinitely for two consecutive hits. It completes on the
    # fourth tick, so contact in the fifth tick is already outside its waiver.
    scene = fixture({"a": ({"first"}, 1)})
    scene["checkpoints"][0]["contact"] = "floor"
    model.write_text(json.dumps(scene))
    tape = b"".join(step(targets) for targets in controls({"a": "00111000"}))
    end = json.loads(invoke([*cli, "--require-held"], tape, code=3)[-1])
    if (end["safety"] != dict(violation_at=5, pair=["floor", "a"]) or end["passed"] != 1
            or end["checkpoints"][0]["completed_at"] != 4):
        raise AssertionError(f"Wrong delayed handoff {end}")

    # A full-length command with no separation must not use another touch.
    scene["checkpoints"][0]["hold"] = 2401
    model.write_text(json.dumps(scene))
    down, hold = controls({"a": "11"})
    dense = invoke(cli, step(down)+step(hold)*2401)
    compact = invoke(cli, step(down)+step(hold, 2400)+step(hold))
    if len(dense) != 2403 or compact != dense[:2]+dense[-2:]:
        raise AssertionError("Maximum-length command changed the contact history")
    last, after = map(json.loads, compact[-2:])
    if (last["passed"] != 1 or last["checkpoints"][0]["completed_at"] != 2401
            or last["safety"]["violation_at"] != -1 or after["safety"]["violation_at"] != 2402
            or after["touch_pairs"][0]["longest"] != 2402):
        raise AssertionError(f"Wrong long handoff {after}")


def main(kx, directory):
    model = directory / "pairs.json"
    cli = [kx, "robot", "run", model]
    single, dual = Counter(), Counter()
    for mask in range(8):
        allowed = frozenset(name for i, name in enumerate(STAGES) if mask & (1 << i))
        for limit in ((None, 1, 2, 3) if allowed else (None,)):
            verify(cli, model, {"a": (allowed, limit)}, 8, single)
    for order in ("ab", "ba"):
        verify(cli, model, {key: (ALL, 1) for key in order}, 5, dual)
    if (single["cases"] != 29*2**8 or dual["cases"] != 2*4**5
            or not min(single["over_limit"], single["after_success"], dual["simultaneous"])):
        raise AssertionError(f"Incomplete coverage {single}, {dual}")
    boundaries(cli, model)
    handoff(cli, model)
    print(json.dumps(dict(single=single, dual=dual, cases=single["cases"]+dual["cases"],
                          steps=single["steps"]+dual["steps"]), sort_keys=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        main(args.kx.resolve(), Path(folder))
