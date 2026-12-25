"""Learn an unknown bank of actuators from commanded and observed edge times."""

import argparse
from functools import lru_cache
import hashlib
import json
from pathlib import Path
import re
from statistics import median
import sys

from switch_trace import Edges


def encode(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), allow_nan=False)


def integer(x, lo, hi):
    return type(x) is int and lo <= x <= hi


def check_score(score):
    if (
        not isinstance(score, dict)
        or score.keys() != {"events", "end", "tolerance"}
        or not integer(score["end"], 2, 24000)
        or not integer(score["tolerance"], 0, score["end"])
        or not isinstance(score["events"], list)
        or not 1 <= len(score["events"]) <= 256
    ):
        raise ValueError("Invalid timing specification")
    previous = 0
    stopped = {}
    for ev in score["events"]:
        if not isinstance(ev, dict) or ev.keys() != {"key", "start", "stop"}:
            raise ValueError("Invalid event")
        key, a, b = ev["key"], ev["start"], ev["stop"]
        if (
            not isinstance(key, str)
            or re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_]{0,30}", key) is None
            or not integer(a, 1, score["end"] - 1)
            or not integer(b, a + 1, score["end"])
            or a < previous
            or a <= stopped.get(key, 0)
        ):
            raise ValueError("Unordered or overlapping event")
        previous, stopped[key] = a, b
    return score


def score_id(score):
    return hashlib.sha256(encode(score).encode()).hexdigest()


def pulses(edges):
    series = {}
    for tick, key, down in edges:
        track = series.setdefault(key, [])
        if down:
            track.append([tick, None])
        else:
            track[-1][1] = tick
    return series


def evaluate(score, edges, tick):
    """Reconstruct timing from the switch stream, independently of KX's task state."""
    measured = pulses(edges)
    errors = []
    matched = wrong = 0
    counts = {}
    for e in score["events"]:
        key = e["key"]
        i = counts.get(key, 0)
        counts[key] = i + 1
        track = measured.get(key, [])
        start, stop = track[i] if i < len(track) else (None, None)
        d = [
            start - e["start"] if start is not None else None,
            stop - e["stop"] if stop is not None else None,
        ]
        errors.append(d)
        if stop is not None:
            if max(map(abs, d)) <= score["tolerance"] and stop <= score["end"]:
                matched += 1
            else:
                wrong += 1
    extra = sum(max(0, len(v) - counts.get(k, 0)) for k, v in measured.items())
    down = sum(int(b is None) for track in measured.values() for _, b in track)
    total = len(score["events"])
    ok = tick >= score["end"] and matched == total and not extra and not down
    return dict(
        success=ok,
        matched=matched,
        total=total,
        extra=extra,
        wrong=wrong,
        down=down,
        end=score["end"],
        tolerance=score["tolerance"],
    ), errors


def validate_memory(memory, motors, keys):
    if (
        not isinstance(memory, dict)
        or memory.keys() != {"format", "probe", "channels", "score", "offsets"}
        or memory["format"] != "kx-rhythm-1"
        or type(memory["probe"]) is not bool
        or not isinstance(memory["channels"], dict)
        or memory["channels"].keys() != set(keys)
        or not isinstance(memory["score"], str)
        or not re.fullmatch("[0-9a-f]{64}", memory["score"])
        or not isinstance(memory["offsets"], list)
        or len(memory["offsets"]) > 256
    ):
        raise ValueError("Invalid rhythm memory")
    assigned = []
    for pair in memory["offsets"]:
        if not isinstance(pair, list) or len(pair) != 2 or not all(integer(x, 0, 120) for x in pair):
            raise ValueError("Invalid event correction")
    for c in memory["channels"].values():
        if (
            not isinstance(c, dict)
            or c.keys() != {"motor", "press", "release"}
            or c["motor"] not in motors
            or not integer(c["press"], 0, 120)
            or not integer(c["release"], 0, 120)
        ):
            raise ValueError("Invalid motor response")
        assigned.append(c["motor"])
    if sorted(assigned) != sorted(motors):
        raise ValueError("Expected a bijection between drives and switches")
    return memory


def plan(score, motors, keys, prior):
    # Motor commands are issued at a physical tick boundary. Simultaneous
    # updates are batched, and a command at t first affects physics at t+1.
    lines = {m: [] for m in motors}
    channels = dict(zip(keys, motors))
    if prior and prior["probe"]:
        # Distinct phase offsets separate identical chord voices. This trial
        # is recorded and scored, even when the probe itself costs a failure.
        for i, m in enumerate(motors):
            lines[m].append([32 + i * 42, 72 + i * 42])
        return "probe", lines
    offsets = []
    if prior:
        channels = {k: c["motor"] for k, c in prior["channels"].items()}
        if score_id(score) == prior["score"]:
            offsets = prior["offsets"]
            if offsets and len(offsets) != len(score["events"]):
                raise ValueError("Inconsistent number of offsets")
    for i, e in enumerate(score["events"]):
        key = e["key"]
        seq = lines[channels[key]]
        advance = release = 0
        if offsets:
            advance, release = offsets[i]
        elif prior:
            c = prior["channels"][key]
            advance, release = c["press"], c["release"]
        down = max(seq[-1][1] + 1 if seq else 0, e["start"] - advance)
        up = max(down + 1, e["stop"] - release)
        seq.append([down, up])
    return "cold" if not prior else "refine" if offsets else "transfer", lines


