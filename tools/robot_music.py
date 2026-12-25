#!/usr/bin/env python3
"""Turn KX switch observations into an original stereo, struck-tine instrument."""

import argparse
from array import array
from contextlib import ExitStack, nullcontext
from functools import lru_cache
import json
import math
from pathlib import Path
from random import Random
import sys
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sim/robot/examples"))
from switch_trace import Edges

RATE = 48000
STEP = RATE // 120
BLOCK = 4096
NOTES = ("C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5")
KEYS = tuple(f"k{i}" for i in range(len(NOTES)))
PITCH = tuple(440 * 2 ** (n / 12) for n in (-9, -7, -5, -4, -2, 0, 2, 3))
TAIL = RATE
DAMP = RATE // 2


def collect(lines):
    """Require an initial observation and unambiguous switch edges across every gap."""
    tracker = Edges()
    scene = None
    events = []
    for number, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
            edges = tracker.observe(row)
            if type(row["hz"]) is not int:
                raise ValueError("expected integer hz")
            if scene is None:
                scene = row.get("scene", "")
            if row.get("scene", "") != scene or not isinstance(scene, str):
                raise ValueError("invalid or changed scene")
            if not row["switches"].keys() <= set(KEYS):
                raise ValueError("use switch names k0 through k7")
            if (tracker.tick * STEP + TAIL) * 4 + 36 > 0xFFFFFFFF:
                raise ValueError("recording exceeds WAV size limit")
            for tick, key, down in edges:
                i = KEYS.index(key)
                events.append(dict(tick=tick, sample=tick * STEP, key=key, down=down,
                                   note=NOTES[i], frequency_hz=PITCH[i]))
        except (ValueError, OverflowError) as exc:
            raise ValueError(f"line {number} — {exc}") from exc
    if tracker.tick < 0:
        raise ValueError("empty observation log")
    return events, tracker.tick * STEP + TAIL


def voices(events):
    """Group dated edges into notes. The expression is synthetic, not measured force."""
    notes = []
    playing = {}
    last = {}
    attack, accent = -RATE, 1.0
    for event in events:
        key, sample = event["key"], event["sample"]
        if event["down"]:
            i = KEYS.index(key)
            gap = (sample - last.get(key, -RATE)) / RATE
            # Let a key recover after each strike. Accent longer rests.
            if sample - attack >= RATE // 16:
                accent = min(1.1, 0.72 + 0.62 * (sample - attack) / RATE)
                attack = sample
            level = (0.38 + 0.29 * (1 - math.exp(-2.3 * gap))) * accent * (0.96 + 0.012 * i)
            playing[key] = [i, sample, None, level]
            notes.append(playing[key])
        else:
            playing.pop(key)[2] = sample
            last[key] = sample
    return notes


@lru_cache(maxsize=8)
def tine(index, duration):
    """Two nearly tuned fundamentals, stiff partials and a short felt attack."""
    hz = PITCH[index]
    pcm = array("f")
    rng = Random(7907 + index)
    noise = 0.0
    for n in range(duration):
        t = n / RATE
        p = math.tau * hz * t
        body = (0.51 * math.sin(p) + 0.26 * math.sin(1.0021 * p)) * math.exp(-1.32 * t)
        bell = (0.20 * math.sin(2.001 * p) + 0.125 * math.sin(3.012 * p)) * math.exp(-3.65 * t)
        glass = (0.105 * math.sin(4.16 * p) + 0.074 * math.sin(5.37 * p)) * math.exp(-15 * t)
        felt = 0.0
        if n < 2000:
            noise += 0.48 * (rng.uniform(-1, 1) - noise)
            felt = 0.21 * noise * math.exp(-176 * t)
        attack = 1 - math.exp(-850 * t)
        fade = min(1, (duration - n) / 2400)
        pcm.append(((body + bell + glass) * attack + felt) * fade)
    return pcm


def release():
    """Damper envelope and faint return noise at the observed up edge."""
    damp, tap = array("f"), array("f")
    for n in range(DAMP):
        t = n / RATE
        damp.append((0.84 * math.exp(-25 * t) + 0.16 * math.exp(-12 * t))
                    * min(1, (DAMP - n) / 960))
        tap.append(0.036 * math.sin(math.tau * 146 * t) * math.exp(-115 * t) if n < 3600 else 0)
    return damp, tap


