---
name: kx-robot-use
description: Build, operate and evaluate simulated robots and machines in KX. Use for the Robot Use CLI, Voyager V7 MCP tools, local Agent policies, URDF import, physics replay, RGB-D, tactile and force feedback, motion planning, calibration, learning from demonstration and testing failures. Includes rovers, drones, quadrupeds, SCARA arms, gantries, conveyors, presses, cranes, five-bar linkages, keyboard performance, two-arm inspection, grasping, insertion and gentle placement. Choose informative demonstrations, infer how to arrange parts, detect jams, vary motor wiring or delays, and reuse verified experience across sessions. Supports Chinese and English. 限 KX 仿真，适用于机器人、机械臂、机器、产线、示范教学、工件摆放、传感器闭环和任务回放。
---

# KX Robot Use

Work in the repository root (three levels above this file). Run only the local simulator. Keep hardware and external services disconnected.

## Connect over MCP

For an existing KX MCP connection, start with `robot_list`. The [setup and examples](../../../docs/agent-mcp.md) use `make agent` and `python3 -B tools/kx_mcp.py`. Add `--robot-only` when a GPU is unavailable. Never mix session IDs from separate connections.

- To run an instruction, select a task from `robot_list`. Pass `task.model` as `model` and either `task.zh` or `task.en` as `instruction` to `robot_use`. Pass the returned `session` to `robot_verify` even if the task failed. Report task `success` separately from replay agreement.
- To drive the simulation directly, read `robot_describe` and use `robot_open`. Set `sensors_only` for sensor-based trials. Use `robot_scan` or `robot_observe`, then `robot_step` with the last `expected_tick`, drive targets and a bounded tick count. Inspect the returned frame. On stale state observe again before acting. Verify and call `robot_close` for each live session.
- For an external view, use `robot_snapshot` on a verified task or a full-state simulation. Set `load` to true only if replacing the current V7 scene is intended. Call `render_view` with a new PNG name. The snapshot has no active robot joints. Continue dynamics in the original session with `robot_step`. Keep external views out of sensor-only trials.

## Establish a baseline

1. Use the project's configured K toolchain. Run `k install --locked` on a fresh checkout and `make robot`. Run `./build/kx robot list` to see the 34 bundled presets.
2. Inspect `./build/kx robot describe MODEL`. Use a preset name or a JSON file. Check frames of reference, drive units, target point, speed bound and required hold time in [the protocol](../../../docs/robot.md).
3. Create a new output directory with `mkdir -p build && mktemp -d build/episode.XXXXXX`. Keep the exact input model, actions, observations and screenshots together. Get a baseline with `./build/kx robot demo rover --require-success`. Demo commands are fixed. For custom models use `plan` or `run`.

## Start with a task and a machine

Use the [unified instruction interface](../../../docs/robot-use.md) for all 34 presets or compatible JSON worlds. Run `python3 tools/robot_use.py --list` to read the catalog. Use a listed `model` and `zh` or `en` instruction. Check `optional_metres` before adding a distance. Give the desired outcome in the supported Chinese or English grammar. Leave `--override` unset during real tasks. The agent selects a method from the request and exposed sensors. The goal in an existing model independently grades the requested operation.

```sh
work=$(mktemp -d build/use.XXXXXX)
python3 tools/robot_use.py spherical 'move to target and hold' --out "$work/aim"
python3 tools/robot_use_decisions.py "$work/aim"
python3 tools/robot_use_verify.py "$work/aim"
```

Use the same instruction for `plate`, `crane`, `air`, `xy`, `fivebar` and `roller`. Supply `--reference FILE` to replace the default target photograph. For other tasks use `fit '放到近盘'`, `weigh '按重量分拣'`, `keys '按节奏操作'`, `plotter '依次按红蓝金绿'` or other entries in the guide. Keep the entire session, including failed attempts. Check `success` for task completion and `ok` for recording consistency. A reproduced failure still has `success:false`. A camera dropout, incompatible interface or missing fit must be reported before any retry.

For [arm calibration and gantry handling](../../../docs/probe.md), start with `arm 'reach the target'` or `gantry 'deliver the parcel'`. To reuse a successful arm session, pass `--learn-from DIR` on another reach job. Check `policy.stderr` for `check` and `discard` events. The runner mounts virtual range sensors around the goal. Keep the complete source session to establish where experience came from. For other controllers see [walking](../../../docs/leg-control.md), [unloading](../../../docs/handling.md) and [mobile and conveyor control](../../../docs/transit.md).

## Learn where to place four parts from before and after views

