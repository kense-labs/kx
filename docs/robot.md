# KX Robot Use

Run a local agent against the same Box3D rigid bodies that KX renders. The K executable accepts JSON Lines over pipes. It has no hardware drivers, remote server, model credentials or external inference dependency. Both the engine and the agent can be run offline once dependencies are installed.

## First run

Use K 0.9.0, Make, a native C/C++ compiler and CMake. The locked physics and graphics packages are built locally. Python 3 is used by the examples and black-box tests. The default simulation opens no window or GPU device. Images and the interactive viewer require a working SDL3 GPU backend.

```sh
k install --locked
make robot
./build/kx robot list
./build/kx robot describe gantry
./build/kx robot demo gantry --require-success
./build/kx robot demo gantry --view
make robot-test
make robot-render-test
```

The executable embeds 34 models and their demonstrations. Run `make robot` after editing the built-ins, or pass a path to test a new model immediately. With K tasks, `k task robot -- demo arm` runs the same demo. For a coding agent use the repository's [kx-robot-use Skill](../.agents/skills/kx-robot-use/SKILL.md).

| Model | Mechanism | Objective | Useful feedback |
|---|---|---|---|
| [rover](../sim/robot/scenes/rover.json) | Two motors, a skid and a sensor mount | Stop in front of the wall | Front and oblique ranges, wheel speed |
| [arm](../sim/robot/scenes/arm.json) | Two revolute servos and a welded tool | Hold the tool at a point | Joint angle, torque and tool pose |
| [gantry](../sim/robot/scenes/gantry.json) | Two linear servos and a vacuum cup | Carry the parcel over the barrier and release it | Gap, attachment and floor contact |
| [conveyor](../sim/robot/scenes/conveyor.json) | Moving surface and a linear pusher | Sort a crate into a side bay | Gate beam, ram extension and crate contacts |
| [quadruped](../sim/robot/scenes/quadruped.json) | Eight rotary servos on four legs | Rise and hold a stance | Ground clearance, foot contacts and torque |
| [printer](printer.md) | Sliding door, movable side probe and three-axis vacuum gantry | Take a part through the door, place it on the tray, close the door | Ordered checkpoints, side profile, cup range and contacts |
| [gripper](gripper.md) | Two sliding fingers and a yaw joint | Lift, rotate and release a box over a barrier | Depth, gap and finger forces |
| [righting](righting.md) | Tilting wrist above an inclined bed | Straighten a leaning part while suspended | Top plane, palm range and finger loads |
| [printer_cell](printer-cell.md) | Tilting gripper, chamber and moving door | Lift, right, transfer, place and close | Seven stages, optical path check and independent playback |
| [walker](walker.md) | Eight servos, four fixed foot pads | Walk 1.5 m and stop | Diagonal support pairs, tilt, speed and slip |
| [drone](../sim/robot/scenes/drone.json) | Four forces applied at local offsets | Hold altitude for one second | Range to the floor and vertical velocity |
| [dual_arm](dual-arm.md) | A friction gripper and an independent two-joint camera arm | Detect rotation in the grasp, straighten the part and correct its path out of the print cell | Paired palm ranges, underside scans, finger loads and continuous contact checks |
| [keys](rhythm.md) | Eight independent plungers and hinged keys | Learn wiring and timing for a 77-note piece | Physical switch edges and tempo feedback |
| [press](keyboard.md) | Eight rocker arms and sliding dies | Execute a 56-stroke cycle | Switch timing, release and repeated strokes |
| [chimes](chimes.md) | Four swinging hammers | Play 18 strikes on fixed tubes | Timed contact and separation |
| [plate](motion-rigs.md) | Two-axis gimbal | Roll a ball to a target | Contact, friction and tilt |
| [crane](motion-rigs.md) | Bridge and carriage | Move a suspended load without residual swing | Passive joints and an unannounced impulse |
| [air](air-table.md) | Floating body | Steer and brake using four one-way thrusters | Momentum and oblique axes |
| [xy](servo-rigs.md) | Two linear stages | Position a tool | Slide friction and travel |
| [fivebar](servo-rigs.md) | Parallel linkage | Position the wrist | Closed-chain motion |
| [spherical](novel-rig.md) | Spherical linkage | Aim a pointer | Two motors, three free bearings |
| [roller](speed-rig.md) | Friction wheel stages | Move and stop a tool | Traction and suspension |
| [transfer](transfer.md) | Interchangeable planar drives and a gripper | Infer a joint model, lift and land a part | Encoders, dual range tags and load audit |
| [fit](socket-tray.md) | Rewired arm, two depth cameras and a four-sided socket | Estimate socket pose, rotate the workpiece and lower it without touching the walls | Position, orientation, finger and tray contact |
| [grip](grip.md) | Two fingers and an overhead camera at a variable pose | Infer grip effort from slip and set a part down before releasing | Calibrated depth, wrist load, five stages and per-finger load limits |
| [weigh](weigh.md) | A two-finger gripper with a wrist force/torque sensor | Weigh two parts in the air and stand each on its assigned light or heavy pad | Unlabelled depth scans, finger contact, wrist force and eight checkpoints |
| [plotter](panel.md) | Two horizontal slides and a stylus | Press coloured keys in order | RGB-D, encoders and contact |
| [polar](panel.md) | Turret, telescoping guide and a stylus | Calibrate the coupled motion and play the sequence | RGB-D, learned motor model and contact |
| [scara](panel.md) | Two rotary joints and a vertical slide | Learn the arm response and press each key | RGB-D, visual feedback and contact |
| [skew](skew.md) | Two nonperpendicular slides and a stylus | Identify the coupled slide directions | RGB-D and joint positions |
| [compass](compass.md) | A sliding pivot and a fixed-length swing arm | Learn the arc and compensate with the slide | RGB-D, joint angle, displacement and contact |
| [route](route.md) | Calibrated stylus, two free pucks and a displaced post | Follow press and push instructions, replan and return home | RGB-D, tactile contact, per-tick pair history |
| [watch](watch.md) | Moving post, free puck and a calibrated arm | Pause mid-push, reacquire the post and replan | Cropped RGB-D, contact-triggered impulses |
| [belt_cell](belt-policy.md) | Constant-speed belt, three parts and a side pusher | Choose one part by colour or position and divert it | RGB-D tracking, return-stroke contact checks |

Try the [unified policy](robot-use.md) on any of the seven visual mechanisms. The plate, crane and air demos use fixed commands. Run the [feedback policy](motion.md) to learn the response from live measurements. See [drive delay, passive joints and contact caching](delay.md) for physics options.

