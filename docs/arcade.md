# 三国 · 风云再起 | Arcade controls and playtests

[中文首页](../README.zh-CN.md) · [English](../README.md) · [出招表 | Moves](officers.md)

## 设计依据

[IGS 经典街机合集](https://store.steampowered.com/app/3417140/IGS_Classic_Arcade_Collection/?l=schinese)收录了多个版本，也提供出招表、辅助输入等功能。[机版画面对比](https://www.bilibili.com/read/cv8437205/)和[街机画面存档](https://gamesdb.launchbox-app.com/games/images/37065-knights-of-valour-super-heroes)展示了不同的选将布局。KX 采用云海双排全身选将。四个阵营各有一页，切页保留光标所在位置。选将与对战通过同一个武将编号取图。

[玩家对连段规则的拆解](https://www.bilibili.com/read/cv8870013/)区分了招式、实际命中和追击上限。KX 采用自己的对战规则。方向、时机和站位决定能否接上，四次正确输入均命中才能完成终结技。画面上的 HIT 记录连续命中次数，按 F1 可查看当前武将的输入路线。格挡、受击、超时或落空会中断路线。合法路线的下一招可以抢在防御前接上，乱按相同招式存在空隙。

## 练习

1. 在单人切磋中按 T 切换木桩。选蜀阵营的赵云，靠近后点按 J、J、前加 J、L。前指对手所在的一侧。完成「长坂回龙」后注意双方的朝向。
2. 用关羽近身打出 J、U、U、L。比较单独按 L 的「江月断流」与连段终结技「白马破围」的动作和命中效果。看气条上的白线判断消耗，亮青色边框表示当前气力和冷却条件都满足。
3. 选魏阵营的张辽。双击朝向对手的方向，第二次按住，靠近时按 J，再按三次 H。H 每次只请求下一段，受距离、气力、冷却和格挡限制。
4. 试试 K 起跳后按 J 或 U 截击，或按住 S 加 J 低扫。低扫能触及相邻纵深，命中会短暂减速。

## 画面与音频

画面保持 4∶3。每位武将有 12 个绘制姿势，左右朝向共用同一套动作。游戏在两次主机状态之间按渲染时间播放动作，连招不等待上段动画播完。招式中的多道光影只表现动作，不增加判定次数。

轻击、重击、格挡和终结技有独立音效，命中声随连击次数变化。六个战场各有配乐变奏。按 B 单独开关配乐，按 M 切换全部声音。

## English

The [official collection](https://store.steampowered.com/app/3417140/IGS_Classic_Arcade_Collection/) includes several arcade editions and modern input assists. [Version comparisons](https://www.bilibili.com/read/cv8437205/) show different roster layouts. This game uses two rows of full-body fighters per faction and shares the same artwork between selection and combat.

The [player analysis of combo limits](https://www.bilibili.com/read/cv8870013/) distinguishes moves from hits. In KX, four confirmed commands trigger a finisher. Tap H once per step to assist. Guards, interruptions, misses and timeouts can break the route. The on-screen counter tracks hits. F1 shows the route. The white tick on the spirit bar marks skill cost. A bright cyan border indicates that spirit, seal and cooldown checks pass.

Try Zhao Yun with J, J, toward + J, L or Guan Yu with J, U, U, L. With Zhang Liao, run toward your opponent, press J, then tap H three times. Double-tap and hold left or right to run, or hold Shift while moving. K followed by J or U attacks in the air. S + J sweeps across a wider lane and briefly slows the target.

Each fighter has twelve poses. The render clock animates confirmed actions between simulation ticks. Light hits, heavy hits, blocks and finishers have distinct sounds. Each battlefield uses a variation of the score. B toggles music and M toggles all sound.
