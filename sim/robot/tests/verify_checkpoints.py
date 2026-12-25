"""Exhaust six ticks of two independent speed gates through the real KX CLI."""
import argparse
from collections import Counter
from itertools import groupby, islice, product
import json
import math
from pathlib import Path
import subprocess
import tempfile


TICKS = 6
MAX_STEP = 2400
POINTS = {"a": [0, 0, 0], "b": [0, 2, 0]}
RESET = b'{"op":"reset"}\n'


def fixture(maintain):
    # One tick of 120 N at the COM of a 1 kg cube changes speed by 1 m/s.
    def gate(link, hold, **extra):
        return dict(link=link, point=POINTS[link], radius=.1, max_speed=.5, hold=hold, **extra)

    return dict(
        version=1, name="bounded", gravity=0,
        bodies=[dict(id=i, pos=p, half=[.5]*3, dynamic=True, density=1) for i, p in POINTS.items()],
        drives=[dict(id=i+suffix, type="thrust", a=i, anchor=[0]*3, axis=[sign, 0, 0], high=120)
                for i in POINTS for suffix, sign in (("go", 1), ("brake", -1))],
        checkpoints=[gate("a", 2, id="first", maintain=maintain), gate("b", 1, id="second")],
        goal=gate("b", 2))


def controls(history):
    previous = (True, True)
    for current in history:
        targets = {}
        for link, before, now in zip(POINTS, previous, current):
            targets[link+"go"] = 120 if before and not now else 0
            targets[link+"brake"] = 120 if not before and now else 0
        yield targets
        previous = current


def step(ticks, targets):
    return json.dumps(dict(op="step", ticks=ticks, set=targets), separators=(",", ":")).encode() + b"\n"


def window(flags, after, required):
    """First complete window and uninterrupted suffix after the previous stage."""
    if after < 0:
        return -1, 0
    eligible = flags[after:]
    first = next((after+i+required for i in range(len(eligible)-required+1)
                  if all(eligible[i:i+required])), -1)
    trailing = next((i for i, hit in enumerate(reversed(eligible)) if not hit), len(eligible))
    return first, trailing


def reference(history, maintain):
    # Recompute from the entire prefix independently of KX's mutable counters.
    a = [left for left, right in history]
    b = [right for left, right in history]
    first, held_a = window(a, 0, 2)
    second, held_b = window(b, first, 1)
    final = [left and right for left, right in history] if maintain else b
    completed, held = window(final, second, 2)
    return dict(passed=int(first >= 0) + int(second >= 0),
                first=(2 if first >= 0 else held_a, first),
                second=(1 if second >= 0 else held_b, second),
                goal=(held, completed, completed >= 0))


def check_state(raw, history, maintain):
    state = json.loads(raw)
    hits = history[-1] if history else (True, True)
    expected = reference(history, maintain)
    context = f"maintain={maintain} history={history}"
    if state.get("ok") is not True or state["tick"] != len(history) or state["hz"] != 120:
        raise AssertionError(f"{context} invalid observation {raw}")
    # Confirm the desired stimulus from physical state without relying on the
    # checkpoint's own satisfied flag or on the engine's progress report.
    for (link, origin), hit in zip(POINTS.items(), hits):
        body = state["bodies"][link]
        if (body["contacts"] or not abs(body["mass"]-1) <= 1e-6
                or not math.dist(body["v"], [0 if hit else 1, 0, 0]) <= 1e-5
                or not math.dist(body["p"], origin) < .1):
            raise AssertionError(f"{context} invalid physical stimulus on {link} {body}")
    left, right = state["checkpoints"]
    if (left["satisfied"], right["satisfied"]) != hits:
        raise AssertionError(f"{context} wrong instantaneous gates {state['checkpoints']}")
    goal = state["goal"]
    actual = dict(passed=state["passed"], first=(left["held"], left["completed_at"]),
                  second=(right["held"], right["completed_at"]),
                  goal=(goal["held"], goal["completed_at"], goal["success"]))
    if actual != expected:
        raise AssertionError(f"{context} expected {expected}, got {actual}")
    return expected


def invoke(cli, data=b"", code=0):
    proc = subprocess.run(cli, input=data, capture_output=True, timeout=30)
    if proc.returncode != code:
        raise AssertionError(f"{cli} exited {proc.returncode}, expected {code}\n"
                             f"{proc.stdout[-1000:]}\n{proc.stderr[-500:]}")
    return proc.stdout.splitlines(keepends=True)