Use `python3 tools/robot_task.py scara 'push the blue puck to the green target' --post bumped --out build/my-route` to try a live instruction. See [motor calibration](calibrate.md), [non-colliding visual markers](visual-only.md), [contact windows and counts](contact-pairs.md) and [per-tick replay](expand.md).

[Discovery](discovery.md) probes anonymous drives on all five tables. It runs by default on `skew` and `compass` without a saved model. The original `plotter`, `polar` and `scara` still default to frozen calibration at rig 0. To reverse all three motor directions and validate previous experience, use `--discover --wiring 7 --load FIRST/experience.json`. Run `python3 tools/robot_decisions.py EPISODE` to [reproduce the decisions](decisions.md) from sensor records without starting KX.

For [depth-only vision](depth-table.md), use `--depth` with left, right, nearest or farthest references. The table policy still reads encoders and contact. Positive [`--variant` and `--paint` seeds](workshop.md) enable this mode automatically. The former varies shapes, layout and colours. The latter changes colours alone.

To [teach a new name](teaching.md), pass `tools/robot_teach.py` two contrasting `--example` recordings of the same press and push sequence. It reads only `observations.jsonl` from each. Inspect `questions` and use `--feedback 'step 2 target should be nearest'` to correct a choice. Once `ready` is true, run the exact name with `robot_task.py` and `--lesson FILE`. An optional `--expect` supplies the evaluator with a separate spatial instruction. The policy receives only the learned program. Lessons cover up to eight table operations.

Use [cross-episode practice](practice.md) to keep a motor calibration after a failed attempt. The panel policy operates all five mechanisms. Each round runs a new simulator and policy process. The [forbidden contact check](avoid-contact.md) invalidates a stage as soon as the tip touches a wrong key at a physical tick boundary. Use [contact sonification](sonify.md) to turn recorded key hits into sound.

```sh
out=$(mktemp -d build/practice.XXXXXX)
python3 tools/robot_practice.py polar --out "$out/run" --noise-mm 5 --dropout .1 \
    -- python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

To save selected GPU frames, use [studio capture and frame ranges](studio.md). For example, `--frames NEW_DIR --fps 24 --frame-range 48 71` renders the third second while the simulator still runs the entire job.

## Operate from sensors

The [two-arm print cell](dual-arm.md) adds an inspection arm to the [single-gripper task](printer-cell.md). Compare the fixed demonstration with a controller that reads the sensors on each run. The commands below work without a GPU.

```sh
./build/kx robot demo dual_arm --require-held
python3 sim/robot/examples/dual_arm.py --seed 42 --noise-mm 2 --dropout .05
python3 sim/robot/examples/dual_arm.py --impulse 0
python3 sim/robot/examples/evaluate_grasp.py dual_arm --episodes 10 --seed 0
```

The [default model](../sim/robot/scenes/dual_arm.json) applies opposite 0.5 N·s impulses at the two ends of the suspended part at tick 1410. The pair produces a turning impulse with zero net linear impulse. The [controller](../sim/robot/examples/dual_arm.py) checks the difference between two palm ranges. When the difference indicates slip, the second arm looks up at the lower face. It can try one lower viewpoint if the first scan is incomplete. It stops the transfer if neither view is usable. A second measurement after turning the wrist verifies the correction and sets the horizontal offset for crossing and placement. Only the two fingers support the part during inspection. With `--impulse 0`, the nominal grasp stays aligned and the camera arm remains parked.

The setup assumes a known rectangular part, calibrated sensors and rotation about one horizontal axis. The seeded experiment varies the bed pose, part position, disturbance and range errors. The default range error in this script is ±2 mm with 5% dropout. Use `--impulse` in [−1, 1] N·s to override the signed impulse per end. The [tests](../sim/robot/tests/dual_arm_test.py) cover both directions, occlusion, reinspection and replay from saved sensor observations alone.

### Sensor observations and evaluation

Use `--sensors-only` on `run` or `demo` for control. The reply keeps the protocol header, drive encoders and efforts, suction attachment, configured touch, inertial and wrist sensors, and range measurements. It withholds rigid-body state, contact identities, task progress, impulses and goal scoring. A ray contains only `distance`. A scan contains `ray`, `width`, `height`, `fov_y`, `aspect`, `distances` and optionally `rgb`. Missed or dropped measurements are JSON null. There are no object labels or world camera poses. The first mounted camera is the default for rendering in this mode. An image request without any camera fails. The mode filters observations inside a local process. A separate process with access to the model can still read ground truth.

- `--noise-mm A` adds a uniform error in [−A, A] millimetres to each returned range, clipped to the interval from zero to the sensor range. A is 0–1000. `--dropout P` discards a return with probability P in [0, 1]. Both default to zero. `--seed N` accepts an integer from 0 through 2147483647, default zero. These flags require `--sensors-only`. Noise affects depth and scalar ranges. Dropout masks both distance and any corresponding colour sample.
- A beam is sampled by seed, sensor index, physical tick and normalized pixel centre. Repeating a scan, changing command grouping or capturing RGB does not change the sample. Advance time or move to reacquire. Reset restores the same noise sequence.
- A model can list 1–128 distinct rigid body names in `tactile`. Each `touch[name]` exposes `contact` and compressive `force` in newtons. The solver estimates force from the sum of nonnegative normal impulses on touching shape pairs during the final substep (1/480 s by default), divided by the substep duration. It excludes shear. A newly arrived pair can report `contact:true` and `force:0` before the solver has applied a normal impulse. See [contact checks](#ordered-checkpoints) for the geometry test.
- Record the policy commands and restricted observations. Replay with identical options to compare the sensor stream. Then omit the sensor options and add `--require-held` to check the task in a separate world. The [Python helper](../sim/robot/examples/sensor_session.py) implements this sequence.

The [batch evaluator](../sim/robot/examples/evaluate_grasp.py) accepts `gripper`, `righting`, `printer_cell` and `dual_arm`. Starting at `--seed`, it compares each policy with the corresponding [fixed recording](../sim/robot/tasks) in fresh copies of the same model. Use `--out` with a new directory or read the generated path from `directory`. Inspect `results.json` for individual trials, including failure reasons, and `summary.json` for `solved`, `fixed_solved`, replay counts and maximum errors among successes. For successful two-arm trials that required inspection, the evaluator also counts successes with both corrections disabled and with wrist rotation alone. These counts use `inspections` as their denominator. A batch with unsolved trials returns 3.

| Controller | Sensor experiment |
|---|---|
| [blind_unload.py](../sim/robot/examples/blind_unload.py) | [Vacuum pickup](blind-unload.md) using two side scans, cap depth and cup touch. Run its own batch with `--episodes 40 --seed 42`. |
| [grasp.py](../sim/robot/examples/grasp.py) | Estimate a horizontal rectangle's centre and yaw from depth. |
| [righting.py](../sim/robot/examples/righting.py) | Estimate a leaning part's top plane and right it during the lift. |
| [printer_cell.py](../sim/robot/examples/printer_cell.py) | Add door travel, an optical clearance check and closure to the lift. |
| [dual_arm.py](../sim/robot/examples/dual_arm.py) | Inspect and correct the disturbed load before crossing the doorway. |
| [weigh.py](../sim/robot/examples/weigh.py) | Generate two loads, run the [sorting policy](../sim/robot/examples/weigh_policy.py) and compare estimated mass and placement against a separate replay. |

### Transfer a grasp across machines

With an unused output folder run `python3 tools/robot_transfer.py scara near --wiring 7 --socket 17 --out build/fit-run`. Reconstruct the commands offline with `python3 tools/robot_grip_decisions.py --transfer build/fit-run`. The [adaptive motion controller](transfer.md) receives the original gripper observations plus two unknown drive channels and the readings of two range tags. Supply `--load build/fit-run/experience.json` on the next run to test, remap or reject the calibration. The [four mechanisms](transfer-rigs.md) share the same vertical wrist and finger design.

### Adjust a grasp from touch

Run `python3 tools/robot_grip.py far --family spool --condition slick --out build/grip-run` with an unused directory. The [controller](../sim/robot/examples/grip_policy.py) receives the destination, control mode and motor cap. It estimates the [camera pose](grip-vision.md), measures slip at 4 N per finger and repeats the lift if needed. The [independent audit](load-limits.md) rejects overload, a dropped part and a regrasp after placement. Verify the decisions with `python3 tools/robot_grip_decisions.py build/grip-run`. Use `--mode light` and `--mode firm` in separate directories for fixed-effort comparisons.

### Weigh and sort two parts

The [weighing task](weigh.md) uses the [same two-finger mechanism](gripper.md) for both pickups. Compare the fixed tape, a randomized workcell and a separate policy process on the original model.

```sh
./build/kx robot demo weigh --require-held
python3 sim/robot/examples/weigh.py --seed 42 --noise-mm 2 --dropout .05
out=$(mktemp -d build/policy.XXXXXX)
python3 tools/robot_agent.py weigh --kx ./build/kx --out "$out/run" \
    --seed 42 --noise-mm 2 --dropout .05 -- python3 sim/robot/examples/weigh_policy.py
