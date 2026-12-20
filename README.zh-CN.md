# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用纯 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 与对标寒霜（Frostbite）的 3D 游戏引擎。纯领域层通过 [KRun](https://github.com/kense-labs/krun) 执行确定性固定步长模拟；3D 运行时集成了 Box3D 多线程刚体破坏、实时可形变弹坑地形、`JOINT_WHEEL` 装甲载具、多通道 SDL3 GPU 渲染器（CSM + PBR + SSAO + Bloom/ACES + 16k GPU 计算粒子）、射线遮挡 HDR 空间音频，以及可交互展示游戏 **`KX Breach`（破壁靶场）**（`games/breach`）。

[构建与测试](#构建引擎) · [KX Breach 3D 展示](#kx-breach-3d-展示) · [形式化验证](#形式化验证) · [引擎架构](#引擎架构) · [AI 与回放](#ai-与回放) · [架构图集](docs/architecture/README.zh-CN.md)

## 构建引擎

构建需要 K 编译器（`>= 0.8.5`）、Make 和 [Zig](https://ziglang.org/download/)。运行无头 KRun 测试与联机内核裁决还需要 [KRun](https://github.com/kense-labs/krun) 与 [knix](https://github.com/kense-labs/knix)。[Makefile](Makefile) 会自动查找同级目录 `../krun` 和 `../knix` 的构建产物，也可用 `KRUN` 和 `KRUN_KNIX_BIN` 指定路径。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make                # 构建无头 KRun engine_tests
make test           # 模块边界 + KRun 引擎测试 + relay + breach 端到端、反僵尸/泄漏与 GPU 冒烟测试
make leak-test      # GPU/物理/音频/UI/子进程句柄压测 + 进程 RSS 与零僵尸门禁（`k task leaks`）
make verify         # 一键复现 TLA+/TLC 与 CBMC 形式化证明
```

## KX Breach 3D 展示

`games/breach` 是完全用纯 K 编写的寒霜风格 3D 破坏沙盒 MVP：

```sh
k task dev                               # 构建并启动交互式 3D 破坏靶场（1440x900）
make breach                              # 等价 Make 命令
make breach-bundle                       # 打包已签名 macOS build/KX-Breach.app
make breach-server                       # 启动由 KRun 内核裁决的局域网联机服务
k task dev -- --connect 127.0.0.1 18766  # 1-2 个客户端实时接入局域网房间
```

- **结构破坏与地形形变**：Box3D SI 标定焊接断裂、预破碎 OBJ 凸包碎片、油桶链式引爆与 48×48 实时弹坑高度场形变。
- **载具与编辑器**：支持自由相机、FPS 胶囊体步行（`F`）与可驾驶四轮 `JOINT_WHEEL` 装甲战车（`V`），内置 FrostEd-lite 场景编辑器（`F2`，支持 `.kxscene` 存取）与 `F9` 一键反馈快照导出（`feedback/report.jsonl` + PNG）。
- **渲染、天气与 HDR 音频**：2 级 2048² 旋转 Vogel-PCF 级联阴影、`RGBA16F` 13 种材质三平面过程式 PBR + Kaplanyan 高光抗锯齿 + 距离法线衰减、4 盏动态爆炸点光源与黄昏探照灯聚光池、屏幕空间体积丁达尔光柱、黄金时刻 / 暴雨（斜向雨丝与全场景湿面反射）/ 黄昏三种天气预设（`L` 键切换）、16 采样 IGN SSAO + 7 采样双边滤波、Bloom + FXAA + FidelityFX CAS 锐化 + ACES、16k GPU 粒子与 FBM 体积火球烟柱、64 棵多层松林 + 雕塑花岗岩 + 280 簇风动草丛、手套握持第一人称武器、战地风罗盘/命中标记/破坏得分 HUD 以及寒霜 HDR 响度窗口动态压缩音频。

## 形式化验证

运行 `make verify` 可零修改复现全部冻结的 [TLA+/TLC](specs/tla) 协议、破坏链与资源生命周期/反僵尸证明（`DestructionChain`、`DestructionSync`、`ResourceLifecycle`，最高 1,797 万状态探索）以及针对未修改 K 生成 C 代码的 [CBMC](bmc) 有界模型检测（`terrain::cell_index`、`mesh_obj::parse_face_index`、`net_sync::parse_i64_field`、`net_sync::valid_event`），全部 15 个定向变异体 100% 拦截且零逃生舱门。架构检查（`tools/architecture.k`）还在编译前静态禁止在 `engine/infrastructure/transport.k` 之外调用裸 `proc_spawn*`，保证所有子进程受控并被回收。详见 [verification/README.md](verification/README.md)。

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
| [领域层](engine/domain) | 纯 KRun 可确定执行的领域规则：ECS、快照、空间、动画、输入、会话、Q 学习、3D 破坏与焊接、粒子、HDR 音频、弹坑地形、`.obj` 解析与联机 `net_sync` |
| [应用层](engine/application) | 2D 插件/调度/精灵，以及 3D `physics3d`（Box3D）、`render3d`（SDL3 GPU PBR/CSM/SSAO/Bloom/Compute）与 `audio_mix`（48 kHz 过程式 HDR 混音） |
| [基础设施层](engine/infrastructure) | 网络请求、响应与 KRun 子进程调用 |
| [公开接口](engine/interfaces) | `engine.k`（二维管线）与 `engine3d.k`（寒霜风格三维组合根） |

[二维管线测试](engine/tests/engine_tests.k)中的 `engine_pipeline` 展示了完整流程。先调用 `engine::install_2d` 安装空间、动画和精灵系统，再用 `app::add` 注册自定义系统，调用 `app::compile_schedule` 编译调度表。每帧调用 `engine::update` 推进模拟并绘制精灵。系统串行执行，延迟命令在阶段边界生效。详见[架构说明](docs/architecture.md)。

## AI 与回放

- **策略学习**　[表格 Q 学习](engine/domain/learning.k)适用于状态和动作空间有限的任务。用 `learning::init` 初始化表格，调用 `learning::best` 选择动作，再用 `learning::learn` 根据奖励和下一状态更新表格。动作编号从 1 开始。
- **输入回放**　用[输入历史](engine/domain/input.k)按模拟步记录和查找输入。从相同的初始状态开始，按原顺序重新提交输入，即可验证确定性模拟结果。
- **状态恢复**　在阶段边界清空待处理命令后，调用 [`snapshot::capture`](engine/domain/snapshot.k) 保存内置组件，用 `snapshot::restore` 恢复世界。调度器、消息和外部类型化组件列由调用方另行保存。

## 参与开发

修改模拟逻辑时，请在 [引擎测试](engine/tests) 中补充回归用例，运行 `make engine-test` 和 `make boundaries`。如果修改了快照或输入格式，请说明对已有回放的影响。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
