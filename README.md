# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D game engine written in [K](https://github.com/kense-labs/klang). It combines an entity component system (ECS), fixed-step simulation, software rendering and agent policies. [KRun](https://github.com/kense-labs/krun) executes the simulation and test binaries.

Play **三国·风云再起** with a friend on your LAN, or run the engine tests without a browser. The game includes 40 historical figures across four factions, four battlefields and an optional AI controller.

![Two players facing off at Red Cliffs](docs/arena.jpg)

## Quick start

On the host, install Make, a native C toolchain, K, [Zig](https://ziglang.org/download/), KRun and [knix](https://github.com/kense-labs/knix). Put the executables on your PATH or set the paths below. Players only need a modern browser. No Node.js installation or external art service is needed.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make engine-test
make arena
```

1. On the host, open [localhost:8765](http://127.0.0.1:8765/). Select **创建游戏** (Create) to claim P1. Copy the address from the [waiting room](docs/room.jpg) and share it with your opponent on the same trusted LAN.
2. Open that address on the second device and select **加入游戏** (Join) to claim P2. Choose a faction and officer. P1 selects Tiger Gate, Guandu, Changban or Red Cliffs. Both players press **准备出战** (Ready).
3. Win by reducing your opponent's health to zero or leading on health after 60 simulation seconds. Equal health at timeout or simultaneous knockouts produce a draw. Choose **返回选将** to select again. Stop the host with Ctrl+C.

**Playing solo?** Create a room, choose **与 AI 切磋** (Practice with AI), then select an officer and ready up. The AI takes the same roster slot in the next faction and pauses between attacks. Close and recreate the room to invite a friend.

Each server hosts one room. Opening the [title screen](docs/title.jpg) leaves both seats untouched. Select **观看对战** to watch a match in progress. After a five-second disconnect or an explicit exit, P2 leaves P1 waiting and P1 closes the room for both players.

The game interface is in Simplified Chinese. The main selection screen shows damage, range, spirit cost and cooldown. Each officer has a distinct special and a four-input combo. See the [roster, sources and move list](docs/officers.md). On an unblocked special, Wei gains armor, Shu heals, Wu drains spirit and the coalition gains speed.

| Action | Keyboard | Touch |
| --- | --- | --- |
| Move horizontally and in depth | WASD or arrow keys | Direction buttons |
| Light / heavy | J / U | 击 / 重 |
| Advancing / low strike | Toward + J / down + J | Direction + 击 |
| Jump | K | 跃 |
| Special | L | 技 |
| Guard | Space | 防 |
| AI takeover | Hold I | Keyboard only |

Walk over a supply while grounded to collect it. The first appears two seconds in, followed by one every 12 seconds. Each lasts nine seconds. The gourd grants 25 spirit, the bun restores 15 health and the charm grants 12 armor. The nearest eligible player wins a contested pickup. Equal distances leave it in place.

The game uses 40 pixel portraits, 40 selection illustrations and five shared combat sprite sets. Each officer has original selection, special and victory lines. Separate buttons toggle effects and speech. Speech uses a local Chinese system voice when available. Captions work without one.

Use Q/E to switch factions, arrow keys to select and Enter to ready up. Try Zhao Yun’s **J › J › toward + J › L**. Each hit must connect before the next step.

[View the officer selection screen](docs/selection.jpg)

## Host configuration

The Makefile accepts `K`, `ZIG`, `KRUN`, `KRUN_KNIX_BIN`, `ARCH`, `HOST`, `PORT` and `LAN_IP`. It detects sibling builds at `../krun/build/krun` and `../knix/build/knix`.

```sh
# Bind only to this machine for a two-tab test
make arena HOST=127.0.0.1 PORT=9000

# Use explicit executable paths
make arena KRUN=/opt/k/bin/krun KRUN_KNIX_BIN=/opt/k/bin/knix
```

By default the host listens on all IPv4 interfaces on TCP 8765. If the displayed address belongs to a VPN, set `LAN_IP` to the host's LAN IPv4 address. It changes the displayed URL only. If a second device cannot connect, check the host firewall and Wi-Fi client isolation. Use a trusted LAN. The demo has no account authentication or TLS.

Tested on macOS ARM64 with a K v0.4.1 development build, Zig 0.16.0, KRun 2.2.0-k and knix 0.9.0-dev. K emits standalone C into the ignored build directory. Zig CC builds the static Linux ELF guest. The engine, authoritative simulation and host are K. The included browser adapter uses HTML, CSS, Canvas and JavaScript for controls and presentation.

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
| `make test` | All suites, K checks, learning and replay fixtures |
| `make -s train` | Train the small Relay grid policy for 80 episodes and evaluate it |

[Relay](examples/relay) is a headless AI regression fixture. It keeps agent observations, action validation and training reproducible without a LAN match. See [the protocol and example trace](docs/relay.md).

**Scope.** This is an early 2D engine. Systems run serially. The LAN host serves one match and starts a KRun guest per tick. Slow hosts may fall below the target rate. The software sprite backend and browser Canvas presentation are separate. There is no GPU or 3D backend.

## Contributing

Run `make test` before submitting a change. Include a regression test for simulation changes and describe any changes to replay data or the wire format. For network bugs, include host OS, tool versions and reproduction steps.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
