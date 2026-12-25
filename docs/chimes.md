# 四路摆锤管钟

[管钟生成器](../sim/robot/examples/chimes.py) 用四根长短不同的悬锤测试时间控制策略能否迁移到另一种机械。它输出用户模型 JSON，调用 [robot_rhythm.py](../tools/robot_rhythm.py) 时传文件路径。控制器沿用[八路键盘和压机](keyboard.md)的实现。

## 从零练习

在已构建 `./build/kx` 的仓库根目录运行下面的命令。也可以直接执行 `./build/kx robot demo chimes --studio --view` 看参考回放，或用 `python3 tools/robot_rhythm.py chimes --rig 31 --wiring 7 --out 新目录` 在线学习。每次用新目录，保留第一轮失败记录和后续修正。

```sh
work=$(mktemp -d build/chimes.XXXXXX)
python3 sim/robot/examples/chimes.py --rig 31 --wiring 7 > "$work/user.json"
python3 tools/robot_rhythm.py "$work/user.json" --out "$work/run"
python3 tools/robot_rhythm_decisions.py "$work/run"
```

本地实测这组参数的三轮分别匹配 0、15、18 个事件。可查看 `run/memory.json` 中的开关接线和估计延迟。`run/round-03/observations.jsonl` 是受限观测，`audit.jsonl` 另有完整接触和判分。最后一条命令离线重算各轮决策。要直接核验物理结果，用实际成功轮次的动作重放。

```sh
./build/kx robot run "$work/user.json" --script "$work/run/round-03/actions.jsonl" --require-held > "$work/replay.jsonl"
```

## 机构和验收

- 四个铰链电机为 `iris`、`lumen`、`ochre`、`cobalt`。各自的上限在 0.46–0.59 弧度之间。目标设为该驱动上限时，悬锤向钟管摆动。目标为零时电机带动它回位。
- 四个开关为 `bass`、`tenor`、`alto`、`treble`。球锤与固定钟管连续接触或分离两步才改变开关状态。这里测量敲击与松开的时刻，未模拟管钟的弹性振动与音高。
- `--rig` 决定摆长、间距、密度、扭矩、角速度和行程。`--wiring` 为零时按上述顺序配对，非零时独立洗牌。两个种子都只用于生成文件。策略接收时间表、驱动观测和开关观测，首次运行没有接线表或旧经验。
- 内嵌 `score` 固定为 18 次敲击，含轮奏、双音和四路齐奏。120 Hz 下每个按下和松开边沿的误差上限都是两步。第 840 步截止，必须无多击、无未释放的开关，低音摆锤还须在起点附近稳定保持 12 步。

## 复核范围

```sh
python3 sim/robot/tests/chimes_test.py ./build/kx --rigs 96
```

[测试](../sim/robot/tests/chimes_test.py) 依次取 `rig=0..95`，`wiring=(19*rig)%97`。逐例检查学到的接线、每轮受限观测回放、离线决策复核、四路同时发生的真实碰撞和末步释放。负例把低音管移走一米，保留同一驱动和最大角度，摆锤空挥时开关保持断开。

本地 96 例均在六轮预算内通过，含首次试错。4 例用两轮，87 例用三轮，5 例用四轮。该结果只覆盖这份时间表和这组参数。策略仍假定每个电机独立对应一个开关，且零位和最大目标分别用于释放和触发。
