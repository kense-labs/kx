# KX

用 [K](https://github.com/kense-labs/klang) 编写、在 [KRun](https://github.com/kense-labs/krun) 中运行的游戏引擎原型。KX 借鉴 [Bevy](https://github.com/bevyengine/bevy) 的插件、ECS、分阶段调度与独立渲染世界。提供字符网格和 RGBA 软件精灵两个 2D 后端。

内置示例 **Relay** 让玩家、寻路器和学习策略控制同一个角色。目标是把 `@` 送到 `G`，避开 `#`。一步对应一次固定更新。游戏以结构化数据返回观察、动作、奖励和终局状态，可关闭渲染训练策略。

```text
#############
#@..#.......#
#.#.#.#####.#
#.#...#...#.#
#.#####.#.#.#
#.......#..G#
#############
```

## 运行

准备 K 编译器、Zig、Make、KRun 和 knix。已验证环境为 macOS ARM64、K v0.4.1 开发版、Zig 0.16.0、KRun 2.2.0-k、knix 0.9.0-dev。可将工具放入 PATH。Makefile 也会查找同级目录的 `../krun/build/krun` 和 `../knix/build/knix`，可用 `K`、`ZIG`、`KRUN`、`KRUN_KNIX_BIN` 覆盖路径。

```sh
make test
make -s demo
make -s train
make -s live
```

在 live 中每行输入一个指令，例如 `right`、`down` 或 `auto`，按回车查看下一步。用 `quit` 退出。批处理可直接传入动作序列。

```sh
printf 'right\ndown\nauto\nreset\n' | make -s run
make replay
```

游戏、策略、测试与交互适配器的源码均为 K。构建使用 K 的 standalone 后端和 Zig CC 生成静态 Linux ELF，编译中间文件留在被忽略的 build 目录。Makefile 将游戏、训练和测试交给 KRun 执行。live 的宿主进程仅负责协议和启动 KRun。使用其他架构时需具备匹配的 knix，当前仅实测 aarch64。

## 智能体接口 v1

程序先输出一行初始 JSON。每行输入一条区分大小写的文本指令，每条指令返回一行 JSON，退出指令除外。完整样例见 [输入](examples/actions.txt) 与 [期望输出](examples/trace.jsonl)。

| 指令 | 行为 |
| --- | --- |
| `wait`、`right`、`down`、`left`、`up` | 对应动作 0 到 4，推进一步 |
| `auto` | 广度优先搜索最近目标，执行路径首步，无路时等待 |
| `observe` | 返回当前观察，保留上一步奖励 |
| `reset` | 重建场景和计时器，返回初始观察 |
| `quit` | 结束会话 |

字段 `v` 是协议版本，`tick` 是步数，`agent` 是实体编号，`x`、`y` 从左上角零点向右、向下递增。`map` 按行给出整个画面。`action` 是实际执行的动作，初始值为 0。`reward` 初始为 0，移动或等待为 -1，撞墙为 -5，到达目标为 100。`status` 为 0 表示进行中，1 表示成功，2 表示 64 步耗尽。后两者的 `done` 为 true。非法指令返回 `invalid_action`，终局后继续行动返回 `episode_done`，两者都不会推进世界。

- **批处理**使用一次 KRun 进程。部分运行环境会等到标准输入结束才交付输出。
- **交互**使用 `make -s live`。每次新动作由独立 KRun 进程从初始状态重放至当前步，最多保留 64 个已接受动作。代价随历史增长，适合这个短回合示例。读取观察直接返回缓存。
- **学习**使用 [train.k](train.k) 进行 80 回合无渲染表格 Q-learning。状态是角色格子，动作仅为四个方向，更新使用整数回报、学习率 1 和折扣 1。时间截断允许继续估值，抵达目标停止估值。评估冻结表格，在此地图实测 18 步到达。表格只存于内存，未验证跨地图泛化。
- **验证**使用 `make test` 检查编译、调度、世界变更、资产校验、渲染隔离、非法动作、超时、训练和回放。批处理与交互输出分别与仓库中的基准记录逐字节比较。

## 架构与扩展

| Bevy 参考 | KX 实现 |
| --- | --- |
| [App 和 Plugin](https://github.com/bevyengine/bevy/tree/main/crates/bevy_app/src) | [app.k](src/app.k) 由插件注册系统，编译调度表后锁定注册 |
| [World、Query 和 Commands](https://github.com/bevyengine/bevy/tree/main/crates/bevy_ecs/src) | [ecs.k](src/ecs.k) 管理实体、组件掩码、类型列、单例资源、消息和延迟命令 |
| [MainSchedule](https://github.com/bevyengine/bevy/blob/main/crates/bevy_app/src/main_schedule.rs) | 一次启动、逐帧阶段和固定步长累积器，支持按依赖排序 |
| [SubApp](https://github.com/bevyengine/bevy/blob/main/crates/bevy_app/src/sub_app.rs) 与 [Render](https://github.com/bevyengine/bevy/tree/main/crates/bevy_render/src) | [render.k](src/render.k) 从主世界提取位置和精灵，在独立世界完成裁剪、按层覆盖和输出 |
| 资产与场景 | [scene.k](src/scene.k) 校验地图并返回句柄，按句柄实例化实体 |
| 游戏逻辑与策略 | [grid.k](src/grid.k) 处理位移和碰撞，[agent.k](src/agent.k) 将策略决策转为延迟写入，[learning.k](src/learning.k) 提供学习表 |

```text
PreStartup → Startup → PostStartup                         (一次)
First → PreUpdate
  ↳ FixedFirst → FixedPreUpdate → FixedUpdate → FixedPostUpdate → FixedLast
Update → SpawnScene → PostUpdate → Last
Extract → Prepare → Render
```

固定阶段默认每 16 毫秒运行一次，单帧默认最多补跑 8 步，未消耗的时间留在累积器。每个阶段末按顺序应用延迟命令，消息保留至下一帧开始。同阶段系统可用 `after` 和 `app::depends` 指定多个前驱，系统键全局唯一。缺失前驱、跨阶段依赖、重名或环会使调度编译失败。系统串行运行。

从 [Relay](examples/relay.k) 开始写新游戏。通过 `app::plugin` 安装模块，把系统键映射到 K 的静态分发函数，向 `app::frame` 传入调度器、主世界、渲染世界、时间增量与分发函数。K 的 root struct 由调用方分别持有。替换 `agent::decide` 的策略函数可在动作落地前读取只读世界。Relay 每次只推进一个固定步，训练时省略渲染插件。

实体 0 存放资源，其余编号在一个世界生命周期内单调分配。每个实体有 32 个组件键，基础值为两个 i64。自定义结构可使用 `ecs::Column<T>` 并独占一个键，见 [Health 测试](tests.k)。基础组件按需分配，移除后复用槽位。外部类型列旧槽和实体编号元数据会保留至重建。重置后请丢弃旧句柄。

当前范围为确定性 2D 模拟。未实现 Bevy 的并行调度、通用反射、GPU 图形管线、3D、窗口、音频和编辑器。KX 与 Bevy 不具备 API 或资产兼容性。

## 引擎独立验证

运行 `make engine-test`，只用 KRun 执行 [引擎测试](engine_tests.k)。示例游戏与下列模块分开构建。

| 模块 | 契约 |
| --- | --- |
| [ECS](src/ecs.k) 与 [快照](src/snapshot.k) | 用 revision 查询写入变化。在延迟命令清空后捕获世界，保留实体编号、墓碑、资源和组件版本。外部类型列、调度器、消息与输入历史需另行保存 |
| [空间](src/spatial.k) | 整数平移层级、环检测、父实体移除处理。非重叠初始状态下沿 X、Y 轴依次扫掠动态盒与静态盒，接触消息含两轴命中实体。不求解旋转和动态刚体之间的冲量 |
| [动画](src/animation.k) | 固定步长驱动图集帧。单次播放只发送一次完成消息，循环播放按帧数回绕 |
| [精灵](src/sprite.k) | 依次调用 resize、upload、extract、draw。纹理按连续帧存储，每帧行优先，颜色为 0xRRGGBBAA。独立 Renderer 持有纹理、绘制队列和像素缓冲，支持整数缩放、翻转、相机、裁剪、稳定层序和透明度 |
| [输入](src/input.k) 与 [双人房间](src/session.k) | 输入包按递增序号接收，短按暂存到下一步，240 ms 未更新清空输入，5 秒回收席位。History 是固定容量环，回放前应同时保存对应世界快照 |
| [传输](src/transport.k) | 局域网短连接 HTTP 与小型 KRun 请求响应。仅用于可信局域网，不提供公网身份认证或加密 |

组件键 16–21 用于空间，22–24 用于动画，25–27 用于精灵。不同世界可以复用编号。调度器按阶段预编译索引，系统默认在所有状态运行，传入非负 state 后仅在 App.state 匹配时运行。依赖用于排序，延迟命令仍在阶段结束时生效。