For uncertain loads on the teaching table, follow [the grip trial](../../../docs/guard.md). Use `arrange.guard.en` or `arrange.guard.zh` from the catalog with the lesson. Choose the recovery form when the user wants previous parts returned. Verify with the same lesson even on exit 3. Report task success, refusal, restored pads and peak contact force separately. To compare jaw speed limits use `arrange.guard.calibrate` with labelled training cells, then test on fresh cells.

Read `arrange` in the catalog and [the teaching guide](../../../docs/arrange.md). Use a local teacher or collect the user's completed simulation rounds. Keep the recipe, teacher's actions and evaluator targets out of the policy input. To choose the second demonstration, give `robot_ask_arrange.py` a pool of starting views. Use a fresh directory for every execution.

```sh
work=$(mktemp -d build/arrange.XXXXXX)
python3 tools/robot_ask_arrange.py --pool 8 --budget 2 --out "$work/ask"
python3 tools/robot_teach_arrange.py world --paint --seed 35 --out "$work/table.json"
python3 tools/robot_use.py "$work/table.json" 'arrange the parts as demonstrated' --seed 35 --demonstration "$work/ask/lesson" --out "$work/run"
python3 tools/robot_use_verify.py "$work/run" --demonstration "$work/ask/lesson"
```

The teacher can also run `python3 tools/robot_teach_arrange.py collect ROUND_DIR ... --out NEW` on audited rounds with full overhead scans before first contact and at the end. Use `--reference FILE` for raw pairs only when a physical source cannot be checked. Report that limitation. Claim verified provenance only with `demonstration_identical:true` and the original lesson directory. Inspect `selection.json`, `rounds[0].lesson` and `rounds[0].arrange`. If `ambiguous_examples` is reported, request a discriminating example before grasping. If examples conflict, check their source and instructions. Never remove failed attempts from the record.

## Guide a passive handle with an inserted pin

For [pin insertion and guiding](../../../docs/fixture.md), read `fixture` in the catalog. Choose `cart`, `skew` or `arm` and `slide`, `left` or `right`. The controller gets three anonymous signed commands, camera scans and tip contact/load. Do not send it the model, seed, guide type or limits.

```sh
work=$(mktemp -d build/guide.XXXXXX)
python3 sim/robot/examples/fixture_cells.py arm left --seed 177100 --out "$work/cell.json"
python3 tools/robot_use.py "$work/cell.json" '把手柄移到绿标并退销' --seed 177100 --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

Require session `success` and verifier `ok`. Report `rounds[0].fixture` including `reasons`, `final_distance_m`, `max_mean_24_n` and `independent_ticks`. Check `outside_contact` even when the native goal passed. Generate a separate case with `--locked` to check that the tool unloads and withdraws. Exit 3 is expected for a jam. Confirm withdrawal, loss of contact and no overload before reporting a clean stop. Preserve failed sessions.

## Set a part down on a tray of unknown height

Read `gentle_place` for `gripper`, `righting`, `printer_cell` or `dual_arm`. Use [the placement guide](../../../docs/landing.md) for calibrated models. The short command is `python3 tools/robot_use.py dual_arm 'orient and gently place the part' --out build/seat`. To vary the tray and shield, use a fresh directory.

```sh
work=$(mktemp -d build/seat.XXXXXX)
python3 sim/robot/examples/landing_cells.py dual_arm --layout right --height .25 --seed 0 --out "$work/cell.json"
python3 tools/robot_use.py "$work/cell.json" '把工件摆正并轻放' --seed 0 --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

Require top-level `success` and verifier `ok`. Check `rounds[0].landing` for the native goal, approach speed, continuous support and withdrawal. Inspect `tray`, `load` and `support` in `round-01/policy.stderr` when diagnosing a stop. If the receiving surface is missing or the lift senses no load transfer, preserve the stopped session with the part held. Keep the model, goal, body poses and replay-only tray force outside the policy input. Peak force is diagnostic. The simulator does not establish hardware limits.

## Inspect a load when the view is blocked

Use [active inspection](../../../docs/active-view.md) on `dual_arm` or a calibrated two-arm cell. Look up `active_view` under `dual_arm` in the CLI catalog. Keep the scene and its privileged audit outside the policy. The second arm only observes. Use a new directory and verify both physical success and replay consistency.

```sh
work=$(mktemp -d build/inspect.XXXXXX)
python3 sim/robot/examples/view_cells.py left --seed 0 --out "$work/cell.json"
python3 tools/robot_use.py "$work/cell.json" 'inspect from another angle, unload and close the door' --seed 0 --out "$work/task"
python3 tools/robot_use_verify.py "$work/task"
```

