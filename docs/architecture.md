# KX architecture · 引擎架构

[English README](../README.md) · [中文说明](../README.zh-CN.md)

## Dependency direction · 依赖方向

```text
src/interfaces/engine.k → src/application → src/domain
                                             ↑
                         src/infrastructure ──┘ (allowed)
desktop.k → gfx / ui / audio + desktop_link.k → /play/
arena.k → competition::advance(Execute) ← KRun adapter
battle.k → combat::step → duel::move_both / duel::settle
```

The domain owns data and invariants. Application code composes use cases. The native host wires the simulation port to KRun. Tests inject an in-process implementation of the same port. Engine code never imports the games. The build checks ordinary single-line imports in all four core layers with [architecture.k](../architecture.k).

领域层维护数据与约束，应用层编排用例。主机把模拟接口接到 KRun，测试通过同一接口注入进程内实现。引擎不导入游戏代码。构建时用 [architecture.k](../architecture.k) 检查核心四层的单行导入声明。

## ECS and scheduling · ECS 与调度

- Entity 0 stores singleton resources. IDs increase until reset. A world supports 32 component keys. Each installed component occupies one reusable cell. A typed column reserves its own key. Use `ecs::changed` with a saved revision to find writes.
- 实体 0 存储单例资源。重置前编号只增不减。每个世界支持 32 个组件键，每个已安装的组件占用一个可复用槽。类型列独占一个键。可保存版本号并用 `ecs::changed` 检查后续写入。
- [Snapshots](../src/domain/snapshot.k) capture built-in components, resources, revisions, tombstones and tick after deferred commands have drained. Save external typed columns, scheduler state and input history separately. Clear old handles on reset.
- [快照](../src/domain/snapshot.k)在延迟命令清空后记录内置组件、资源、版本、已销毁编号与步数。外部类型列、调度器状态和输入历史需单独保存。重置后请丢弃旧句柄。

```text
PreStartup → Startup → PostStartup                           once
First → PreUpdate
  ↳ FixedFirst → FixedPreUpdate → FixedUpdate → FixedPostUpdate → FixedLast
Update → SpawnScene → PostUpdate → Last
Extract → Prepare → Render
```

Order is stable across independent systems. Use `app::depends` for multiple predecessors within a stage. A missing predecessor, cycle, duplicate key or cross-stage dependency fails compilation. Deferred writes become visible at the next stage. Messages last until the next frame. The default fixed interval is 16 ms with at most eight steps per frame. Remaining time stays accumulated.

无依赖的系统按注册顺序执行。可通过 `app::depends` 追加同阶段前驱。缺失前驱、环、重复键或跨阶段依赖会使调度编译失败。延迟写入在下一阶段可见，消息保留至下一帧开始。默认固定间隔 16 毫秒，每帧最多补跑 8 步，剩余时间留在累积器。

## 2D pipeline · 二维管线

See [engine_pipeline](../engine_tests.k) for the smallest working composition. Keep the App, simulation world, view world and Renderer as separate K root owners. Reserve component keys 16–21 for spatial transforms and collision, 22–24 for animation, and 25–27 for sprites. The renderer reads consecutive row-major atlas frames in 0xRRGGBBAA format. It supports stable layer sorting, integer scale, mirroring, camera offsets, clipping and alpha blending.

最小可运行组合见 [engine_pipeline](../engine_tests.k)。调用方分别持有 App、模拟世界、视图世界和 Renderer。空间与碰撞使用组件键 16–21，动画使用 22–24，精灵使用 25–27。图集按连续帧存储，每帧行优先，颜色为 0xRRGGBBAA。渲染支持稳定层序、整数缩放、镜像、相机偏移、裁剪和透明度混合。

The spatial system propagates translation through parent links. Axis sweeps resolve moving root boxes against initially separate static boxes. It does not solve rotation, interpenetration or dynamic body impulses.

空间系统沿父子关系传播平移。逐轴扫掠处理移动根实体与初始不重叠的静态盒之间的接触。暂不求解旋转、初始穿插和动态刚体冲量。

## Multiplayer · 联机

The host exposes its LAN endpoint as plain text at `/room`. The third field of each sync packet selects the operation. 0 polls or updates, 1 creates an empty room as P1, 2 leaves, 3 joins as P2, 4 invites the practice AI, 5 queues a directional key press and 6 toggles target practice. The final response flag identifies practice. The replay records the actual AI control mask, including pauses. P1 cannot ready alone. P2 departure clears readiness. P1 departure closes both seats.

主机通过 `/room` 返回供分享的局域网地址。同步包第三项为操作码，0 查询或更新，1 创建房间成为房主，2 退出，3 加入房间成为挑战者，4 邀请 AI，5 将带方向的出招加入队列，6 切换木桩。响应末位标识 AI 切磋，回放记录包括停顿在内的实际输入。房主不能独自准备。挑战者离开会清除准备状态，房主离开释放双方席位。

The duel snapshot ends with supply kind, claimant, horizontal position and depth. The K simulation resolves pickup ties before hit settlement. Native screen effects such as camera shake and hit flashes do not change simulation time.

决斗快照末尾保存补给类型、拾取者、横坐标与纵深。K 模拟在伤害结算前判定拾取归属。原生客户端的震屏和受击闪光只影响表现，不改变模拟时间。

The room owns two seats, readiness, arena selection, a countdown and a monotonic input sequence per seat. Short taps survive until sampled. Input expires after 240 ms and an unresponsive seat is released after 5 s. A new match clears history. A failed kernel call never commits a partial frame. Current hosts stop on kernel failure.

房间维护双方席位、准备状态、战场、倒计时和各自递增的输入序号。短按会暂存至下一次采样。输入超过 240 毫秒未刷新会清空，席位超过 5 秒未响应会回收。开始新比赛时清空历史。客体调用失败不会提交半帧状态，当前主机会停止运行。
