# Turning a physical keyboard recording into music

[Glass](../sim/robot/examples/recital.py) is an original eight-bar miniature at
100 beats per minute. Its 77 notes include single strikes, overlapping voices
and chords. The score occupies 2,544 physics ticks (21.2 seconds), with time
for each key to reset. The eight switch names `k0` through `k7` play C4, D4,
E4, F4, G4, A4, B4 and C5 in equal temperament with A4 at 440 Hz.

From the repository root, with KX built, run two attempts and render the
second recording. The synthesizer uses only the Python standard library and
the local switch decoder.

```sh
work=$(mktemp -d build/music.XXXXXX)
python3 tools/robot_rhythm.py keys --rig 0 --wiring 7 --out "$work/keys"
python3 tools/robot_music.py "$work/keys/round-02/observations.jsonl" \
  --out "$work/glass.wav" --events "$work/edges.jsonl"
```

Replace `round-02` with `round-01` and choose new output paths to hear the
initial attempt. Both `observations.jsonl` and the full `audit.jsonl` work.
Pass `-` for standard input. Existing files are protected. The optional
`--events` file contains both kinds of edge, in time and key order. The JSON
summary counts strikes as `hits` and all transitions as `edges`.

## What produces a sound

Each note starts on the recorded `pressed_at` tick and starts damping on
`released_at`. The keyboard requires two consecutive contact samples for a
press and two consecutive clear samples for a release. The timestamp belongs
to the confirming sample. The synthesizer follows these timestamps directly.
The target score, drive commands, success flag and body poses have no role
in the audio. Timing errors and incorrect keys remain audible.

Output is 48 kHz, stereo, 16-bit PCM. One tick at 120 Hz corresponds to 400
sample frames. A press at tick 72 starts at zero-based stereo frame 28,800.
The file lasts through the final observation time plus one second of decay.
A key still held at the end decays naturally without an invented release
edge. A recording with no presses produces silence.

The instrument combines a short felt attack, slightly detuned resonances,
a damper, an octave-wide stereo image and a small simulated room. Attack
strength varies with the time since earlier strikes and releases. These
sound-design choices are synthetic. The switches measure contact timing,
without measuring impact velocity or acoustic pressure.

## Recording requirements

Use one successful observation stream (`ok` true) beginning at tick zero,
with a stable scene, 120 Hz rate and a fixed subset of `k0` through `k7`.
A failed performance can still provide valid observations. A state records
`down`, the cumulative press `count`, and the latest press and release times.
A sparse interval can contain both a press and a release for one key when
their timestamps remain recoverable. If an earlier edge was overwritten,
the count or state change exposes the loss and the command fails with exit
status 2. Split resets into separate recordings. Repeated observations at
one tick must agree. No decoder can infer events after the final supplied
observation.

Run `python3 sim/robot/tests/music_test.py ./build/kx` to verify physical
debounce, the pitch and release envelope, stream equivalence, missed edges
and file protection.