The Chinese instruction is `换视角检查工件并取出关门`. For the fixed-view comparison use `取出工件并关门` with a different output folder. Read `viewpoint`, `rescan`, `face` and `lift_camera` events in `round-01/policy.stderr`. A suggested opening still needs a confirming scan. On `no_clear_view`, `no_side_returns`, `no_reachable_view` or `insufficient_camera_clearance` preserve the stopped session. Report any `safety.violation_at` other than -1 from the audit. A stopped robot can still be gripping the part. Do not force release or reset as a successful result.

## Reuse visual experience after rewiring

Use the [transfer guide](../../../docs/retarget.md) with `stamp`, `indexer` or `rail`. Read `trajectory.variants` in the catalog. Begin with `--path 3` for A → B → A. Use `--variant 1` for C → D → A on the same device. For a local simulation, try the following comparison.

```sh
work=$(mktemp -d build/transfer.XXXXXX)
python3 tools/robot_station.py indexer --seed 134100 --path 3 --out "$work/task"
python3 tools/robot_teach_path.py --verify "$work/task"
python3 tools/robot_use.py "$work/task/model.json" 'follow the depth path' --seed 134100 --reference "$work/task/reference.json" --out "$work/source"
python3 sim/robot/examples/rewire.py "$work/task/model.json" --seed 134100 --out "$work/new.json"
python3 tools/robot_use.py "$work/new.json" 'follow the depth path' --seed 135100 --reference "$work/task/reference.json" --learn-from "$work/source" --out "$work/child"
python3 tools/robot_use_verify.py "$work/child" --learn-from "$work/source"
```

Use `--learn-from` only with a completed and verified visual source containing the initial views and both probe directions per motor. Keep the rewiring answer away from the policy. Use the default adaptive camera mode. Check `experience_identical` and `success` separately. Without the parent, verification checks the local recording alone. Preserve all source sessions and verify each parent-child pair when chaining attempts. `discard` means the old configuration was not trusted. On `no_visible_response` stop and inspect the depth evidence in `responses`. A camera can miss motion because a joint is hidden. If a signal hold is expected, check `command_held` and `applied_target` in the post-run audit. Do not use them as live feedback.

## Approach new goals after a change in wiring

For three new poses, select `--variant 2` on `stamp`, `indexer`, `rail` or `swivel`. Follow the [calibration and verification example](../../../docs/fit-motion.md). Use `--fit-motion` on depth poses or paths with adaptive views. Omit `--no-reuse`. To reuse earlier responses, add `--learn-from SOURCE`. Without a source this mode measures both directions of every port.

Check `motion_fit.live` and `motion_fit.historical` in the round. A positive historical count means the run lacks an independent pair of measurements for every port. Use the original complete source for the next job. Verify a fitted child with `python3 tools/robot_use_verify.py CHILD --learn-from SOURCE` and require `parent_identical`, `experience_identical` and `success`. A local replay alone cannot establish provenance. Keep the record when `ambiguous_depth_pose`, `depth_budget`, `no_visible_response` or `reference_mismatch` occurs. The `contrast` and `inspect` events show extra measurements used to distinguish nearly symmetric tools.

## Follow a sequence of demonstrated tool poses

Use [ordered depth images](../../../docs/sequence.md) for a series of stops on a simulated machine with three to eight symmetric position servos. Read `trajectory.preset_stops` in the catalog. Use a fresh directory for each recording.

```sh
work=$(mktemp -d build/path.XXXXXX)
python3 tools/robot_station.py tower --path 3 --seed 130800 --out "$work/task"
python3 tools/robot_teach_path.py --verify "$work/task"
k task use -- "$work/task/model.json" '按示范依次对齐工具' --seed 130800 \
  --reference "$work/task/reference.json" --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

Use `follow the depth path` in English. For a new task, [teach 2–8 stops](../../../docs/teach-path.md) from a physical tape in a separate process. Keep the tape, scoring model and audit out of the controller input. Give the runner the resulting model and reference together. Stop on a rejected task. Never drop an intermediate target to make an episode pass.

Check `success` in the session summary and `ok` from verification. Inspect every `arrivals` entry in `rounds[0]` for `departed`, `held`, `physical` and `matched`. A return to the last pose alone is insufficient. Review `waypoint` and `arrived` in `round-01/policy.stderr` to distinguish prediction, recall and correction. Compare with `--no-reuse` using the same reference and seed in a new output directory. Recalled actions must still be checked against live images, especially after a servo zero shift.

## Imitate a demonstrated pose without markers

For [unmarked tools](../../../docs/geometry.md) choose `bench`, `lathe` or `mill` in `generated`. A depth task requires either a physical demonstration or three saved depth views. Inspect `reference_required` in the catalog.

```sh
work=$(mktemp -d build/shape.XXXXXX)
python3 tools/robot_station.py mill --seed 126700 --demo --out "$work/rig"
k task use -- "$work/rig/model.json" 'align by depth' --seed 126700 --demonstration "$work/rig/show.jsonl" --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

