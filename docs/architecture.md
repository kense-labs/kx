# KX architecture · 引擎架构

[English README](../README.md) · [中文说明](../README.zh-CN.md) · [Relay](relay.md) · [三国·风云再起](arcade.md)

[Architecture and workflows](architecture/README.md) · [引擎架构与业务流程图集](architecture/README.zh-CN.md)

## Dependency direction · 依赖方向

```text
games/arena ────→ engine ←──── fixtures/relay

engine/interfaces → engine/application → engine/domain
engine/infrastructure → os, net
```

The [engine](../engine) owns reusable rules and services. The [desktop game](../games/arena) and [regression fixture](../fixtures/relay) each define their own domain, application services and entry points. They can use KX independently. Run `make engine-test` for engine-only tests and `make boundaries` to check imports across the repository with [tools/architecture.k](../tools/architecture.k).

[引擎](../engine)提供可复用的规则与服务。[桌面游戏](../games/arena)和[回归测试夹具](../fixtures/relay)各自维护领域模型、应用服务和程序入口，分别依赖引擎。运行 `make engine-test` 独立测试引擎，用 `make boundaries` 调用 [tools/architecture.k](../tools/architecture.k) 检查各模块的导入关系。

| Module / 模块 | Responsibility / 职责 |
| --- | --- |
| [engine/domain](../engine/domain) | ECS world, spatial rules, animation, snapshots, input, sessions and Q-learning / ECS 世界、空间规则、动画、快照、输入、会话与 Q 学习 |
| [engine/application](../engine/application) | Plugins, scheduling, sprite extraction and software rendering / 插件、调度、精灵提取与软件渲染 |
| [engine/interfaces](../engine/interfaces/engine.k) | Compose and update the 2D pipeline / 组装与更新二维管线 |
| [engine/infrastructure](../engine/infrastructure/transport.k) | Network and subprocess I/O / 网络与子进程通信 |

## ECS and scheduling · ECS 与调度

- Entity 0 stores singleton resources. IDs increase until reset. A world supports 32 component keys. Each installed component occupies one reusable cell. A typed column reserves its own key. Use `ecs::changed` with a saved revision to find writes.
- 实体 0 存储单例资源。重置前编号只增不减。每个世界支持 32 个组件键，每个已安装的组件占用一个可复用槽。类型列独占一个键。可保存版本号并用 `ecs::changed` 检查后续写入。
- [Snapshots](../engine/domain/snapshot.k) capture built-in components, resources, revisions, tombstones and tick after deferred commands have drained. Save external typed columns, scheduler state and input history separately. Clear old handles on reset.
- [快照](../engine/domain/snapshot.k)在延迟命令清空后记录内置组件、资源、版本、已销毁编号与步数。外部类型列、调度器状态和输入历史需单独保存。重置后请丢弃旧句柄。

![Frame lifecycle](architecture/frame.svg)

[中文单帧流程图](architecture/frame.zh-CN.svg) · [Record and verify](architecture/workflow.svg) · [输入记录与回放验证](architecture/workflow.zh-CN.svg)

Order is stable across independent systems. Use `app::depends` for multiple predecessors within a stage. A missing predecessor, cycle, duplicate key or cross-stage dependency fails compilation. Deferred writes become visible at the next stage. Messages last until the next frame. The default fixed interval is 16 ms with at most eight steps per frame. Remaining time stays accumulated.

无依赖的系统按注册顺序执行。可通过 `app::depends` 追加同阶段前驱。缺失前驱、环、重复键或跨阶段依赖会使调度编译失败。延迟写入在下一阶段可见，消息保留至下一帧开始。默认固定间隔 16 毫秒，每帧最多补跑 8 步，剩余时间留在累积器。

## 2D pipeline · 二维管线

See [engine_pipeline](../engine/tests/engine_tests.k) for the smallest working composition. Keep the App, simulation world, view world and Renderer as separate K root owners. Reserve component keys 16–21 for spatial transforms and collision, 22–24 for animation, and 25–27 for sprites. The renderer reads consecutive row-major atlas frames in 0xRRGGBBAA format. It supports stable layer sorting, integer scale, mirroring, camera offsets, clipping and alpha blending.

