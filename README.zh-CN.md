# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用纯 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 游戏引擎。引擎通过 [KRun](https://github.com/kense-labs/krun) 执行固定步长模拟，提供实体组件系统（ECS）、输入历史、世界快照、精灵渲染和表格 Q 学习。

[构建引擎](#构建引擎) · [第一个系统](#第一个系统) · [引擎架构](#引擎架构) · [AI 与回放](#ai-与回放) · [架构图集](docs/architecture/README.zh-CN.md)

## 构建引擎

构建需要 K 编译器、Make 和 [Zig](https://ziglang.org/download/)。运行测试还需要 [KRun](https://github.com/kense-labs/krun) 与 [knix](https://github.com/kense-labs/knix)。[Makefile](Makefile) 会查找同级目录 `../krun` 和 `../knix` 的构建产物。也可用 `KRUN` 和 `KRUN_KNIX_BIN` 指定可执行文件路径。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make
make engine-test
make boundaries
```

`make` 只构建 `build/<arch>/engine_tests`。运行 `make engine-test` 时，KRun 会在无图形界面的环境中执行引擎测试。看到 `ok independent engine pipeline` 表示二维管线测试通过。`make boundaries` 检查模块之间的依赖方向。

## 第一个系统

在仓库根目录将以下代码保存为 `movement.k`。示例给一个实体添加位置、碰撞体和速度组件，调用一次内置运动系统，验证实体从 (0, 0) 移动到了 (3, 0)。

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

## 引擎架构

KX 用领域驱动设计（DDD）划分模块职责，用实体组件系统（ECS）管理运行时状态。

![KX 整体架构与模块边界](docs/architecture/architecture.zh-CN.svg)

[13 个模块的架构与业务流程](docs/architecture/README.zh-CN.md) · [单帧调度](docs/architecture/frame.zh-CN.svg) · [输入记录与回放验证](docs/architecture/workflow.zh-CN.svg)

| 引擎分层 | 职责 |
| --- | --- |
| [领域层](engine/domain) | 实体身份、组件存储、命令、消息、快照、空间规则、动画、输入历史、会话与学习算法 |
| [应用层](engine/application) | 插件、系统调度、固定更新、精灵数据提取与渲染 |
| [基础设施层](engine/infrastructure) | 网络请求、响应与进程调用 |
| [公开接口](engine/interfaces/engine.k) | 安装二维管线，分发自定义系统 |

[二维管线测试](engine/tests/engine_tests.k)中的 `engine_pipeline` 展示了完整流程。先调用 `engine::install_2d` 安装空间、动画和精灵系统，再用 `app::add` 注册自定义系统，调用 `app::compile_schedule` 编译调度表。每帧调用 `engine::update` 推进模拟并绘制精灵。系统串行执行，延迟命令在阶段边界生效。详见[架构说明](docs/architecture.md)。

## AI 与回放

- **策略学习**　[表格 Q 学习](engine/domain/learning.k)适用于状态和动作空间有限的任务。用 `learning::init` 初始化表格，调用 `learning::best` 选择动作，再用 `learning::learn` 根据奖励和下一状态更新表格。动作编号从 1 开始。
- **输入回放**　用[输入历史](engine/domain/input.k)按模拟步记录和查找输入。从相同的初始状态开始，按原顺序重新提交输入，即可验证确定性模拟结果。
- **状态恢复**　在阶段边界清空待处理命令后，调用 [`snapshot::capture`](engine/domain/snapshot.k) 保存内置组件，用 `snapshot::restore` 恢复世界。调度器、消息和外部类型化组件列由调用方另行保存。

## 参与开发

修改模拟逻辑时，请在 [引擎测试](engine/tests) 中补充回归用例，运行 `make engine-test` 和 `make boundaries`。如果修改了快照或输入格式，请说明对已有回放的影响。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
