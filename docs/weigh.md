# 让夹爪称重分拣

[双指夹爪](gripper.md)依次拿起两件工件。轻件放在青色托盘，重件放在橙色托盘。沿 X 方向的两列托盘分别对应取件顺序。两件可能同轻或同重。要验证策略是否依赖腕力，可以保持几何、摩擦、初始位置和光照不变，只改变两件工件的密度，检查放置位置是否随重量改变。

## 在本机试两次

在源码根目录用 K 0.9.0 安装锁定依赖。实时控制、称重和验收只需 CPU。

```sh
k install --locked
make robot
work=$(mktemp -d build/weigh.XXXXXX)
python3 sim/robot/examples/weigh.py --out "$work/normal"
python3 sim/robot/examples/weigh.py --out "$work/swapped" --masses 1.32 .58
```

在本机，空夹爪静止时腕部 Y 轴支撑力为 36.724 N。以下读数来自两次独立测量。测距误差设置为 ±2 毫米，缺失率为 5%。

| 输入 | 工件 | 悬空支撑力 | 估算质量 | 托盘 | 最终位置误差 |
|---|---|---:|---:|---|---:|
| 默认 | 瓶形件 | 42.415 N | 0.58015 kg | 青色第一列 | 5.99 mm |
| 默认 | 方块 | 49.674 N | 1.32008 kg | 橙色第二列 | 5.80 mm |
| 交换质量 | 瓶形件 | 49.674 N | 1.32011 kg | 橙色第一列 | 4.90 mm |
| 交换质量 | 方块 | 42.415 N | 0.58010 kg | 青色第二列 | 5.89 mm |

`summary.json` 写入质量、位置误差和各阶段通过时刻。默认任务共 6252 步，最后连续达标 323 步，交换后共 5992 步，连续达标 311 步。引擎每秒推进 120 步。下面的反例把第一份动作送进换过重量的场景。进程应返回 3，只完成 2 个阶段。

```sh
./build/kx robot run "$work/swapped/model.json" --script "$work/normal/actions.jsonl" \
    --require-held > "$work/wrong.jsonl"
```

## 换成独立的 Agent

[本地进程接口](robot-agent.md)支持任何能收发 JSON Lines 的可信程序。以下命令在内置场景里启动[称重控制器](../sim/robot/examples/weigh_policy.py)。更换 `--` 后的命令即可比较其他策略。可选 `--hide-scene-name` 将场景名统一为 `episode`。驱动、相机和传感器仍要使用不泄露答案的名字。

```sh
python3 tools/robot_agent.py weigh --out "$work/agent" --noise-mm 2 --dropout .05 \
    -- python3 sim/robot/examples/weigh_policy.py
cmp "$work/normal/actions.jsonl" "$work/agent/actions.jsonl"
cmp "$work/normal/observations.jsonl" "$work/agent/observations.jsonl"
```

驱动程序只向策略发送传感器观测。策略用 `step` 和 `scan` 操作设备，发送 `done` 结束。评测器检查动作与观测记录摘要，在新世界逐字节回放观测，再用完整状态检查 `--require-held`。模型、标签、检查点、目标和计分数据不进入控制协议。进程使用本机账户权限，不能隔离不受信任的代码。

`./build/kx robot demo weigh --require-held` 播放随源码提供的固定动作。在有 GPU 的机器上，加 `--view --studio` 可看[摄影棚视角](studio.md)。要看自己的操作，把下面的目录换成本次实验的输出目录。例子导出从第 12 秒开始的一秒画面，包括首尾两帧。

```sh
./build/kx robot run "$work/agent/model.json" --script "$work/agent/actions.jsonl" \
    --studio --frames "$work/lift" --fps 24 --frame-range 288 311 \
    --require-held > "$work/view.jsonl"
cmp "$work/agent/audit.jsonl" "$work/view.jsonl"
```

## 传感器和控制

1. 在两个相机位置分别采集一幅 64 × 48 的无标签距离图。根据已标定的相机位姿和编码器，把有效测距点投回工作台坐标。对每个取件区求平面凸包及最小面积外接矩形，用掌心测距复核顶面。
2. 长件沿短边夹持。接近圆形的工件默认不转腕。如果与坐标轴对齐的矩形面积比最小面积大 10% 以上，接近正方形的工件改用最近的一对平面夹取，减少夹住棱角时的打滑。根据两指实际开度收紧，持续检查触觉。
3. 用[腕部力传感器](wrench.md)测量空载和悬空静止时的 Y 轴力，各取七个有效读数的中位数。两者之差除以 9.81 得到千克数。与 1 kg 的差小于 0.02 kg、测量不稳定、失去接触或无法确认表面时，控制器停止发出动作，评测会记录失败。
4. 托盘允许工件绕竖直轴转动。紧凑工件保持抓取方向搬运，长件在空中转正，重件降低转腕速度。下降前再次测量掌心间隙，补偿在夹指间的下滑。默认方块的测得滑移约 21.8 mm。夹爪依赖接触摩擦，无吸附或焊接。
5. [任务模型](../sim/robot/scenes/weigh.json)要求每件依次通过台面夹紧、悬空称重、到达目标托盘上方、松开放稳。悬空到抵达之间每个物理步都必须只接触两指。放稳后只允许接触对应托盘，第一件须持续达标。最终连续 90 步，两件的中心误差均不超过 40 mm，局部 +Y 轴与世界竖直方向夹角不超过 0.055 rad，线速度不超过 0.04 m/s，角速度不超过 0.10 rad/s。可用 [robot-verify](robot-verify.md) 单独检查有界时序条件。

