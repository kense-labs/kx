# Indexer

[variable_holdout.py](../sim/robot/examples/variable_holdout.py) builds
a five-axis trunnion positioner. The longitudinal saddle, transverse
carriage and telescoping column translate the fork. Its horizontal hinge
tilts a rotary table. A second hinge turns the work around the table's
inclined spindle. The plate, foot and asymmetric valve casting constitute
one unmarked rigid body named `tool`. All surfaces use the same grey.
There are five powered position servos and no passive joints.

## Scenes and teaching routes

`KIND` is `indexer`. Each integer seed from 0 through 2,147,483,647
fixes the machine dimensions, casting, handedness, servo order and
polarity, travel limits, rates, view order and station poses.

| Function | Result |
| --- | --- |
| `machine(seed)` | A KX v1 model without a goal or checkpoints |
| `steps(seed)` | Three simultaneous setpoint commands for A → B → A |
| `steps(seed, variant=1)` | Three commands for C → D → A on the same machine |

Each command runs for 300 physical steps at 120 Hz. Each uses metres
on the slides and radians on the hinges. All limits are symmetric.
Multiply a normalized input by its own drive's positive upper limit.
Both routes end at exactly the same setpoints as the first A command.
The other three stations have different positions and orientations.

A teaching host can capture the pose of `tool` at the end of each command
and build ordered checks for the first two stops followed by a final
hold. Scan `v0`, `v1` and `v2` at 128 × 96 without RGB for the depth
references. Their origins are fixed on the bed. A blind evaluation
must withhold the model, seed, actuator parameters, teaching
commands and scoring data from its controller.

## Independent checks

```sh
python3 -B sim/robot/tests/variable_holdout_test.py ./build/kx
```

The [black-box test](../sim/robot/tests/variable_holdout_test.py) constructs
a separate scoring scene for each route. It computes the expected poses
by forward kinematics, including the arc followed by the tool origin
during tilt. At each stop, KX checks a continuous 60-step hold within
30 mm and 0.08 rad, with linear speed at most 0.05 m/s and angular
speed at most 0.1 rad/s. It also compares the three measured A poses,
checks pairwise separation of A, B, C and D, and tests each drive at
±19% of full travel from reset.

The initial check used the frozen KX build at
`build/retarget/kx-initial` on 24 seeds including the two endpoints.
All 48 routes met their physical tests and all 240 motor probes settled.
Every stop completed its hold within 116 steps. Among 576 depth scans
at home and at the three stops, the smallest tool footprint was 270
valid pixels under ±2 mm range noise and 5% dropout. The coverage check
uses labels only in a separate noiseless replay. No controller was
used in these checks.