def batch(cli, tape, histories, maintain, counts):
    # Separate stdin and script readers. Keep only one batch in memory.
    single = bytearray()
    grouped = bytearray()
    boundaries = []
    for history in histories:
        inputs = list(controls(history))
        for targets in inputs:
            single.extend(step(1, targets))
        ends = []
        tick = 0
        for targets, group in groupby(inputs):
            n = len(list(group))
            grouped.extend(step(n, targets))
            tick += n
            ends.append(tick)
            counts["merged_commands"] += int(n > 1)
            counts["longest_step"] = max(counts["longest_step"], n)
        boundaries.append(ends)
        single.extend(RESET)
        grouped.extend(RESET)

    dense = invoke(cli, bytes(single))
    tape.write_bytes(grouped)
    compact = invoke([*cli, "--script", tape])
    if len(dense) != 1+len(histories)*(TICKS+1) or len(compact) != 1+sum(len(b)+1 for b in boundaries):
        raise AssertionError("KX emitted the wrong number of observations")
    check_state(dense[0], (), maintain)
    if compact[0] != dense[0]:
        raise AssertionError("Initial observations diverged")
    short = long = 0
    for history, ends in zip(histories, boundaries):
        for tick in range(1, TICKS+1):
            short += 1
            expected = check_state(dense[short], history[:tick], maintain)
            if tick in ends:
                long += 1
                if dense[short] != compact[long]:
                    raise AssertionError(f"Grouped replay diverged at {tick}, maintain={maintain}, {history}")
        short += 1
        long += 1
        if dense[short] != dense[0] or compact[long] != dense[0]:
            raise AssertionError(f"Reset diverged after maintain={maintain}, {history}")
        held, completed, success = expected["goal"]
        counts["histories"] += 1
        counts["held"] += int(held >= 2)
        counts["lost_after_success"] += int(success and held < 2)
        counts["unfinished"] += int(completed < 0)


def terminal_flags(cli, maintain):
    # Success occurs at tick 5. Only A leaves on tick 6. B still qualifies.
    history = ((True, True),)*5 + ((False, True),)
    data = b"".join(step(1, targets) for targets in controls(history))
    any_hold = invoke([*cli, "--require-success"], data)
    final_hold = invoke([*cli, "--require-held"], data, code=3 if maintain else 0)
    if any_hold != final_hold:
        raise AssertionError("Terminal checks changed physics or task progress")
    check_state(any_hold[-1], history, maintain)
    after_reset = invoke([*cli, "--require-success"], data+RESET, code=3)
    if after_reset[-1] != any_hold[0]:
        raise AssertionError("Reset leaked success into the next episode")


def long_step(cli, maintain):
    # Separate boundary probe. Both cubes stay at rest for the maximum
    # legal command, crossing both checkpoints and the full final hold.
    grouped = invoke([*cli, "--require-held"], step(MAX_STEP, {}))
    dense = invoke([*cli, "--require-held"], step(1, {})*MAX_STEP)
    if len(dense) != MAX_STEP+1 or grouped != [dense[0], dense[-1]]:
        raise AssertionError("A maximum-length step changed the terminal observation")
    check_state(grouped[-1], ((True, True),)*MAX_STEP, maintain)


def verify(kx, directory, maintain):
    model = directory / "model.json"
    model.write_text(json.dumps(fixture(maintain)))
    cli = [kx, "robot", "run", model]
    counts = Counter()
    alphabet = tuple(product((False, True), repeat=2))
    histories = product(alphabet, repeat=TICKS)
    while chunk := list(islice(histories, 128)):
        batch(cli, directory / "grouped.jsonl", chunk, maintain, counts)
    if (counts["histories"] != 4**TICKS or counts["longest_step"] != TICKS
            or min(counts["held"], counts["lost_after_success"], counts["unfinished"]) == 0):
        raise AssertionError(f"Incomplete coverage {counts}")
    terminal_flags(cli, maintain)
    long_step(cli, maintain)
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kx", type=Path)
    executable = parser.parse_args().kx.resolve()
    with tempfile.TemporaryDirectory() as temp:
        ordinary = verify(executable, Path(temp), False)
        maintained = verify(executable, Path(temp), True)
    if maintained["held"] >= ordinary["held"]:
        raise AssertionError("Maintenance did not reject any terminal histories")
    print(json.dumps(dict(ticks=TICKS, histories=4**TICKS, cases=2*4**TICKS, max_step=MAX_STEP,
                          ordinary=ordinary, maintained=maintained), sort_keys=True))