Use [robot_teach_pose.py](../../../docs/teach-depth.md) with `--script` and `--tool` if a machine needs a new physical goal. Check `--verify` on the resulting directory, then pair its `model.json` with `--reference` and its `reference.json`. The policy receives only timing, three to eight normalized servo ports and depth images. Keep demonstration actions and audit data private from the policy. Review `recover` or `recenter` events, final distance, angle error and held ticks. Stop on sensor loss or a rejected reference. This procedure matches a final configuration in a fixed simulated scene.

## Align a tool using multiple camera views

The `generated` section of `--list` describes [additional workstations](../../../docs/pose.md). For example, inspect the rigid pose controls with a six-axis elbow arm.

```sh
work=$(mktemp -d build/pose.XXXXXX)
python3 tools/robot_station.py unseen --seed 122202 --out "$work/arm" --demo
python3 tools/robot_use.py "$work/arm/model.json" 'match the pose' --seed 122202 --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

For a separate imitation trial, add `--demonstration "$work/arm/show.jsonl"` and choose a fresh output directory. The host runs the steps in a different simulation. The controller gets only the three final RGB-D exposures as reference. A saved `--reference FILE` can replace the demonstration. Use `--view` only for comparisons. Check `angle_error` in radians as well as `distance` in metres, `held` and `success`. A missing landmark can cause a policy stop even when the physical goal was briefly reached. Keep the source of any external reference with your experiment.

## Run a separate agent process

Use a trusted local program on macOS or Linux. Make a fresh folder and run the [policy driver](../../../docs/robot-agent.md). The driver supplies the sensor stream to stdin, checks each reply, then independently replays the sensors and verifies the terminal hold. This interface does not sandbox code.

```sh
work=$(mktemp -d build/agent.XXXXXX)
python3 tools/robot_agent.py weigh --out "$work/sort" --noise-mm 2 --dropout .05 \
    -- python3 sim/robot/examples/weigh_policy.py
```

Use `--hide-scene-name` before the separator if the model name might reveal a label. Choose neutral drive and sensor names. Replace the command after `--` to test your own controller. Read one observation, reply with one flushed `step` or `scan` line and wait for its response. Send `{"op":"done"}` and exit zero after the last observation. Log to stderr. Keep the action, tick and time budgets explicit for long runs. Inspect `summary.json` for `success` and `replay_identical`. Diagnose a failure with `policy.stderr` and the recorded sensor stream. Only inspect `audit.jsonl` after the trial.

## Stabilize a moving load

Use [motion control](../../../docs/motion.md) for a ball on a `plate`, a load on a `crane` or an `air` platform with four thrusters. The agent receives a reference measurement. It probes motor response before steering. The `demo` commands in KX play the recorded tape for one layout.

```sh
work=$(mktemp -d build/motion.XXXXXX)
python3 tools/robot_motion.py crane --rig 8 --wiring 5 --view 3 --seed 71 --delay 8 --kick .34 --out "$work/run"
python3 tools/robot_motion_decisions.py "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" --require-held > "$work/audit.jsonl"
cmp "$work/audit.jsonl" "$work/run/audit.jsonl"
```

Choose `--sensor ranges` for paired distance readings. Use `--reference FILE` with a compatible JSON model and matching sensor configuration. Preserve the raw reference, observations and actions. Read `policy_stop` and the fitted response in `experience.json` if identification succeeded. A supported motion trial lasts 1,560 ticks. Reject an early stop or failure to hold the final goal. Use `--kick 0` for the matched undisturbed trial and replay those commands on the disturbed model to test the value of feedback. See [delayed drives](../../../docs/delay.md) for timing and reset semantics.

## Learn a timed sequence from switch edges

Use [rhythm practice](../../../docs/rhythm.md) for `keys`, `press`, `chimes` or a compatible JSON scene. The controller pairs up to twelve independently actuated motors and switches. Use a new output directory on each invocation.

```sh
work=$(mktemp -d build/recital.XXXXXX)
python3 tools/robot_rhythm.py keys --wiring 7 --out "$work/keys"
python3 tools/robot_rhythm_decisions.py "$work/keys"
python3 tools/robot_music.py "$work/keys/round-02/observations.jsonl" --out "$work/glass.wav"
python3 tools/robot_rhythm.py press --rig 3 --wiring 19 \
  --imitate "$work/keys/round-02/observations.jsonl" --out "$work/press"
