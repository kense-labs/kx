# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 游戏引擎。引擎采用实体组件系统（ECS），支持固定步长模拟、软件渲染和 AI 策略，由 [KRun](https://github.com/kense-labs/krun) 执行模拟和测试程序。

主游戏 **《三国·风云再起》** 支持局域网双人对战。魏、蜀、吴、群雄各有 10 位史载人物，可在四座战场交手。玩家可随时按住按键让 AI 接管。开发者也可以独立验证引擎，无需启动浏览器。

![两位玩家在赤壁对战](docs/arena.jpg)

## 快速开始

主机需要 Make、本机 C 编译工具链、K、[Zig](https://ziglang.org/download/)、KRun 和 [knix](https://github.com/kense-labs/knix)。将工具加入 PATH，或按下文指定路径。玩家只需现代浏览器，无需安装 Node.js 或额外下载美术资源。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
make engine-test
make arena
```

1. 主机打开 [localhost:8765](http://127.0.0.1:8765/)。在[标题画面](docs/title.jpg)点 **创建游戏** 成为 1P，在[候场页](docs/room.jpg)复制地址发给对手。
2. 对手在同一可信局域网打开该地址，点 **加入游戏** 成为 2P。双方各自选择阵营和武将，P1 从虎牢关、官渡、长坂坡、赤壁中选择战场。双方点击 **准备出战**。
3. 将对方体力降至零即可获胜。模拟时间满 60 秒时，体力高者获胜。双方同时倒地或超时时体力相同则平局。点击 **返回选将** 可以重赛。主机按 Ctrl+C 停止服务。

每个服务进程提供一个房间，打开网页不会占座。开战后其他人可点 **观看对战**。主动退出或掉线满 5 秒会释放席位。2P 离开时，房主回到候场页。房主离开时，房间解散。

选将界面显示绝技伤害、距离、气力消耗和冷却时间。每人有独立绝技、四段连招和终结效果，详见[人物、史料与出招表](docs/officers.md)。绝技命中且未被格挡时，魏获得护甲、蜀回复体力、吴削减敌方气力、群雄获得加速。

| 操作 | 键盘 | 触屏 |
| --- | --- | --- |
| 横向和纵深移动 | WASD 或方向键 | 方向按钮 |
| 轻击、重击 | J、U | 击、重 |
| 前进轻击、下段轻击 | 朝对手方向 + J、下 + J | 方向 + 击 |
| 跳跃 | K | 跃 |
| 绝技 | L | 技 |
| 防御 | 空格 | 防 |
| AI 接管 | 按住 I | 仅键盘 |

选将时用 Q / E 切换阵营、方向键选人、回车准备。以赵云为例，依次命中 **J › J › 前 + J › L** 触发「长坂回龙」。前方指朝向对手的一侧。

[查看选将界面](docs/selection.jpg)

## 主机配置

Makefile 支持 `K`、`ZIG`、`KRUN`、`KRUN_KNIX_BIN`、`ARCH`、`HOST`、`PORT` 和 `LAN_IP`。默认也会查找同级构建产物 `../krun/build/krun` 和 `../knix/build/knix`。

```sh
# 仅本机双标签页测试
make arena HOST=127.0.0.1 PORT=9000

# 指定运行时路径
make arena KRUN=/opt/k/bin/krun KRUN_KNIX_BIN=/opt/k/bin/knix
```

默认监听全部 IPv4 接口的 TCP 8765 端口。若启动提示显示 VPN 地址，可将 `LAN_IP` 设为主机的局域网 IPv4 地址。此参数只影响显示的网址。第二台设备无法连接时，请检查防火墙和无线网络的客户端隔离设置。当前版本无账号认证或 TLS，请在可信局域网使用。

已验证 macOS ARM64、K v0.4.1 开发版、Zig 0.16.0、KRun 2.2.0-k、knix 0.9.0-dev。K 编译器生成的中间 C 文件保留在被忽略的 build 目录，Zig CC 负责生成静态 Linux ELF。引擎、战斗结算和主机使用 K，浏览器适配器使用 HTML、CSS、Canvas 和 JavaScript 接收输入、显示画面。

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
| `make test` | 全部测试、K 编译检查、训练与基准回放 |
| `make -s train` | 在 Relay 网格上训练 80 回合并冻结策略评估 |

[Relay](examples/relay) 是用于 AI 回归测试的小型网格环境，可脱离联机游戏验证观察、动作校验和训练行为。详见[协议与回放记录](docs/relay.md)。

**当前范围**为早期 2D 引擎。系统串行执行，联机主机一次承载一场比赛，每步启动一个 KRun 客体。较慢的主机可能达不到目标速率。引擎的软件精灵后端与浏览器 Canvas 显示层相互独立，尚无 GPU 或 3D 后端。

## 参与开发

提交前运行 `make test`。修改模拟规则时请补充回归测试，说明是否影响回放数据或传输格式。报告网络问题时请附上主机系统、工具版本和复现步骤。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