## 随机实验与失败记录

[评测脚本](../sim/robot/tests/evaluate_weigh.py)在不同进程中运行同一份控制器，并对成功案例从原始传感器记录重新推导所有指令。默认测距误差为 ±5 mm，掉点概率为 10%。`--episodes` 指种子数，`twins` 每个种子运行两次。输出目录包含输入、动作、传感器记录、完整回放、按案例统计的 `results.json` 和汇总的 `summary.json`。若任何一轮失败，批次退出码为 3。

```sh
python3 sim/robot/tests/evaluate_weigh.py stock   --seed 4000  --episodes 120 --workers 4
python3 sim/robot/tests/evaluate_weigh.py twins   --seed 2000  --episodes 60  --workers 4
python3 sim/robot/tests/evaluate_weigh.py unseen  --seed 3000  --episodes 120 --workers 4
python3 sim/robot/tests/evaluate_weigh.py holdout --seed 5000  --episodes 120 --workers 4
python3 sim/robot/tests/evaluate_weigh.py holdout --seed 9000  --episodes 240 --workers 4
python3 sim/robot/tests/evaluate_weigh.py holdout --seed 16000 --episodes 240 --workers 4
```

四组工件使用相同夹爪、工作台、相机标定和验收条件。常规工件有长方体、圆筒、瓶形件、线轴和阶梯条。`twins` 使用两件外形相同的工件，在成对实验中交换质量。两批额外几何由[第一组](../sim/robot/tests/weigh_unseen.py)和[第二组](../sim/robot/tests/weigh_holdout.py)独立生成，共八类组合刚体，包括双滚筒、双开窗件、车轴和联轴器。

在引入第一组形状前固定的策略首次通过 112/120 次。补偿滑移并限制转腕速度后，第二组新形状首次通过 117/120 次。随后改进近方形轮廓抓取，第二组另 240 个种子通过 236 次，4 次在转腕时失去接触。保留紧凑工件的抓取角度后，以上 15 个失败样本全部进入[回归测试](../sim/robot/tests/weigh_test.py)。同一批种子的再次测试只能说明回归修复情况。

### 当前策略的测量结果

固定策略文件 SHA-256 为 `b60ca9909f10d9dfc871ddbd2d8d33e823f79c8d37675643873c4a5533a55af5`。下表在 macOS arm64、K 0.9.0 和仓库锁定的物理库上测得。误差列是每批两件工件合并后的最大绝对误差。

| 工件组 | 种子 | 完成任务 | 最大落点误差 | 最大质量误差 |
|---|---|---:|---:|---:|
| 常规 | 4000–4119 | 120/120 | 9.00 mm | 0.408 g |
| 同形换重 | 2000–2059，每对两次 | 120/120 | 8.95 mm | 0.985 g |
| 第一组额外形状 | 3000–3119 | 120/120 | 15.97 mm | 1.173 g |
| 第二组额外形状 | 5000–5119 | 120/120 | 10.66 mm | 0.930 g |
| 第二组扩测 | 9000–9239 | 240/240 | 14.15 mm | 1.353 g |
| 同分布新种子 | 16000–16239 | 240/240 | 12.83 mm | 0.840 g |

全部 960 次传感器回放与原始记录逐字节一致。最后一行在修正控制器后首次运行，形状族已知。交换同形实验的动作记录后，固定动作仅完成 **0/120** 次。零摩擦、完全缺失测距、恰好 1 kg 的输入另做失败测试。可运行 `python3 sim/robot/tests/weigh_test.py ./build/kx` 检查。

### 适用范围

工作台固定，每个取件区只有一个独立、直立、形状大致对称的刚体。常规生成器使用 0.32–0.91 kg 及 1.09–1.68 kg 两段质量，摩擦系数为 0.82–1.25。控制器知道机构尺寸、取件区域和托盘位置。测距带有扰动，力传感器和编码器直接读取仿真量。结果没有覆盖力传感器漂移、任意形状、杂乱堆叠、软体、实机延迟或未知工作台。控制规则由人编写，测试不涉及模型训练。
