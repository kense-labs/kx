# Running a URDF mechanism in KX

[import_urdf.py](../tools/import_urdf.py) converts a local collision model to a [KX v1 scene](robot.md). It uses Python 3.8+ and the standard library. KX creates the rigid bodies, applies motor commands and advances the simulation in K. The converter opens no network connections and needs neither ROS nor a display.

## Try the inspection head

From the repository root, build the CLI and import the [five-link example](../sim/robot/examples/inspection.urdf). The pedestal stays fixed. The first command swivels the post by 0.4 rad, raises the carriage by 0.25 m and spins the head at 2.5 rad/s. The probe is welded to the head.

```sh
make robot
out=$(mktemp -d build/inspection.XXXXXX)
python3 tools/import_urdf.py sim/robot/examples/inspection.urdf -o "$out/model.json"
./build/kx robot describe "$out/model.json"
./build/kx robot run "$out/model.json" --record "$out/actions.jsonl" > "$out/states.jsonl" <<'JSONL'
{"op":"step","ticks":240,"set":{"swivel":0.4,"lift":0.25,"spindle":2.5}}
JSONL
./build/kx robot run "$out/model.json" --script "$out/actions.jsonl" > "$out/replay.jsonl"
cmp "$out/states.jsonl" "$out/replay.jsonl"
```

The first observation shows the zero pose. Read the second observation's `drives` for measured angle, translation and spin rate after two simulated seconds. With a GPU, append `--view` to the replay command to watch the motion. Replays are tested on the same host and executable.

Omit `-o` for JSON on stdout. An existing destination, invalid XML or unsupported model produces an error on stderr and exit code 2. The converter frames the zero pose with `eye` and `look` when the camera fits within KX bounds. It adds no floor, goals, rays or tasks. Add these to the resulting JSON as needed.

## Try the tilted turntable

The [turntable](../sim/robot/examples/tilted.urdf) uses three bodies. Its rotor has five collision shapes, a tilted joint and an offset center of mass. Its optical barrel travels along a guide. Run the following commands to turn the mechanism by 0.55 rad and extend the barrel by 0.08 m.

```sh
out=$(mktemp -d build/tilted.XXXXXX)
python3 tools/import_urdf.py sim/robot/examples/tilted.urdf --cylinder-hull -o "$out/model.json"
./build/kx robot describe "$out/model.json"
./build/kx robot run "$out/model.json" --record "$out/actions.jsonl" > "$out/states.jsonl" <<'JSONL'
{"op":"step","ticks":240,"set":{"turn":0.55,"focus":0.08}}
JSONL
./build/kx robot run "$out/model.json" --script "$out/actions.jsonl" > "$out/replay.jsonl"
cmp "$out/states.jsonl" "$out/replay.jsonl"
```

To save a GPU preview, add `--capture "$out/end.png"` to the replay. Warnings on stderr identify two choices in this example. The collision cylinders use convex hulls, and the preview applies the visual colors to collision geometry. The guide and barrel share space as a telescoping assembly. Their direct joint suppresses contacts between them.

## Coordinate frames and geometry

