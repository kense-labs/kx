# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D game engine written in [K](https://github.com/kense-labs/klang). It combines an entity component system (ECS), fixed-step simulation, software rendering and agent policies. [KRun](https://github.com/kense-labs/krun) executes the simulation and test binaries.

Play **三国·风云再起** in a native macOS window. The game has six battlefields, ten officers in each of four factions, single-player practice and two-player LAN duels.

![Guan Yu at Tiger Gate](docs/arena.jpg)

## Run the game

Open **KXArena.app**. The macOS bundle contains its game assets, K host, battle guest, KRun and knix. No separate server setup is required.

- **单人切磋** opens practice. Choose an officer and press Return. Press **T** to switch between a sparring opponent and a stationary target.
- **创建房间** starts a LAN room. Give the displayed IPv4 address to the other player.
- **加入房间** connects to that address. Type it or paste with V, then press Return. Both players select an officer and ready up. The host chooses the battlefield.

Use a trusted LAN with TCP port 18765 available. Each instance hosts one room. If the host leaves, the room closes. Guest departure returns the host to the waiting screen.

[Title screen](docs/title.jpg) · [Officer selection](docs/selection.jpg) · [Move list and sources](docs/officers.md) · [Arcade controls and playtests](docs/arcade.md)

| Action | Keys |
| --- | --- |
| Select faction, officer, battlefield | Q/E, arrows, Tab |
| Move across or into the screen | WASD or arrows |
| Sprint | Double-tap and hold left/right, or move while holding Shift |
| Dash or aerial strike | J or U while running toward the opponent or jumping |
| Thrust, low sweep | Toward + J, S + J |
| Light, heavy, special | J, U, L |
| Jump, guard | K, Space |
| Enter one assisted combo step | H |
| Let AI take over | Hold I |
| Show controls and the current combo | F1 |
| Full screen, music, master sound, back | F, B, M, Esc |

**Try a combo.** In practice, select Guan Yu and press T. Stand on the same horizontal line within one body length. Tap **J U U L** or tap **H** four times. Each step must land. The special still requires enough spirit and a completed cooldown. Collect the gourd for 25 spirit, the bun for 15 health or the charm for 12 armor.

The desktop game opens in a resizable 1440 × 1080 window and preserves a 4∶3 playfield in full screen. Each fighter has 12 poses and a distinct attack sequence. Each of the six stages has a musical variation. Hit sounds change as the combo builds. All audio plays locally.

![Zhao Yun in the dungeon](docs/dragon.jpg)

## Build on macOS

Install K with its gfx, UI and audio package, a native C toolchain, CMake, Make, [Zig](https://ziglang.org/download/), [KRun](https://github.com/kense-labs/krun) and [knix](https://github.com/kense-labs/knix). The Makefile detects sibling builds in ../krun and ../knix. Override KRUN and KRUN_KNIX_BIN if needed.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make arena
```

Use `make bundle` to produce `build/KXArena.app` without opening it. The app is locally signed and has been tested on Apple Silicon. Use `make desktop-test` in a graphical session for a native playthrough. `make desktop-audio-test` checks the offline mixer and plays a match with sound. `make art-test` renders every finisher, battlefield and roster page to `build/view-*.png`. The [desktop entry point](desktop.k) uses K graphics, audio and input. [KRun runs the battle simulation](battle.k).

## Engine architecture

KX uses domain-driven design (DDD) for dependency boundaries and ECS for runtime state. The engine has no dependency on either example.

| Layer | Responsibility |
| --- | --- |
| [Domain](src/domain) | World aggregate, entity identity, sparse component storage, commands, messages, snapshots, spatial rules, animation, input history and session transitions |
| [Application](src/application) | Plugins, dependency graphs, state-gated systems, fixed updates, agent decisions and render extraction |
| [Infrastructure](src/infrastructure) | LAN requests and the KRun process adapter |
| [Public interface](src/interfaces/engine.k) | Compose spatial, animation and sprite systems, then dispatch game-defined systems |

Start with [the independent engine pipeline test](engine_tests.k). Register plugins, add systems, compile the schedule and call `engine::update`. The world stores state, systems query it, and deferred commands apply at stage boundaries. [Architecture notes](docs/architecture.md) cover invariants, extension points and limitations.

The [arena application](examples/arena/application) accepts input and runs a simulation port. [The K host](arena.k) passes a compact snapshot and both input masks to [the guest](battle.k) at a target of 20 ticks per second. The host commits a frame only after receiving its result. The renderer displays the same authoritative snapshot on each client.

## Verification

| Command | What it checks |
| --- | --- |
| `make engine-test` | Import boundaries and engine-only KRun tests |
| `make duel-test` | All 40 skills, guard, cooldowns, match outcomes, deterministic AI and replay |
| `make lan-test` | Start a local server, play through two clients, compare results and request a rematch |
| `make test` | Engine, duels, motion, LAN, K checks, learning and replay fixtures |
| `make -s train` | Train the small Relay grid policy for 80 episodes and evaluate it |

[Relay](examples/relay) is a headless AI regression fixture. It keeps agent observations, action validation and training reproducible without a LAN match. See [the protocol and example trace](docs/relay.md).

**Scope.** This is an early 2D engine. Systems run serially. The LAN host serves one match and starts a KRun guest per tick. Slow hosts may fall below the target rate. The engine software renderer and the desktop GPU presentation layer are independent.

## Contributing

Run `make test` before submitting a change. Include a regression test for simulation changes and describe any changes to replay data or the wire format. For network bugs, include host OS, tool versions and reproduction steps.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