```

For other runs take the last successful round from `summary.json`. Compare `matched`, `total`, `extra` and `down` in each `score`. Count failed probes as attempts. Require successful termination, `verified_timing`, `replay_identical` and a current physical hold. The offline decision checker judges the requested program. Use the independent simulator audit for the actual grade. Pass `--load OLD/memory.json` for prior wiring, `--score FILE` for explicit times or `--pattern 104` for a new eight-station cycle.

For a qualitative tempo change use `--respond PREVIOUS --feedback 'too fast'` or `'too slow'`. Use exactly the direction supplied by the user. For a precise edit use `--feedback 'event 3 earlier 8 ticks'` on the original score. Do not change the evaluator's tolerance or deadline to hide a miss. Read [physical switches](../../../docs/switches.md) before configuring debounce or a passive motor. Never send `set` or `effort` to a passive drive.

## Transfer a grasp to another mechanism

Use [the same policy](../../../docs/transfer.md) with `cart`, `skew`, `polar` or `scara`. The machine argument configures the simulation. The controller sees joint types and limits, encoders and [anchor distances](../../../docs/ranges.md). The two horizontal channels are anonymous. Use `--rig` for a geometry seed, `--wiring` to exchange or reverse channels and `--socket` to specify a [fitted tray](../../../docs/socket-tray.md) seed. Use fresh directories.

```sh
work=$(mktemp -d build/transfer.XXXXXX)
python3 tools/robot_transfer.py scara near --out "$work/learn"
python3 tools/robot_transfer.py scara near --wiring 7 --socket 17 \
  --load "$work/learn/experience.json" --out "$work/fit"
python3 tools/robot_grip_decisions.py --transfer "$work/fit"
./build/kx robot run "$work/fit/model.json" --script "$work/fit/actions.jsonl" \
  --require-held >"$work/check"
cmp "$work/check" "$work/fit/audit.jsonl"
```

Check `identification.reused`, `discarded`, `samples` and `error_m` in `summary.json`. Keep `prior.json` for replay. Separate motion identification from successful delivery. Require current hold, replay agreement, all five stages, no stop and no forbidden contact. On an offset event inspect both jaw encoders. A motion model may be learned before a failed lift. Do not mix it with a table, lesson or practice file. For compliance studies use [solver substeps and joint frequency](../../../docs/substeps.md).

## Pick up an unfamiliar load

Use [grip](../../../docs/grip.md) for a parallel gripper, a variable camera pose and an upright part. Choose `near` or `far` from the request. Use the named material only to construct the simulation. For a user-specified motor limit in newtons per finger add `--max-effort N`. Start each comparison in a fresh directory.

```sh
work=$(mktemp -d build/grip.XXXXXX)
python3 tools/robot_grip.py near --family spool --condition slick --view 42 --out "$work/run"
python3 tools/robot_grip_decisions.py "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" --require-held >"$work/check"
cmp "$work/check" "$work/run/audit.jsonl"
```

Read `policy.stderr` for the trial lift, measured slip, effort change and tray support. Require `success`, `replay_identical`, five checkpoints, current hold and no safety violation. Compare [actual windowed loads](../../../docs/load-limits.md) with the independent threshold on each finger. `--mode light` and `--mode firm` are fixed-effort controls. Preserve a rejected run. Do not raise a user limit after a stop. A repeatable decision stream can still fail the physical task.

## Execute a sorting instruction

Use [robot_task.py](../../../docs/route.md) with `plotter`, `polar`, `scara`, [`skew`](../../../docs/skew.md) or [`compass`](../../../docs/compass.md). Start with a short [Chinese or English command](../../../docs/instructions.md) or a JSON array of at most eight press and push operations. The table has red and gold keys, blue and violet pucks and green and gold targets. Resolve relative references from the initial camera view.

```sh
work=$(mktemp -d build/route.XXXXXX)
task='先按红键，再把蓝色圆片推到绿色目标区，最后按金键'
python3 tools/robot_task.py scara "$task" --seed 3 --post bumped --out "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" \
    --require-held > "$work/verified.jsonl"
cmp "$work/verified.jsonl" "$work/run/audit.jsonl"
```

Read `task.json` for the parsed instruction. Inspect `policy.stderr` for the initial survey, a possible replan, measured contact and delivery. Require `success`, `replay_identical`, `safety.violation_at == -1` and a current hold in `summary.json`. For `robot_task.py` also check `policy_stop`. A physical success can coincide with an interrupted final visual inspection. A latched earlier success cannot establish a safe return. Use [per-tick replay](../../../docs/expand.md) for brief events. Compare `--post loose` and `--post bumped` on the same seed in separate folders. Reuse frozen weights only for the corresponding rig. [Recalibrate](../../../docs/calibrate.md) after changing a mechanism.

When authoring models, use [visual_only](../../../docs/visual-only.md) for printed destinations. Use [avoid_pairs and touch_pairs](../../../docs/contact-pairs.md) for whole-episode contact restrictions and statistics. Limit exceptions to named checkpoints and use `max_touches` for a prescribed number of key contacts.

## Identify anonymous drives

Use [discovery](../../../docs/discovery.md) for a new table. With no loaded parameters, `skew` and `compass` use discovery by default. The other three tables retain their frozen rig 0 calibrations. Choose the default control mode. Reverse all three drive directions with `--wiring 7` to test whether a prior can be remapped.

```sh
work=$(mktemp -d build/discovery.XXXXXX)
python3 tools/robot_task.py compass '按红键' --discover --seed 3 --out "$work/first"
python3 tools/robot_task.py compass '按金键' --discover --seed 4 --wiring 7 \
    --load "$work/first/experience.json" --out "$work/next"
