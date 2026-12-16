# KX 引擎架构图集

[KX](../../README.zh-CN.md) · [English](README.md) · [简体中文](README.zh-CN.md) · [DDD + ECS](../architecture.md)

每张分图上半部分展示模块组成，下半部分按编号列出业务流程。每行从左向右阅读，蓝框表示输出，虚线框标注约束。

| 模块 | 源码 | 矢量图 |
| --- | --- | --- |
| [01 · 二维管线入口](#m01) | [interfaces/engine.k](../../engine/interfaces/engine.k) | [SVG](01-engine.zh-CN.svg) |
| [02 · 插件注册](#m02) | [application/plugins.k](../../engine/application/plugins.k) | [SVG](02-plugins.zh-CN.svg) |
| [03 · 系统调度](#m03) | [application/app.k](../../engine/application/app.k) | [SVG](03-app.zh-CN.svg) |
| [04 · 软件渲染](#m04) | [application/sprite.k](../../engine/application/sprite.k) | [SVG](04-sprite.zh-CN.svg) |
| [05 · 实体组件系统](#m05) | [domain/ecs.k](../../engine/domain/ecs.k) | [SVG](05-ecs.zh-CN.svg) |
| [06 · 运动与碰撞](#m06) | [domain/spatial.k](../../engine/domain/spatial.k) | [SVG](06-spatial.zh-CN.svg) |
| [07 · 动画片段播放](#m07) | [domain/animation.k](../../engine/domain/animation.k) | [SVG](07-animation.zh-CN.svg) |
| [08 · 表现层计时](#m08) | [domain/timing.k](../../engine/domain/timing.k) | [SVG](08-timing.zh-CN.svg) |
| [09 · 输入与回放](#m09) | [domain/input.k](../../engine/domain/input.k) | [SVG](09-input.zh-CN.svg) |
| [10 · 世界快照](#m10) | [domain/snapshot.k](../../engine/domain/snapshot.k) | [SVG](10-snapshot.zh-CN.svg) |
| [11 · 会话生命周期](#m11) | [domain/session.k](../../engine/domain/session.k) | [SVG](11-session.zh-CN.svg) |
| [12 · 表格 Q 学习](#m12) | [domain/learning.k](../../engine/domain/learning.k) | [SVG](12-learning.zh-CN.svg) |
| [13 · 网络与子进程通信](#m13) | [infrastructure/transport.k](../../engine/infrastructure/transport.k) | [SVG](13-transport.zh-CN.svg) |

## 引擎整体架构

![引擎整体架构](architecture.zh-CN.svg)

## 引擎单帧业务流程

![引擎单帧业务流程](frame.zh-CN.svg)

## 记录与回放验证

![记录与回放验证](workflow.zh-CN.svg)

<a id="m01"></a>

## 01 · 二维管线入口

[interfaces/engine.k](../../engine/interfaces/engine.k) · [SVG](01-engine.zh-CN.svg)

![二维管线入口 · 四个根对象由宿主持有。自定义系统只接收系统键和两个世界，无法直接获取渲染器句柄。](01-engine.zh-CN.svg)

<a id="m02"></a>

## 02 · 插件注册

[application/plugins.k](../../engine/application/plugins.k) · [SVG](02-plugins.zh-CN.svg)

![插件注册 · 重复注册或调度编译完成后注册会返回 false。精灵插件由 sprite.k 注册。](02-plugins.zh-CN.svg)

<a id="m03"></a>

## 03 · 系统调度

[application/app.k](../../engine/application/app.k) · [SVG](03-app.zh-CN.svg)

![系统调度 · 系统串行运行。依赖只能指向同一阶段的系统，无依赖冲突时按注册顺序执行。](03-app.zh-CN.svg)

<a id="m04"></a>

## 04 · 软件渲染

[application/sprite.k](../../engine/application/sprite.k) · [SVG](04-sprite.zh-CN.svg)

![软件渲染 · 渲染器跳过无效纹理、越界帧和零缩放实体。宿主负责显示最终像素。](04-sprite.zh-CN.svg)

<a id="m05"></a>

## 05 · 实体组件系统

[domain/ecs.k](../../engine/domain/ecs.k) · [SVG](05-ecs.zh-CN.svg)

![实体组件系统 · 实体 0 保存资源。每个世界支持 32 个组件键，重置前正编号不会复用。](05-ecs.zh-CN.svg)

<a id="m06"></a>

## 06 · 运动与碰撞

[domain/spatial.k](../../engine/domain/spatial.k) · [SVG](06-spatial.zh-CN.svg)

![运动与碰撞 · 扫掠检测要求初始包围盒互不重叠，不处理旋转或动态刚体冲量。](06-spatial.zh-CN.svg)

<a id="m07"></a>

## 07 · 动画片段播放

[domain/animation.k](../../engine/domain/animation.k) · [SVG](07-animation.zh-CN.svg)

![动画片段播放 · 每个固定步推进一次动画。调用 play 时，帧数与每帧步数都必须为正。](07-animation.zh-CN.svg)

<a id="m08"></a>

## 08 · 表现层计时

[domain/timing.k](../../engine/domain/timing.k) · [SVG](08-timing.zh-CN.svg)

![表现层计时 · 计时函数只映射时间戳，不暂停模拟，也不修改 ECS 世界。](08-timing.zh-CN.svg)

<a id="m09"></a>

## 09 · 输入与回放

[domain/input.k](../../engine/domain/input.k) · [SVG](09-input.zh-CN.svg)

![输入与回放 · 宿主需显式记录每步输入。已被覆盖或超出范围的记录无法读取。](09-input.zh-CN.svg)

<a id="m10"></a>

## 10 · 世界快照

[domain/snapshot.k](../../engine/domain/snapshot.k) · [SVG](10-snapshot.zh-CN.svg)

![世界快照 · 外部类型列、消息、调度器状态和输入历史需要另行保存。](10-snapshot.zh-CN.svg)

<a id="m11"></a>

## 11 · 会话生命周期

[domain/session.k](../../engine/domain/session.k) · [SVG](11-session.zh-CN.svg)

![会话生命周期 · 默认步长为 50 毫秒。任一席位离开或超时，房间都会回到等待阶段。](11-session.zh-CN.svg)

<a id="m12"></a>

## 12 · 表格 Q 学习

[domain/learning.k](../../engine/domain/learning.k) · [SVG](12-learning.zh-CN.svg)

![表格 Q 学习 · 宿主定义观测、动作与奖励。学习率和折扣因子均为 1。](12-learning.zh-CN.svg)

<a id="m13"></a>

## 13 · 网络与子进程通信

[infrastructure/transport.k](../../engine/infrastructure/transport.k) · [SVG](13-transport.zh-CN.svg)

![网络与子进程通信 · 每条连接处理一次请求。子进程退出码为 0 且输出非空时，kernel 才返回成功。](13-transport.zh-CN.svg)