```

The policy scans each pickup lane from two positions, checks the top face with a palm range and lifts by friction. It takes the median of seven settled wrist readings with an empty gripper and again with each part suspended. The change in upward force divided by 9.81 gives mass in kg. The 1 kg threshold selects the pad row. Pickup order selects the column. Before lowering the part, the policy measures how far it slipped between the fingers and adjusts the release height. It stops if the mass estimate differs from the threshold by less than 0.02 kg or the readings are unstable. It assumes the fixture geometry, camera calibration and gravity are known.

Each part must pass four checkpoints in order. The part must be pinched on the plate, weighed in the air, carried to the selected pad and placed upright. Only the two fingers may support it from the weighing checkpoint through arrival above the pad. Both placements must hold during the final 90 ticks. In the [preset](../sim/robot/scenes/weigh.json), `goal.up` and each placement checkpoint's `up` point along [0, 1, 0]. Each part may tilt at most 0.055 rad and spin at most 0.1 rad/s, with no prescribed yaw.

KX checks physical contact, position, tilt and motion. The [Python experiment](../sim/robot/examples/weigh.py) also reports mass errors in `summary.json`. Its `--seed` changes the generated parts and range samples. The process runner's `--seed` changes range samples on a fixed model.

Use the [weighing evaluator](../sim/robot/tests/evaluate_weigh.py) for separate trials with the five standard part families (`stock`), two sets of four additional compound shapes (`unseen` and `holdout`) or identical shapes with exchanged masses (`twins`). For example, `python3 sim/robot/tests/evaluate_weigh.py twins --episodes 1 --seed 0` runs two jobs and tries each recorded tape in the other world. Compare `successes` with `swapped_tape_successes`. The evaluator defaults to ±5 mm range error and 10% dropout.

### Evaluate a local policy process

The [process runner](../tools/robot_agent.py) accepts a preset or model file with a goal. Use a new `--out` directory and put the policy command after `--`. On macOS or Linux, the policy reads an initial sensor-only JSON line from stdin, then flushes one `step` or `scan` to stdout per observation. Send diagnostics to stderr. After reading the last observation, write `{"op":"done"}`, flush and exit with status 0. The runner rejects `observe`, `reset`, `quit` and extra output. Only run trusted programs. They inherit local file and environment access, including access to the model snapshot.

By default the budget is 4,096 actions, 24,000 ticks, 16,384 bytes per policy reply and 60 wall seconds including verification. After control, the runner replays `actions.jsonl` in a fresh world and compares `replay.jsonl` with `observations.jsonl` byte for byte. A second replay writes full observations to `audit.jsonl` and checks `--require-held`. Exit 0 requires both checks. Setup or model errors return 2. Policy, replay and final hold failures return 3. Read `summary.json` for `phase`, `error`, `replay_identical` and the result. See the [process protocol and limits](robot-agent.md) for details.

### Six-axis joint force and torque

Add `"wrench_sensors":[{"id":"wrist","drive":"yaw"}]` at the top level. Both observation modes report `wrench.wrist.valid`, `force` in newtons and `torque` in N·m. The force acts on body `b` at its joint anchor, and the torque is about that anchor. The optional XYZW unit quaternion `quat` maps sensor axes to body `b` axes. They coincide by default. A level wrist supporting a load reads positive Y force. Finger `touch` reports normal gripping force separately.

The reading uses the final solver substep (1/480 s by default). At tick zero, immediately after reset, while a suction joint is detached or when the rotational basis is singular, both vectors are zero with `valid:false`. Wait until the gripper alone supports a stationary load before weighing. Fast motion and other supports change the reaction. See [calibration and solver limits](wrench.md) and run `python3 sim/robot/tests/wrench_test.py ./build/kx`.

### Six-axis IMU

Add a top-level array such as `"imus":[{"id":"nav","link":"frame","pos":[0,0,0],"quat":[0,0,0,1]}]`. Both full and restricted observations report `imu.nav.valid`, `gyro` in rad/s and `specific_force` in m/s². Both vectors use sensor axes. A level, stationary sensor measures +9.81 along Y under default gravity. A freely falling sensor at the centre of mass measures approximately zero. An offset mount also measures tangential and centripetal acceleration.

At tick zero and immediately after reset, the vectors are zero and `valid` is false. Each physical tick updates the sample. A long command returns only the final tick's sample. To capture a one-tick impact, request `ticks:1` around the event. Calling `observe` or `scan` preserves the sample. Range noise and dropout leave the ideal IMU unchanged.

```sh
python3 sim/robot/examples/inertial.py --seed 40 --noise-mm 2 --dropout .05
python3 sim/robot/tests/imu_test.py ./build/kx
python3 sim/robot/tests/inertial_test.py ./build/kx
```

The [inertial flight example](imu.md) instruments the drone and estimates its state from the IMU and ranges to a calibrated floor and two walls. It compares recovery after three impulses with fixed thrust. The four parallel forces control tilt and lift but cannot independently command yaw.

## Run an ordered task

The [printer example](printer.md) drives a sliding door, a movable side probe and a vacuum gantry. The controller fits the part position from a labelled side scan, aligns the cup and checks a downward scan before descending. It verifies contact, attachment, passage, release and closure. The example can run without a GPU.

```sh
out=$(mktemp -d build/inspection.XXXXXX)
python3 sim/robot/examples/unload.py --dx .14 --dz -.10 --out "$out/offset"
./build/kx robot run "$out/offset/model.json" --script "$out/offset/actions.jsonl" --require-held
./build/kx robot demo printer --require-held --follow-scan --frames "$out/views"
```

The last command uses a GPU. Compare the side and downward views with the matching scan objects in the replies. `--follow-scan` renders each scan through the requested sensor and returns to the default viewpoint on the next ordinary command. It requires `--frames` without `--fps`. With separate action and observation pipes, wait for the response before opening the PNG. Images start at index zero for the initial observation.

### Ordered checkpoints

Models with a final goal may define a top-level `checkpoints` array of 1–16 entries. Each has a unique `id` and the same fields as a goal. A step counts toward a checkpoint only if all its predicates are true together. Optional fields can require simultaneous physical contact with one body (`"contact":"tray"`) or 1–16 distinct other bodies (`"contact":["finger1","finger2"]`), a live suction attachment (`attached`, the drive ID) or release from all suction drives (`released:true`). Attachment and release are mutually exclusive.

At tick zero, including just after reset, contact lists are empty and touch sensors report no load. After a physics tick, KX asks Box3D for nearby shapes using an expanded axis-aligned bounding box. It then measures the actual shape separation at the current poses. The maximum accepted gap is 0.1 mm. This includes newly arrived pairs even if the solver has yet to report a contact manifold. It excludes self-contact, pairs of static bodies and bodies directly connected by a live joint.

Body contact lists, touch sensors, suction acquisition and checkpoint contacts share this geometry test. For a live suction weld, use the drive's `attached` flag. Checks at 120 Hz can miss a separation that begins and ends between two physical ticks.

```json
{"id":"placed","link":"workpiece","point":[1,0.52,0.35],"radius":0.08,"max_speed":0.05,"hold":30,"released":true,"contact":"tray","maintain":true}
```

Only one checkpoint accumulates a hold at a time. The next checkpoint or final goal becomes eligible on the following tick. A missed tick clears the active count. Completed checkpoints keep their completion times. A checkpoint marked `maintain:true` must also be satisfied during every tick counted toward the final goal. Losing it resets the final hold. An earlier completion stays visible through `goal.success` unless an extra press invalidates a [timed score](switches.md). Use `--require-held` to test terminal success. Reset clears all progress.

Observations add `passed` and an ordered `checkpoints` array with `id`, `link`, `held`, `hold`, `completed_at` and `satisfied`. The last field reports the live physical condition even for future or completed stages. Only `completed_at >= 0` indicates that a stage counted in order. The external camera marks the active point. Onboard views omit that marker.

To check a grasp across several stages, the [two-arm model](../sim/robot/scenes/dual_arm.json) includes these fields on its `raised` checkpoint.

```json
{"contact":["finger1","finger2"],"exclusive":true,"contact_until":"through"}
```

- Both optional fields require `contact`. With `exclusive:true`, the named bodies must be the entire set touching the checkpoint link. Otherwise additional contacts are allowed. Multiple colliders on the same body count as one body.
- `contact_until` names a later checkpoint. Once `raised` completes, the engine checks its contact set at every 120 Hz tick through the last qualifying tick of `through`, including ticks inside a long step. This extends only the contact rule. The gripper can change position and orientation in transit.
- A loss or an extra forbidden contact latches the first violating tick in `contact_lost_at`, initially −1. The current stage cannot finish until `reset`, even if the grasp is restored and `satisfied` becomes true. Full observations report the deadline and violation on the originating checkpoint. The plan report also records losses. After `through` completes, this rule permits release on the next tick.

## Plan a motion

The planner searches through real simulations. It receives a model and a target, with an optional partial solution. Here the arm must reach to its left. Save the successful commands and check the final hold in a separate process.

```sh
out=$(mktemp -d build/plan-demo.XXXXXX)
./build/kx robot plan arm --goal -1.9 1.25 0 --record "$out/arm.jsonl"
./build/kx robot run arm --goal -1.9 1.25 0 --script "$out/arm.jsonl" --require-held
./build/kx robot plan arm --up 1 0 0 --angle-tolerance .01 --max-angular-speed .05
./build/kx robot plan gantry --goal .65 .2 0 --template sim/robot/tasks/gantry.jsonl --tune rail_x
./build/kx robot plan rover --goal .7 .36 -.5 --template sim/robot/tasks/rover.jsonl --tune left@1,right@1
python3 tools/import_urdf.py --cylinder-hull sim/robot/examples/tilted.urdf -o "$out/rig.json"
./build/kx robot plan "$out/rig.json" --reach barrel -.125 .936 -.069 --record "$out/rig.jsonl"
./build/kx robot run "$out/rig.json" --reach barrel -.125 .936 -.069 --script "$out/rig.jsonl" --require-held
```

- On `plan`, `run` and `demo`, `--goal X Y Z` changes the point of an existing goal, preserving the body and all tolerances. For models without a goal, `--reach BODY X Y Z` selects a dynamic body with a 2 cm radius, a 0.05 m/s limit and a 24-tick hold. Use the same flags at replay. Tapes contain actions only.
- Use `--orient X Y Z W` for a full world orientation or `--up X Y Z` to align the body's local +Y with a world direction. Supply a unit quaternion or a unit vector. A goal or checkpoint accepts either `quat` or `up`, never both. For example, `"up":[0,1,0]` requires an upright part and allows any yaw. An upside-down part has an error of π. Negating a target quaternion leaves its orientation unchanged. Negating a direction reverses the target.
- On `plan`, `run` and `demo`, a CLI orientation replaces the final goal's orientation and preserves checkpoint settings. `--angle-tolerance R` sets `angle_tolerance` in radians (0 through π, default 0.1 for a new orientation). It requires an orientation. `--max-angular-speed S` caps the magnitude of angular velocity in rad/s (0–1000), including rotation about a free axis. The model field `max_angular_speed` also works on a position-only goal. Omitted CLI bounds retain model values. Full observations and plan scores report `angle_error` or `angular_speed` when constrained.
- For example, `./build/kx robot plan arm --orient 0 0 -.7071068 .7071068 --angle-tolerance .01 --max-angular-speed .05` also constrains the tool rotation. At most six components are optimized at once, three in metres and three for the shortest rotation. A damped 6×6 solve allows fewer than six drives. The planner verifies serialized actions by comparing completion ticks, the final hold, position, speed and requested angular metrics.
- Without a template the planner changes the continuous targets at tick zero. After 180 ticks it brakes spins and belts. It maintains the other targets. Settling lasts 180 ticks plus the requested hold, or 300 plus hold when braking, capped at 2400 ticks.
- `--template FILE` accepts up to 256 KiB of step-only JSONL, 256 steps and 4800 total ticks. The planner keeps the schedule, discrete suction commands and each step's written keys. `--tune DRIVE,...` selects the channels to change. Each explicit write is a separate variable, including a command to stop. Append `@N` to select only step N, counting from 1. Name each drive once. At most 64 continuous variables may be tuned. Weld joints cannot be controlled.
- `--budget N` limits the search to 1–512 simulations including the baseline, default 96. It takes finite differences of the active target residual, solves a damped least-squares update, tests shorter steps and restarts deterministically when progress stalls. The score adds squared position error and a penalty for excess linear speed over 0.2 seconds. If requested, it adds the squared rotation error weighted by `clamp(radius / max(0.001, angle_tolerance), 0.01, 100)` before squaring, and the squared excess rotation over 0.2 seconds. Acceptance uses the actual unscaled bounds. For ordered tasks the planner prioritizes completed stages, then minimizes the closest attempt at the next stage. The report gives checkpoint completion ticks and verifies each one during replay. It stops on the first qualifying final hold.
- The single JSON report compares `baseline` and `best`. It includes `rollouts`, `ticks`, `actions` and `success`. One additional fresh-world replay checks the serialized result even after an unsuccessful search. `verified` means the terminal measurement reproduced. Exit 0 and a new `--record` file require a successful final hold. Exit 3 returns the best attempt without writing a tape. An invalid request or replay mismatch exits 2.
- The search is local. Failure within budget cannot prove a target is unreachable. Supply a multi-step template for tasks involving grasping and release. Use feedback for disturbances. The solver has no collision avoidance objective or guarantee of minimum travel.

[The evaluation script](../sim/robot/examples/evaluate_plan.py) generates reachable targets by driving the arm and rover, checking the final hold and saving those actions separately. The planner gets only the point and model. The test also requests 15 fixed rover stops. It replays every result in a new process, including unsuccessful attempts, and writes per-case evidence under `build/plan.*`.

```sh
python3 sim/robot/examples/evaluate_plan.py --seed 20261222 --episodes 128 --budget 96
```

## Trials with changed inputs

```sh
python3 sim/robot/examples/recover.py
python3 sim/robot/examples/park.py --capture
python3 sim/robot/examples/pick.py --episodes 100 --seed 0
```

[The recovery experiment](recover.md) applies three scheduled impulses to the same drone and compares constant thrust against attitude and position feedback.

[park.py](../sim/robot/examples/park.py) adds 17.16 kg of ballast, compares the default actions to closed-loop parking, brakes on a lost wall return and verifies the recorded trajectory. Try `--front-range 0.1` to reproduce a lost sensor and a failed trial.

[pick.py](../sim/robot/examples/pick.py) draws a new parcel centre X (−1.42 to −0.58 m), parcel density (60 to 120 kg/m³) and delivery X (0.6 to 1.4 m) for every seed. Each model runs both the original sequence and a controller that uses labelled distance samples, the joint encoders and the attachment flag. It checks release, floor contact, the final hold and a byte-for-byte replay of the feedback run. Results go to a new directory under `build/` with one folder per seed, including failures. `--capture` adds one final GPU image per successful run. This test measures performance within these ranges with perfect simulated labels.

Use [the URDF importer](urdf.md) to convert a supported local robot to a JSON model and then inspect it with `describe`.

## Episodes and feedback

Each command consumes a complete line. Read the initial observation at tick zero before writing. Close stdin to finish. For example, this session advances 0.1 s with both wheels at 5 rad/s, then sets their speed targets to zero.

```sh
./build/kx robot run rover <<'JSONL'
{"op":"step","ticks":12,"set":{"left":5,"right":5}}
{"op":"step","ticks":60,"set":{"left":0,"right":0}}
{"op":"observe"}
JSONL
```

For a feedback policy, [hover.py](../sim/robot/examples/hover.py) samples the altimeter and body velocity at 20 Hz and changes the four forces. The example assumes a level frame over a horizontal floor at y = 0. This experiment changes the drone from 1 kg to 1.25 kg without changing the goal. The original demonstration exits with status 3. The controller uses measured mass to compensate for gravity and records its new commands.

```sh
out=$(mktemp -d build/hover.XXXXXX)
./build/kx robot describe drone > "$out/base.json"
python3 - "$out" <<'PY'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
model = json.loads((d / "base.json").read_text())
next(b for b in model["bodies"] if b["id"] == "frame")["density"] *= 1.25
(d / "heavy.json").write_text(json.dumps(model))
PY
./build/kx robot run "$out/heavy.json" --script sim/robot/tasks/drone.jsonl \
    --require-success > "$out/baseline.jsonl" || test "$?" -eq 3
