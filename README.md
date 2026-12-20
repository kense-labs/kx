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

- **Destruction, Voronoi & Terrain**: Box3D SI-calibrated weld fracture, deterministic 3D Voronoi structural cell fracture (`fracture.k`) driving rebar-studded polyhedral hull shards, lingering smoldering crater fires & embers, barrel chain-reaction fuses, and real-time 48×48 crater heightfield deformation with weathered helipad `"H"` concrete apron markings.
- **Assets, Skeletal Skinning, Frustum Culling & World Partition**: Pure-K glTF 2.0 + binary `.glb` parser (`gltf.k`), skeletal FK/2-bone analytical IK (`skeleton.k`) driving smooth capsule 6-bone GPU-skinned FPS arms & 5-digit gloved hands across all 4 weapons (`SKIN_VS`), hot-reloadable `.kmat` PBR material library (`materials.k`), 6-plane Gribb-Hartmann frustum culling + hysteresis LOD (`culling.k`), and 64m×64m World Partition cell streaming with f64→f32 floating-origin rebasing (`world_stream.k`).
- **Vehicles, Editor & Networking**: Free-Cam, FPS capsule walk (`F`), and drivable 4-wheel `JOINT_WHEEL` armored IFV (`V`), FrostEd v2 in-game editor (`F2`: 3D cyan placement preview gizmo, Undo/Redo stack, `.kxscene` save/load, live `.kmat` hot-reload), rolling 60-frame pass profiler (`profiler.k`), Quality Tiers (`Low/Med/High/Ultra`), one-click `F9` feedback snapshot, KRun-adjudicated LAN sync, plus 24-byte binary UDP prediction/reconciliation (`net_udp.k` + `udp_transport.k`).
- **Renderer, SSR, Volumetrics, GI, Decals, TAA & HDR Audio**: 2-cascade 2048² Vogel-PCF CSM shadows, `RGBA16F` 13-material triplanar PBR + Kaplanyan Specular AA + data-driven Material SSBO, 64-light dynamic SSBO (blasts, crater fires, RPG glow, IFV dual headlights, Dusk/Storm floodlights), real-time 108-probe 3D Irradiance Grid GI (`DEBUG_GI`), 128 persistent world-space decals (`DEBUG_DECALS`), Halton(2,3) jittered TAA (`prev_view_proj` + 3×3 YCoCg clamp), 24-step wet-puddle Screen-Space Reflections (SSR), 8-tap Screen-Space Contact Shadows, 3D analytical volumetric spotlight cones & smooth 32-tap sun god-rays, Golden/Storm/Dusk presets (`L`), 16-tap IGN SSAO, Bloom + FXAA + FidelityFX CAS + ACES, 16k GPU compute sparks, and canyon-reverberant raycast-occluded Frostbite HDR audio.

## Formal verification

Run `make verify` to reproduce all frozen [TLA+/TLC](specs/tla) proofs (`DestructionChain`, `DestructionSync`, `ResourceLifecycle`, `UdpReconciliation` — 8 configs, 15 safety invariants, up to 17.97M states) and [CBMC](bmc) bounded model checks on unmodified K-generated C (`terrain::cell_index`, `mesh_obj::parse_face_index`, `net_sync::parse_i64_field`, `net_sync::valid_event`, `gltf::parse_u32_token`, `net_udp::decode_header`, `gltf::parse_glb_header`, `culling::select_lod`), with 23/23 targeted mutants caught, 46/46 cover checks reached, and zero escape hatches. Static architecture checks (`tools/architecture.k`) also ban raw `proc_spawn*` outside `engine/infrastructure/transport.k`, ensuring every subprocess is bounded and reaped. See [verification/README.md](verification/README.md).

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
