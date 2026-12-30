# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D & Voyager-class 3D world/game engine written in pure [K](https://github.com/kense-labs/klang). Its pure domain core runs fixed-step simulations in [KRun](https://github.com/kense-labs/krun), while its 3D runtime pairs Box3D multi-threaded rigid-body physics/destruction, deformable crater heightfields, a Voyager first-principles SDL3 GPU renderer (GPU-baked PMREM IBL, 3-CSM PCSS, 4-MRT OpenPBR/Clearcoat/SSS/Sheen/POM, GTAO, universal SSGI & 44-step SSR, 3D Froxel volumetric fog, Catmull-Rom TAA, Bokeh DoF, 5-mip Bloom, AgX/PBR-Neutral/ACES, 12 AOVs), occluded HDR spatial audio, the LLM-native **`kx_world`** studio (`games/voyager`), and the playable showcase **`KX Breach`** (`games/breach`).

[Robot Use](#robot-use) · [KX Voyager](docs/voyager.md) · [KX v4.0 深度优化计划](docs/KX_V4_PLAN.zh-CN.md) · [Enterprise GA execution plan](docs/KX_ENTERPRISE_GA_EXECUTION_PLAN.zh-CN.md) · [k-gfx v2 release prep](docs/KX_GFX_V2_RELEASE_PREP.zh-CN.md) · [Enterprise GA Matrix](docs/ENTERPRISE_GA.md) · [Changelog](CHANGELOG.md) · [Build & test](#build-the-engine) · [KX Breach MVP](#kx-breach-3d-showcase) · [Formal verification](#formal-verification) · [Engine architecture](#engine-architecture) · [AI and replay](#ai-and-replay) · [Diagram atlas](docs/architecture/README.md)

## M1 rain lane

`make rain-preview` runs the real-time camera path. Space pauses playback,
R toggles wet surfaces and Esc closes the preview. The [rendering guide
(Chinese)](docs/rain.zh-CN.md) covers dependencies, HDR and motion checks,
the sampling comparison and offscreen timings.

## M0 standalone engine and flagship client

`make sdk-test SDK_FLAGS=` builds the engine, a minimal external client and
the new `games/flagship` package outside the workspace. See the
[M0 guide (Chinese)](docs/m0.zh-CN.md) for native Vulkan checks and timing
limitations. The static material preview is a calibration fixture.

## KX v4.0 first vertical slice

The current worktree contains the first KX v4.0 implementation slice. It
connects versioned shader and PSO artifacts, a KPS2 SHA-256 PSO envelope, live G-buffer PSO warm-up, a
double-context frame pipeline, deterministic multi-core chunk work and the
100,000-instance GPU benchmark to the production renderer. `kx_cook` emits a
versioned PSO and KCM3 dependency manifests inside the cooked pak and verifies
both during `--verify`.

The SDL_GPU fallback remains the active backend. Runtime PSO manifest loading
is connected to `Renderer3D` and `kx_world --pso-manifest`, with malformed
records rejected before frame zero. Native Metal, D3D12 and
Vulkan queue, heap, descriptor, mesh shader and ray query paths remain gated
until their implementations and four-machine evidence are available. See the
[v4.0 plan](docs/KX_V4_PLAN.zh-CN.md) and the [RHI v2 plan](https://github.com/kense-labs/k-gfx/blob/main/RHI_V2_PLAN.md).

The release evidence is fail-closed. `make v4-baseline` records the KX and
`k-gfx` revisions, lockfile digests, domain-module count and host toolchain
without inventing performance measurements. `make kx-server-pressure-test`
builds the live server and runs 64 real loopback UDP endpoints with packet
loss, jitter, duplicate packets and wire reordering. The command fails if any
socket handle remains live. Four-machine performance fields remain pending
until Metal, D3D12, Vulkan and AMD D700 captures are available.
`make gpu-bench FRAMES=900 REPORT=performance.json BACKEND=Metal HARDWARE_EVIDENCE=1` can emit a `kx.v4.performance.v1` report. Measured captures must pass `make v4-gate REPORT=performance.json`. The gate
rejects identity-only reports, missing metrics, runtime shader compilation,
frame-time budget violations, non-zero handles and captures without hardware
evidence.

Run `make v4-host-preflight HOST=mac-arm64 BACKEND=Metal OUT_FILE=preflight.json`
before a physical capture. Add `SSH_TARGET=4090` or another configured SSH
target for remote hosts. The preflight records real toolchain and driver probes
and returns non-zero when a required probe is unavailable.

Create the fail-closed GA evidence envelope with
`make v4-ga-evidence OUT_FILE=ga.json HOST=mac-arm64 BACKEND=Metal STATUS=pending`
and validate it with `make v4-ga-verify REPORT=ga.json`. A measured envelope
requires current commits, clean worktrees, ready preflight, performance data,
all gates and zero live handles.

`make kx-server-pressure-test REPORT=network.json` writes a live
`kx.v4.network.v1` report. `make network-gate REPORT=network.json` requires 64
real UDP endpoints, packet loss, wire reordering, duplicates, jitter, seamless
travel, spatial delta evidence and zero socket handles.

The Iris replication envelope carries a schema version, monotonic sequence,
baseline and field mask. Network reports must include
`replication_schema_version`, `replication_packets`, `replication_fields`,
`replication_bytes` and `replication_acks`. `make v4-wiring-audit` checks live
source edges for RHI, RDG, frame context, Nanite, Lumen, VSM, SVT, Cook, PSO
and server paths. KCM3 rejects zero source digests, invalid records, duplicate
IDs, out-of-range edges and reachability mismatches, and falls back to a full
recook when the previous manifest is unreadable.

### GitHub access on macOS

When a local macOS resolver cannot resolve `github.com`, run
`tools/fix_github_dns_macos.sh "Wi-Fi"` from a real Terminal session. The
helper checks the resolver first, changes DNS only when resolution fails, flushes
the resolver cache, and verifies the configured Git remote. Use `FORCE_DNS=1`
only when an explicit DNS refresh is required. A browser or VPN can have a
separate network path from a sandboxed terminal, so a browser check alone does
not prove that Git can open SSH or HTTPS sockets.
If DNS succeeds but SSH port 22 remains blocked, switch the remote explicitly
to `https://github.com/kense-labs/kx.git` and use the configured GitHub
credential helper.

## Robot Use

**[Connect an Agent to Voyager V7](docs/agent-mcp.md)** with `make agent` and `python3 -B tools/kx_mcp.py`. The local MCP service exposes 11 robot tools alongside 44 world tools. Use `robot_use` for a task, or control motors at 120 Hz with `robot_step`. Verify the session and load an observation-only snapshot into the V7 renderer. For CPU-only operation append `--robot-only`.

[One instruction interface](docs/robot-use.md) covers all 34 presets. Run `python3 tools/robot_use.py --list` for bilingual examples, distances and units. Try `k task use -- roller 'move to target and hold' --out build/first-run`. Seven different devices expose the same pair of anonymous controls. The policy probes them and uses camera measurements to choose position, velocity or acceleration feedback.

[Test each grip](docs/guard.md) before carrying a part. The gantry can retry with more force, refuse a load, and return earlier parts to their original pads. Compare jaw speeds on recorded tasks and check the peak impact separately from sustained force.

[Learn a rearrangement from demonstrations](docs/arrange.md). Show a two-finger gantry paired RGB-D images of a table before and after a job. It can request another demonstration, move four free parts using one empty pad, and check the result of each lift. The same instruction and starting view can produce different arrangements.

[Guiding a passive handle](docs/fixture.md) uses the same camera and contact controller on a Cartesian stage, a skew stage and a rotary extension arm. It probes three anonymous motors, inserts a pin, estimates the path from the handle’s motion and retracts the pin. Run the locked version to check how it responds to a jam.

[Gentle placement](docs/landing.md) works across four two-finger machines. Try `python3 tools/robot_use.py dual_arm 'orient and gently place the part' --out build/seat`. The gripper measures the tray from depth, senses the load transfer, then releases in stages. A separate replay checks the handoff at 120 Hz.

[Active inspection](docs/active-view.md) moves a second arm to see around an obstruction, checks the grasp and corrects a tilted part before unloading. Try `python3 tools/robot_use.py dual_arm 'inspect from another angle, unload and close the door' --out build/inspect`. The guide also covers generated obstacles and paired tests.

Use [visual motion fitting](docs/fit-motion.md) to approach three new targets on the same rewired machine. `--fit-motion` measures both directions of each servo. Adding `--learn-from` allows verified historical images to supply the opposite directions after a successful match. The controller can inspect small differences between similar silhouettes. Try the new [three-axis polar inspection arm](docs/novel-holdout.md).

[Reuse visual experience after rewiring](docs/retarget.md). A policy can probe three to eight anonymous position servos, check the new order and polarity against a verified session and reapply a learned pose. Try the four-axis stamp, five-axis positioner or seven-axis rail arm. A repeated lack of visible response stops the default adaptive policy.

[Follow a demonstrated path](docs/sequence.md) from ordered depth images. The agent can revisit a pose, recheck it after a servo zero shift and correct the return motion. Generate a three-stop cylindrical arm with `python3 tools/robot_station.py tower --path 3 --seed 130800 --out build/tower`. Use `follow the depth path` with the resulting model and reference. The simulator checks every stop.

[Depth-only imitation](docs/geometry.md) aligns an unmarked wrench, offset driver or C-frame gauge. Use `bench`, `lathe` or `mill` with `align by depth`. A [teaching CLI](docs/teach-depth.md) turns a simulated demonstration into a task with a physical goal and three depth images.

[3D pose alignment](docs/pose.md) adds two generated six-axis workstations. The controller chooses live RGB-D views, probes anonymous motors and corrects both position and orientation. Supply `--demonstration` to photograph a separate simulated trial.

A [two-joint arm](docs/probe.md) can learn its own motion from range readings, reuse the calibration for another destination and detect reversed motors. The gantry scans for obstacles before carrying a load.

Use the [Agent Skill](.agents/skills/kx-robot-use/SKILL.md) or drive the KX simulator over stdin and stdout. The 34 built-in robot presets share the same 120 Hz Box3D runtime and optional SDL3 GPU view. The physics runtime, model parser, protocol and renderer are K. Python provides example controllers, a URDF converter and black-box tests.

```sh
k install --locked
make robot
./build/kx robot list
./build/kx robot demo weigh --require-held
work=$(mktemp -d build/agent.XXXXXX)
python3 tools/robot_use.py spherical 'move to target and hold' --out "$work/aim"
python3 tools/robot_use_verify.py "$work/aim"
python3 tools/robot_motion.py crane --delay 8 --kick .34 --seed 71 --out "$work/crane"
python3 tools/robot_motion_decisions.py "$work/crane"
python3 tools/robot_rhythm.py keys --wiring 7 --out "$work/keys"
python3 tools/robot_rhythm_decisions.py "$work/keys"
python3 tools/robot_grip.py near --condition slick --out "$work/grip"
python3 tools/robot_grip_decisions.py "$work/grip"
python3 tools/robot_task.py scara 'press red, then push the blue puck to the green target, then press gold' \
    --post crossing --seed 3 --out "$work/route"
python3 tools/robot_task.py belt_cell 'divert the middle block into the side tray' --seed 4 --out "$work/belt"
python3 tools/robot_practice.py polar --out "$work/practice" --noise-mm 5 --dropout .1 \
    -- python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
python3 tools/robot_agent.py weigh --out "$work/sort" --noise-mm 2 --dropout .05 \
    -- python3 sim/robot/examples/weigh_policy.py
./build/kx robot demo dual_arm --require-held
python3 sim/robot/examples/dual_arm.py
python3 sim/robot/examples/inertial.py
./build/kx robot demo printer_cell --require-held
python3 sim/robot/examples/printer_cell.py --seed 42 --noise-mm 2 --dropout .05
./build/kx robot plan arm --goal -1.9 1.25 0
./build/kx robot demo walker --require-held
python3 sim/robot/examples/unload.py --dx .14 --dz -.1
./build/kx robot demo gantry --require-success
./build/kx robot demo gantry --view --visual parcel sim/robot/assets/parcel.gltf
python3 sim/robot/examples/park.py
python3 sim/robot/examples/recover.py
python3 sim/robot/examples/pick.py --episodes 100 --seed 0
make robot-test
make robot-verify
```

On the [moving conveyor](docs/belt-policy.md), choose a part by colour or position. The controller estimates its speed from [cropped RGB-D scans](docs/crop.md) to time the pusher. For [in-motion avoidance](docs/watch.md), the arm monitors the post while pushing and replans when it moves. Replay either example with `./build/kx robot demo belt_cell --studio --view` or `./build/kx robot demo watch --studio --view`.

Give a [short Chinese or English instruction](docs/instructions.md) to [press keys and push pucks](docs/route.md). The original three tables retain their frozen motor calibrations. If a post slides after the initial scan, the controller looks again and replans. KX checks [collisions and extra presses](docs/contact-pairs.md) at each tick. Watch the recorded run with `./build/kx robot demo route --studio --view`.

The [same policy](docs/transfer.md) can operate a Cartesian gantry, oblique slides, a telescopic arm and a SCARA arm. It fits the horizontal mechanism from encoder and [range](docs/ranges.md) readings, checks previously learned parameters after rewiring and can turn a workpiece to fit a [physical socket](docs/socket-tray.md). Run `./build/kx robot demo fit --studio --view` or use `python3 tools/robot_transfer.py scara near --wiring 7 --socket 17 --out build/fit-run` with a new output path.

The [adaptive gripper](docs/grip.md) estimates camera pose from the table, tests a short lift, and changes motor effort if the part slips. The controller waits for the tray to support the part before opening. A separate replay checks both finger loads at every simulation tick. Try `./build/kx robot demo grip --view --studio` to see the recorded motion.

Use [`--discover`](docs/discovery.md) to probe anonymous drives on all five tables, including the [skew gantry](docs/skew.md) and [Compass swing arm](docs/compass.md). Try `--wiring 7 --load FIRST/experience.json` on a second discovery run to check a learned mapping after reversing all three axes. [Replay the decisions](docs/decisions.md) without KX using `python3 tools/robot_decisions.py EPISODE`.

For spatial press and push tasks, [`--depth`](docs/depth-table.md) makes the camera report only distances. [Vary shapes and layout](docs/workshop.md) with `--variant` or just recolour the scene with `--paint`. [Teach a name](docs/teaching.md) with `tools/robot_teach.py` using only the `observations.jsonl` files from two contrasting demonstrations. Refine it with human feedback, run it with `--lesson` and set an independent scoring objective with `--expect`.

Use [one controller](docs/panel.md) on a Cartesian plotter, a telescoping arm and a SCARA robot. The policy finds coloured keys from [RGB-D scans](docs/rgbd.md), probes the motors and learns how joint commands move a stylus. The [practice driver](docs/practice.md) starts a fresh simulation on every attempt and carries the learned calibration into the next one. Watch a recorded run with `./build/kx robot demo scara --studio --view`.

[Learn to control a moving load](docs/motion.md) on a tilting plate, a bridge crane or a four-thruster platform. One policy probes the motors, estimates their response and tracks a reference image through two disturbances. Try `--sensor ranges` for paired distance readings or change the [motor delays](docs/delay.md).

[Timed practice](docs/rhythm.md) learns wiring and response delays from failed attempts on a [keyboard or stamping press](docs/keyboard.md) and [four pendulum hammers](docs/chimes.md). Replay a performance from switch readings with `--imitate`, adjust tempo with `--respond` and [synthesize the recorded notes](docs/music.md). The simulator grades both edges of every [physical switch](docs/switches.md).

[Bounded checkpoint checks](docs/robot-verify.md) exercise 8,192 two-body motion sequences for stage order, hold times, replay and reset. The same target [checks contact windows and touch counts](docs/verify-pairs.md).

In [weigh and sort](docs/weigh.md), the gripper locates parts from unlabelled depth scans and weighs them with a [wrist force/torque sensor](docs/wrench.md). Run `python3 sim/robot/examples/weigh.py --masses 1.32 .58` to reverse the destinations without changing either shape. Connect a [local policy process](docs/robot-agent.md) or watch the fixed demonstration with `./build/kx robot demo weigh --studio --view`. See [GPU capture](docs/studio.md) to export a clip.

Try [two-arm inspection](docs/dual-arm.md) when a part turns in the gripper after lift. A second arm moves a depth camera into position. The gripper corrects its angle, measures again and compensates for lateral displacement. Run `python3 sim/robot/examples/dual_arm.py --impulse 0` for the undisturbed case. For flight control, the [inertial example](docs/imu.md) recovers from three impulses using a six-axis IMU and range sensors.

The [print cell](docs/printer-cell.md) combines a sliding door, a sloped print bed and a two-finger gripper. The live example estimates the lean from unlabelled depth, checks both finger loads and lifts the part upright before bringing it through the door. `demo` replays a fixed recording. To run with restricted observations use `--sensors-only` and score the tape in a separate replay.

Start with a rover, articulated arm, vacuum gantry, conveyor, four-point thruster or quadruped that can stand and [walk](docs/walker.md). Try a [five-stage printer unloading task](docs/printer.md) with two mounted sensors. Use [`robot plan`](docs/robot.md#plan-a-motion) to search for controls and verify the result in a fresh world. Export JSON to change the machine. Read joint effort, contacts, body poses and range images while stepping. Replay the resulting commands and check the goal hold. See the [CLI, units and scene schema](docs/robot.md) and [URDF subset](docs/urdf.md). This is a simulator with simplified collision geometry. It has no physical robot driver.

## Build the engine

Install the K compiler (`>= 0.8.5`), Make and [Zig](https://ziglang.org/download/). To run headless KRun suites and multiplayer kernel adjudication, install [KRun](https://github.com/kense-labs/krun) and [knix](https://github.com/kense-labs/knix). The [Makefile](Makefile) looks for sibling builds in `../krun` and `../knix`. You can set `KRUN` and `KRUN_KNIX_BIN` to override the executable paths.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
k install --locked
# On a cold machine, populate the CLI's native package cache before offline tests.
mkdir -p build
k build sim/robot/bin/kx.k --locked --stdlib . -o build/warm-kx
make                # Build headless KRun engine_tests
make test           # Architecture + engine_tests + relay + breach E2E, leak/anti-zombie & GPU smoke
make native-test     # Run without a Linux guest runtime
make native-gpu-test # SDL3 GPU and local two-process checks
make leak-test       # Check subprocess cleanup, handles and RSS
```

Tested with K 0.9.0, Zig 0.14.1 and KRun 2.2.0. On macOS arm64 some optimized Linux guests fail in knix. The Makefile retains K and machine code optimization and skips LLVM IR optimization for these guests with `-Xclang -disable-llvm-passes`. This can affect guest performance. On this platform the V7 engine test guest uses C `-O0` with `-fsanitize=undefined -fsanitize-trap=undefined` so a violation stops the process directly. The same suite runs natively with debug checks. Native 3D builds use their usual flags.

## KX Voyager (Universal LLM 3D World & Godot-Aligned Engine)

`games/voyager` provides a declarative `.kxworld` JSON world IR, native Pure-K **MCP v7.0.0** JSON-RPC 2.0 server (`44` tools), Bob/Sculta-compatible native **`.pipe` procedural solid modeler** (`solid_model.k` + `model_pipe.k`: watertight primitives, Local BSP CSG `add`/`cut`/`intersect`, `bevel`/`inset`/`shell`/`mirror`/`taper`/`twist`/`bend`, millisecond watertight/genus/gap checks, `--variant` batching, and native `.glb`/`.stl`/`.obj` export), incremental LLM patching, `PackedScene` prefab instancing, Godot-aligned `SceneTree` (lifecycle notifications, `%UniqueName`, `Groups`/`call_group`, `Signals`, `ProcessMode`, `Area3D` layers), `UndoRedo` transaction history, 12×4 `Tween` / `BlendSpace1D/2D` / `AnimationTree` state machines, Multi-Layer `NavigationServer3D` (elevated decks, `NavLink3D`, live `NavObstacle3D`, A* + Funnel + RVO2 crowd avoidance), `InputMap`, `CharacterBody3D`, 6-plane frustum + CSM cascade culling + Multi-LOD `VisibilityRange`, `512×512` `tex_canvas` decals, Loop SubD, binary `.glb`/glTF/OBJ & 46 procedural kits, headless multi-camera/multi-AOV rendering, and an interactive Godot-style live-reload Studio (`build/kx_world` with Scene Tree dock, Node3D Inspector, Undo/Redo, and 3D raycast picking). See [docs/voyager.md](docs/voyager.md).

```sh
make voyager        # Launch interactive live-reload studio on Wet Forest Rally
make voyager-test   # Run E2E/GLB/patch/zero-leak suite + render flagship rally & town worlds
```

## KX Breach (3D Showcase)

Use [`$kx-scene-author`](.agents/skills/kx-scene-author/SKILL.md) to export a blueprint, change an object by UID, compare unaffected objects and welds, then preview both versions.

`games/breach` is a playable Frostbite-aligned destruction sandbox built entirely in pure K:

```sh
k task dev                               # Build and launch KX Breach (1440x900)
make breach                              # Equivalent Make target
make breach-bundle                       # Package signed macOS build/KX-Breach.app
make breach-server                       # Start LAN server with KRun kernel certification
k task dev -- --connect 127.0.0.1 18766  # Join live LAN room from 1-2 clients
```

- **Structures and terrain**. Welding, recursive box and cylinder splits in local object space, inherited materials and momentum, and a deformable collision heightfield.
- **Driving and weather**. Press `V` to drive, `C` to toggle the cockpit and `L` for weather. Run `make crossing-test` to compare two 20-second drives. See [telemetry and wipers](docs/vehicle.md).
- **Scenes and assets**. Use `F2` or `make build/scene` to edit a blueprint. The CLI changes objects by UID and binds up to 16 GLB or glTF models to different bodies with independent local offsets and scales. The first can play an animation. The rest follow their bodies in their initial poses. Plants and rocks stream by cell while physics objects remain resident. See [scene editing](docs/scene.md) and [glTF, skinning and animation](docs/gltf.md).
- **Multiplayer**. KRun adjudicates the HTTP LAN path. Optional UDP loopback exchanges positions and ordered events between local processes. Each process simulates its own rigid bodies. See [network behavior](docs/network.md).
- **Engine services**. Breach uses InputMap, CharacterBody3D, AudioBus, undo history and frustum culling from the same engine as KX Voyager.
- **Renderer, SSR, Volumetrics, GI, Decals, TAA & HDR Audio**: 2-cascade 2048² Vogel-PCF CSM shadows, `RGBA16F` 13-material triplanar PBR + Kaplanyan Specular AA + data-driven Material SSBO, 64-light dynamic SSBO (blasts, crater fires, RPG glow, IFV dual headlights, Dusk/Storm floodlights), real-time 108-probe 3D Irradiance Grid GI (`DEBUG_GI`), 128 persistent world-space decals (`DEBUG_DECALS`), Halton(2,3) jittered TAA (`prev_view_proj` + 3×3 YCoCg clamp), 24-step wet-puddle Screen-Space Reflections (SSR), 8-tap Screen-Space Contact Shadows, 3D analytical volumetric spotlight cones & smooth 32-tap sun god-rays, Golden/Storm/Dusk presets (`L`), 16-tap IGN SSAO, Bloom + FXAA + FidelityFX CAS + ACES, 16k GPU compute sparks, and canyon-reverberant raycast-occluded Frostbite HDR audio.

## Formal verification

- **Native K SMT**. `make verify-k` now discovers every `engine/domain/*.k` module automatically. The current tree contains 176 modules. The v4 first-slice modules have been checked with the builtin solver and fail closed on counterexamples, vacuous proofs, weak specifications, unknown results and failed obligations.
- **First-slice evidence**. `frame_pipeline.k` passes 6/6 builtin obligations, `rdg_graph.k` passes 10/10 and `pso_cache.k` passes 4/4. `FramePipeline.tla` covers double-context ownership, submission, reclamation and the two-context bound.
- **Full-stack gates**. The existing v3 gates cover live RDG, Nanite, Lumen, VSM, cooking, the dedicated server and MCP. The v4 GPU benchmark adds a fixed 100,000-instance scene with P99 and frame-spike assertions. Native GPU execution and four-machine release evidence remain pending when the required dependency cache and hosts are available.
- **V7 and CBMC**. The upstream [verification report](verification/README.md) covers the historical TLA+ specifications and CBMC rules. Run `make verify` for the current V7 checks followed by the [Iris delivery checks](docs/network.md#iris-cbmc). Run `make verify-iris` for Iris alone and `make verify-frozen` for the historical proof entry.

## First system

Save this code as `movement.k` in the repository root. It attaches position, body and velocity components to an entity, runs the built-in movement system once and verifies that the entity moved from (0, 0) to (3, 0).

```k
import engine.domain.ecs;
import engine.domain.spatial;

fn main() {
    var world = ecs::World { .. };
    let id = ecs::spawn(world);
    ecs::put(world, id, spatial::LOCAL, 0, 0);
    ecs::put(world, id, spatial::BODY, 1, 1);
    ecs::put(world, id, spatial::VELOCITY, 3, 0);
    spatial::integrate(world);
    let position = ecs::get(world, id, spatial::LOCAL);
    assert(position.x == 3 && position.y == 0);
    print("ok movement");
}
```

```sh
k run movement.k --stdlib .
```

## Engine architecture

KX uses domain-driven design (DDD) to separate responsibilities and an entity component system (ECS) to manage runtime state.

![KX architecture and module boundaries](docs/architecture/architecture.svg)

[Architecture and workflows for all 13 modules](docs/architecture/README.md) · [Frame lifecycle](docs/architecture/frame.svg) · [Record and verify](docs/architecture/workflow.svg)

| Engine layer | Responsibility |
| --- | --- |
| [Domain](engine/domain) | Pure KRun-safe rules: ECS, snapshots, spatial, animation, input, sessions, Q-learning, Godot-aligned `scene_tree`, `tween`, `input_map`, `char_body`, `nav3d`, `audio_bus`, plus 3D destruction/welds, particles, HDR audio, crater terrain, `world_ir`, `tex_canvas`, `subd`, `gltf`, `.obj`, and multiplayer `net_sync` |
| [Application](engine/application) | 2D plugins/scheduling/sprites plus 3D `physics3d` (Box3D + `CharacterBody3D`), `render3d` (SDL3 GPU OpenPBR/CSM/GTAO/SSGI/SSR/Froxel/Frustum Culling), and `audio_mix` (48 kHz HDR + `AudioBus` DSP mixer) |
| [Infrastructure](engine/infrastructure) | Network requests, replies, asset I/O and KRun subprocess execution |
| [Public interfaces](engine/interfaces) | `engine.k` (2D pipeline), `engine3d.k` (3D Frostbite composition root), and `world_runtime.k` (Voyager V6 runtime) |

The `engine_pipeline` function in the [engine tests](engine/tests/engine_tests.k) shows the full loop. Call `engine::install_2d` to install spatial, animation and sprite systems. Register custom systems with `app::add`, then call `app::compile_schedule`. Each frame, `engine::update` advances the simulation and draws sprites. Systems run serially and deferred commands take effect at stage boundaries. See the [architecture guide](docs/architecture.md).

## AI and replay

- **Policy learning.** Use [tabular Q-learning](engine/domain/learning.k) for tasks with finite state and action spaces. Initialize the table with `learning::init`, select an action with `learning::best` and pass the reward and next state to `learning::learn`. Action IDs start at 1.
- **Input replay.** Record and retrieve inputs by simulation tick with [input history](engine/domain/input.k). To check determinism, start from the same initial state and replay the inputs in order.
- **State recovery.** After flushing pending commands at a stage boundary, call [`snapshot::capture`](engine/domain/snapshot.k) to save built-in components. Restore the world with `snapshot::restore`. The caller must save the scheduler, messages and external typed columns separately.

## Contributing

For simulation changes, add a regression case to the [engine tests](engine/tests) and run `make engine-test` and `make boundaries`. If you change a snapshot or input format, describe how it affects existing replays.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