python3 sim/robot/examples/hover.py --model "$out/heavy.json" --record "$out/actions.jsonl"
./build/kx robot run "$out/heavy.json" --script "$out/actions.jsonl" \
    --require-success --capture "$out/end.png" > "$out/replay.jsonl"
```

### Capture a movie

For uniformly spaced images use `--frames DIR --fps N` without `--view`. The rate must divide 120. The engine captures tick zero and every complete interval, without adding protocol messages. Use `--capture` for a final image between sample ticks. With FFmpeg installed, a clip can be encoded locally.

```sh
out=$(mktemp -d build/movie.XXXXXX)
./build/kx robot demo gantry --frames "$out/frames" --fps 24 --require-success \
    --visual parcel sim/robot/assets/parcel.gltf > "$out/observations.jsonl"
ffmpeg -framerate 24 -i "$out/frames/%d.png" -c:v libx264 -pix_fmt yuv420p "$out/gantry.mp4"
```

### Studio lighting

```sh
out=$(mktemp -d build/studio.XXXXXX)
./build/kx robot demo weigh --studio --capture "$out/sorted.png" --require-held > "$out/trace.jsonl"
```

On `run` or `demo`, combine `--studio` with `--view`, `--capture` or `--frames`. It gives the external view a continuous backdrop, softer shadows and highlights along the edges of generated parts. The goal ring is hidden. Physics, scoring and JSON observations are unchanged. Mounted cameras keep their usual RGB rendering, including `--camera`, scan frames from `--follow-scan` and the camera selected by `--sensors-only`. These outputs require a GPU.

### Rigid body visuals

```sh
./build/kx robot demo gantry --view --visual parcel sim/robot/assets/parcel.gltf
```

`--visual BODY FILE` replaces one body’s visible proxy with the initial pose of an embedded-buffer glTF or GLB. The mesh origin tracks the body origin and its orientation follows the simulated quaternion. Align the source mesh with the body’s local frame. Use `--scale FACTOR` for a positive uniform scale (0.0001–1000, default 1). The original shape still drives contacts, range scans and mass. The mesh requires `--view`, `--capture` or `--frames`.

Repeat the binding for up to 16 different bodies. Put each scale after its file. All robot viewer slots use the initial mesh pose and follow the corresponding rigid body.

```sh
./build/kx robot demo arm --view \
  --visual mount sim/robot/assets/arm_mount.gltf \
  --visual upper sim/robot/assets/arm_upper.gltf \
  --visual forearm sim/robot/assets/arm_forearm.gltf \
  --visual tool sim/robot/assets/arm_tool.gltf