def fit(sent, measured, previous):
    """Solve a minimum cost one-to-one assignment using whole pulse trains."""
    keys = sorted(previous)
    motors = sorted(sent)
    models = {}
    for key in keys:
        got = measured.get(key, [])
        for m in motors:
            trial = sent[m]
            if len(got) != len(trial) or any(end is None for _, end in got):
                continue
            delta = [(a - x, b - y) for (a, b), (x, y) in zip(got, trial)]
            if any(min(d) < 1 or max(d) > 120 for d in delta):
                continue
            if delta:
                a, b = [round(median(col)) for col in zip(*delta)]
                spread = sum(abs(x - a) + abs(y - b) for x, y in delta)
                cost = 20 * spread + a + b
            else:
                c = previous[key]
                a, b = (c["press"], c["release"]) if c["motor"] == m else (0, 0)
                cost = 0
            models[key, m] = (cost, dict(motor=m, press=a, release=b))

    @lru_cache(None)
    def assign(mask):
        if not mask:
            return 0, (), False
        key = keys[len(keys) - bin(mask).count("1")]
        choices = []
        for j, m in enumerate(motors):
            if mask & (1 << j) and (key, m) in models:
                tail = assign(mask ^ (1 << j))
                if tail is not None:
                    choices.append((tail[0] + models[key, m][0], (m,) + tail[1], tail[2]))
        if not choices:
            return None
        choices.sort(key=lambda x: (x[0], x[1][0] != previous[key]["motor"], x[1]))
        cost, selected, ambiguous = choices[0]
        tied = len(choices) > 1 and choices[1][0] == cost
        return cost, selected, ambiguous or tied

    result = assign((1 << len(keys)) - 1)
    if result is None:
        return previous, True
    return {k: models[k, m][1] for k, m in zip(keys, result[1])}, result[2]


def update(score, motors, keys, lines, prior, edges, mode, result, errors):
    old = (
        prior["channels"] if prior else {k: dict(motor=m, press=0, release=0) for k, m in zip(keys, motors)}
    )
    tracks = pulses(edges)
    channels, ambiguous = fit(lines, tracks, old)
    offsets = []
    # Iterative learning control. A repeated stroke with too little return
    # time can arrive earlier than a stroke from rest. On a repeated score,
    # retain the measured delay for that stroke, not just the channel median.
    if (
        mode != "probe"
        and not ambiguous
        and all(channels[k]["motor"] == c["motor"] for k, c in old.items())
    ):
        index = {}
        for e, err in zip(score["events"], errors):
            k = e["key"]
            j = index.get(k, 0)
            index[k] = j + 1
            a, b = lines[channels[k]["motor"]][j]

            def correct(lead, error):
                # Near reversal a later command also increases return travel.
                # A full correction can oscillate on alternate attempts.
                if mode == "cold":
                    return lead + error
                if abs(error) <= score["tolerance"]:
                    return lead
                step = (abs(error) + 1) // 2
                return lead + (step if error > 0 else -step)

            offsets.append([correct(e["start"] - a, err[0]), correct(e["stop"] - b, err[1])])
    memory = dict(
        format="kx-rhythm-1",
        probe=ambiguous and not result["success"],
        channels=channels,
        score=score_id(score),
        offsets=offsets,
    )
    return validate_memory(memory, motors, keys)


def conduct(score, prior, exchange):
    state = exchange(None)
    decoder = Edges()
    edges = decoder.observe(state)
    motors, keys = sorted(state["drives"]), sorted(state["switches"])
    if (
        not 1 <= len(motors) == len(keys) <= 12
        or not all(e["key"] in keys for e in score["events"])
        or any(
            d["type"] not in ("slide", "hinge") or not d["min"] <= 0 < d["max"] or d["target"] != 0
            for d in state["drives"].values()
        )
    ):
        raise ValueError("Expected paired, initially retracted actuators and switches")
    if prior is not None:
        validate_memory(prior, motors, keys)
    mode, lines = plan(score, motors, keys, prior)
    commands = {}
    for m, intervals in lines.items():
        for a, b in intervals:
            commands.setdefault(a, {})[m] = state["drives"][m]["max"]
            commands.setdefault(b, {})[m] = 0
    end = max(score["end"], max(commands) + 96) if mode == "probe" else score["end"]
    tick = 0
    for boundary in sorted(set(commands) | {end}):
        while tick < boundary:
            ticks = min(boundary - tick, 12)
            action = dict(op="step", ticks=ticks)
            if tick in commands:
                action["set"] = commands[tick]
            state = exchange(action)
            tick += ticks
            if state["tick"] != tick:
                raise ValueError("Unexpected observation tick")
            edges.extend(decoder.observe(state))
    result, errors = evaluate(score, edges, tick)
    memory = update(score, motors, keys, lines, prior, edges, mode, result, errors)
    return memory, dict(mode=mode, score=result, errors=errors, edges=edges)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("score", type=Path)
    p.add_argument("--load", type=Path)
    p.add_argument("--save", required=True, type=Path)
    args = p.parse_args()
    score = check_score(json.loads(args.score.read_bytes()))
    prior = json.loads(args.load.read_bytes()) if args.load else None

    def exchange(action):
        if action is not None:
            print(encode(action), flush=True)
        return json.loads(input())

    memory, report = conduct(score, prior, exchange)
    print(encode(report), file=sys.stderr)
    with args.save.open("x") as f:
        print(encode(memory), file=f)
    print('{"op":"done"}', flush=True)


if __name__ == "__main__":
    main()
