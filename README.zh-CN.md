# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 游戏引擎。引擎采用实体组件系统（ECS），支持固定步长模拟、软件渲染和 AI 策略，由 [KRun](https://github.com/kense-labs/krun) 执行模拟和测试程序。

**《三国·风云再起》** 是原生 macOS 桌面游戏，支持单人切磋和局域网双人对战。魏、蜀、吴、群雄各 10 位武将，可在虎牢关、官渡、长坂坡、赤壁、青砖地牢和铜雀台交战。

![关羽在虎牢关迎战甘宁](docs/arena.jpg)

## 开始游戏

双击 **KXArena.app**。应用内含美术资源、K 对战主机、战斗客体、KRun 和 knix，开房时自动启动主机。

- **单人切磋**　选好武将，回车准备。按 **T** 可在 AI 对手与静止木桩之间切换。
- **创建房间**　把候场页显示的 IPv4 地址发给对手。
- **加入房间**　输入房主的 IPv4 地址或按 V 粘贴，回车加入。双方选将并准备，由房主选择战场。

联机请使用可信局域网，保持 TCP 18765 端口可用。一个进程承载一间房。房主离开会解散房间，对手离开时房主回到候场页。

[标题画面](docs/title.jpg) · [选将画面](docs/selection.jpg) · [武将出招表与史料](docs/officers.md) · [街机操作与练习](docs/arcade.md)

| 操作 | 按键 |
| --- | --- |
| 阵营、武将、战场 | Q/E、方向键、Tab |
| 横向和纵深移动 | WASD 或方向键 |
| 疾跑 | 双击左或右并按住，也可按住 Shift 移动 |
| 跑攻、跳攻 | 朝对手疾跑或跳起时按 J 或 U |
| 前刺、低扫 | 朝对手的方向 + J、S + J |
| 轻击、重击、绝技 | J、U、L |
| 跳跃、防御 | K、空格 |
| 辅助输入下一段连招 | H |
| AI 托管 | 按住 I |
| 查看按键和当前武将的连招 | F1 |
| 全屏、配乐、总声音、返回 | F、B、M、Esc |

**试试第一套连招。** 单人选择关羽，按 T 切到木桩。与对手站在同一横线，靠近到一个身位以内，依次点按 **J U U L**，或连续点按四次 **H**。每段都需命中，绝技仍需足够气力且冷却结束。走近酒葫芦补 25 气，包子补 15 体力，护符加 12 护甲。

默认窗口为 1440 × 1080，可自由调整大小，全屏时保留 4∶3 的对战区域。每位武将有 12 个姿势和独立招式编排。六个战场各有配乐变奏，命中声会随连击次数变化，所有声音均在本机播放。

![赵云在青砖地牢使出长坂回龙](docs/dragon.jpg)

## 在 macOS 构建

需要带 gfx、ui、audio 包的 K 工具链、本机 C 编译工具链、CMake、Make、[Zig](https://ziglang.org/download/)、[KRun](https://github.com/kense-labs/krun) 和 [knix](https://github.com/kense-labs/knix)。默认检测同级目录 ../krun 和 ../knix 的构建产物，也可设置 KRUN 和 KRUN_KNIX_BIN。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make arena
```

仅打包使用 `make bundle`，产物为 `build/KXArena.app`。程序使用本地签名，已在 Apple Silicon 上测试。图形桌面会话中可运行 `make desktop-test` 验证完整对局。`make desktop-audio-test` 验证离线混音并进行有声试玩。`make art-test` 将各阵营、战场和全部终结技渲染至 `build/view-*.png`。[桌面入口](desktop.k) 使用 K 原生图形、音频和输入，由 [KRun 执行战斗模拟](battle.k)。

## 引擎架构

KX 用领域驱动设计（DDD）划分依赖边界，用 ECS 管理运行时状态。引擎可以独立于游戏和训练示例构建、测试。

| 分层 | 职责 |
| --- | --- |
| [领域层](src/domain) | World 聚合、实体身份、稀疏组件存储、命令、消息、快照、空间规则、动画、输入历史与房间状态转换 |
| [应用层](src/application) | 插件、调度依赖图、按状态运行系统、固定更新、AI 决策与渲染数据提取 |
| [基础设施层](src/infrastructure) | 局域网请求收发与 KRun 进程适配 |
| [公开接口](src/interfaces/engine.k) | 组装空间、动画和精灵系统，分发游戏自定义系统 |

从[引擎独立测试](engine_tests.k)里的 `engine_pipeline` 开始。注册插件和系统，编译调度表后调用 `engine::update`。世界保存状态，系统按条件查询组件，延迟命令在阶段结束时生效。[架构说明](docs/architecture.md)记录了扩展方式和约束。

[对战应用层](examples/arena/application)接收输入，通过模拟接口推进比赛。[K 主机](arena.k)按每秒 20 步的目标速率将快照和双方输入传给 [KRun 客体](battle.k)。每步拿到结果后才提交新状态。两个客户端从同一个主机读取战况。

## 验证

| 命令 | 验证内容 |
| --- | --- |
| `make engine-test` | 引擎导入边界和独立 KRun 测试 |
| `make duel-test` | 40 个技能、格挡、冷却、比赛结果、AI 和确定性回放 |
| `make lan-test` | 启动本机服务器，验证双客户端对战、旁观、结果同步和重赛 |
| `make test` | 引擎、对战、动作、联机、K 编译检查、训练与基准回放 |
| `make -s train` | 在 Relay 网格上训练 80 回合并冻结策略评估 |

[Relay](examples/relay) 是用于 AI 回归测试的小型网格环境，可脱离联机游戏验证观察、动作校验和训练行为。详见[协议与回放记录](docs/relay.md)。

**当前范围**为早期 2D 引擎。系统串行执行，联机主机一次承载一场比赛，每步启动一个 KRun 客体。较慢的主机可能达不到目标速率。引擎的软件精灵后端与桌面 GPU 显示层相互独立。

## 参与开发

提交前运行 `make test`。修改模拟规则时请补充回归测试，说明是否影响回放数据或传输格式。报告网络问题时请附上主机系统、工具版本和复现步骤。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
