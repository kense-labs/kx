"""Black-box checks for contact timing, pitch, polyphony and sensor isolation."""
from array import array
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

KX = Path(sys.argv[1]).resolve()
TOOL = Path(__file__).resolve().parents[3] / "tools/robot_sonify.py"


def sonify(name, log, *args, fail=False):
    sound = out / f"{name}.wav"
    events = out / f"{name}.jsonl"
    proc = subprocess.run([sys.executable, TOOL, "-", "--out", sound, "--events", events, *args],
                          input=log, capture_output=True, timeout=20)
    if fail:
        assert proc.returncode == 2 and not sound.exists() and not events.exists(), proc.stderr
        return
    assert proc.returncode == 0, proc.stderr
    with wave.open(str(sound), "rb") as f:
        assert (f.getnchannels(), f.getsampwidth(), f.getframerate()) == (1, 2, 48000)
        samples = array("h", f.readframes(f.getnframes()))
    if sys.byteorder != "little":
        samples.byteswap()
    hits = [json.loads(row) for row in events.read_text().splitlines()]
    summary = json.loads(proc.stdout)
    assert summary["hits"] == len(hits) and summary["samples"] == len(samples)
    return hits, samples


def observation(tick, contact=False, force=0):
    return dict(ok=True, scene="tone", hz=120, tick=tick, touch={"tip": dict(contact=contact, force=force)})


def lines(*rows):
    return "".join(json.dumps(row) + "\n" for row in rows).encode()


def energy(segment, hz):
    w = 2*math.pi*hz/48000
    return abs(sum(v * complex(math.cos(w*i), math.sin(w*i)) for i, v in enumerate(segment)))


with tempfile.TemporaryDirectory() as folder:
    out = Path(folder)
    full, sensors = [subprocess.check_output([KX, "robot", "demo", "gripper", *flags], timeout=15)
                     for flags in ([], ["--sensors-only"])]
    touch = ["--touch", "finger1", "A4"]
    events, audio = sonify("full", full, *touch)
    assert (events, audio) == sonify("sensors", sensors, *touch)
    rows = [json.loads(row) for row in sensors.splitlines()]
    onset = next(i for i, row in enumerate(rows) if row["touch"]["finger1"]["contact"])
    assert len(events) == 1 and events[0]["frequency_hz"] == 440
    assert events[0]["tick"] == rows[onset]["tick"]
    assert events[0]["previous_tick"] == rows[onset-1]["tick"]
    offset = events[0]["sample"]
    assert offset == 400 * rows[onset]["tick"]
    assert not any(audio[:offset]) and any(audio[offset:offset+32])
    signal = audio[offset:offset+9600]
    assert energy(signal, 440) > 20 * energy(signal, 475)
    print("ok full and sensor-only replays, sample onset and A4 spectrum")

    pair = ["--pair", "finger1", "piece", "Bb4"]
    pair_events, pair_audio = sonify("pair", full, *pair)
    reverse, swapped = sonify("reverse", full, "--pair", "piece", "finger1", "A#4")
    assert swapped == pair_audio and len(reverse) == 1
    assert reverse[0]["frequency_hz"] == pair_events[0]["frequency_hz"] == 440 * 2**(1/12)
    assert len(pair_events) == 1 and pair_events[0]["tick"] == events[0]["tick"]
    assert pair_events[0]["force_n"] is None
    chord, chord_audio = sonify("chord", full, *touch, *pair)
    assert len(chord) == 2 and chord_audio != pair_audio and chord_audio != audio
    assert max(map(abs, chord_audio)) <= 31000
    deck = lines(dict(ok=True, tick=2, hz=120, bodies={"tip": {"contacts": ["pad"]}, "pad": {}}))
    hits, _ = sonify("static", deck, "--pair", "pad", "tip", "523.25")
    assert len(hits) == 1 and hits[0]["sample"] == 800 and hits[0]["previous_tick"] is None
    print("ok simultaneous pitches and symmetric dynamic/static body selection")

    force = lines(observation(0), observation(6, True), observation(7, True, 4),
                  observation(7, True, 4), observation(8, True, .2), observation(9, True, 5),
                  observation(10), observation(24, True, 2))
    opts = ["--touch", "tip", "C5"]
    geometric, _ = sonify("geometric", force, *opts)
    assert [h["tick"] for h in geometric] == [6, 24]
    triggered, accelerated = sonify("threshold", force, *opts, "--min-force", "2", "--speed", "2")
    assert [h["tick"] for h in triggered] == [7, 24]
    assert [h["sample"] for h in triggered] == [1400, 4800]
    assert len(accelerated) == 4800+60000
    no_hits, silence = sonify("silent", lines(observation(0), observation(4)), *opts)
    assert no_hits == [] and not any(silence) and len(silence) == 1600
    print("ok force gate, duplicate observation, sustained contact, release, speed and silence")

    for index, (data, flags) in enumerate([
        (sensors, pair), (sensors, opts), (sensors, []), (full, pair + ["--pair", "piece", "finger1", "D5"]),
        (sensors, touch + ["--speed", "0"]), (sensors, touch + ["--min-force", "nan"]),
        (sensors, ["--touch", "finger1", "F12"]), (full, ["--pair", "finger1", "missing", "G4"]),
        (b"", opts), (b"{bad}", opts), (lines(observation(1), observation(0)), opts),
        (lines(observation(0), observation(0, True, 1)), opts),
        (lines(observation(0), dict(observation(1), hz=60)), opts),
        (lines(observation(0, True, -1)), opts), (lines(observation(2**40)), opts),
    ]):
        sonify(f"invalid{index}", data, *flags, fail=True)
    saved = (out / "full.wav").read_bytes()
    failed = subprocess.run([sys.executable, TOOL, "-", "--out", out / "full.wav", *touch],
                            input=sensors, capture_output=True, timeout=20)
    assert failed.returncode == 2 and (out / "full.wav").read_bytes() == saved
    print("ok invalid streams, unknown channels, reset, timebase changes and existing files")
