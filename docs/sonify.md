# Listen to recorded robot contacts

`tools/robot_sonify.py` reads KX observation JSONL and writes a 48 kHz
mono, 16-bit PCM WAV. It uses the Python standard library. These are
synthetic mallet notes assigned to observed events. They do not model
the acoustic response of a body or measure force from sound.

## From a tactile sensor

```sh
./build/kx robot demo gripper --sensors-only > build/grip.jsonl
python3 tools/robot_sonify.py build/grip.jsonl --out build/grip.wav \
    --touch finger1 C5 --touch finger2 E5 --events build/grip-hits.jsonl
```

Use the observations emitted on standard output. The command tape written
with `--record` contains actions and needs a replay first. Both full and
sensor-only observations support `--touch SENSOR NOTE` for sensors declared
in the scene's `tactile` list.

By default the first observation of geometric contact rings a note, even
when the solver has yet to report a force. Set `--min-force 2` to wait until
the sensor reports at least 2 N while touching. This threshold applies to
all tactile mappings. The reported load influences loudness. Force changes
during a continuous contact never retrigger a note. A recorded release
rearms that mapping.

## From a pair of bodies

```sh
./build/kx robot demo gripper | python3 tools/robot_sonify.py - \
    --out build/contacts.wav --pair piece finger1 D5 --pair piece tray G5
```

`--pair BODY OTHER NOTE` needs a full observation log. Either order works,
including a static surface paired with a dynamic body. A body pair uses
its geometric contact list and a fixed loudness. KX reports touch force
for a sensor as a whole, so assigning it to one particular pair would be
ambiguous. A pair and a sensor can intentionally sound together. Specify
each mapping once. Notes accept names such as `C5`, `Bb4`, `"F#4"` or a
frequency in Hz from 25 to 4000. Output paths must be new.

## Timing limits

* The WAV uses tick zero as its origin. `--speed 2` puts the notes at half
  their original times without transposing them. Each onset falls at the
  nearest sample to `48000 × tick / hz / speed`. The track lasts through
  the final observation or the end of the last 1.25-second note, whichever
  comes later. A silent scene produces no events.
* `--events FILE.jsonl` records the previous distinct observed tick, current
  tick, simulation rate, output sample, source IDs, pitch and tactile force
  if available. Identical observations at the same tick do not retrigger.
  A contact already active in the first observation sounds there with
  `previous_tick` set to `null`.
* `step` commands can span many physics ticks. A new contact first observed
  at tick 100 after a release at tick 80 could have begun anywhere in
  that interval. Brief contacts or releases between observations can go
  undetected. For timing at the simulation's tick resolution, record one
  tick per command or replay the same commands in one-tick increments,
  preserving target changes and checking the original command boundaries.
  A positive force threshold can delay onset further.
* Use one episode per file. A backwards tick, a change of scene or rate,
  missing readings and failed observations are rejected. For edited
  video, map event ticks through each edit separately. `--speed` assumes
  a single constant playback speed.

Run `python3 sim/robot/tests/sonify_test.py ./build/kx` for the real
gripper replay, pitch, timing and validation checks.
