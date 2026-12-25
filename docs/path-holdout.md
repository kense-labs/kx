# Cylindrical handling arm and return path

[path_holdout.py](../sim/robot/examples/path_holdout.py) produces a KX v1
workstation and an independent three-leg teaching sequence. The pedestal
rotates a two-post tower. A carriage runs vertically on the tower, a beam
slides radially through the carriage, and a three-hinge wrist orients an
offset tandem roller shoe. The two rollers, cast support and upper housing
are one rigid tool. The model represents transport of the shoe and does
not simulate roller spin. Every part is grey and the tool has no markers.

## Interface

- `machine(seed=0)` returns a fresh, unscored scene. There is no goal,
  checkpoint or demonstration in it. The graded rigid body is `tool`.
- `steps(seed=0)` returns three KX step commands in physical units. Each
  holds six simultaneous position targets for 300 ticks at 120 Hz. The
  first leg goes from home to A, the second goes to B, and the third
  returns to A. Returning restores all six original A targets.
- An integer seed from 0 through 2,147,483,647 sets the geometry, tool
  handedness, drive permutation, polarity, rates, symmetric limits,
  camera ordering and the teaching poses. Each drive accepts a normalized
  command multiplied by its own positive `high` limit. KX uses metres
  for the two slides and radians for the four hinges.

A teaching host can save depth scans at the end of each command and use
the measured tool positions and XYZW orientations for two ordered
checkpoints and a final goal. Both occurrences of A are intentional.
Check the final hold after B. For a depth-only task request 128 × 96
scans on the three fixed rays `v0`, `v1` and `v2` without RGB. The host
must keep the teaching commands, model, drive readings and evaluation
data out of the control input.

## Independent checks

Run the test from the repository root with a built KX executable.

```sh
python3 -B sim/robot/tests/path_holdout_test.py ./build/kx
shasum -a 256 sim/robot/examples/path_holdout.py
```

The [test](../sim/robot/tests/path_holdout_test.py) derives each endpoint
by forward kinematics from the generated arm. It builds an ordered
physical task using those analytic targets, leaving the original
generator unscored. At all three endpoints, KX requires a 60-step hold
within 30 mm and 0.08 rad, with linear and angular speed at most 0.05 m/s
and 0.1 rad/s. The test also compares the two measured A poses, probes
each joint at ±19% of its limit from rest and checks three cameras at
home and at each endpoint.

The initial run covered 32 independently selected seeds including both
seed limits, 384 signed probes and 384 depth images. Every leg completed
the hold by its 108th step. The largest endpoint residuals were 2.23 mm
and 0.00273 rad. The measured legs spanned 0.115–0.430 m and 0.285–0.694
rad. With ±2 mm noise and 5% dropout, the smallest tool footprint was
147 valid depth samples in one view. Only the offline coverage check
uses labels from the full replay. No control policy was run for these
mechanical and visibility checks.

The frozen generator SHA-256 is
`5a32493142c7550de2067782145f6c0d665434f9903bdd92bba2fe5d25870c43`.
