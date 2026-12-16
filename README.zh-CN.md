# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用纯 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 游戏引擎。引擎通过 [KRun](https://github.com/kense-labs/krun) 执行固定步长模拟，提供实体组件系统（ECS）、输入历史、世界快照、精灵渲染和表格 Q 学习。

[构建引擎](#构建引擎) · [架构说明](docs/architecture.md) · [开始游戏](#开始游戏) · [运行测试](#验证)

[**《三国·风云再起》**](games/arena) 是用 KX 开发的桌面游戏，支持单人切磋和局域网双人对战。魏、蜀、吴、群雄各 10 位武将，可在虎牢关、官渡、长坂坡、赤壁、青砖地牢和铜雀台交战。

![关羽在虎牢关迎战甘宁](docs/arena.jpg)

## 构建引擎

构建需要 K 编译器、Make 和 [Zig](https://ziglang.org/download/)。运行测试还需要 [KRun](https://github.com/kense-labs/krun) 与 [knix](https://github.com/kense-labs/knix)。[Makefile](Makefile) 会查找同级目录 `../krun` 和 `../knix` 的构建产物。也可用 `KRUN` 和 `KRUN_KNIX_BIN` 指定可执行文件路径。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make
make engine-test
make boundaries
```

`make` 默认只构建 `build/<arch>/engine_tests`。`make engine-test` 独立运行引擎测试，无需图形桌面、游戏代码或游戏资源。`make boundaries` 检查引擎、游戏和回归测试夹具的导入关系。

## 引擎架构

KX 用领域驱动设计（DDD）划分职责，用 ECS 管理运行时状态。[引擎](engine)可以独立于[游戏](games/arena)和 [AI 回归测试夹具](fixtures/relay)构建。

| 引擎分层 | 职责 |
| --- | --- |
| [领域层](engine/domain) | 实体身份、组件存储、命令、消息、快照、空间规则、动画、输入历史、会话与学习算法 |
| [应用层](engine/application) | 插件、系统调度、固定更新、精灵数据提取与渲染 |
| [基础设施层](engine/infrastructure) | 网络请求、响应与进程调用 |
| [公开接口](engine/interfaces/engine.k) | 安装二维管线，分发自定义系统 |

可从[引擎测试](engine/tests/engine_tests.k)中的 `engine_pipeline` 入手，了解如何注册系统、编译调度表并调用 `engine::update`。系统查询世界中的组件，延迟命令在阶段边界生效。详见[架构与约束](docs/architecture.md)。

**AI 与回放。** 引擎提供[输入历史](engine/domain/input.k)、[世界快照](engine/domain/snapshot.k)和 [Q 学习表](engine/domain/learning.k)。[游戏陪练策略](games/arena/application/combat.k)读取战斗组件，生成和玩家相同的按键输入。[Relay](docs/relay.md) 在无图形界面的小型环境中验证观察、动作校验、训练和回放。

## 开始游戏

在 macOS 上，除引擎依赖外，还需安装 K 的图形、界面和音频包、本机 C 编译工具链及 CMake。在仓库根目录执行以下命令。

```sh
k check --stdlib . games/arena/bin/desktop.k
make arena
```

`make arena` 构建并打开 `build/三国·风云再起.app`。仅打包可运行 `make bundle`。应用使用本地签名，已在 Apple Silicon 上测试。包内含[桌面客户端](games/arena/bin/desktop.k)、[房间主机](games/arena/bin/arena.k)、[战斗模拟程序](games/arena/bin/battle.k)、KRun、knix 与[游戏资源](games/arena/assets)。客户端按需自动启动主机。详见[构建规则](games/arena/arena.mk)与 [macOS 打包文件](games/arena/packaging)。

- **单人切磋**　选好武将，回车准备。按 **T** 可在 AI 对手与静止木桩之间切换。
- **创建房间**　把候场页显示的 IPv4 地址发给对手。
- **加入房间**　输入房主的 IPv4 地址或按 V 粘贴，回车加入。双方选将并准备，由房主选择战场。

**局域网双人对战没有道具。** 单人切磋可拾取补给，酒葫芦补 25 气，包子补 15 体力，护符加 12 护甲。

联机请使用可信局域网，保持 TCP 18765 端口可用。一台主机承载一间房。房主离开会解散房间，对手离开时房主回到候场页。

[标题画面](docs/title.jpg) · [选将画面](docs/selection.jpg) · [赤壁战场](docs/chibi.jpg) · [武将出招表与史料](docs/officers.md) · [街机操作与练习](docs/arcade.md) · [人物与战场考据](docs/visual-sources.md)

| 操作 | 按键 |
| --- | --- |
| 阵营、武将、战场 | Q/E、方向键、Tab |
| 横向和纵深移动 | WASD 或方向键 |
| 疾跑 | 双击左或右并按住，也可按住 Shift 移动 |
| 快步突进 | 对战时按 E 默认朝对手突进，按住左或右可指定方向。E E 连续两段，E E J 衔接突击 |
| 滑击 | 朝对手双击左或右，疾跑时按 J 或 U。松开第二下后 140 毫秒内仍可接一次 |
| 跳攻 | 跳起后按 J 或 U |
| 专属招式技，不耗气 | 连续命中两次后，地面第三击按 U，例如 J J U |
| 前刺、低扫 | 朝对手的方向 + J、S + J |
| 轻击、重击、绝技 | J、U、L |
| 挑空小招，不耗气 | Z 或 ↓↑ + J |
| 追击小招，不耗气 | X 或 ↓前 + J，之后可再点两次 J |
| 击倒中招，消耗 20 气 | V 或 ↑↓ + J |
| 两段旋转技，地面和空中均可用，消耗 10 气 | R 或 后前 + U |
| 远程技，消耗 15 气 | 在地面按 Y 发出气劲。可正面格挡、起跳或上下换线躲避 |
| 跳跃、原地转身、正面格挡 | K、C、按住空格 |
| 集气、满 100 气后爆气 | 按住 O、点按 P |
| 超杀 | 满气时输入 ↓↑ + U，或爆气后 5 秒内按 L |
| 辅助输入下一段连招 | H |
| AI 托管 | 按住 I |
| 查看按键和当前武将的连招，对战继续计时 | F1 |
| 全屏、配乐、总声音、返回 | F、B、M、Esc |

**试试浮空追击。** 40 位武将的体力均为 200 点，气力上限为 100 点。单人切磋选赵云，按 T 切到木桩。近身试试 **Z → J → J → J → J → J** 浮空六连。换成 **Z → Z → Z → Z** 或 **X → J → J → Z**，第四击就能击倒对手。

**试试终结技。** 换关羽，与对手站在同一横线，靠近到一个身位以内，依次点按 **J U U L**，或连续点按四次 **H**。四段都命中即可打出终结技。普通绝技需要足够气力且冷却结束。

**格挡前先转向对手。** A/D 决定左右朝向，背后受击无法格挡。V 或超杀命中会让对手倒地 0.9 秒，起身后有 0.35 秒保护。攻击、集气或爆气会提前解除保护。详见[方向指令与出招时机](docs/arcade.md)。

桌面版用 K 的 `gfx` 创建原生窗口，用 `ui` 绘制界面与精灵。默认窗口为 1440 × 1080，可自由调整大小，全屏时保留 4∶3 的对战区域。每位武将有独立招式编排、1 个出场立姿、12 个基础姿势和单独绘制的倒地姿势。赵云、关羽、张飞、黄忠、马超另有 12 个扩展姿势。六个战场各有配乐变奏，命中声会随连击次数变化，所有声音均在本机播放。

![赵云在青砖地牢使出长坂回龙](docs/dragon.jpg)

## 验证

[游戏测试](games/arena/tests)覆盖战斗、操作、画面、声音和局域网联机。桌面和美术测试需要 macOS 图形桌面会话。

| 命令 | 验证内容 |
| --- | --- |
| `make engine-test` | 检查引擎的导入边界，在 KRun 中独立运行引擎测试 |
| `make boundaries` | 用[架构检查工具](tools/architecture.k)验证三个模块的导入规则 |
| `make duel-test` | 40 个技能、格挡、冷却、比赛结果、AI 和确定性回放 |
| `make motion-test` | [指令技与浮空六连](games/arena/tests/technique_tests.k)、气力、朝向、倒地、起身保护和动作时序 |
| `make lan-test` | 启动本机服务器，验证双客户端对战、旁观、结果同步和重赛 |
| `make test` | 引擎、对战、动作、联机、K 编译检查、训练与基准回放 |
| `make desktop-test` | 验证键盘输入，在图形桌面会话中完成一场对局 |
| `make desktop-audio-test` | 验证离线混音并进行有声试玩 |
| `make art-test` | 将选将画面、六个战场和 40 个终结技渲染至 `build/view-*.png` |
| `make relay-test` | 运行夹具测试、比对批处理与交互回放并训练策略 |
| `make -s train` | 在 Relay 网格上训练 80 回合并冻结策略评估 |

兼容命令 `make demo`、`make run`、`make live`、`make train`、`make replay` 均用于 [Relay](fixtures/relay)。详见[协议与基准回放](docs/relay.md)。

**当前限制。** 引擎系统串行执行，桌面游戏有独立的 GPU 显示层。局域网主机一次承载一场比赛，每个 50 毫秒的模拟步启动一个 KRun 客体。较慢的主机可能达不到每秒 20 步的目标速率。

## 参与开发

提交前运行 `make test`。修改模拟规则时请补充回归测试，说明是否影响回放数据或传输格式。报告网络问题时请附上主机系统、工具版本和复现步骤。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