```

[Breach scene files](scene.md) can persist up to 16 bindings to distinct non-ground block UIDs. Use `./build/scene edit in.kxscene out.kxscene --uid N --asset models/part.gltf`, one UID per edit. Paths are relative to the output scene. Only the first binding can loop its first animation clip. The remaining models keep their initial mesh poses. Each follows the block transform, and fracture removes only the affected mesh. Removing the first binding promotes the next one. The standalone `breach --asset FILE` preview cannot be combined with a scene containing bindings.

### CLI contract

- `list` returns the protocol version, clock rate and built-in names. `describe MODEL` validates and prints the source JSON document, including any formatting. Use a preset name or a model file path.
- `demo PRESET` executes the [bundled actions](../sim/robot/tasks). `run MODEL` reads stdin or streams `--script FILE` in bounded chunks. Script mode skips empty lines and stops on the first rejection. Interactive mode emits an error and accepts further input.
- `--record NEW_FILE` appends accepted actions, observations requested by the agent and resets as command lines. Exit commands and replies are excluded. Capture stdout separately for the observation trace. The file must be new. Keep the model and executable version with the recording.
- `--view` plays a demo or script in a window. Escape cancels playback. `--capture FILE.png` saves the final frame. `--frames DIR` saves `0.png` at initialization and one numbered frame per accepted command, independent of elapsed ticks. Image targets must be new. Do not use a PNG name for recordings. These options require a GPU.
- Exit 0 means successful execution. Exit 2 indicates a malformed command, model or runtime error. Exit 3 means the requested goal check failed. `--require-success` checks for any completed hold in the last episode. `--require-held` checks for a qualifying hold at the end. Both require a goal. If a score is present, an additional switch press can revoke a completed hold. A malformed command returns a JSON object with `v:1`, `ok:false`, `error` and the unchanged `tick`.

### Actions

| JSON | Effect |
|---|---|
| `{"op":"scan","ray":"front","width":33,"height":21}` | Sample a body-mounted range image without advancing time |
| `{"op":"observe"}` | Resample without advancing physics |
| `{"op":"step","ticks":6,"set":{"lift":0.8}}` | Validate all targets atomically, then advance 6 ticks |
| `{"op":"step","ticks":6,"effort":{"jaw1":4,"jaw2":4}}` | Set persistent [motor limits](effort.md) in N for slides or N·m for hinges, optionally with `set` |
| `{"op":"step","ticks":120}` | Advance one second with retained targets |
| `{"op":"reset"}` | Rebuild the original world, clear targets and success, return tick zero |
| `{"op":"quit"}` | Finish without an additional reply |

The limit is 16 KiB per line and 1–2400 integer ticks per step. Omitted targets persist. Unknown fields, duplicate keys, unknown drives and out-of-range targets are rejected. One simulation tick is 1/120 s with [four solver substeps by default](substeps.md) on one physics worker. An idle input pipe pauses the world. Replay comparisons in the tests use the same binary and host. Cross-platform bit identity is unverified.

### Observations

In full observation mode each reply contains `v`, `ok`, `scene`, `hz`, `tick` and these fields. Body poses and velocities are in world space with +Y up. Use metres, seconds, radians and kilograms.

| Field | Meaning |
|---|---|
| `bodies[id]` | Position `p` and quaternion `q` in x, y, z, w order. Dynamic bodies also report world velocity `v` at the body origin, angular velocity `omega`, mass, local `inertia` and unique contact body IDs. |
| `drives[id]` | Type, min, max, target. Revolute joints add angle, speed and torque. Linear joints add position, speed and force. Suction adds attached. After an explicit motor limit, the affected axis reports `effort` until reset. Fixed welds have no input. |
| `rays[id]` | Distance from the ray origin and first hit ID. Misses report the range limit and a null hit. |
| `loads` | Optional [rolling tactile load checks](load-limits.md), peak values and first violation times. Hidden in sensor-only mode. |
| `touch[id]` | Optional contact flag and normal load in newtons for a configured tactile body. |
| `imu[id]` | Optional sample validity, angular velocity and specific force in the sensor frame. |
| `wrench[id]` | Optional sample validity and three-component force and torque at the joint anchor, in sensor axes. |
| `goal` | Null or goal settings, current distance, consecutive qualifying ticks `held`, latched `success` and first `completed_at` tick, initially −1. A later departure resets the current hold. |

### Body-mounted cameras

```sh
out=$(mktemp -d build/camera.XXXXXX)
./build/kx robot run rover --camera front --frames "$out" > "$out/trace.jsonl" <<'JSONL'
{"op":"scan","ray":"front","width":33,"height":21}
{"op":"step","ticks":60,"set":{"left":4,"right":4}}
{"op":"scan","ray":"front","width":33,"height":21}
JSONL
```

The camera shares a ray's local origin and forward axis. Image up follows local +Y, or local −Z near vertical. The vertical field of view is 0.96 radians and the aspect ratio is 1.6. `--camera RAY` selects this viewpoint for `--frames`, `--capture` or `--view`. With `--frames` the engine writes the image before emitting each corresponding observation. Onboard images omit the goal marker.

A `scan` command works without a GPU. The reply includes a `scan` object with world-space `eye`, `forward` and `up`. Depth scans accept 1–128 columns and 1–96 rows. Request `"rgb":true` for [CPU colour and depth](rgbd.md) up to 128 × 96. The aligned `rgb` array contains packed 0xRRGGBB numeric values from the material of the closest collision shape or null for no reading. Pixel centres cover the same frustum regardless of resolution. `distances` contains ray lengths in metres, in row-major order from the upper left. Each `ids` entry indexes `labels`. Misses have distance null and ID −1. With odd dimensions the centre pixel coincides with the single ray. Onboard GPU RGB includes visual details and the background, with a 1 mm onboard near plane. Onboard views omit debug markers and the camera body’s imported visual. External views retain a 0.12 m near plane. Scans see collision shapes up to the ray's configured range.

Use [`"crop":[left,top,width,height]`](crop.md) to sample only that rectangle in a CPU scan. The original image size and field of view stay fixed. Arrays follow the crop in row-major order.

## Building a machine

Start from a preset or save the following JSON as `build/drop.json`. Run `echo '{"op":"step","ticks":240}' | ./build/kx robot run build/drop.json --require-success`.

```json
{
  "version": 1, "name": "drop",
  "bodies": [
    {"id":"floor", "pos":[0,-0.1,0], "half":[2,0.1,2]},
    {"id":"ball", "pos":[0,2,0], "radius":0.2, "dynamic":true}
  ],
  "goal": {"link":"ball", "point":[0,0.2,0], "radius":0.02, "max_speed":0.05, "hold":30}
}
```

A v1 file is limited to 256 KiB. Names and IDs use 1–32 ASCII letters, digits, underscores or hyphens. IDs must be unique in their category. Vectors have three components in [−1000, 1000]. Optional `gravity` is a Y acceleration in [−50, 0], default −9.81. Optional `eye` and `look` set the render camera.

- `bodies` contains 1–128 entries. Supply `id` and the world position `pos` of the body origin. Optional `quat` is a unit quaternion in XYZW order, default identity. Static by default. Use `dynamic:true` for motion, `friction` (0–5, default 0.7) and optional integer `rgb` (0–255).
- Use box half-extents `half` (0.02–100), a sphere `radius` (0.02–20) or a cylinder with `radius` and full `height` (0.04–200). Cylinder axes follow local Y. Contact uses a 32-sided hull with density compensation for the inscribed cross section. Alternatively set `shapes` to a list of 1–16 such geometries, each with optional body-local `pos` and `quat`. The scene limit is 256 shapes. Overlap counts once per shape in density-derived mass.
- The optional root field `tolerance_scale` selects the process-wide Box3D tolerance scale from 0.2 to 1, default 1. The CLI sets it before its first world. Box3D's nominal linear slop is 5 mm times this value. It also affects broad-phase margins and other length-derived constants. All KX inputs and outputs still use SI units. A process embedding the engine must call `robotics::configure_tolerances(scene)` before using Box3D for a nondefault scale and use that scale for its lifetime. Reset rejects a mismatched scale. Compare the same recorded commands at both settings before choosing a tighter tolerance.
- Dynamic bodies accept optional `linear_damping` and `angular_damping` in s⁻¹, each in [0, 120]. Defaults are 0 and 0.08 respectively. For free motion with no external forces each solver substep scales the corresponding velocity by `1 / (1 + damping * dt)`, where `dt = 1 / (120 * substeps)` seconds. This models viscous losses independently of contact friction. Static bodies reject both keys. See the [passive handle](fixture.md) experiment.
- A dynamic body may use `density` in kg/m³ (0.1–10000, default 100) or an explicit `inertial` object. Use `mass` in kg, optional local `center`, required `diagonal` [xx, yy, zz] and optional `products` [xy, xz, yz]. These are entries of the symmetric inertia matrix in the body's axes about its centre of mass, in kg·m². The [inertia constraints](urdf.md#mass-and-inertia) apply.
- Set `surface_velocity` on a static body for [constant surface motion](belt-cell.md) in body-local m/s.
- Optional `impulses` schedules up to 256 external disturbances. Absolute ticks must be nondecreasing. [Contact-triggered events](contact-impulses.md) use `after_contact` and `delay` instead of `tick` and may be interleaved with them. For example, `{"tick":120,"link":"frame","impulse":[0.4,0,0],"point":[0,0.01,0]}` applies a world-space impulse in N·s at a body-local point just before integrating tick 120 to 121. Omit `point` for the centre of mass. The link must be dynamic and tick an integer in [0, 10⁹]. Full observations include `impulses_applied` when scheduled and `contact_impulses` for contact-triggered events. Reset restores the schedule. There is no live action for applying an external impulse.
- `drives` contains up to 64 entries. Supply `id`, `type` and body `a`. When present, `b` must be a different dynamic body. Axes are normalized. Initial targets are zero. For joint motors `rate` defaults to 2 and `effort` to 100. Bounds must include zero. A servo converts position error to speed with gain 12/s and applies the rate and force or torque limits.
- Drive `delay_ticks` queues continuous commands for 0–120 ticks. A passive hinge or slide with `effort:0` has no motor. Set `contact_recycling:false` on a body to refresh contact normals under small tilts. See [physics and replay semantics](delay.md).
- An active `slide` or `hinge` can have a scheduled [servo zero shift](#servo-zero-shift), a [command hold](#command-hold) or both. The requested target remains visible at the drive port.
- `substeps` sets the number of solver subdivisions (integer 1–32, default 4). On a joint, `constraint_hz` sets its constraint frequency between 1 and 30 times the substep count in Hz. It defaults to 60 Hz with the physics engine's internal cap. See [joint compliance](substeps.md).
- `ranges` accepts up to 32 [tag-to-anchor measurements](ranges.md). Give each one an `id`, its rigid `link`, a local `start`, a world-space `anchor` and optionally a maximum `range`. The result `ranges[id].distance` is null outside range or when dropped. Other bodies do not block these distances.
- `rays` contains up to 32 entries with `id`, `link`, local `start`, local `axis` and optional `range` (0.01–1000, default 10). Place the start at or outside the sensing surface.
- `imus` accepts up to 32 mounts, each with a unique `id` and a static or dynamic `link`. Optional `pos` is relative to the body origin, default zero. Optional `quat` maps sensor axes to body axes, default identity. See [IMU sampling](imu.md).
- `load_limits` can monitor up to 16 distinct tactile links. Each entry needs a `link`, a `window` of 1–120 simulation ticks and a positive `max_mean` in newtons. Exceeding this mean latches a safety violation. The tactile sample is the final solver substep on each tick.
- `wrench_sensors` accepts up to 32 entries. Each has a unique `id`, a `drive` of type `hinge`, `spin`, `slide`, `weld` or `suction`, and an optional `quat`. Multiple sensors may share a joint. The anchor is fixed by the joint. See [wrist measurements](wrench.md).
- `goal` selects a dynamic `link` and world-space `point`. Its body origin must stay within `radius` (default 0.15 m) at or below `max_speed` (default 0.25 m/s) for `hold` consecutive ticks (default 12). Set `released:true` to exclude time while any suction drive holds this payload.
- For a goal or checkpoint, use `up` for direction only or `quat` for full orientation. Both use `angle_tolerance`. An optional `max_angular_speed` independently limits spin. See [pose constraints](#plan-a-motion).

| Type | Additional model fields | Input |
|---|---|---|
| `hinge` | b, initial world anchor, axis, low/high in [−π, π], optional rate and effort | Target angle in rad |
| `slide` | b, initial world anchor, axis, low/high in [−100, 100], optional rate and effort | Target travel in m |
| `spin` | b, initial world anchor, axis, optional rate and effort | Angular velocity in rad/s, bounded by rate |
| `weld` | b | Fixed at the initial relative pose |
| `belt` | Static a, body-local axis, high up to 30 | Signed contact surface speed in m/s |
| `thrust` | Dynamic a, body-local anchor and axis, high up to 10000 | Force in N from zero to high |
| `suction` | b as the allowed payload | 1 acquires at contact (0.1 mm numerical tolerance), 0 removes the weld |

The rover wheels use spherical collision proxies. The cup is an ideal temporary constraint. The drone has point thrust and gravity without a rotor airflow model. Only the model defines physical ground. In the default external view, box shapes on a body named `floor` show a 0.5 m grid. This view adds visual joints, propellers and a goal ring at the specified radius. Its colour indicates the current hold. Treat measurements as simulation results for these simplified models. Walker uses a fixed gait on level ground. Real sensor noise and physical hardware drivers are outside these examples.

### Servo zero shift

To simulate a slipped servo reference, add `"zero_shift":{"tick":120,"offset":0.125}` to the `rail_x` drive in a copy of the [gantry model](../sim/robot/scenes/gantry.json). Send `{"op":"step","ticks":120,"set":{"rail_x":0.5}}` followed by `{"op":"step","ticks":1}`. At tick 120 the servo still uses 0.5 m. On the step from 120 to 121 it starts using 0.625 m. The joint moves under its usual speed and effort limits.

Each active `slide` or `hinge` accepts one optional `zero_shift` object in the model. Its only fields are the required integer `tick` from 0 through 1,000,000,000 and a nonzero signed `offset` in metres for slides or radians for hinges. Its magnitude may equal the full travel `high - low`. Larger offsets, passive joints, other drive types and attempts to set the shift in a command are rejected.

At each physics tick KX first reads the [delayed request](delay.md), then adds the active offset once and clamps the result to the joint limits. The offset persists across holds and new requests without accumulating. A shift at tick 0 first affects step 1. Long steps cross the same activation boundary as single ticks. `reset` clears the current offset and restarts the schedule. `--record` saves the requests, so replay with the same model.

Both observation modes keep the latest request in `drives[id].target`. For a configured shift, full observations also report `zero_offset` (zero before activation) and `applied_target` (the last setpoint used by the servo), even without a delay. `--sensors-only` hides both fields and `delay_ticks`. The measured position or angle still follows the simulated motion.

Run `python3 sim/robot/tests/zero_shift_test.py ./build/kx` to [compare 48 ticks](../sim/robot/tests/zero_shift_test.py) against explicit equivalent commands and check delay ordering, clamping, tick-zero activation, reset, grouped steps, sensor visibility and invalid configurations.

### Command hold

Add `"command_hold":{"tick":120,"ticks":60}` to an active `slide` or `hinge` in the model to freeze the servo setpoint for half a second. Steps 121–180 reuse the setpoint applied on step 120. Step 181 uses the current input after delay, zero shift and clamping. The request and delay queue keep updating during the hold. Skipped setpoints are never replayed. The joint can keep moving under load and `effort` changes still take effect immediately.

Each drive accepts one hold. Both fields must be JSON integers without a fraction or exponent. The start `tick` ranges from 0 to 1,000,000,000 and the duration `ticks` from 1 to 1,000,000,000 inclusive. A long finite duration can cover the rest of an episode. A start of 0 holds the initial setpoint of zero, even with a simultaneous zero shift. KX rejects missing, duplicate or unknown fields, passive joints, other drive types and attempts to set a hold in an action. `reset` clears the setpoint and delay history and restarts the schedule.

For a configured hold, full observations report `command_held` (false at startup, then true on each held step) and `applied_target`. A scheduled `zero_offset` can change while the setpoint stays frozen. `--sensors-only` exposes the latest `target` and physical readings but hides the hold and applied setpoint. Anonymous ports gain no fields. Run `python3 sim/robot/tests/command_hold_test.py ./build/kx` to [check motion, timing, replay, planner and visibility](../sim/robot/tests/command_hold_test.py).
