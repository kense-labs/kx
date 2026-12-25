# Six-axis inspection arm

[unseen_pose.py](../sim/robot/examples/unseen_pose.py) builds a second
workstation for camera-based pose alignment. The generator has no dependency
on the controller. It was frozen before evaluating the controller on this
machine. Its SHA-256 is
`cfa996386774f64a6629206dc0a11032b1fedc0b6f207cac2476606080c183bf`.

## Mechanics

The rotating pedestal carries an inclined upper arm, a parallel-axis elbow
and a wrist with separate yaw, pitch and roll bearings. All six joints are
powered hinges. The tool and the three coloured spheres move under gravity.
Three fixed welds attach the individual 94 mm radius spheres to a three-spoke
tool. The centres lie 224 mm from the spindle and 388 mm apart. Rotation
about the spindle is visible at the spheres even when the tool centre hardly
moves.

`machine(seed=0)` returns a KX v1 dictionary. Use an integer seed from 0
through 2,147,483,647. It determines the upper arm and forearm geometry,
the permutation and polarity of the six motors, the target and the assignment
of views to `v0`, `v1` and `v2`. Each camera is attached to the fixed base.
The views look at the initial tool from the front, side and above. They
can partially occlude individual spheres. The marker colours are pure red,
green and blue. No other part uses these colours.

The terminal goal is computed by forward kinematics, composing the six
rotations about the home anchors from the tip back to the base. KX evaluates
the simulated `tool` origin and its XYZW orientation. It requires 60 consecutive
physics ticks within 35 mm and 0.09 rad, at speeds up to 0.05 m/s and
0.12 rad/s. Motor setpoints are in radians. A signed normalized command
is multiplied by the corresponding hinge's `high` limit.

## Independent checks

`angles(seed=0)` returns the physical angles used **only to verify
reachability**. Keep those values and the model out of the controller's
inputs. The following example moves directly to the known joint targets.
It does not test visual control.

```sh
work=$(mktemp -d build/inspection-arm.XXXXXX)
python3 -B - "$work" <<'PY'
import json, pathlib, sys
sys.path.insert(0, "sim/robot/examples")
from unseen_pose import machine, angles

out = pathlib.Path(sys.argv[1])
seed = 122200
(out / "arm.json").write_text(json.dumps(machine(seed)))
command = dict(op="step", ticks=160, set=angles(seed))
(out / "check.jsonl").write_text(json.dumps(command) + "\n")
PY
./build/kx robot run "$work/arm.json" --script "$work/check.jsonl" \
  --require-held --studio --capture "$work/goal.png" > "$work/physical.jsonl"
python3 -B sim/robot/tests/unseen_pose_test.py ./build/kx
```

The [test](../sim/robot/tests/unseen_pose_test.py) runs without a GPU.
It checks seeds 122200–122229 plus 0, 1, 17 and 2147483647. Every seed
is tested with the reference angles, three 128 × 96 RGB-D scans at each
endpoint and twelve single-axis probes. Each probe starts from reset,
commands one axis to ±18% of its limit and runs for 160 ticks. The
visibility criterion is at least 15 pixels per sphere in at least one
camera at each endpoint. Different spheres can use different cameras.
A second replay uses restricted observations with ±2 mm range noise,
5% dropout and the same seed.

In the initial check all 34 poses met the physical hold requirement by
tick 106. The maximum residuals at tick 160 were 1.46 mm and 0.00175 rad.
The smallest best-view count was 45 pixels with ideal scans and 42 with
dropout. The largest sphere displacement per probe ranged from 50.5
to 165.9 mm over 408 probes. These checks establish reachability and
visibility on this set. They do not estimate policy performance.