python3 tools/robot_decisions.py "$work/next"
```

Check `identification.reused`, `identification.discarded` and `policy_stop`. Keep `prior.json` for [decision replay](../../../docs/decisions.md). It verifies policy outputs without KX. Check physical success separately. Keep discovery experience distinct from frozen motor calibrations.

## Teach a name from depth demonstrations

Use [`--depth`](../../../docs/depth-table.md) on tables for spatial press and push instructions only. The camera returns ranges. Encoders and contact remain available. Use positive [`--variant`](../../../docs/workshop.md) seeds to vary shapes, layout and colour or `--paint` to change colour alone. Both enable depth mode.

1. Record the same sequence in two layouts that distinguish horizontal and depth references. Follow the [worked example](../../../docs/route.md#用两次示范教一个名字). Give [the teacher](../../../docs/teaching.md) only the two observation logs with `python3 tools/robot_teach.py NAME --example A/observations.jsonl --example B/observations.jsonl --out lesson.json`.
2. Inspect `ready`, `questions` and the inferred program. Refine with `--load lesson.json --feedback 'step 2 target should be nearest' --out revised.json` on the same name. For negative feedback, include `--attempt EPISODE`. Use fresh output files. Unresolved lessons cannot run.
3. Pass the exact name and `--lesson FILE` to `robot_task.py`. For independent evaluation, supply a spatial `--expect` instruction. Keep it out of policy inputs. Compare `task.json` fields `program` and `scoring_program`. Without `--expect`, scoring uses the learned program. A lesson names up to eight table operations.

## React to moving objects

Use `--post crossing` for one displacement after the stylus makes physical contact with a puck. Use `--post returning` for two. The table defaults to [watch](../../../docs/watch.md). Check `pause`, `settled` and `reroute` in `policy.stderr`. Look for `occlusion` when the arm hides part of the post and `backoff` when the retreat path clears nearby keys and pucks. Compare with `--mode plan` on the same seed. Check [contact events](../../../docs/contact-impulses.md) only after completion. The trigger and impulse boundary are absent from the sensor stream.

Use [belt_cell](../../../docs/belt-policy.md) to divert one part while the conveyor runs. Give one sort command by colour (red, green, blue) or initial position (leftmost, middle, rightmost). The controller gets that reference and sensor frames. Read `samples`, `target`, `speed_mps` and `fire_tick` from the policy log. Check all four stages, the other two parts and the final hold. Use a new folder and `--mode late` to test waiting for alignment.

```sh
work=$(mktemp -d build/motion.XXXXXX)
python3 tools/robot_task.py scara '把蓝色圆片推到绿色目标区' --seed 3 --post returning --out "$work/arm"
python3 tools/robot_task.py belt_cell '把中间的积木送到收集槽' --seed 4 --out "$work/belt"
```

For [cropped scans](../../../docs/crop.md), use `{"op":"scan","ray":"eye","width":128,"height":96,"rgb":true,"crop":[0,34,100,22]}`. Use the crop width to index rows and add the top-left offsets before projecting through the full camera. Hold existing targets if tracking is lost and stop if repeated observations are inconclusive.

## Learn from attempts

For a [colour panel](../../../docs/panel.md), choose `plotter`, `polar`, `scara`, `skew` or `compass`. Use the instruction matching the panel. Run [practice](../../../docs/practice.md) with a fresh directory. The policy has one positioning move per key here. Omit `--attempts 1` for online visual corrections.

```sh
work=$(mktemp -d build/practice.XXXXXX)
python3 tools/robot_practice.py polar --out "$work/run" --rounds 8 --noise-mm 5 --dropout .1 \
    -- python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

Compare `rounds[].passed` and the first and final attempts. Confirm each replay, the saved memory digest and the next round's input digest. Keep all failed traces. Load `memory.json` only for the same actuator calibration. Changing axis signs or arm lengths can invalidate a fit even when drive names match. For generalization tests, separate the training seeds from new layouts, freeze the model with `--fixed` and report both cold and trained results.

