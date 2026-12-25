# 用第二条机械臂检查空中偏转

先看一个问题。夹爪已经竖直，工件也被两指夹住，为什么穿过舱门后还是放不准？

[工件](../sim/robot/scenes/dual_arm.json)靠摩擦夹持。提起后受到一对方向相反的冲量，会在两指之间发生转动。腕部编码器只知道夹爪的角度。即使把工件转回竖直，工件中心和腕部转轴之间仍有偏移。[控制器](../sim/robot/examples/dual_arm.py)用另一条机械臂从侧下方观察，先量角度，再量横向偏移。

## 在本机运行

在仓库根目录操作。只需 K 工具链、锁定的原生依赖和 Python 3 标准库。命令默认无窗口。

```sh
k install --locked
make robot
./build/kx robot demo dual_arm --require-held
python3 sim/robot/examples/dual_arm.py
python3 sim/robot/examples/dual_arm.py --impulse 0
python3 sim/robot/examples/dual_arm.py --seed 42 --noise-mm 5 --dropout .1
```

第一条演示回放[固定动作](../sim/robot/tasks/dual_arm.jsonl)，可加 `--view` 打开 GPU 窗口。三个 Python 实验分别在默认冲量、无冲量和随机条件下实时决定动作。每次都会输出实验目录。要播放刚才的控制器动作，可指定新的输出路径。

```sh
work=$(mktemp -d build/inspect.XXXXXX)
python3 sim/robot/examples/dual_arm.py --out "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" --require-held --view
```

## 读数如何改变动作

1. 延续[打印舱任务](printer-cell.md)的开门、上方测距、斜向夹取和抬升。夹爪沿三个直线轴移动，手腕绕 Z 轴转动，两指各有滑动关节。舱门由独立电机驱动。
2. 夹爪直立后，评测器在工件局部上下各 0.20 米处施加一对沿世界 X 轴的反向冲量。默认在第 1410 步各施加 0.5 N·s。线冲量之和为零，力矩使工件偏转。整个过程工件保持自由刚体。
3. 掌下两束测距相距 80 毫米。最多采 32 次，要求至少 9 对有效读数。平均距离差绝对值低于 3.8 毫米时直接搬运，观察臂留在原位。观测不足则停止。
4. 若出现明显偏转，控制器用逆运动学移动观察臂的肩、肘关节。通过编码器和相机标定将 64 × 48 的无标签测距图转换成空间点。先用成对斜率的中位数筛除离群点，再拟合工件底边。若看不清，观察臂从 0.585 米降到 0.470 米再试一次。连续失败时停止下发动作，仿真停在夹持状态。
5. 主臂转腕后再次扫描。若剩余倾角大于 0.035 弧度或横移补偿超过 115 毫米，停止搬运。否则收回观察臂，按实测偏移调整过门和放置的 X 轴目标。放稳、松爪、退回并关门。

控制阶段只使用 `--sensors-only` 的距离、触觉与驱动反馈。控制器知道相机外参、构件尺寸、工作区和机构标定。它看不到本次布局、扰动时刻、物体标识、世界位姿或检查点结果。[记录器](../sim/robot/examples/sensor_session.py)保存 `observations.jsonl` 和 `actions.jsonl`，在新世界中逐字节比对受限回放，随后单独生成完整的 `audit.jsonl`。

## 检查是否始终夹紧

七个阶段依次为 `opened`、`pinched`、`raised`、`upright`、`through`、`placed`、`closed`。下面是 `raised` 检查点中约束接触的字段。

```json
{"contact":["finger1","finger2"],"exclusive":true,"contact_until":"through"}
```

从抬升达标至过门达标的最后一步，引擎每隔 1/120 秒检查工件接触集合。任何一次少一根手指或多一个接触体都会记录 `contact_lost_at` 并阻止后续验收。长指令中途松脱再夹紧也会失败。该检查只保证每个物理步结束时的接触，无法排除单步内部更短的分离。几何接触与夹持压力是两个量，刚碰到时可能尚无已解算的冲量。[接触协议](robot.zh-CN.md)和[截止步测试](../sim/robot/tests/checkpoints_test.py)说明了这一边界。

默认布局下，第 1652 步侧视测得 9.36°，事后用工件四元数算得 9.40°。第 1808 步真值残差约 0.13°。控制器又补偿了 66.2 毫米。最终工件只接触托盘，中心误差 10.90 毫米、姿态误差 0.058°，已稳定 193 步。目标要求为 55 毫米、0.08 弧度、线速度不超过 0.04 米每秒、角速度不超过 0.1 弧度每秒，连续保持至少 90 步。

## 比较控制策略

```sh
python3 sim/robot/tests/dual_arm_test.py ./build/kx
python3 sim/robot/examples/evaluate_grasp.py dual_arm --seed 0 --episodes 120
python3 sim/robot/examples/evaluate_grasp.py dual_arm --seed 1000 --episodes 120
python3 sim/robot/examples/evaluate_grasp.py dual_arm --seed 1000 --episodes 120 --noise-mm 5 --dropout .1
```

[批量测试](../sim/robot/examples/evaluate_grasp.py)在各自相同的布局和冲量下比较四种动作。`fixed` 固定整个演示。`uncorrected` 沿用本次取件和观察动作，只关闭受扰后的两项修正。`turn_only` 保留转腕，去掉横移补偿。后二者只在完整策略成功且实际使用侧视时生成。下面每组 120 例均满足这一条件。

| 种子 | 测距误差和缺失率 | 固定演示 | 关闭两项修正 | 只转腕 | 转腕和横移 | 最大终点误差 |
|---|---|---:|---:|---:|---:|---:|
| 0–119 | ±2 毫米，5% | 14 | 4 | 82 | 120 | 10.56 毫米 |
| 1000–1119 | ±2 毫米，5% | 8 | 1 | 76 | 120 | 12.32 毫米 |
| 1000–1119 | ±5 毫米，10% | 8 | 2 | 73 | 120 | 11.48 毫米 |

后两行共用布局和扰动，共测试了 240 个不同的随机场景。初始倾角 0.40–0.74 弧度，斜台基准 X 在 −0.88 至 −0.82 米之间，工件 Z 在 ±0.13 米内。冲量时刻随机取第 1170–1430 步，每端幅值 0.44–0.59 N·s，方向随机。测距噪声和缺失仅影响距离读数。

这些是本机 macOS arm64、K 0.9.0 和仓库锁定依赖下的仿真结果。这里采用已知矩形工件、单轴偏转和手写控制策略。第二条臂只负责观察。未测试双手共同操作、跨形状泛化或实体机器人。
