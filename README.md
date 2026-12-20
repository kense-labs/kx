# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D & Frostbite-aligned 3D game engine written in pure [K](https://github.com/kense-labs/klang). Its pure domain core runs fixed-step simulations in [KRun](https://github.com/kense-labs/krun), while its 3D runtime pairs Box3D multi-threaded rigid-body destruction, deformable crater heightfields, `JOINT_WHEEL` vehicles, a multi-pass SDL3 GPU renderer (CSM + PBR + SSAO + Bloom/ACES + 16k GPU compute particles), occluded HDR spatial audio, and the playable showcase **`KX Breach`** (`games/breach`).

[Build & test](#build-the-engine) · [KX Breach MVP](#kx-breach-3d-showcase) · [Formal verification](#formal-verification) · [Engine architecture](#engine-architecture) · [AI and replay](#ai-and-replay) · [Diagram atlas](docs/architecture/README.md)

## Build the engine

Install the K compiler (`>= 0.8.5`), Make and [Zig](https://ziglang.org/download/). To run headless KRun suites and multiplayer kernel adjudication, install [KRun](https://github.com/kense-labs/krun) and [knix](https://github.com/kense-labs/knix). The [Makefile](Makefile) looks for sibling builds in `../krun` and `../knix`. You can set `KRUN` and `KRUN_KNIX_BIN` to override the executable paths.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make                # Build headless KRun engine_tests
make test           # Architecture + engine_tests + relay + breach E2E, leak/anti-zombie & GPU smoke
make leak-test      # Stress-test GPU/Physics/Audio/UI/Child handles + OS RSS & zero-zombie gate (`k task leaks`)
make verify         # Reproduce TLA+/TLC + CBMC formal proofs
```

## KX Breach (3D Showcase)

`games/breach` is a playable Frostbite-aligned destruction sandbox built entirely in pure K:

```sh
k task dev                               # Build and launch KX Breach (1440x900)
make breach                              # Equivalent Make target
make breach-bundle                       # Package signed macOS build/KX-Breach.app
make breach-server                       # Start LAN server with KRun kernel certification
k task dev -- --connect 127.0.0.1 18766  # Join live LAN room from 1-2 clients
```

- **Destruction & Terrain**: Box3D SI-calibrated weld fracture, convex hull OBJ debris shards, barrel chain-reaction fuses, and real-time 48×48 crater heightfield deformation.
- **Vehicles & Controls**: Free-Cam, FPS capsule walk (`F`), and drivable 4-wheel `JOINT_WHEEL` armored vehicle (`V`), plus FrostEd-lite in-game scene editor (`F2`, `.kxscene` save/load) and one-click `F9` feedback snapshot (`feedback/report.jsonl` + PNG).
- **Renderer, Atmosphere & HDR Audio**: 2-cascade 2048² rotated Vogel-PCF CSM shadows, `RGBA16F` 13-material triplanar procedural PBR + Kaplanyan Specular AA + distance bump fade, 4 dynamic blast lights + Dusk floodlight spotlights, volumetric sun god-rays, Golden Hour / Overcast Storm (rain streaks + wet reflections) / Dusk weather presets (`L`), 16-tap IGN SSAO + 7-tap bilateral blur, Bloom + FXAA + FidelityFX CAS + ACES, 16,384 GPU compute sparks + FBM fireballs/smoke, 64-tree sculpted alpine forest + boulders + 280 wind-swaying grass tufts, gloved FPS weapon viewmodels, Battlefield compass/hitmarker/score HUD, and raycast-occluded Frostbite HDR dynamic loudness audio.

## Formal verification

Run `make verify` to reproduce all frozen [TLA+/TLC](specs/tla) protocol, destruction-chain, and resource-lifecycle/anti-zombie proofs (`DestructionChain`, `DestructionSync`, `ResourceLifecycle` — up to 17.97M states) and [CBMC](bmc) bounded model checks on unmodified K-generated C (`terrain::cell_index`, `mesh_obj::parse_face_index`, `net_sync::parse_i64_field`, `net_sync::valid_event`), with 15/15 targeted mutants caught and zero escape hatches. Static architecture checks (`tools/architecture.k`) also ban raw `proc_spawn*` outside `engine/infrastructure/transport.k`, ensuring every subprocess is bounded and reaped. See [verification/README.md](verification/README.md).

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
| [Domain](engine/domain) | Pure KRun-safe rules: ECS, snapshots, spatial, animation, input, sessions, Q-learning, 3D destruction/welds, particles, HDR audio, crater terrain, `.obj` mesh parser, and multiplayer `net_sync` |
| [Application](engine/application) | 2D plugins/scheduling/sprites plus 3D `physics3d` (Box3D), `render3d` (SDL3 GPU PBR/CSM/SSAO/Bloom/Compute), and `audio_mix` (48 kHz procedural HDR mixer) |
| [Infrastructure](engine/infrastructure) | Network requests, replies and KRun subprocess execution |
| [Public interfaces](engine/interfaces) | `engine.k` (2D pipeline) and `engine3d.k` (3D Frostbite composition root) |

The `engine_pipeline` function in the [engine tests](engine/tests/engine_tests.k) shows the full loop. Call `engine::install_2d` to install spatial, animation and sprite systems. Register custom systems with `app::add`, then call `app::compile_schedule`. Each frame, `engine::update` advances the simulation and draws sprites. Systems run serially and deferred commands take effect at stage boundaries. See the [architecture guide](docs/architecture.md).

## AI and replay

- **Policy learning.** Use [tabular Q-learning](engine/domain/learning.k) for tasks with finite state and action spaces. Initialize the table with `learning::init`, select an action with `learning::best` and pass the reward and next state to `learning::learn`. Action IDs start at 1.
- **Input replay.** Record and retrieve inputs by simulation tick with [input history](engine/domain/input.k). To check determinism, start from the same initial state and replay the inputs in order.
- **State recovery.** After flushing pending commands at a stage boundary, call [`snapshot::capture`](engine/domain/snapshot.k) to save built-in components. Restore the world with `snapshot::restore`. The caller must save the scheduler, messages and external typed columns separately.

## Contributing

For simulation changes, add a regression case to the [engine tests](engine/tests) and run `make engine-test` and `make boundaries`. If you change a snapshot or input format, describe how it affects existing replays.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