- Read `{"op":"scan","ray":"eye","width":128,"height":96,"rgb":true}` for [aligned RGB-D](../../../docs/rgbd.md). Each `rgb` sample is the nearest body's packed material colour or null. Do not infer contact from colour. Use the tactile channel and offline physical audit.
- To reject an intermediate wrong touch, add [`avoid_contact`](../../../docs/avoid-contact.md) to each relevant checkpoint. Check `forbidden_contact_at` after replay. Use [contact audio](../../../docs/sonify.md) only for presentation.

## Work from sensor feedback

- For [weight sorting](../../../docs/weigh.md), use `python3 sim/robot/examples/weigh.py` then repeat with `--masses 1.32 .58`. Tare the [wrist sensor](../../../docs/wrench.md) at rest with empty jaws. Read `wrench.wrist.force[1]` only when valid, with the sensor Y axis vertical. Lift clear of all supports and wait for stable readings before dividing the change in newtons by 9.81. Watch both fingers and check palm clearance before lowering. Verify the eight stages, uninterrupted finger contact through docking and the two final tray contacts. Compare with swapped recordings via `python3 sim/robot/tests/evaluate_weigh.py twins --episodes 2`.

- For [two-arm inspection](../../../docs/dual-arm.md), run `python3 sim/robot/examples/dual_arm.py` and compare it with `--impulse 0`. One arm transports the part and the other carries a depth camera. A palm range imbalance triggers inspection. Retry one obstructed view from lower down, then stop with the grasp held if evidence is still insufficient. Check the second scan, lateral correction and final tray contact. Use `python3 sim/robot/examples/evaluate_grasp.py dual_arm --episodes 120` to compare fixed, uncorrected, rotation-only and full runs. The full controller uses known part dimensions and camera calibration.
- For [inertial flight](../../../docs/imu.md), run `python3 sim/robot/examples/inertial.py` and repeat with `--reverse`. Ignore invalid initial samples, read `imu.nav.gyro` in rad/s and `specific_force` in m/s² at each `ticks=1` step. Subtract the gravity contribution in the correct frame. A long step returns only the last sample. IMUs are ideal. Verify all three recoveries independently of the latched goal.

- Start with `./build/kx robot demo printer_cell --require-held` for a fixed reference. For the live seven-stage transfer use `python3 sim/robot/examples/printer_cell.py --seed 42 --noise-mm 2 --dropout .05`. The two fingers support the load by friction. Check the wrist rotation before and after lifting, both finger forces, the open passage and final tray contact. [Print cell](../../../docs/printer-cell.md)
- When testing perception, separate the evaluator from the controller. Give the policy only `run MODEL --sensors-only --record NEW.jsonl` and its calibration. Keep the generated model, seed, positions, object labels, task score and validation trace out of the decision loop. Use [sensor_session.py](../../../sim/robot/examples/sensor_session.py) to record and replay. `--noise-mm` and `--dropout` affect range measurements only.
- Use `scan.distances` in metres. A null value means the beam missed or dropped out. Repeating the same beam in one tick returns the same sample. On missing input, stop motion or hold the load and reacquire within a bounded number of steps. Inspect `touch[name].contact` and `force` in newtons. Contact alone does not establish which object is present. [Unlabelled vacuum transfer](../../../docs/blind-unload.md) and [tilted workpiece](../../../docs/righting.md) give examples.
- Compare the sensor stream byte for byte against a fresh replay using identical options. After the policy exits, replay without sensor restrictions and check `--require-held`, checkpoint order and terminal pose. To compare against the original tape on identical variants run `python3 sim/robot/examples/evaluate_grasp.py printer_cell --episodes 120 --seed 0`. Preserve failed attempts and report the tested range.

## Solve a point or pose goal

For a known static setup, try `./build/kx robot plan arm --goal -1.9 1.25 0 --record NEW.jsonl`. Use the actual model and target. Omit `--goal` to use its original point. On goal-free imports use `--reach BODY X Y Z` for a dynamic body. Save the model and exact goal flags alongside the tape. Preserve the original tolerances.

