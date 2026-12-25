# 用物理开关学习接线、时序和节奏

同一个[控制器](../sim/robot/examples/rhythm_policy.py)可以操作[八键键盘和八工位压机](keyboard.md)，也可以接入[四路悬锤](chimes.md)。它看到可控驱动的名称、类型、行程、读数以及[开关](switches.md)的闭合和断开时刻。程序不接收机器型号、驱动到开关的对应表、惯性参数或完整评分状态。每次练习都从静止的机器和新的策略进程开始。

## 先听，再复查每个音

在 KX 根目录构建。以下示例先在错误接线上试奏，再根据开关记录重排动作。参考环境为 macOS arm64、K 0.9.0、Python 3.9。

```sh
k install --locked
make robot
work=$(mktemp -d build/recital.XXXXXX)
python3 tools/robot_rhythm.py keys --wiring 7 --out "$work/keys"
python3 tools/robot_rhythm_decisions.py "$work/keys"
python3 tools/robot_music.py "$work/keys/round-02/observations.jsonl" --out "$work/glass.wav"
./build/kx robot demo keys --studio --view
```

第一轮发出 77 次按压，按键名称、每键次序、按下和松开时机都合格的有 0 次。第二轮 77 次都匹配。第一轮确实有声音。合成工具按实测开关边沿生成琴音，详见[声音说明](music.md)。最后一条命令播放已学会的固定动作。

### 只给另一台机器看示范

```sh
python3 tools/robot_rhythm.py press --rig 3 --wiring 19 \
  --imitate "$work/keys/round-02/observations.jsonl" --out "$work/press"
python3 tools/robot_rhythm.py press --rig 3 --wiring 19 \
  --load "$work/press/memory.json" --pattern 104 --out "$work/cycle"
python3 tools/robot_rhythm_decisions.py "$work/cycle"
```

`--imitate` 从一次完整演示中提取开关的名字和边沿时间，忽略演示者的电机设置。它拒绝含场景真值的完整回放、开关名单变化、计数跳跃、时间倒退和末尾没有松开的按键。目标采用演示中实际发生的时刻，包括示范者可能犯的错误。每个起止时间允许相差 2 步。`--load` 读取接线、延迟和逐事件修正量。后者只在目标时间表的摘要相同时才复用。

### 调整指令和节奏

```sh
python3 tools/robot_rhythm.py keys --wiring 7 --load "$work/keys/memory.json" \
  --feedback '第3个音提前8步' --out "$work/earlier"
python3 tools/robot_rhythm.py keys --wiring 7 --respond "$work/keys" \
  --feedback '整体太快' --out "$work/slower"
python3 tools/robot_rhythm.py keys --wiring 7 --respond "$work/slower" \
  --feedback '整体太慢' --out "$work/adjusted"
```

明确修改单个事件时，使用“第 N 个音提前、推迟、延长、缩短 M 步”的无空格形式，或 `event 3 earlier 8 ticks`。英文动词可选 `earlier`、`later`、`longer`、`shorter`。可以重复传入，按原文件从 1 开始编号，和弦中的每个音各占一个编号。调整后重新按起点排序。同一按键不能重叠。`--expect FILE` 可在测试时指定单独的验收时间表，控制器仍只收到修改后的指令。评测器在整轮通过时结束练习。

仅给快慢方向时，`--respond` 读取上一份完整练习的最后一轮，要求它已按自己的指令准确演奏。每次只接受一句 `整体太快`、`整体太慢`、`too fast` 或 `too slow`。默认继承上一份练习的经验，可以用 `--load` 显式指定其他经验。程序把从首音到最后松键的时长作为待学习参数，保留首音位置与结尾休止长度。候选时长在原时长上下约八分之一内，步距至少为两倍容差加一。每次按反馈去掉不可能的区间，在剩余区间取中点。每次从原时间表按比例重算全部边沿。`tempo.json` 保存原始节奏、方向历史和剩余候选数。反馈矛盾到没有候选值时程序停止。它不会从麦克风中识曲。

## 自定义机器与时间表

`python3 tools/robot_rhythm.py MODEL.json --score SCORE.json --out 新目录` 可以替换整台设备。单个程序要求 1 至 12 路可控滑动或铰链电机，每个独立驱动一个物理开关。起始目标为零，按压目标取正向行程上限。回位电机设置 `passive:true`。模型中还要定义一个独立的 `goal`。学习器要求事件名以英文字母开头，后接字母、数字或下划线，总长不超过 31。最多 256 个事件，计划结束步不超过 24,000。引擎本身的上限见[开关协议](switches.md)。