def blocks(events, length):
    """Mix voices in blocks so silence and long recordings need no sample buffer."""
    notes = voices(events)
    damp, tap = release()
    # Keep one recording of the longest audible strike on each used key.
    sizes = {}
    for i, start, stop, level in notes:
        duration = (length if stop is None else stop + DAMP) - start
        sizes[i] = max(sizes.get(i, 0), min(4 * RATE, duration + 2400))
    bank = {i: tine(i, n) for i, n in sizes.items()}
    active = []
    cursor = 0
    for begin in range(0, length, BLOCK):
        end = min(length, begin + BLOCK)
        left, right = [0.0] * (end - begin), [0.0] * (end - begin)
        while cursor < len(notes) and notes[cursor][1] < end:
            active.append(notes[cursor])
            cursor += 1
        remaining = []
        for i, start, stop, level in active:
            pcm = bank[i]
            pan = (i - 3.5) * 0.126
            gl, gr = level * math.sqrt(1 - pan), level * math.sqrt(1 + pan)
            finish = length if stop is None else stop + DAMP
            if finish > end:
                remaining.append((i, start, stop, level))
            # Preserve a real release click even after a very long natural decay.
            for pos in range(max(start, begin), min(end, finish)):
                n = pos - start
                v = pcm[n] if n < len(pcm) else 0.0
                if stop is not None and pos >= stop:
                    v = v * damp[pos - stop] + tap[pos - stop]
                left[pos - begin] += gl * v
                right[pos - begin] += gr * v
        active = remaining
        yield begin, left, right


def render(stream, events, length):
    """Small stereo room using a damped, orthogonal four-delay feedback matrix."""
    a, b, c, d = ([0.0] * size for size in (1487, 1867, 2153, 2593))
    x = y = z = w = 0.0
    with wave.open(stream, "wb") as wav:
        wav.setparams((2, 2, RATE, length, "NONE", "not compressed"))
        for begin, left, right in blocks(events, length):
            samples = array("h")
            for n, (l, r) in enumerate(zip(left, right), begin):
                ia, ib, ic, id_ = n % len(a), n % len(b), n % len(c), n % len(d)
                x += .70 * (a[ia] - x)
                y += .70 * (b[ib] - y)
                z += .70 * (c[ic] - z)
                w += .70 * (d[id_] - w)
                a[ia] = .37 * (x + y + z + w) + l
                b[ib] = .37 * (x - y + z - w) + r
                c[ic] = .37 * (x + y - z - w) + l
                d[id_] = .37 * (x - y - z + w) - r
                gain = 30200 * min(1, (length - n) / 3600)
                samples.append(round(gain * math.tanh(0.565 * (l + .112 * (x + z)))))
                samples.append(round(gain * math.tanh(0.565 * (r + .112 * (y - w)))))
            if sys.byteorder != "little":
                samples.byteswap()
            wav.writeframesraw(samples.tobytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", help="full or sensor-only KX observation JSONL, or - for stdin")
    parser.add_argument("--out", type=Path, required=True, help="new 48 kHz stereo WAV")
    parser.add_argument("--events", type=Path, help="new JSONL file with both down and up edges")
    args = parser.parse_args()
    created = []
    try:
        with nullcontext(sys.stdin) if args.log == "-" else open(args.log, encoding="utf8") as f:
            events, length = collect(f)
        with ExitStack() as stack:
            stream = stack.enter_context(args.out.open("xb"))
            created.append(args.out)
            if args.events:
                log = stack.enter_context(args.events.open("x", encoding="utf8"))
                created.append(args.events)
                for event in events:
                    print(json.dumps(event, allow_nan=False), file=log)
            render(stream, events, length)
    except (OSError, ValueError, OverflowError, wave.Error) as exc:
        for path in created:
            path.unlink(missing_ok=True)
        parser.error(str(exc))
    print(json.dumps(dict(hits=sum(ev["down"] for ev in events), edges=len(events),
                          channels=2, sample_rate=RATE, samples=length, seconds=length / RATE)))


if __name__ == "__main__":
    main()
