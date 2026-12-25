"""Exercise a real KX contact score and the switch-to-WAV CLI with no audio libraries."""
from array import array
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

ROOT = Path(__file__).resolve().parents[3]
TOOL = ROOT / "tools/robot_music.py"
KX = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build/kx"
sys.path.insert(0, str(ROOT / "sim/robot/examples"))
import keyboard
import recital


def check_song():
    score = recital.song()
    assert score == recital.song("glass") and score["tolerance"] == 2
    assert 18 * 120 <= score["end"] <= 24 * 120
    assert 60 <= len(score["events"]) <= 90
    previous, last = 60, {}
    for event in score["events"]:
        start, stop, key = (event[field] for field in ("start", "stop", "key"))
        assert previous <= start and stop - start >= 20 and start >= last.get(key, 0) + 32
        previous, last[key] = start, stop
    assert set(last) == {f"k{i}" for i in range(8)} and max(last.values()) + 65 <= score["end"]
    assert len({e["start"] for e in score["events"]}) < len(score["events"])
    score["events"].clear()
    assert recital.song()["events"]
    try:
        recital.song("unknown")
    except ValueError:
        pass
    else:
        raise AssertionError("unknown score accepted")


def encode(*states):
    return "".join(json.dumps(s) + "\n" for s in states).encode()


def state(tick, pressed=-1, released=-1, count=None, key="k5"):
    sample = dict(count=int(pressed > 0) if count is None else count,
                  pressed_at=pressed, released_at=released, down=pressed > released)
    return dict(hz=120, tick=tick, scene="bells", ok=True, switches={key: sample})


def music(name, data, fail=False):
    wav, edges = folder / f"{name}.wav", folder / f"{name}.jsonl"
    cmd = [sys.executable, TOOL, "-", "--out", wav, "--events", edges]
    proc = subprocess.run(cmd, input=data, capture_output=True, timeout=20)
    if fail:
        assert proc.returncode == 2 and not wav.exists() and not edges.exists(), proc.stderr
        return
    assert proc.returncode == 0, proc.stderr
    events = [json.loads(line) for line in edges.read_bytes().splitlines()]
    with wave.open(str(wav), "rb") as stream:
        assert (stream.getnchannels(), stream.getframerate(), stream.getsampwidth()) == (2, 48000, 2)
        pcm = array("h", stream.readframes(stream.getnframes()))
    if sys.byteorder != "little":
        pcm.byteswap()
    result = json.loads(proc.stdout)
    assert len(pcm) == 2 * result["samples"] and len(events) == result["edges"]
    assert result["hits"] == sum(e["down"] for e in events)
    assert not pcm or max(map(abs, pcm)) <= 30200
    return events, pcm


def power(samples):
    return sum(v*v for v in samples)


def tone(samples, hz):
    freq = math.tau * hz / 48000
    return abs(sum(v * complex(math.cos(i*freq), math.sin(i*freq)) for i, v in enumerate(samples)))


def physical():
    model = folder / "keyboard.json"
    model.write_text(json.dumps(keyboard.machine()))
    # The commands have known times. The instrument must follow the *later*
    # switch edges, including the two consecutive contact samples for debounce.
    actions = b"".join(encode(dict(op="step", ticks=1, set=change)) for t in range(1, 130)
                      for change in [{8: {"m0": .18, "m7": .18}, 67: {"m0": 0, "m7": 0}}.get(t, {})])
    tape = folder / "keys.jsonl"
    tape.write_bytes(actions)
    args = [KX, "robot", "run", model, "--script", tape]
    full = subprocess.check_output(args, timeout=20)
    sensors = subprocess.check_output([*args, "--sensors-only"], timeout=20)
    events, pcm = music("full", full)
    assert (events, pcm) == music("sensors", sensors)
    states = [json.loads(line) for line in full.splitlines()]
    assert [q["tick"] for q in states] == list(range(130))
    assert len(events) == 4
    for i in (0, 7):
        group = [e for e in events if e["key"] == f"k{i}"]
        assert [e["down"] for e in group] == [True, False]
        contact = [f"stop{i}" in q["bodies"][f"key{i}"]["contacts"] for q in states]
        for e, command in zip(group, (8, 67)):
            t = e["tick"]
            assert command < t and e["sample"] == t * 400
            assert contact[t-2] != contact[t-1] == contact[t] == e["down"]
    first = events[0]["sample"] * 2
    assert not any(pcm[:first]) and any(pcm[first:first+32])
    assert pcm[::2] != pcm[1::2]
    assert {ev["note"] for ev in events} == {"C4", "C5"}
    # Both down and up edges can be recovered from the final observation.
    assert (events, pcm) == music("sparse", encode(states[0], states[-1]))


def synthetic():
    base, onset, held, up = state(0), state(12, 12), state(50, 12), state(96, 12, 54)
    events, pcm = music("note", encode(base, onset, held, held, up))
    assert [(e["sample"], e["down"]) for e in events] == [(4800, True), (21600, False)]
    assert all(e["frequency_hz"] == 440 for e in events)
    assert len(pcm) == (96*400 + 48000)*2
    signal = pcm[9600:33600:2]
    assert tone(signal, 440) > 12 * tone(signal, 490)
    # A sustained note lacks an up edge. Do not infer a release at the last tick.
    down, sustained = music("hold", encode(base, held, state(96, 12)))
    assert down == events[:1] and sustained[:2*21600] == pcm[:2*21600]
    assert power(sustained[60000:80000]) > 5 * power(pcm[60000:80000])
    assert power(pcm[54000:60000]) > 0 and power(pcm[-4000:]) < power(signal) / 1000
    assert not any(music("empty-keys", encode(base))[1])
    repeat, _ = music("again", encode(base, held, state(90, 83, 54, 2)))
    assert [e["tick"] for e in repeat] == [12, 54, 83]

    for idx, log in enumerate((
        b"", b"{bad}\n", encode(onset), encode(base, held, base),
        encode(base, state(50, 20, 18, 2)), encode(base, held, state(80, 23, 54)),
        encode(base, dict(onset, scene="other")), encode(base, dict(onset, hz=100)),
        encode(base, dict(onset, ok=False)), encode(base, state(10, key="k0")),
        encode(state(0, key="k8")), encode(base, state(0, 1)),
        encode(base, dict(held, switches={})), encode(base, state(2**40)),
    )):
        music(f"invalid-{idx}", log, fail=True)
    existing = folder / "important"
    existing.write_bytes(b"preserve")
    fresh = folder / "fresh"
    for wav, side in ((existing, fresh), (fresh, existing), (fresh, fresh)):
        p = subprocess.run([sys.executable, TOOL, "-", "--out", wav, "--events", side],
                           input=encode(base), capture_output=True, timeout=10)
        assert p.returncode == 2 and existing.read_bytes() == b"preserve" and not fresh.exists()


with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    check_song()
    print("ok original score, polyphony and key reset timing")
    physical()
    print("ok physical debounce, full and sensor-only audio, sparse observations")
    synthetic()
    print("ok stereo pitch, damping, room decay, missing edges and file safety")