以下文件让两个键同时按下，在不同时间松开，再单按第一个键。`start` 和 `stop` 表示开关完成消抖的物理步，1 步是 1/120 秒。

```json
{
  "end": 350,
  "tolerance": 2,
  "events": [
    {"key":"k0", "start":64, "stop":98},
    {"key":"k2", "start":64, "stop":124},
    {"key":"k0", "start":175, "stop":235}
  ]
}
```

`--score`、`--pattern`、`--imitate`、`--respond` 四选一。没有指定时优先用模型的 `score`，否则使用原创乐段 [Glass](../sim/robot/examples/recital.py)。`--pattern SEED` 为八路机构生成 56 次动作的密集周期。`--rig` 改几何与动力学，`--wiring` 改接线，两者只适用于内置生成器。自定义文件保留其驱动和接线。默认最多 6 轮，可用 `--rounds` 指定 1 至 64。

## 第一轮之后学到了什么

1. 从零开始时，按名称排序建立临时对应关系，先在要求的起止时刻直接驱动电机。开关的延时来自接触与回弹过程。主动驱动的目标值无法直接触发开关。
2. 对每一路命令与每一路实测开关按时间排序配对。次数不符、未松开或延时超出 1 至 120 步的候选会被排除。以每种边沿的中位延迟估计响应时间，用位掩码动态规划找到总成本最低的一一对应。延迟离散程度在成本中占主要比重。
3. 如果多组接线同样合理，例如八个键一直齐奏，失败后专门错开脉冲，逐个辨认。探测在正常仿真中进行，同样计入轮数和失败次数。它可以持续到原时间表结束之后。
4. 新时间表使用每路典型延迟提前发令。反复练同一段时，控制器根据每个音的剩余误差单独改动提前量。间隔很短时，上一次松键的回程也影响这一次按下。接线已辨认后只校正超差部分，每轮修正约一半，防止来回振荡。
5. 每轮内部按计划发令，最多每 12 步接收一次观测。引擎逐步采样。若计数表明两个观测间的边沿无法完整恢复，拒绝这轮数据。每轮结束后才更新动作计划。该方式适合可重复的机械响应，尚未处理演奏途中突然改变的接线或指令。

## 核对结果

`summary.json` 包含各轮的 `mode`、`score`、`verified_timing`、输入输出摘要和终态。`score.matched` 只统计同键同次按下与松开均符合容差的事件。整段通过还要满足无额外按压、结束时所有开关断开、达到规定时长和物理回零目标。仅按下过或按准了大部分事件均不合格。八路样机的回零目标检查第一路键体。其余通道验收开关断开，不单独约束所有机件的最终速度。

- `python3 tools/robot_rhythm_decisions.py SESSION` 仅读指令、受限传感记录、动作、策略日志和经验文件，重算每轮控制及经验传递。其统计按控制器接收的指令计算，独立评分可能不同。
- `robot_agent.py` 用新世界重放受限观测，再做完整物理验收。每轮 `timing.json` 记录按外部要求算出的起止偏差。正数表示晚了，负数表示早了。`audit.jsonl` 给出场景和实际接触。命令行退出 0 表示成功，3 表示任务失败或执行故障，2 表示无效输入或目录不可用。
- [跨轮运行器](practice.md)使用普通本机账户权限。只运行可信策略。分进程传递观测无法阻止任意第三方策略自行读取文件。

```sh
python3 sim/robot/tests/rhythm_test.py ./build/kx
python3 sim/robot/tests/evaluate_rhythm.py --first 52000 --layouts 60 --jobs 4 --out "$work/paired"
python3 sim/robot/tests/evaluate_tempo.py --out "$work/tempos"
```

[配对实验](../sim/robot/tests/evaluate_rhythm.py)在每个种子下改变两台机器的物理参数与接线，分别比较获取经验、新任务从零开始、复用本机经验、加载另一台机器的经验、从另一台机器的受限记录学习和照搬动作。最后两组使用同一个验收模型。[速度实验](../sim/robot/tests/evaluate_tempo.py)的测试程序根据实际最后松键时间给出快慢反馈。两台机器各覆盖 59 个离散速度，共享相同反馈历史对应的试验，另用相邻速度对同一动作重新验收，保持截止步不变。两种实验都记录失败或用于辨认的轮次。
