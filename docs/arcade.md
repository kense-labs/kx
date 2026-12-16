# 三国·风云再起 · 街机操作与练习

[中文首页](../README.zh-CN.md) · [English guide](#english) · [40 位武将出招表](officers.md)

## 先试一局

在单人切磋选蜀阵营的关羽，按 **T** 切换木桩。走到同一横线，靠近到一个身位内。按 **F1** 查看当前路线和进度，再按一次关闭。打开说明时对战继续计时。

1. 依次点按 **J U U L**，四击命中打出「白马破围」。也可以点按四次 **H**，每次只输入下一段。H 仍受距离、格挡和技能条件限制。
2. 换赵云试 **J J 前J L**。表中的「前J」指朝对手按方向键并轻击，换边后方向随之改变。
3. 换张辽，朝对手双击方向键并按住第二次，跑近后按 **J**，接三次 **H**。也可以按住 Shift 左右疾跑。朝对手跑时按 J 或 U 发动滑击。起跳后按 J 或 U 可出跳攻。
4. 按住 **S** 点 **J** 低扫。低扫能打到相邻纵深，命中后短暂减速。按 **K** 跳开可避开低扫。

单人切磋有补给。局域网双人对战不生成道具。

**滑击。** 在 245 毫秒内点两次同一水平方向，第二次按住即可跑。朝对手疾跑时按 **J** 或 **U** 贴地滑击，也可以松开第二下，在 140 毫秒内补一次攻击。转向、格挡或改按其他指令会取消这次机会。滑击开始后的两个模拟步仍可命中，一旦打中或被挡，后续滑行只减速。步行、跑动、起跳和落地各有脚下扬尘，长坂坡雨地会溅水。

**地面招式技。** 近身按 **J → J → U**。前两击命中后，第三击会触发当前武将的专属招式，赵云为「游龙摆尾」。这招不耗气，封技期间只出重击。选将画面下方显示衣装特征和第三击招名。

[赵云滑击](slide.jpg) · [游龙摆尾](signature.jpg) · [浮空第六击](juggle.jpg)

**快步突进。** 40 位武将都能在战斗时点按 **E** 向对手突进。按住左或右再点 E 可指定方向。连续点按 **E → E** 可突进两段，再接 **J** 打出突击。选将时 **E** 仍用于切换阵营。

## 指令技与远程技

40 位武将都有两种不耗气的小招、消耗 20 气的中招、消耗 10 气的旋转技和消耗 15 气的远程技。每人有 200 点体力，气力上限为 100 点。快捷键与对应的方向指令触发同一招。

| 动作 | 赵云招式 | 快捷键 | 面向右 | 面向左 | 耗气 |
| --- | --- | --- | --- | --- | --- |
| 挑空 | 大鹏展翅 | Z | ↓↑ + J | ↓↑ + J | 0 |
| 追击，可再接两次 J | 白鹤亮翅 | X | ↓↘→ + J | ↓↙← + J | 0 |
| 中招，命中击倒 | 倒转昆仑 | V | ↑↓ + J | ↑↓ + J | 20 |
| 两段旋转，地面或空中 | 银龙盘云 | R | ←→ + U | →← + U | 10 |
| 地面远程技 | 龙胆飞星 | Y | Y | Y | 15 |

**方向怎么按？** 方向键和 WASD 都能用。按小键盘方位记，2 是下，8 是上，**28J** 就是依次按下、上、J，也可以按 S、W、J。追击可省略斜向，面向右依次按 S、D、J，面向左按 S、A、J。V 在输入房间地址时用于粘贴，对战时用于击倒。

**用赵云练习浮空接力。** 40 位武将都能用下面三种连段。靠近木桩，观察对手的浮空高度，逐次点按。输入队列最多缓存六次按键。每次命中才延长滞空时间，空中改按 U 重击会提前击倒。每次练习前等对手起身并结束保护。

- **Z → J → J → J → J → J**　挑空后以五次轻击追打，第六击击倒。
- **Z → Z → Z → Z**　连续挑空，第四击击倒。也可重复输入四次 **28J**。
- **X → J → J → Z**　追击命中后，趁对手仍在受击硬直中点两次轻击，最后用挑空击倒。

[指令技测试](../games/arena/tests/technique_tests.k)在两个席位、两种朝向上分别验证 40 位武将的连段、耗气、格挡和落空。

**练习两段旋转。** 近身按 **R** 或输入 **后、前 + U**。也可以按 K 起跳后再按 R。一次出招消耗 10 气，两次命中判定相隔 150 毫秒。第一击后若被打断，第二击会取消。试试张飞的低位旋转、赵云的上升旋转和关羽的横扫，观察两次接触时的位置。

**练习远程技。** 在地面与对手站到同一横线，按 **Y** 消耗 15 气发出气劲。每人同一时间只能有一道气劲在场。防守时可面向来袭方向按住空格格挡，或在气劲到达前按 K 跳起、用 W/S 上下换线躲开。

## 集气、爆气与超杀

按住 **O** 原地集气，每秒最多增加 40 点。集气时可被打断。普通绝技消耗因武将而异，气条白线标记消耗，青色边框表示气力、冷却与封技条件允许出招。

| 动作 | 面向右 | 面向左 |
| --- | --- | --- |
| 普通绝技 | L | L |
| 满气直接超杀 | ↓↑ + U | ↓↑ + U |
| 满气爆气 | P | P |
| 爆气后超杀 | L 或 ←→ + J | L 或 →← + J |

搓招按**第一个方向键按下时的朝向**判断前后。两次方向输入相隔不超过 280 毫秒，第二个方向后 160 毫秒内按攻击键，整套输入最多 380 毫秒。

满气可用 **↓↑ + U** 直接放超杀。也可以在地面按 **P** 消耗满气、清除冷却，趁 5 秒倒计时内用下一次绝技放超杀。超杀不需要先打三段，出招即消耗机会。封技期间无法使用 Z、X、V、R、Y，也不能爆气或释放绝技、超杀。

## 格挡、连击与起身

- A/D 或左右键决定朝向。按 **C** 原地转身。按住空格格挡正面攻击，格挡中也能左右转向。来自背后的攻击和破防技可穿过格挡。
- **HIT** 统计连续命中。按武将路线及时追击可抢在对手防御前接上。重复首招会留下防守空隙。被挡、落空、受击或超时会断连。
- 地面连中四击、V 或超杀命中均能击倒对手。挑空后接轻击可打到六连。倒地 0.9 秒内无法追击，起身时自动面向对手并获得 0.35 秒保护。主动攻击、集气或爆气会提前解除保护。

## 设计参考

[IGS 经典街机合集](https://store.steampowered.com/app/3417140/IGS_Classic_Arcade_Collection/?l=schinese)提供多个版本和辅助输入。[版本画面对比](https://www.bilibili.com/read/cv8437205/)与[街机画面存档](https://gamesdb.launchbox-app.com/games/images/37065-knights-of-valour-super-heroes)展示了不同选将布局。《三国·风云再起》按阵营分页，每页两排全身人物。选将和实战共用武将编号与动作图。

[街机迷整理的出招表](https://www.jiejimi.com/show-517.html)收录了赵云的「大鹏展翅」「白鹤亮翅」「倒转昆仑」和原有爆气条件。原表的「白鹤亮翅」需爆气，可追加一次攻击。本作允许所有武将零耗气追击并追加两次轻击，气力消耗和连击上限按双人对战重新设定。[基础操作说明](https://www.wifijy.com/news/8056.html)记录了街机 ABC 爆气和赵云特定招式按住 A 蓄力的操作。[玩家连段分析](https://www.bilibili.com/read/cv8870013/)区分招式、命中和追击上限。

每位武将有 1 个出场立姿、12 个基础姿势和单独绘制的倒地姿势，赵云、关羽、张飞、黄忠、马超另有 12 个扩展姿势。连续轻击或重击有四种接触姿势。长兵器的弹性由动画表现，命中停顿与回弹不改变碰撞范围。多道光影只表现动作，伤害按主机确认的命中次数计算。B 切换配乐，M 切换全部声音。

## English

Choose Guan Yu (关羽) in practice and press **T** for a stationary target. Stand close in the same lane and tap **J U U L**, or tap **H** four times. Each H requests one step. **F1** shows the route and progress while the clock keeps running. Pickups appear only in practice. LAN duels have no items.

- **Movement.** Double-tap and hold left or right, or hold Shift while moving sideways. Tap the same horizontal direction twice within 245 ms. Slide with J or U while running toward the opponent or within 140 ms after releasing the second press. For an aerial attack, jump with K and press J or U. S + J sweeps a wider lane and briefly slows the target. Try Zhao Yun with J, J, toward + J, L. For Zhang Liao, run in, tap J, then tap H three times.
- **Signature technique.** Land two hits and press U as the third hit on the ground. Try J, J, U. This costs no spirit. A seal turns it into a normal heavy attack.
- **Quick step.** All 40 officers can tap **E** in combat to dash toward the opponent. Hold left or right to choose the direction. Tap **E → E** for two steps, then **J** for a rush attack. During officer selection, **E** still switches factions.
- **Facing.** A/D set facing. C turns in place. Hold Space to guard from the front. Rear hits and guard-breaking specials bypass defense. In the [move list](officers.md), 前J means toward the opponent + J. For multi-direction commands, forward means the direction you faced when you entered the first direction.

All 40 officers have 200 health, a 100-point spirit gauge and the five moves below. Use the arrows or WASD. On a number pad, 2 means down and 8 means up, so **28J** means down, up, J. The diagonal in a pursuit is optional. When facing right, use S, D, J. When facing left, use S, A, J.

| Action | Zhao Yun’s move | Shortcut | Command | Spirit cost |
| --- | --- | --- | --- | --- |
| Launch | 大鹏展翅 | Z | ↓↑ + J | 0 |
| Pursue, then tap J up to twice | 白鹤亮翅 | X | ↓ forward + J | 0 |
| Knock down | 倒转昆仑 | V | ↑↓ + J | 20 |
| Two-hit spin, grounded or airborne | 银龙盘云 | R | Back, forward + U | 10 |
| Grounded ranged attack | 龙胆飞星 | Y | Y | 15 |

**Practice a spin.** Tap **R** at close range or jump with K and press R in the air. Each spin costs 10 spirit. The two contact checks are 150 ms apart. An interruption after the first cancels the second. Compare Zhang Fei’s low spin, Zhao Yun’s rising arc and Guan Yu’s wide sweep.

**Practice a ranged attack.** Stand on the ground in the same lane as your opponent and press **Y** to spend 15 spirit. Each player can have one energy wave in flight. Face the incoming wave and hold Space to guard, jump over it with K or use W/S to change lanes before it arrives.

**Zhao Yun practice.** Try **Z → J → J → J → J → J** for a six-hit juggle at close range. The queue holds six presses. Each confirmed hit extends airtime. A heavy U ends the juggle early. Repeated launches with **Z → Z → Z → Z** and pursuit with **X → J → J → Z** knock down on the fourth hit. All 40 officers can perform these sequences. Wait until wake-up protection ends before trying another sequence.

- **Specials.** Press **L** for your officer’s regular special. The white mark on the spirit bar shows its cost. A cyan border indicates readiness. For directional commands, enter the second direction within 280 ms, press the attack button within another 160 ms and finish within 380 ms total.
- **Spirit.** Hold **O** to charge in place. A hit can interrupt you. At 100 spirit, press down, up, **U** for an immediate super. Alternatively press **P** on the ground to spend the gauge, clear cooldown and burst. Use L or back, forward, J within five seconds for one super. A seal blocks Z, X, V, R, Y, bursts, specials and supers.
- **Recovery.** Four consecutive ground hits, a clean V or a clean super knock the target down for 0.9 seconds. The target then faces the attacker and has 0.35 seconds of protection. Attacking, charging or bursting cancels protection.

The [arcade move list](https://www.jiejimi.com/show-517.html) and [player control guide](https://www.wifijy.com/news/8056.html) informed the directional commands. This game sets its own costs, pursuit follow-ups and combo limits for duels. Each officer has a separate standing illustration, 12 base poses and a knockdown pose. Zhao Yun, Guan Yu, Zhang Fei, Huang Zhong and Ma Chao each have 12 additional poses. The host confirms hits independently of visual trails. B toggles music and M toggles all sound.
