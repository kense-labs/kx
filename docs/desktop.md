# 三国·风云再起

[简体中文](#开始游戏) · [English](#play-on-macos)

## 开始游戏

在 macOS 上，除引擎依赖外，还需安装 K 的图形、界面和音频包、本机 C 编译工具链及 CMake。在仓库根目录执行以下命令。

```sh
k check --stdlib . games/arena/bin/desktop.k
make arena
```

`make arena` 构建并打开 `build/三国·风云再起.app`。仅打包可运行 `make bundle`。应用使用本地签名，已在 Apple Silicon 上测试。包内含[桌面客户端](../games/arena/bin/desktop.k)、[房间主机](../games/arena/bin/arena.k)、[战斗模拟程序](../games/arena/bin/battle.k)、KRun、knix 与[游戏资源](../games/arena/assets)。客户端按需自动启动主机。详见[构建规则](../games/arena/arena.mk)与 [macOS 打包文件](../games/arena/packaging)。

全程可用 **W A S D J K L I** 八个键。独自练习可选**单人切磋**。局域网对战时，房主选择**创建房间**，将候场页的 IPv4 地址发给对手。对手选择**加入房间**，输入地址。双方选好武将后按 J 准备。

联机请使用可信局域网，保持 TCP 18765 端口可用。房主选择战场，一台主机承载一间房。房主离开会解散房间，对手离开时房主回到候场页。所有模式、六个战场均无道具。

[标题画面](title.jpg) · [选将画面](selection.jpg) · [赤壁战场](chibi.jpg) · [武将出招表与史料](officers.md) · [街机操作与练习](arcade.md) · [人物与战场考据](visual-sources.md)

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
| 追击，赵云须爆气 | ↓前J、↑↓↓J 或 ↑↓↑↓J。除赵云外可追加两次 J，每次在上一击命中后 150–250 毫秒按下 |
| 击倒，消耗 20 气 | ↑↓J |
| 两段旋转技，消耗 10 气 | 后前L，地面和空中均可用 |
| 远程技，消耗 15 气 | 地面按 S+L。可正面格挡、跳起或换线躲避 |

**朝向与收招**　用 A/D 转身后再出招。攻击与技能只打前方。施放技能期间不能移动、转身或格挡，新按的攻击键也不会排队。

赵云按 **W S W J** 使出大鹏展翅，2.4 秒收招后可按 J 空中追击。白鹤亮翅需要先爆气。满气按 **W+I**，面右依次按 **S D J**，面左按 **S A J**。也可在方向序列前加 W。命中后等 2.2 秒收招，再按一次 J 追击。

**连招节奏。** 地面普攻命中后，J 间隔 200～300 毫秒、L 间隔 250～400 毫秒可接下一招。具体时间随武将和连击段数变化，支持提前输入。

**四连招。** 地面连按四次 J，第二、三击命中后换姿衔接，第四击触发武将专属收招和击退。挥空或被格挡会断连。

**试试六连击。** 单人对战时按住 A+D 400 毫秒，松开后按 L 切到木桩。与木桩站在同一横线，近身依次输入 `J J ↓↑J J J J`（`J J S W J J J J`）。40 位武将都能打出这套六连，也可用 `↓↑J J L` 让对手提前落地。每人有 200 体力，气力上限为 100。

桌面版用 K 的 `gfx` 创建原生窗口，用 `ui` 绘制界面与精灵。默认窗口为 1440 × 1080，可自由调整大小，全屏时保留 4∶3 的对战区域。40 位武将走路按位移切换 24 帧，奔跑采用八相位步态，各有独立的招式编排和翻滚、倒地姿势。[赵云、关羽、吕布](poses-right.jpg)和[张飞、黄忠、马超](poses-left.jpg)各有 4 个额外攻击姿势，兵器图层保持固定比例。其余 34 人各有一幅 [J J L 第三击的专属姿势](contact.jpg)。郭嘉、诸葛亮、陈宫在战斗中使用佩剑。

客户端绘制地裂、岩柱、旋风、烈焰、骤雨、飞雪和雷电[七种元素特效](../games/arena/presentation/element.k)。各战场都有配乐变奏，命中声会随连击次数变化，所有声音均在本机播放。

![赵云在青砖地牢使出长坂回龙](dragon.jpg)

## Play on macOS

To build **三国·风云再起**, install the K graphics, UI and audio packages, a native C toolchain and CMake in addition to the engine prerequisites. Run these commands from the repository root.

```sh
k check --stdlib . games/arena/bin/desktop.k
make arena
```

`make arena` builds and opens `build/三国·风云再起.app`. Use `make bundle` to package it without launching. The app uses a local signature and has been tested on Apple Silicon. It includes the [desktop client](../games/arena/bin/desktop.k), [room host](../games/arena/bin/arena.k), [battle simulation](../games/arena/bin/battle.k), KRun, knix and [game assets](../games/arena/assets). See [the build rules](../games/arena/arena.mk) and [macOS packaging files](../games/arena/packaging). The client starts the host automatically when needed.

Use **W A S D J K L I** for the entire game. Select **单人切磋** for solo practice. For a LAN duel, one player selects **创建房间** and shares the IPv4 address. The other selects **加入房间**. Both players choose an officer and press J to ready up.

Use a trusted LAN with TCP port 18765 available. The host chooses the battlefield and runs one room. The room closes when the host leaves. If the guest leaves, the host returns to the waiting screen. All six battlefields are item-free in every mode.

[Title screen](title.jpg) · [Officer selection](selection.jpg) · [Red Cliffs](chibi.jpg) · [Moves](officers.md) · [Arcade controls](arcade.md) · [Historical references (Chinese)](visual-sources.md)

| Screen | Controls |
| --- | --- |
| Main menu | W/S select, J confirm, K back or quit, L help |
| Join a room | W/S cycle through digits and the dot, D append, A delete, L paste an IPv4 address, J join, K back |
| Officer selection | WASD move, L change faction, I change battlefield (host), J confirm, K back |
| Match menu | Hold A+D for 400 ms, then release. J closes the menu, K returns to the main menu, L toggles the stationary target in solo practice |
| Match settings in the same menu | I toggles full screen, W music, S sound and A AI control |

### Combat

Press keys joined by `+` together. Enter a sequence in order. ↑ and ↓ mean W and S. Forward is D when facing right and A when facing left. Back is the opposite.

| Action | Input |
| --- | --- |
| Move, crouch | A/D move left/right, W/S move up/down. Hold S+K to crouch. S+A or S+D moves diagonally down |
| Run | Double-tap A or D within 245 ms and hold the second press |
| Running attacks | Attacks follow your running direction. J lunges forward, S+J slides low, L performs a heavy slide |
| Light attack, jump, heavy attack | J, K, L. Press J or L in the air for an aerial attack |
| Basic moves, turn | Forward+J thrusts, S+J sweeps low, A/D change facing |
| Quick step | W+K, up to twice in succession |
| Dodge, roll, pounce | J+K to dodge, A+J+K or D+J+K to roll, W+J+K to pounce. After 200 ms of a pounce, press J or L in the air |
| Frontal guard | Hold I to block with your weapon. Xu Chu and Zhou Tai use bracers, and Cao Ren uses a shield. A perfect guard in the first 50 ms awards 12 spirit. Release and press again at least 300 ms after the last attempt |
| Charge, burst | Hold S+I to charge. At 100 spirit, W+I pushes opponents in front of you away |
| Special, super | J+L for a special. For a super, enter ↓↑L at full spirit or press J+L within 5 seconds of bursting |
| Signature technique, combo assist | Land J J L on the ground. W+L enters one assisted combo step |
| Launch, free | ↓↑J or ↓ forward ↑ J |
| Pursuit, burst required for Zhao Yun | ↓ forward J, ↑↓↓J or ↑↓↑↓J. Other than Zhao Yun, follow with up to two J presses, each 150–250 ms after the previous hit |
| Knockdown, 20 spirit | ↑↓J |
| Two-hit spin, 10 spirit | Back, forward, L on the ground or in the air |
| Ranged attack, 15 spirit | S+L on the ground. Guard from the front, jump or switch lanes to avoid it |

**Facing and recovery**  Use A/D to turn before attacking. Attacks and skills only hit in front. During a skill you cannot move, turn or guard. New attacks pressed during recovery are discarded.

As Zhao Yun, enter **W S W J** to launch, then tap J after 2.4 seconds for an aerial follow-up. All Zhao Yun pursuit inputs require burst. At full spirit press **W+I**, then enter **S D J** facing right or **S A J** facing left. You can prefix either sequence with W. On hit, tap J once after the 2.2-second animation.

**Four-hit string.** Land four grounded J attacks. Hits two and three change grip and stance. The fourth ends with an officer-specific flourish and knockback. A miss or block breaks the string.

**Combo timing.** After a standing hit, the next strike can start in 200–300 ms for J or 250–400 ms for L, depending on the officer and combo step. You can tap the next attack early.

**Try a six-hit combo.** In solo practice, hold A+D for 400 ms, release and press L to switch to a stationary target. Start close in the same lane. All 40 officers can land `J J ↓↑J J J J` (`J J S W J J J J`). Use `↓↑J J L` for an early knockdown. Each officer has 200 health and up to 100 spirit.

The desktop game uses K’s `gfx` for the native window and `ui` for the interface and sprites. It opens in a resizable 1440 × 1080 window and preserves a 4∶3 playfield in full screen. All 40 officers have 24-frame walk cycles driven by distance, eight-frame runs, distinct attack sequences and individual roll and knockdown poses. [Zhao Yun, Guan Yu, Lü Bu](poses-right.jpg), [Zhang Fei, Huang Zhong and Ma Chao](poses-left.jpg) each have four extra attack poses and a fixed-scale weapon layer. The other 34 each have a dedicated pose for the [third hit of J J L](contact.jpg). Guo Jia, Zhuge Liang and Chen Gong fight with swords.

The client draws [seven elemental effects](../games/arena/presentation/element.k) depicting ground fissures, rock pillars, wind, fire, rain, snow and lightning. Each stage has a musical variation. Hit sounds change as the combo builds. All audio plays locally.

![Zhao Yun in the dungeon](dragon.jpg)
