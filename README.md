# KX

**English** · [简体中文](README.zh-CN.md) · [MIT](LICENSE)

KX is a deterministic 2D game engine written in pure [K](https://github.com/kense-labs/klang). It runs fixed-step simulations in [KRun](https://github.com/kense-labs/krun) and provides an entity component system (ECS), input history, snapshots, sprite rendering and tabular Q-learning.

[Build the engine](#build-the-engine) · [Architecture](docs/architecture.md) · [Play 三国·风云再起](#play-on-macos) · [Run tests](#verification)

[**三国·风云再起**](games/arena) is the desktop game built with KX. Choose from 40 officers across four factions and six battlefields. Practice solo or duel another player on your LAN.

![Guan Yu at Tiger Gate](docs/arena.jpg)

## Build the engine

Install the K compiler, Make and [Zig](https://ziglang.org/download/). To run tests, install [KRun](https://github.com/kense-labs/krun) and [knix](https://github.com/kense-labs/knix). The [Makefile](Makefile) looks for sibling builds in `../krun` and `../knix`. You can set `KRUN` and `KRUN_KNIX_BIN` to override the executable paths.

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make
make engine-test
make boundaries
```

`make` builds only `build/<arch>/engine_tests`. `make engine-test` runs the engine suite without a desktop session, game code or game assets. `make boundaries` checks imports across the engine, game and regression fixture.

## Engine architecture

KX uses domain-driven design (DDD) to separate responsibilities and ECS to manage runtime state. The [engine](engine) builds independently of [the game](games/arena) and [the AI regression fixture](fixtures/relay).

| Engine layer | Responsibility |
| --- | --- |
| [Domain](engine/domain) | Entity identity, component storage, commands, messages, snapshots, spatial rules, animation, input history, sessions and learning |
| [Application](engine/application) | Plugins, system scheduling, fixed updates, sprite extraction and rendering |
| [Infrastructure](engine/infrastructure) | Network requests, replies and process execution |
| [Public interface](engine/interfaces/engine.k) | Install the 2D pipeline and dispatch custom systems |

Start with `engine_pipeline` in [the engine tests](engine/tests/engine_tests.k). It registers systems, compiles the schedule and calls `engine::update`. Systems query the world and queue changes that take effect at stage boundaries. See [architecture and limitations](docs/architecture.md).

**AI and replay.** The engine provides [input history](engine/domain/input.k), [world snapshots](engine/domain/snapshot.k) and [a Q-learning table](engine/domain/learning.k). The [game’s sparring policy](games/arena/application/combat.k) reads combat components and produces the same button inputs as a player. [Relay](docs/relay.md) exercises observation, action validation, training and replay in a small headless environment.

## Play on macOS

To build **三国·风云再起**, install the K graphics, UI and audio packages, a native C toolchain and CMake in addition to the engine prerequisites. Run these commands from the repository root.

```sh
k check --stdlib . games/arena/bin/desktop.k
make arena
```

`make arena` builds and opens `build/三国·风云再起.app`. Use `make bundle` to package it without launching. The app uses a local signature and has been tested on Apple Silicon. It includes the [desktop client](games/arena/bin/desktop.k), [room host](games/arena/bin/arena.k), [battle simulation](games/arena/bin/battle.k), KRun, knix and [game assets](games/arena/assets). See [the build rules](games/arena/arena.mk) and [macOS packaging files](games/arena/packaging). The client starts the host automatically when needed.

- **单人切磋** opens practice. Choose an officer and press Return. Press **T** to switch between a sparring opponent and a stationary target.
- **创建房间** starts a LAN room. Give the displayed IPv4 address to the other player.
- **加入房间** connects to that address. Type it or paste with V, then press Return. Both players select an officer and ready up. The host chooses the battlefield.

**Only practice has pickups.** Walk over the gourd for 25 spirit, the bun for 15 health or the charm for 12 armor. LAN matches have no items.

Use a trusted LAN with TCP port 18765 available. Each host runs one room. The room closes when the host leaves. If the guest leaves, the host returns to the waiting screen.

[Title screen](docs/title.jpg) · [Officer selection](docs/selection.jpg) · [Red Cliffs](docs/chibi.jpg) · [Move list and sources](docs/officers.md) · [Arcade controls and playtests](docs/arcade.md) · [Historical references (Chinese)](docs/visual-sources.md)

| Action | Keys |
| --- | --- |
| Select faction, officer, battlefield | Q/E, arrows, Tab |
| Move across or into the screen | WASD or arrows |
| Sprint | Double-tap and hold left/right, or move while holding Shift |
| Quick step in combat | E toward the opponent by default, or hold left/right to choose the direction. Tap E twice for two steps, then J for a rush attack |
| Sliding attack | Double-tap toward your opponent. Press J or U during the run or within 140 ms of releasing the second tap |
| Aerial strike | J or U after jumping |
| Signature technique, no spirit cost | Land two hits and press U for the third on the ground, e.g. J J U |
| Thrust, low sweep | Toward + J, S + J |
| Light, heavy, special | J, U, L |
| Launch, no spirit cost | Z or ↓↑ + J |
| Pursue, no spirit cost | X or ↓ forward + J, then tap J up to twice |
| Knock down, 20 spirit | V or ↑↓ + J |
| Two-hit spin on the ground or in the air, 10 spirit | R or back, forward + U |
| Ranged attack, 15 spirit | Y on the ground. Face the incoming attack and guard, jump over it or move to another lane |
| Jump, turn in place, guard from the front | K, C, hold Space |
| Build spirit, burst at 100 spirit | Hold O, press P |
| Super | ↓↑ + U at 100 spirit, or L within 5 seconds of bursting |
| Enter one assisted combo step | H |
| Let AI take over | Hold I |
| Show controls and the current combo while play continues | F1 |
| Full screen, music, master sound, back | F, B, M, Esc |

**Try a juggle.** All 40 officers have 200 health and a 100-point spirit gauge. In practice, select Zhao Yun (赵云) and press T for a stationary target. Start close and tap **Z → J → J → J → J → J** for a six-hit juggle. Try **Z → Z → Z → Z** or **X → J → J → Z** for a knockdown on the fourth hit.

**Try a finisher.** Choose Guan Yu (关羽) and move within one body length in the same lane. Tap **J U U L** or tap **H** four times. Land all four hits for the finisher. A regular special requires enough spirit and a completed cooldown.

**Face your opponent to guard.** A/D set facing. A clean V or super knocks the target down for 0.9 seconds. Getting up grants 0.35 seconds of protection. Attacking, charging or bursting ends it early. See [directional inputs and timing](docs/arcade.md#english) for more.

The desktop game uses K’s `gfx` for the native window and `ui` for the interface and sprites. It opens in a resizable 1440 × 1080 window and preserves a 4∶3 playfield in full screen. Each officer has a distinct attack sequence, a separate standing illustration, 12 base poses and a knockdown pose. Zhao Yun, Guan Yu, Zhang Fei, Huang Zhong and Ma Chao each have 12 additional poses. Each of the six stages has a musical variation. Hit sounds change as the combo builds. All audio plays locally.

![Zhao Yun in the dungeon](docs/dragon.jpg)

## Verification

The [game tests](games/arena/tests) cover combat, controls, presentation and LAN play. The desktop and art tests require a graphical macOS session.

| Command | What it checks |
| --- | --- |
| `make engine-test` | Engine import checks and standalone tests in KRun |
| `make boundaries` | Import rules across all three modules with [the architecture checker](tools/architecture.k) |
| `make duel-test` | All 40 skills, guard, cooldowns, match outcomes, deterministic AI and replay |
| `make motion-test` | [Command moves and six-hit juggles](games/arena/tests/technique_tests.k), spirit, facing, knockdown, wake-up protection and animation timing |
| `make lan-test` | Start a local server, play through two clients, compare results and request a rematch |
| `make test` | Engine, duels, motion, LAN, K checks, learning and replay fixtures |
| `make desktop-test` | Check keyboard input and play a native match in a graphical session |
| `make desktop-audio-test` | Check the offline mixer and play a match with sound |
| `make art-test` | Render roster pages, all six stages and 40 finishers to `build/view-*.png` |
| `make relay-test` | Run fixture tests, compare batch and live traces and train the policy |
| `make -s train` | Train the Relay policy for 80 episodes and evaluate it |

The compatibility targets `make demo`, `make run`, `make live`, `make train` and `make replay` all operate on [Relay](fixtures/relay). See [the protocol and reference trace](docs/relay.md).

**Current limits.** Engine systems run serially. The desktop client uses its own GPU presentation layer. The LAN host serves one match and starts a KRun guest for each 50 ms step. Slow hosts may miss the target of 20 ticks per second.

## Contributing

Run `make test` before submitting a change. Include a regression test for simulation changes and describe any changes to replay data or the wire format. For network bugs, include host OS, tool versions and reproduction steps.

## License

[MIT License](LICENSE) · Copyright © 2026 Kense Labs.
