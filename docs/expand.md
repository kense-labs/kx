# Inspect every physics tick

`tools/robot_expand.py` takes a model or preset and a finite JSONL action
tape. It runs KX twice, once with the original commands and once with each
step split into single ticks. It checks the initial observation and every
original command response byte for byte, including scan arrays and line
endings. Both processes use the same observation mode and sensor options.

## Replay a recording

```sh
python3 tools/robot_expand.py gripper sim/robot/tasks/gripper.jsonl \
    --kx ./build/kx --out build/grip-ticks
python3 tools/robot_sonify.py build/grip-ticks/observations.jsonl \
    --pair finger1 piece C5 --pair piece tray G5 --out build/grip-ticks.wav
```

For a recorded agent episode, use its actual `model.json`, including any
change to the scene name. Pass `--reference` to check the fresh original
replay against a prior log as well. Use the options from the recording.
For example, a sensor-only run with 5 mm noise, 10% dropout and seed zero
can be checked with the following command.

```sh
python3 tools/robot_expand.py build/episode/model.json build/episode/actions.jsonl \
    --reference build/episode/observations.jsonl --out build/episode-sensors \
    --sensors-only --noise-mm 5 --dropout 0.1 --seed 0
```

To verify a full-state audit, use its `audit.jsonl` as the reference and
omit all sensor-only flags. The reference is checked independently on
every run. A missing, changed or extra byte fails verification. Without
a reference the comparison covers only the two fresh replays.

## Use the outputs

Choose a new directory for `--out`. Simulation state comes from KX in
both passes. The script applies each target update to the first split
tick and lets KX retain the target on subsequent ticks.

| File | Contents |
| --- | --- |
| `source.jsonl` | Original commands with LF endings and empty lines removed |
| `original.jsonl` | Fresh replay of the source tape |
| `actions.jsonl` | Replayable one-tick commands, retaining scans, observations, resets and any terminal quit |
| `observations.jsonl` | Initial state, every physics tick and all zero-time responses |
| `boundaries.jsonl` | Zero-based row numbers in `original` and `dense` outputs, plus the operation and expected tick |
| `summary.json` | Verified row counts, accumulated ticks, final tick, return status, byte count and both observation hashes |

Use the row mapping to find the state after a particular original command.
A scan or an observe can produce several rows at the same tick. A reset
returns to tick zero while the row index keeps increasing. The tick budget
includes all episodes. A final quit has no response and does not count
toward the response totals. Split episodes before [sonification](sonify.md)
if the tape includes resets.

For filming, the full-state rows provide the poses and contact lists of
dynamic bodies. Touch readings are available in both modes for declared
sensors. Sensor-only output excludes body poses and the task score.
The expansion resolves the first reported contact to one KX tick, about
8.33 ms at 120 Hz. It cannot recover contacts that begin and end inside a
single tick. Geometry can register before a nonzero force is available.

## Failure handling and limits

A verified replay exits 0 even if the robot missed its goal. Pass
`--require-held` to preserve the verified output and exit 3 if the goal
is unheld at the end. The full-state summary reports `goal_held` when a
goal is available. In sensor-only mode this field stays null. The strict
flag passes through KX's exit status in either mode.

Invalid inputs, output collisions, excessive output, inconsistent ticks,
unexpected termination, missing records and comparisons that fail exit 2.
Check `summary.json` for `verified` before consuming a recording. The
script stages data in a temporary directory while verifying both passes
and writes the summary last.

The default budgets are 4,096 source actions, 24,000 physics ticks,
256 MiB of combined JSONL files and 60 seconds for both replays. Change
them with `--max-actions`, `--max-ticks`, `--max-bytes` and `--timeout`.
Each command may have at most 16,384 bytes and each observation 1 MiB.
Output is processed a line at a time. The Python CLI reuses the POSIX
process handling and sensor checks in `tools/robot_agent.py`.

Run `python3 sim/robot/tests/expand_test.py ./build/kx` for replay checks
with a falling block, dense contact audio, noisy RGB-D, resets and damaged
simulator output.
