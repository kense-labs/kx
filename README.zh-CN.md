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

全程可用 **W A S D J K L I** 八个键。独自练习可选**单人切磋**。局域网对战时，房主选择**创建房间**，将候场页的 IPv4 地址发给对手。对手选择**加入房间**，输入地址。双方选好武将后按 J 准备。

联机请使用可信局域网，保持 TCP 18765 端口可用。房主选择战场，一台主机承载一间房。房主离开会解散房间，对手离开时房主回到候场页。所有模式、六个战场均无道具。

[标题画面](docs/title.jpg) · [选将画面](docs/selection.jpg) · [赤壁战场](docs/chibi.jpg) · [武将出招表与史料](docs/officers.md) · [街机操作与练习](docs/arcade.md) · [人物与战场考据](docs/visual-sources.md)

| 界面 | 操作 |
| --- | --- |
| 主界面 | W/S 选择，J 确认，K 返回或退出，L 查看说明 |
| 加入房间 | W/S 在数字和小数点间切换，D 追加一位，A 删除，L 粘贴 IPv4 地址，J 加入，K 返回 |
| 选将 | WASD 选择武将，L 切换阵营，房主按 I 换战场，J 确认，K 退回 |
| 对战说明菜单 | 按住 A+D 400 毫秒，菜单打开后松开。J 关闭，K 返回主界面，单人时按 L 切换木桩 |
| 菜单内的开关 | I 全屏，W 音乐，S 音效，A 切换 AI 托管 |

### 对战操作

`+` 表示同时按，其余指令依次输入。↑ 是 W，↓ 是 S。面向右时前为 D、后为 A，面向左时相反。

| 动作 | 指令 |
| --- | --- |
| 移动、下蹲 | A/D 左右移动，W/S 上下移动。按住 S+K 下蹲，S+A 或 S+D 斜向下移 |
| 疾跑 | 245 毫秒内双击 A 或 D，第二下按住 |
| 疾跑攻击 | 奔跑时按 J 沿原方向突击，S+J 向前滑铲，L 重滑击 |
| 轻击、跳跃、重击 | J、K、L。空中按 J 或 L 跳攻 |
| 常规招式、转身 | 前+J 前刺，S+J 低扫，A/D 转向 |
| 快步突进 | W+K，可连续两段 |
| 闪避、翻滚、扑跃 | J+K 闪避，A+J+K 或 D+J+K 翻滚，W+J+K 扑跃。扑跃 200 毫秒后可接 J 或 L 跳攻 |
| 正面格挡 | 按住 I 持械格挡。许褚、周泰用护腕，曹仁用盾。起防首 50 毫秒内精准格挡可获得 12 气。松开 I 后，距上次起防至少 300 毫秒再按可重试 |
| 集气、爆气 | 按住 S+I 集气。满 100 气时按 W+I 爆气，震开前方近身对手 |
| 绝技、超杀 | J+L 释放绝技。满气时输入 ↓↑L，或爆气后 5 秒内按 J+L 释放超杀 |
| 专属招式、连招辅助 | 地面连续命中 J J L 触发专属招式。W+L 辅助输入下一段连招 |
| 挑空，不耗气 | ↓↑J 或 ↓前↑J |
| 追击，不耗气 | ↓前J、↑↓↓J 或 ↑↓↑↓J。除赵云外可追加两次 J，每次在上一击命中后 150–250 毫秒按下 |
| 击倒，消耗 20 气 | ↑↓J |
| 两段旋转技，消耗 10 气 | 后前L，地面和空中均可用 |
| 远程技，消耗 15 气 | 地面按 S+L。可正面格挡、跳起或换线躲避 |

**朝向与收招**　用 A/D 转身后再出招。攻击与技能只打前方。施放技能期间不能移动、转身或格挡，新按的攻击键也不会排队。

赵云按 **W S W J** 使出大鹏展翅，2.4 秒收招后可按 J 空中追击。按 **W S F J** 使出白鹤亮翅，2.2 秒收招后可追加一次 J。短指令 **S 前 J** 需要先爆气，长指令保留为免爆气快捷键。F 也可以用前方向键代替，面右按 D，面左按 A。

**连招节奏。** 地面普攻命中后，J 间隔 200～300 毫秒、L 间隔 250～400 毫秒可接下一招。具体时间随武将和连击段数变化，支持提前输入。

**四连招。** 地面连按四次 J，第二、三击命中后换姿衔接，第四击触发武将专属收招和击退。挥空或被格挡会断连。

**试试六连击。** 单人对战时按住 A+D 400 毫秒，松开后按 L 切到木桩。与木桩站在同一横线，近身依次输入 `J J ↓↑J J J J`（`J J S W J J J J`）。40 位武将都能打出这套六连，也可用 `↓↑J J L` 让对手提前落地。每人有 200 体力，气力上限为 100。

桌面版用 K 的 `gfx` 创建原生窗口，用 `ui` 绘制界面与精灵。默认窗口为 1440 × 1080，可自由调整大小，全屏时保留 4∶3 的对战区域。40 位武将走路按位移切换 24 帧，奔跑采用八相位步态，各有独立的招式编排和翻滚、倒地姿势。[赵云、关羽、吕布](docs/poses-right.jpg)和[张飞、黄忠、马超](docs/poses-left.jpg)各有 4 个额外攻击姿势，兵器图层保持固定比例。其余 34 人各有一幅 [J J L 第三击的专属姿势](docs/contact.jpg)。郭嘉、诸葛亮、陈宫在战斗中使用佩剑。

客户端绘制地裂、岩柱、旋风、烈焰、骤雨、飞雪和雷电[七种元素特效](games/arena/presentation/element.k)。各战场都有配乐变奏，命中声会随连击次数变化，所有声音均在本机播放。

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
