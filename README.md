# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D game engine written in pure [K](https://github.com/kense-labs/klang). It runs fixed-step simulations in [KRun](https://github.com/kense-labs/krun) and provides an entity component system (ECS), input history, snapshots, sprite rendering and tabular Q-learning.

[Build the engine](#build-the-engine) · [First system](#first-system) · [Engine architecture](#engine-architecture) · [AI and replay](#ai-and-replay) · [Diagram atlas](docs/architecture/README.md)

## Build the engine

Install the K compiler, Make and [Zig](https://ziglang.org/download/). To run tests, install [KRun](https://github.com/kense-labs/krun) and [knix](https://github.com/kense-labs/knix). The [Makefile](Makefile) looks for sibling builds in `../krun` and `../knix`. You can set `KRUN` and `KRUN_KNIX_BIN` to override the executable paths.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make
make engine-test
make boundaries
```

`make` builds only `build/<arch>/engine_tests`. Run `make engine-test` to execute the headless suite in KRun. Look for `ok independent engine pipeline` to confirm the 2D pipeline passed. Run `make boundaries` to check module dependencies.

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
| [Domain](engine/domain) | Entity identity, component storage, commands, messages, snapshots, spatial rules, animation, input history, sessions and learning |
| [Application](engine/application) | Plugins, system scheduling, fixed updates, sprite extraction and rendering |
| [Infrastructure](engine/infrastructure) | Network requests, replies and process execution |
| [Public interface](engine/interfaces/engine.k) | Install the 2D pipeline and dispatch custom systems |

The `engine_pipeline` function in the [engine tests](engine/tests/engine_tests.k) shows the full loop. Call `engine::install_2d` to install spatial, animation and sprite systems. Register custom systems with `app::add`, then call `app::compile_schedule`. Each frame, `engine::update` advances the simulation and draws sprites. Systems run serially and deferred commands take effect at stage boundaries. See the [architecture guide](docs/architecture.md).

## AI and replay

- **Policy learning.** Use [tabular Q-learning](engine/domain/learning.k) for tasks with finite state and action spaces. Initialize the table with `learning::init`, select an action with `learning::best` and pass the reward and next state to `learning::learn`. Action IDs start at 1.
- **Input replay.** Record and retrieve inputs by simulation tick with [input history](engine/domain/input.k). To check determinism, start from the same initial state and replay the inputs in order.
- **State recovery.** After flushing pending commands at a stage boundary, call [`snapshot::capture`](engine/domain/snapshot.k) to save built-in components. Restore the world with `snapshot::restore`. The caller must save the scheduler, messages and external typed columns separately.

## Contributing

For simulation changes, add a regression case to the [engine tests](engine/tests) and run `make engine-test` and `make boundaries`. If you change a snapshot or input format, describe how it affects existing replays.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
