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

Use **W A S D J K L I** for the entire game. Select **单人切磋** for solo practice. For a LAN duel, one player selects **创建房间** and shares the IPv4 address. The other selects **加入房间**. Both players choose an officer and press J to ready up.

Use a trusted LAN with TCP port 18765 available. The host chooses the battlefield and runs one room. The room closes when the host leaves. If the guest leaves, the host returns to the waiting screen. All six battlefields are item-free in every mode.

[Title screen](docs/title.jpg) · [Officer selection](docs/selection.jpg) · [Red Cliffs](docs/chibi.jpg) · [Moves](docs/officers.md) · [Arcade controls](docs/arcade.md) · [Historical references (Chinese)](docs/visual-sources.md)

| Screen | Controls |
| --- | --- |
| Main menu | W/S select, J confirm, K back or quit, L help |
| Join a room | W/S cycle through digits and the dot, D append, A delete, L paste an IPv4 address, J join, K back |
| Officer selection | WASD move, L change faction, I change battlefield (host), J confirm, K back |
| Match menu | Hold A+D for 400 ms, then release. J closes the menu, K returns to the main menu, L toggles the stationary target in solo practice |
| Match settings in the same menu | I toggles full screen, W music, S sound and A AI control |

### Combat

Press keys joined by `+` together. Enter a sequence in order. ↑ and ↓ mean W and S. Forward is D when facing right and A when facing left. Back is the opposite.

| Action | Input |
| --- | --- |
| Move, crouch | A/D move left/right, W/S move up/down. Hold S+K to crouch. S+A or S+D moves diagonally down |
| Run | Double-tap A or D within 245 ms and hold the second press |
| Running attacks | Attacks follow your running direction. J lunges forward, S+J slides low, L performs a heavy slide |
| Light attack, jump, heavy attack | J, K, L. Press J or L in the air for an aerial attack |
| Basic moves, turn | Forward+J thrusts, S+J sweeps low, A/D change facing |
| Quick step | W+K, up to twice in succession |
| Dodge, roll, pounce | J+K to dodge, A+J+K or D+J+K to roll, W+J+K to pounce. After 200 ms of a pounce, press J or L in the air |
| Frontal guard | Hold I to block with your weapon. Xu Chu and Zhou Tai use bracers, and Cao Ren uses a shield. A perfect guard in the first 50 ms awards 12 spirit. Release and press again at least 300 ms after the last attempt |
| Charge, burst | Hold S+I to charge. At 100 spirit, W+I pushes opponents in front of you away |
| Special, super | J+L for a special. For a super, enter ↓↑L at full spirit or press J+L within 5 seconds of bursting |
| Signature technique, combo assist | Land J J L on the ground. W+L enters one assisted combo step |
| Launch, free | ↓↑J or ↓ forward ↑ J |
| Pursuit, burst required for Zhao Yun | ↓ forward J, ↑↓↓J or ↑↓↑↓J. Other than Zhao Yun, follow with up to two J presses, each 150–250 ms after the previous hit |
| Knockdown, 20 spirit | ↑↓J |
| Two-hit spin, 10 spirit | Back, forward, L on the ground or in the air |
| Ranged attack, 15 spirit | S+L on the ground. Guard from the front, jump or switch lanes to avoid it |

**Facing and recovery**  Use A/D to turn before attacking. Attacks and skills only hit in front. During a skill you cannot move, turn or guard. New attacks pressed during recovery are discarded.

As Zhao Yun, enter **W S W J** to launch, then tap J after 2.4 seconds for an aerial follow-up. All Zhao Yun pursuit inputs require burst. At full spirit press **W+I**, then enter **S D J** facing right or **S A J** facing left. You can prefix either sequence with W. On hit, tap J once after the 2.2-second animation.

**Four-hit string.** Land four grounded J attacks. Hits two and three change grip and stance. The fourth ends with an officer-specific flourish and knockback. A miss or block breaks the string.

**Combo timing.** After a standing hit, the next strike can start in 200–300 ms for J or 250–400 ms for L, depending on the officer and combo step. You can tap the next attack early.

**Try a six-hit combo.** In solo practice, hold A+D for 400 ms, release and press L to switch to a stationary target. Start close in the same lane. All 40 officers can land `J J ↓↑J J J J` (`J J S W J J J J`). Use `↓↑J J L` for an early knockdown. Each officer has 200 health and up to 100 spirit.

The desktop game uses K’s `gfx` for the native window and `ui` for the interface and sprites. It opens in a resizable 1440 × 1080 window and preserves a 4∶3 playfield in full screen. All 40 officers have 24-frame walk cycles driven by distance, eight-frame runs, distinct attack sequences and individual roll and knockdown poses. [Zhao Yun, Guan Yu, Lü Bu](docs/poses-right.jpg), [Zhang Fei, Huang Zhong and Ma Chao](docs/poses-left.jpg) each have four extra attack poses and a fixed-scale weapon layer. The other 34 each have a dedicated pose for the [third hit of J J L](docs/contact.jpg). Guo Jia, Zhuge Liang and Chen Gong fight with swords.

The client draws [seven elemental effects](games/arena/presentation/element.k) depicting ground fissures, rock pillars, wind, fire, rain, snow and lightning. Each stage has a musical variation. Hit sounds change as the combo builds. All audio plays locally.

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