- To keep a part upright with free yaw, use `--up 0 1 0 --angle-tolerance .055 --max-angular-speed .1`. This constrains the local +Y direction to a world unit vector. Use one of `up` or `quat` per goal or checkpoint. Repeat the same flags on replay.
- For a world pose, add `--orient X Y Z W --angle-tolerance R --max-angular-speed S`. Use a unit quaternion, radians and radians per second. Repeat these flags on replay. Check `angle_error` and `angular_speed` as well as the distance. An ordered checkpoint can require simultaneous `contact` with both fingers.
- The planner tries real simulations and replays the best result. Check `success` and `verified` separately. Exit 3 reports an unsuccessful search and leaves no recording. Check the joint limits, contact sequence and available settling time before spending a larger budget.
- For staged motion, start from a step-only tape. For example, run `./build/kx robot plan gantry --goal .65 .2 0 --template sim/robot/tasks/gantry.jsonl --tune rail_x`. Freeze brakes by selecting only the first write with `--tune left@1,right@1` if both drives are set in step 1. Leave suction timing intact. [Planner options](../../../docs/robot.md#plan-a-motion)
- Replay via `./build/kx robot run MODEL --script NEW.jsonl --require-held` with the same goal flags. Inspect contacts for unintended collisions. Report both baseline and terminal distance. If changing conditions matter, run a feedback controller.

## Observe, act and verify

Start `./build/kx robot run MODEL --record NEW.jsonl --require-success` with a persistent pipe. Omit the success flag for a model without a goal. Read the initial JSON line before writing. Send one line at a time, flush, and read exactly one response before deciding again.

- Send `{"op":"step","ticks":6,"set":{"left":4,"right":4}}` for the rover. Select only drives listed in the observation. Values persist, so send explicit zeros to brake. Use 1–2400 ticks per step at 120 Hz. Use short steps near contact.
- Check `ok`, position `p`, linear velocity `v`, ray `hit` and `distance`, joint effort and gripper `attached`. A null ray hit means no return within range. Require real contact for suction. Verify release before counting delivery. Use these privileged fields only in the full observation mode.
- For an onboard view use `--camera front --frames NEW_DIR` on the rover. For CPU-only perception send `{"op":"scan","ray":"front","width":33,"height":21}`. In full observation mode use the `ids` array to index `labels`, and treat −1 as a miss. Brake and reacquire on a lost target. [pick.py](../../../sim/robot/examples/pick.py) uses a scan to locate a package across changing layouts.
- For tasks with `checkpoints`, inspect the required order and any `maintain` conditions. Watch `passed` and each `completed_at`. A future stage can be physically satisfied before it counts. For a two-finger lift, `exclusive:true` requires exactly the listed contacts. Set `contact_until` to a later checkpoint ID to enforce this at every tick through that stage. A nonnegative `contact_lost_at` invalidates the attempt even if contact resumes. Reset before retrying. In [the printer task](../../../docs/printer.md), verify the portal, locate the part with `profile`, check `gap` and physical contact, then confirm transfer, release and door closure. Use `--follow-scan --frames NEW_DIR` for aligned RGB views of successive scans. Run `python3 sim/robot/examples/unload.py --dx .14 --dz -.1` to test a displaced part.
- Use `{"op":"observe"}` to resample without stepping and `{"op":"reset"}` to reconstruct the world. Close stdin to finish. A rejected input does not advance time. Record the error and start a clean trial for acceptance.
- Bound the number of actions. Check `goal.success`, `completed_at` and final `held` separately. Success stays true after a later departure. Inspect the final pose, velocity and contacts for a stable finish.
- Replay with `./build/kx robot run MODEL --script NEW.jsonl --require-success`. Compare ticks, final state and success with the original episode. Add `--capture END.png` or `--frames NEW_DIR` for GPU evidence. Use repeated `--visual BODY FILE [--scale N]` for up to 16 rigid meshes. For an external [studio view](../../../docs/studio.md) add `--studio`. With `--frames NEW_DIR --fps 24`, add `--frame-range 48 71` to save only the third second. The simulation runs to completion. Avoid GPU flags on a CPU-only host.

## Change a machine

Export a preset with `describe` to a new file. Change only requested fields. Validate it with `describe FILE`, review the diff, and run the same actions before tuning. Preserve the source model, goal tolerances and initial failure as controls. See [hover.py](../../../sim/robot/examples/hover.py) for a closed loop that adapts thrust to changed mass.

For locomotion use [walker](../../../docs/walker.md) and compare with foot friction set to zero. For a local URDF, follow [the importer limits](../../../docs/urdf.md). Inspect the imported origin, quaternion, inertia, compound collision shapes and clearances. Use scheduled model `impulses` for repeatable disturbances. Keep them identical in the baseline, feedback and replay runs. [recover.py](../../../sim/robot/examples/recover.py) tests disturbance rejection with forward and reversed impulses. Welded pairs may have collisions disabled. [park.py](../../../sim/robot/examples/park.py) tests a heavier chassis with sensor loss.

Use `make robot-verify` to check [bounded stage and hold semantics](../../../docs/robot-verify.md) after a scoring change. The reference enumerates two bodies over six ticks.

Report the exact model and commands, measured errors, completion tick, replay agreement and any unresolved limitations. Treat simulation results as evidence about this model only.