最小可运行组合见 [engine_pipeline](../engine/tests/engine_tests.k)。调用方分别持有 App、模拟世界、视图世界和 Renderer。空间与碰撞使用组件键 16–21，动画使用 22–24，精灵使用 25–27。图集按连续帧存储，每帧行优先，颜色为 0xRRGGBBAA。渲染支持稳定层序、整数缩放、镜像、相机偏移、裁剪和透明度混合。

The spatial system propagates translation through parent links. Axis sweeps resolve moving root boxes against initially separate static boxes. It does not solve rotation, interpenetration or dynamic body impulses.

空间系统沿父子关系传播平移。逐轴扫掠处理移动根实体与初始不重叠的静态盒之间的接触。暂不求解旋转、初始穿插和动态刚体冲量。

The [timing functions](../engine/domain/timing.k) let a caller pause one animation against a monotonic clock and then catch up before a deadline. The [game’s motion code](../games/arena/presentation/motion.k) uses these functions to hold a contact pose while the simulation and other animations continue.

[计时函数](../engine/domain/timing.k)基于单调时钟暂停单个动画，并允许它在指定时间内追上进度。[游戏动作模块](../games/arena/presentation/motion.k)用这套机制短暂停留在命中姿势，模拟和其他动画照常推进。

## Desktop game · 桌面游戏

```text
games/arena/
  bin/desktop.k → interfaces/desktop_link.k → /play/
  bin/arena.k   → interfaces/room.k → application/competition.k
                 ↳ infrastructure/guest.k → KRun
  bin/battle.k  → application/combat.k → domain/duel.k
```

The [domain](../games/arena/domain) defines officers, moves, movement and damage. The [application](../games/arena/application) coordinates fixed steps, input queues, practice AI and match state. [Interfaces](../games/arena/interfaces) translate keyboard events and room messages. The [presentation layer](../games/arena/presentation) draws the stage and fighters and plays sound. The game owns its [assets](../games/arena/assets), [macOS packaging](../games/arena/packaging) and [tests](../games/arena/tests).

[游戏领域层](../games/arena/domain)定义武将、招式、移动和伤害规则。[应用层](../games/arena/application)编排固定步长模拟、输入队列、陪练 AI 与对局状态。[接口层](../games/arena/interfaces)转换按键事件和房间消息。[表现层](../games/arena/presentation)绘制场景与人物并播放声音。[美术资源](../games/arena/assets)、[macOS 打包文件](../games/arena/packaging)和[测试](../games/arena/tests)均归游戏模块管理。

The [room host](../games/arena/bin/arena.k) supplies the [KRun adapter](../games/arena/infrastructure/guest.k) to `competition::advance`. Tests can inject an in-process simulation through the same function parameter. Every 50 ms, the host passes a match snapshot and two input masks to the [battle guest](../games/arena/bin/battle.k). The guest executes movement in `FixedUpdate` and settles hits in `FixedPostUpdate`. The [client](../games/arena/bin/desktop.k) renders the confirmed result. Camera shake, impact flashes and [seven elemental effects](../games/arena/presentation/element.k) run locally.

[房间主机](../games/arena/bin/arena.k)向 `competition::advance` 传入 [KRun 适配器](../games/arena/infrastructure/guest.k)，测试可通过同一参数注入进程内模拟。主机以 50 毫秒为一步，将对局快照和双方输入传给[战斗客体](../games/arena/bin/battle.k)。客体在 `FixedUpdate` 更新移动，在 `FixedPostUpdate` 结算命中。[客户端](../games/arena/bin/desktop.k)根据主机确认的结果绘制画面，震屏、受击闪光和[七种元素特效](../games/arena/presentation/element.k)均在本地播放。

The [desktop client](../games/arena/bin/desktop.k) uses eight keys throughout the game. The active screen decides how to interpret W, A, S, D, J, K, L and I. Holding A+D for 400 ms opens the match menu. The [combat input adapter](../games/arena/interfaces/controls.k) recognizes directional sequences relative to the initial facing and pairs J with K or L within 48 ms. It sends the direction with J+K so the [simulation](../games/arena/domain/agility.k) can distinguish a dodge, roll or pounce.