- Input is a single UTF-8 URDF 1.0 document up to 1 MiB. Use a connected tree of at most 64 joints. Name the robot, each link and each joint with 1–32 ASCII letters, digits, underscores or hyphens. Link IDs and joint IDs must be unique in their respective sets.
- [REP 103](https://github.com/ros-infrastructure/rep/blob/master/rep-0103.rst) forward, left and up map to KX −Z, −X and +Y. A point `(x, y, z)` becomes `(-y, z, -x)`. Origins take fixed-axis roll, pitch and yaw in radians. The importer composes parent frames and `Rz(yaw) Ry(pitch) Rx(roll)` at zero travel. Joint anchors and axes are in initial world coordinates. Position components must fit within ±1000 m.
- Each link has 1–16 `collision` elements, up to 256 across the model. Each collision contains one box, sphere or explicitly enabled cylinder. Box side lengths and cylinder lengths must be 0.04–200 m. Radii must be 0.02–20 m.
- KX body positions are at the single shape center or the volume-weighted centroid of all shapes. A compound body uses local `shapes` records and keeps one link ID. Its shapes share the same body, mass and color. The importer creates no extra joints. Body and local shape rotations use `quat` in x, y, z, w order. For compatibility, quarter turns within 10⁻⁸ rad use exact axis permutations. Axis-aligned boxes bake their orientation into half extents where possible. An absent quaternion denotes identity.
- `--cylinder-hull` opts into 32-sided convex hulls for cylinder collisions. URDF's local +Z cylinder axis maps to local KX +Y. The simulator adjusts density for the inscribed polygon's area to preserve mass. Contact and density-derived inertia can differ slightly from a smooth cylinder. Without this flag a cylinder collision is an error.
- Each `visual` needs one box, sphere, cylinder or mesh. The importer reads inline and named material colors and selects the first available RGB triplet per link, rounded to 8 bits. KX draws collision shapes. The tool warns about replacing visual geometry and poses, conflicting colors, ignored opacity and skipped textures. Mesh and texture references are never opened. Unknown material names and mesh **collisions** fail import.

## Mass and inertia

A root without `inertial` is fixed by convention. Giving it a mass makes it free to move under gravity. All other links require `inertial` with a mass in kg, including welded children.

- For uniform density, mass is divided by total collision volume. The range is 0.1–10,000 kg/m³. Overlapping volumes count once per shape. When a tensor is omitted, the inertial origin must equal the volume centroid within 10⁻⁸ m. The default inertial origin is the link origin.
- Supply all six tensor entries about the center of mass to model an offset mass or nonuniform density. The importer rotates the tensor into body coordinates and preserves the local center offset in `inertial.center`. The `products` array stores the matrix entries xy, xz and yz directly. The custom mass range is 10⁻⁶–10⁶ kg. The largest diagonal entry must lie in 10⁻⁹–10⁹ kg·m². The tensor must be positive definite and satisfy the principal moment triangle inequalities. The importer rejects ill-conditioned tensors with a determinant below 10⁻⁷ after dividing by the largest diagonal.
- Uniform boxes and spheres retain the simpler `density` representation when the tensor agrees within relative tolerance 10⁻⁵ or absolute tolerance 10⁻¹⁰ kg·m². This check includes parallel-axis contributions of the individual shapes. Explicit tensors for cylinders always take precedence over hull-derived inertia.

## Joints

Following the [URDF joint parser](https://github.com/ros/urdfdom/blob/master/urdf_parser/src/joint.cpp), the default motion axis is joint-local +X. A supplied nonzero axis is normalized. Every moving joint needs a `limit` with positive `effort` (0.001–100,000 N or N·m) and `velocity` (0.001–80 m/s or rad/s). Bounded intervals must include zero and have positive width. Omitted bounds on a bounded joint default to zero.

| URDF joint | KX drive | Controller input | Bounds |
|---|---|---|---|
| `fixed` | `weld` | None | No axis or limits |
| `revolute` | `hinge` | Angle in radians | Within ±π |
| `prismatic` | `slide` | Displacement in metres | Within ±100 |
| `continuous` | `spin` | Angular velocity in rad/s | ±velocity, no position bounds |

Unsupported elements and attributes cause an error. These include mesh collisions, mimic joints, damping, transmissions, extensions and XML DTDs. KX supplies its own contact and servo behavior. Review geometry for initial overlap in the resulting model before running a task.

## Regression checks

```sh
python3 sim/robot/tests/import_urdf_test.py ./build/kx
```

The test validates the generated scene with KX, runs all four joint types, checks measured masses and motion, replays the recording and exercises reordered frame hierarchies and invalid input. It checks the tilted turntable’s axes, compound geometry, cylinder center, inertia, reset and visual warnings. It also runs the independent [loaded rover controller](../sim/robot/examples/park.py) against the built-in rover, including sensor loss and an intentionally tight error threshold.
