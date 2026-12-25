# Unmarked C-frame inspection gauge

[blind_tool.py](../sim/robot/examples/blind_tool.py) attaches an asymmetric
gauging head to the existing [six-axis inspection arm](unseen-pose.md). Its
open frame, fixed anvil, stepped plunger, offset spindle and diagonal brace
are physical boxes and cylinders. The rigid assembly has no markers or
spheres. It represents a gauge in a fixed measuring configuration. The
jaws have no actuator and the model does not simulate a measurement cycle.

`machine(seed=0)` returns a KX v1 scene. Integer seeds from 0 to
2,147,483,647 choose the arm and its task. A separate pseudorandom stream
selects the gauge dimensions, its mounting twist and the rear housing.
The head spans roughly 0.41 to 0.45 m along its local measuring axis.
It has a single rigid weld to the graded spindle. All surfaces share the
same grey RGB value. The scene keeps the gravity, six hinge drives, fixed
camera rays and goal of the underlying machine. KX checks the spindle
position, orientation, speed and angular speed against 35 mm, 0.09 rad,
0.05 m/s and 0.12 rad/s for 60 consecutive steps.

## Optical inputs

Request 128 × 96 scans at `v0`, `v1` and `v2`. Omit `rgb`. Use
`--sensors-only` to remove body labels and camera extrinsics. The restricted
protocol also carries drive readings, so a depth-only host should forward
only the permitted timing and scan fields. Keep the model, seed, audit and
`angles(seed)` private. The latter returns the underlying hinge targets in
radians for reachability checks.

KX accepts `visual_only` on static geometry, including the two base trim
pieces here. That flag disables mechanical contact while retaining optical
visibility. The moving arm, spindle and gauge remain physical. The scans
include their real occlusions.

## Independent checks

```sh
python3 -B sim/robot/tests/blind_tool_test.py ./build/kx
shasum -a 256 sim/robot/examples/blind_tool.py sim/robot/examples/unseen_pose.py
```

The [test](../sim/robot/tests/blind_tool_test.py) uses only the physics engine,
the known reachability targets and six pairs of single-axis probes. It
compares ideal and restricted depth scans at home and after 160 ticks. An
offline scorer uses the ideal scan's labels to count valid gauge pixels
in the restricted scan under ±2 mm noise and 5% dropout. The test checks
that each view covers at least 35 head pixels, at least one view covers
130 or more, and the head stays clear of the image border.

In the initial hardware-independent simulation check, 32 distinct heads
passed, along with 384 single-axis probes and 192 endpoint views. The
smallest coverage in any view was 105 valid head pixels. All 32 goals met
the hold requirement by tick 123. These are mechanical and optical checks.
No depth controller was used to design the family or establish these figures.

The frozen generator SHA-256 is
`b09776efb53b744f2250cd35cbdbaa7b9cdd6e15105b0e2b217e136dd7ccd256`.
It uses the original arm generator with SHA-256
`cfa996386774f64a6629206dc0a11032b1fedc0b6f207cac2476606080c183bf`.