[桌面客户端](../games/arena/bin/desktop.k)按当前界面解释 W、A、S、D、J、K、L、I 八个键。对战时按住 A+D 400 毫秒打开说明菜单。[战斗输入适配器](../games/arena/interfaces/controls.k)以首次输入方向时的朝向识别方向序列，在 48 毫秒内识别 J+K 和 J+L。J+K 会携带方向，[模拟层](../games/arena/domain/agility.k)据此区分闪避、翻滚和扑跃。

The [duel simulation](../games/arena/domain/duel.k) maps S to downward movement, S+K to crouching and S+A or S+D to diagonal movement. While running, J starts a dash strike, S+J a low slide and L a heavy slide. The match snapshot preserves the pending attack through two more contact checks. A block or hit ends the checks.

[对战模拟](../games/arena/domain/duel.k)将 S 解释为下移，S+K 解释为下蹲，S+A 或 S+D 解释为斜向下移。沿奔跑方向出招，J 向前突击，S+J 向前滑铲，L 重滑击。对局快照记录尚未命中的跑动攻击，后续最多再判定两次，命中或被挡后停止判定。

At 50 ms per step, a confirmed [standing attack](../games/arena/domain/footwork.k) chains after 4–6 steps for J or 5–8 for L. A pounce allows an aerial attack after four steps. Pursuit follow-ups land on steps 3–5 after each hit. The first step of a frontal guard with I can earn 12 spirit. A new perfect guard requires a fresh press at least six steps after the previous attempt.

战斗按每步 50 毫秒计时。[地面普攻](../games/arena/domain/footwork.k)命中后，J 间隔 4～6 步、L 间隔 5～8 步可接招。扑跃 4 步后可接跳攻，追击在每次命中后第 3 至 5 步衔接下一段。按 I 正面起防的第 1 步可精准格挡并获得 12 气。再次尝试需松开重按，两次起防至少相隔 6 步。

## Multiplayer · 联机

The host publishes its LAN address at `/room`. The [room adapter](../games/arena/interfaces/room.k) serves numeric desktop responses at `/play/` and JSON at `/sync/`. The third request field selects the operation. The final desktop response field distinguishes a LAN duel (0), sparring AI (1) and a stationary target (2).

主机通过 `/room` 返回局域网地址。[房间接口](../games/arena/interfaces/room.k)通过 `/play/` 返回桌面端数字序列，通过 `/sync/` 返回 JSON。请求第三项为操作码。桌面端响应末位的 0、1、2 分别表示局域网对战、AI 陪练和静止木桩。

| Code / 操作码 | Action / 操作 |
| --- | --- |
| 0 | Poll or update / 查询或更新 |
| 1 | Create room as P1 / 创建房间成为房主 |
| 2 | Leave / 退出房间 |
| 3 | Join as P2 / 加入房间成为挑战者 |
| 4 | Invite the practice AI / 邀请 AI 陪练 |
| 5 | Queue a button press and its direction / 将按键及方向加入队列 |
| 6 | Toggle stationary target / 切换木桩 |

The [session](../engine/domain/session.k) tracks both seats, readiness, battlefield, countdown and input sequence numbers. P1 needs an opponent before readying. P2 leaving clears readiness. P1 leaving closes the room. Taps persist until sampled, held input expires after 240 ms and idle seats are released after five seconds.

[会话](../engine/domain/session.k)维护双方席位、准备状态、战场、倒计时和输入序号。房主需等对手入座才能准备。挑战者离开会清除准备状态，房主离开会解散房间。短按保留至采样，持续按键超过 240 毫秒未刷新会清空，席位超过 5 秒未响应会回收。

The [match snapshot](../games/arena/application/snapshot.k) stores the simulation tick, outcome, both fighters’ state and each projectile’s origin, direction and age. All modes and maps are item-free. The simulation clears four reserved fields to preserve the packet layout. A new match clears input history. The host checks the returned snapshot size and tick before recording inputs and committing the step. The current host stops on a failed guest call. Replay includes the practice control flags so the same deterministic policy can reproduce the opponent’s actions.

[对局快照](../games/arena/application/snapshot.k)保存模拟步数、胜负、双方武将状态及各自气劲的起点、方向和飞行步数。所有模式和地图均无道具。为兼容原有数据包布局，模拟层将四个预留字段清零。新比赛会清空输入历史。主机校验返回的快照长度与步数后才记录输入并提交本步。当前实现会在客体调用失败时停止主机。回放保留陪练控制标记，可用同一确定性策略复现对手动作。
