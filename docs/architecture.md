# KX architecture · 引擎架构

[English README](../README.md) · [中文说明](../README.zh-CN.md) · [Relay](relay.md)

[Architecture and workflows](architecture/README.md) · [引擎架构与业务流程图集](architecture/README.zh-CN.md)

## Dependency direction · 依赖方向

```text
fixtures/relay ────→ engine
games/breach   ────→ engine
games/voyager  ────→ engine

engine/interfaces → engine/application → engine/domain (pure K, KRun-safe)
engine/infrastructure → os, net
```

The [engine](../engine) owns reusable 2D and 3D rules and services. Both the [regression fixture](../fixtures/relay) and the [3D showcase game](../games/breach) define their own bounded contexts and depend only on `engine`. Run `make test` for the full suite, `make boundaries` to verify module imports with [tools/architecture.k](../tools/architecture.k), and `make verify` for TLA+/TLC + CBMC formal proofs.

[引擎](../engine)提供可复用的 2D 与 3D 规则与服务。[回归测试夹具](../fixtures/relay)与 [3D 展示游戏](../games/breach)各自维护独立限界上下文并单向依赖 `engine`。运行 `make test` 执行全量测试，用 `make boundaries` 调用 [tools/architecture.k](../tools/architecture.k) 检查模块边界，用 `make verify` 复现 TLA+/TLC 与 CBMC 形式化证明。

| Module / 模块 | Responsibility / 职责 |
| --- | --- |
| [engine/domain](../engine/domain) | Pure KRun-safe domain: ECS, spatial, animation, snapshots, input, sessions, Q-learning, Godot-aligned `scene_tree`, `undo_redo`, `tween`, `input_map`, `char_body`, `nav3d`, `audio_bus`, plus 3D `destruction`, `particles`, `audio_hdr`, `terrain`, `world_ir`, `tex_canvas`, `subd`, `gltf`, `mesh_obj`, `net_sync` / 纯 KRun 领域层 |
| [engine/application](../engine/application) | 2D plugins, scheduling, sprites + 3D `physics3d` (Box3D + `CharacterBody3D` + spatial overlaps), `render3d` (SDL3 GPU OpenPBR/CSM/GTAO/SSGI/SSR/Froxel/Frustum+CSM Culling/Multi-LOD), `audio_mix` (HDR + `AudioBus` DSP + `ReverbZone`) / 2D 调度渲染与 3D 物理/渲染/音频应用层 |
| [engine/interfaces](../engine/interfaces) | `engine.k` (2D pipeline), `engine3d.k` (3D Frostbite composition root), and `world_runtime.k` (Voyager V7 scene/tween/multi-layer nav runtime) / 组装与更新二维/三维管线 |
| [engine/infrastructure](../engine/infrastructure/transport.k) | Network and KRun subprocess I/O / 网络与 KRun 子进程通信 |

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

The [timing functions](../engine/domain/timing.k) let a caller pause one animation against a monotonic clock and then catch up before a deadline while the simulation and other animations continue.

[计时函数](../engine/domain/timing.k)基于单调时钟暂停单个动画，并允许它在指定时间内追上进度，同时模拟和其他动画照常推进。
