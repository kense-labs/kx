#!/usr/bin/env python3
"""Play a synthetic mallet note on each newly observed KX contact."""
import argparse
import json
import math
import re
import sys
import wave
from array import array
from contextlib import ExitStack, nullcontext
from functools import lru_cache
from pathlib import Path

RATE = 48000
RING = RATE * 5 // 4
BLOCK = 4096


def pitch(note):
    match = re.fullmatch(r"([A-Ga-g])([#b]?)([0-9])", note)
    if match:
        letter, accidental, octave = match.groups()
        key = 12 * (int(octave) + 1) + "C D EF G A B".index(letter.upper())
        key += {"": 0, "#": 1, "b": -1}[accidental]
        hz = 440.0 * 2 ** ((key - 69) / 12)
    else:
        hz = float(note)
    if not 25 <= hz <= 4000:
        raise ValueError("use a note or frequency between 25 and 4000 Hz")
    return hz


def read_contact(row, source):
    """Return the sampled contact state and optional compressive load."""
    if len(source) == 1:
        touch = row.get("touch")
        sample = touch.get(source[0]) if isinstance(touch, dict) else None
        if not isinstance(sample, dict) or type(sample.get("contact")) is not bool:
            raise ValueError(f"missing or invalid touch sensor {source[0]}")
        force = sample.get("force")
        if type(force) not in (int, float) or not math.isfinite(force) or force < 0:
            raise ValueError(f"invalid force at {source[0]}")
        return sample["contact"], force
    bodies = row.get("bodies")
    if not isinstance(bodies, dict):
        raise ValueError("--pair requires a full observation log with bodies")
    a, b = source
    seen = []
    for name, other in [(a, b), (b, a)]:
        body = bodies.get(name)
        if not isinstance(body, dict):
            raise ValueError(f"unknown body {name}")
        # Only dynamic bodies report contacts, which can include a static partner.
        if "contacts" in body:
            contacts = body["contacts"]
            if not isinstance(contacts, list) or any(not isinstance(t, str) for t in contacts):
                raise ValueError(f"invalid contacts at {name}")
            seen.append(other in contacts)
    if not seen:
        raise ValueError("at least one body of a pair must report contacts")
    return any(seen), None


def collect(lines, channels, min_force=0.0, speed=1.0):
    """Return JSON-compatible events and the length in samples at RATE."""
    if not math.isfinite(speed) or speed <= 0 or not math.isfinite(min_force) or min_force < 0:
        raise ValueError("speed must be positive and min-force nonnegative")
    if min_force and not any(len(key) == 1 for key in channels):
        raise ValueError("--min-force requires a touch sensor")
    frequencies = {key: pitch(note) for key, note in channels.items()}
    emitted = set()
    events = []
    hz = previous = scene = prior_values = None
    for line_no, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
            if not isinstance(row, dict) or row.get("ok") is not True:
                raise ValueError("expected a successful KX observation")
            tick, rate = row.get("tick"), row.get("hz")
            if type(tick) is not int or tick < 0 or type(rate) is not int or rate <= 0:
                raise ValueError("invalid tick or hz")
            if previous is not None:
                if tick < previous or rate != hz or row.get("scene") != scene:
                    raise ValueError("split resets or changes of scene or hz into separate recordings")
            hz, scene = rate, row.get("scene")
            values = {key: read_contact(row, key) for key in channels}
            if tick == previous:
                if values != prior_values:
                    raise ValueError("inconsistent readings at the same tick")
                continue
            sample = round(tick * RATE / hz / speed)
            if (sample + RING) * 2 + 36 > 0xFFFFFFFF:
                raise ValueError("recording exceeds the WAV size limit")
            for key, (contact, force) in values.items():
                if not contact:
                    emitted.discard(key)
                elif key not in emitted and (force is None or force >= min_force):
                    emitted.add(key)
                    events.append(dict(tick=tick, previous_tick=previous, hz=hz, sample=sample,
                                       source="touch" if len(key) == 1 else "pair", ids=list(key),
                                       note=channels[key], frequency_hz=frequencies[key], force_n=force))
            previous, prior_values = tick, values
        except (ValueError, OverflowError) as exc:
            raise ValueError(f"line {line_no} — {exc}") from exc
    if previous is None:
        raise ValueError("empty observation log")
    return events, max(sample, events[-1]["sample"] + RING if events else 0)


