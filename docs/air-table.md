# Air table

[air_table.py](../sim/robot/examples/air_table.py) builds a zero-gravity
test chamber in the KX v1 format. A free orange body travels between four
frictionless walls. Its X and Z coordinates range approximately from −1 m
to +1 m. Its centre starts 0.26 m above the deck. The cyan **central spot**
has the acceptance radius of 45 mm. The larger dashed circle helps the
operator see the destination while the craft covers the spot.

Generate a scene from the repository root with KX already built. The following
commands save an external view, then run a thrust pulse and a coast interval.

```sh
work=$(mktemp -d build/air.XXXXXX)
python3 -B - > "$work/air.json" <<'PY'
import json, sys
sys.path.insert(0, "sim/robot/examples")
from air_table import machine
print(json.dumps(machine(rig=0, wiring=7, task=0)))
PY
./build/kx robot run "$work/air.json" --studio --capture "$work/air.png" </dev/null
printf '%s\n' '{"op":"step","ticks":17,"set":{"m0":1.8}}' \
  '{"op":"step","ticks":80,"set":{"m0":0}}' |
  ./build/kx robot run "$work/air.json" > "$work/coast.jsonl"
```

The last two observations have the same velocity. Setting all targets to
zero leaves the craft in motion. Braking requires thrust in the opposite
direction.

## Independent parameters

`machine(rig=0, wiring=0, task=0)` returns a new dictionary. Each seed must
be an integer from 0 through 2,147,483,647.

| Seed | Effect |
| --- | --- |
| `rig` | Mass from 1.05 to 1.16 kg, spherical bumper radius from 174 to 192 mm, two nonparallel bearings, and wall offset for the chosen radius |
| `wiring` | Permutation of the four signed directions among channels `m0` through `m3`. Zero keeps each opposing pair adjacent |
| `task` | Start and goal in opposite quadrants. A straight transfer from rest needs both thrust axes |

All four drives act on `payload`. Each accepts a nonnegative force up to
1.8 N and applies it through the centre of mass. Each bearing lies within
0.32 rad of its nominal X or Z direction, and the angle between bearings
stays within 0.44 rad of a right angle. A single channel delivers about
1.55–1.71 m/s² at full power. Net acceleration remains below 3 m/s² for
any combination. KX retains force setpoints between commands.

The destination requires the centre to stay inside a 45 mm sphere at no
more than 0.06 m/s for 60 consecutive ticks at 120 Hz. The base model has
no onboard sensors. A caller can add ranges, calibrated cameras or horizontal
impulses. For a top-down RGB-D scan use a ray attached to `floor` starting
at `[0, 3.65, 0]`, pointing along `[0, -1, 0]` with range 5 m. The floor
body origin is at the world origin. The craft has RGB `[245, 105, 25]`
and the target marks have RGB `[30, 214, 185]`. Marks are optical only.

## Physics and checks

The model approximates free planar motion by zero gravity, initial rest and
horizontal forces. The solver still integrates a three-dimensional rigid
body. A vertical or off-centre impulse can change altitude or attitude.
The spherical bumper reaches a wall before the smaller lower skirts.
With zero friction, the ideal normal reaction crosses the centre. Expect
small integration and impact errors at a finite step rate. The explicit
inertia approximates a balanced cylinder 0.33 m tall with the bumper
radius, so the overlapping shapes do not double-count material. No gas
flow, hover cushion or autonomous altitude control is simulated.

Run `python3 sim/robot/tests/air_table_test.py ./build/kx`. It checks
the visibility of both colours in an overhead sensor scan, compares
velocity with the impulse divided by mass, and checks tangential sliding
and normal stopping after oblique wall impacts. A separate white-box test
solves the force allocation from the model and applies equal-duration
acceleration and braking pulses. It validates physical reachability and
deterministic replay independently of any learned controller.