@lru_cache(maxsize=32)
def strike(hz):
    """A short hammer transient and independently decaying, slightly stiff partials."""
    modes = [(1, .68, 4.7), (2.003, .22, 7), (3.009, .16, 11), (4.021, .11, 24), (5.41, .07, 64)]
    partials = [(math.tau * hz * f, a, decay) for f, a, decay in modes if hz * f < RATE * .47]
    pcm = array("f")
    for i in range(RING):
        t = i / RATE
        gain = (1 - math.exp(-1300*t)) * min(1.0, (RING - i) / 1200)
        pcm.append(gain * sum(a * math.sin(w*t) * math.exp(-decay*t) for w, a, decay in partials))
    return pcm


def render(stream, events, length):
    """Mix overlapping strikes in sample order without buffering a whole soundtrack."""
    with wave.open(stream, "wb") as wav:
        wav.setparams((1, 2, RATE, length, "NONE", "not compressed"))
        first = 0
        for offset in range(0, length, BLOCK):
            stop = min(offset + BLOCK, length)
            block = [0.0] * (stop - offset)
            while first < len(events) and events[first]["sample"] + RING <= offset:
                first += 1
            j = first
            while j < len(events) and events[j]["sample"] < stop:
                event = events[j]
                start = event["sample"]
                force = event["force_n"]
                gain = .63 if force is None else .45 + .34 * min(1.0, math.sqrt(force / 25))
                voice = strike(event["frequency_hz"])
                for i in range(max(offset, start), min(stop, start + RING)):
                    block[i-offset] += voice[i-start] * gain
                j += 1
            if first == j:
                wav.writeframesraw(bytes(2 * len(block)))
            else:
                pcm = array("h", (round(31000 * math.tanh(v)) for v in block))
                if sys.byteorder != "little":
                    pcm.byteswap()
                wav.writeframesraw(pcm.tobytes())


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("log", help="KX observation JSONL or - for stdin")
    p.add_argument("--out", type=Path, required=True, help="new mono 48 kHz WAV")
    p.add_argument("--events", type=Path, help="new JSONL event list with tick and audio sample")
    p.add_argument("--touch", action="append", nargs=2, default=[], metavar=("SENSOR", "NOTE"))
    p.add_argument("--pair", action="append", nargs=3, default=[], metavar=("BODY", "OTHER", "NOTE"))
    p.add_argument("--min-force", type=float, default=0, help="minimum touch load in newtons")
    p.add_argument("--speed", type=float, default=1, help="constant playback speed multiplier")
    args = p.parse_args()
    channels = {}
    for *ids, note in args.touch + args.pair:
        key = tuple(sorted(ids))
        if key in channels or len(set(key)) != len(key) or not all(key):
            p.error("use each sensor and distinct body pair only once")
        channels[key] = note
    if not channels:
        p.error("specify at least one --touch or --pair with a pitch such as C5 or 440")
    created = []
    try:
        with nullcontext(sys.stdin) if args.log == "-" else open(args.log, encoding="utf8") as lines:
            events, length = collect(lines, channels, args.min_force, args.speed)
        with ExitStack() as stack:
            stream = stack.enter_context(args.out.open("xb"))
            created.append(args.out)
            if args.events:
                sidecar = stack.enter_context(args.events.open("x", encoding="utf8"))
                created.append(args.events)
                for event in events:
                    print(json.dumps(event, allow_nan=False), file=sidecar)
            render(stream, events, length)
    except (OSError, ValueError, OverflowError, wave.Error) as exc:
        for path in created:
            path.unlink(missing_ok=True)
        p.error(str(exc))
    print(json.dumps(dict(hits=len(events), sample_rate=RATE, samples=length, seconds=length/RATE)))


if __name__ == "__main__":
    main()
