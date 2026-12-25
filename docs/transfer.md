# 换机械臂、换接线，再把工件放进槽里

同一份 [Python 控制器](../sim/robot/examples/transfer_policy.py) 操作[四种机构](transfer-rigs.md)。水平驱动标为 `m0`、`m1`。Agent 看得到关节类型、读数和限位，需要自己测出驱动方向、旋转中心和两轴的运动关系。工件通过真实摩擦接触搬运，落盘前持续检查两指接触。默认仿真频率为 120 Hz，每步四个求解子步。

## 快速运行

在仓库根目录构建。命令 `demo transfer` 和 `demo fit` 分别回放一个普通搬运和一次窄槽装配。加 `--studio --view` 可以看 GPU 演示。要从观测重新决策，运行后面的 Python 命令。每次使用未占用的输出目录。

```sh
k install --locked
make robot
./build/kx robot demo transfer --require-held >build/transfer.jsonl
./build/kx robot demo fit --require-held >build/fit.jsonl
work=$(mktemp -d build/transfer.XXXXXX)
python3 tools/robot_transfer.py scara 近盘 --out "$work/first"
python3 tools/robot_transfer.py scara 近盘 --wiring 7 --socket 17 \
  --load "$work/first/experience.json" --out "$work/run"
python3 tools/robot_grip_decisions.py --transfer "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" \
  --require-held >"$work/audit.jsonl"
cmp "$work/audit.jsonl" "$work/run/audit.jsonl"
```

第一个命令行参数由[实验程序](../tools/robot_transfer.py)选用，`cart` 表示正交滑台，`skew` 表示斜交滑台，`polar` 表示旋转伸缩臂，`scara` 表示双转臂。第二个参数可用 `近盘`、`远盘`、`near` 或 `far`。每轮只有一块接收托盘。其余参数可组合使用。

| 选项 | 作用 |
|---|---|
| `--rig 3` | 改变机器的轨道、臂长、基座或肘部布置，按机构类型选择 |
| `--wiring 7` | 取值 0 至 7，位 2 交换两轴，位 0 和 1 反转相应通道 |
| `--load FILE` | 提供一份之前保存的 `experience.json`。由新试动判断能否复用 |
| `--socket 17` | 改变接收台位置和方向，增加四道实体挡边。用第二台相机找目标 |
| `--seed 7 --view 7` | 分别控制工件与测距噪声、取件相机位姿。所有种子都是 0 至 2147483647 的整数 |
| `--family box --condition slick` | 工件轮廓和材料。默认光滑长方体，支持[五种轮廓、三种材料及独立质量](grip.md) |
| `--noise-mm 2 --dropout .05` | 相机与基站距离默认有 ±2 毫米噪声和 5% 掉点 |
| `--mode adapt --max-effort 40` | 自适应调力和每指电机上限。也可选固定夹力 `light`、`firm` |

`summary.json` 的 `identification` 记录辨认结果。`reused` 指通过新测量验证并使用了旧模型，`discarded` 指旧模型未能通过检查。`policy.stderr` 中的 `measure` 和 `aligned` 分别对应试动测量和最终定位。检查 `policy_stop` 及 `safety.violation_at`，要求 `success` 和 `replay_identical` 都为真、`passed` 等于 5、`goal.held` 至少为 90。限力不足或看不清时会留下可复查的失败样本，退出码为 3。

## 从测距学到运动关系

1. 夹爪掌心两端各有一个[测距标签](ranges.md)，相距 0.5 米。每个标签到 8 个已知基站都有独立距离读数。每个姿态收集 10 组观测，先对有效读数取平均。每个标签至少需要 6 个有足够样本的基站。
2. 设标签位置为 `p`，基站位置为 `b`，距离为 `d`。用 `d² − |b|² = |p|² − 2 b·p` 做最小二乘拟合，共同的 `|p|²` 项作为第四个未知数。检查测距残差与两标签间距。两点中点给出掌心位置，水平连线给出偏航，还能测得关节下垂。
3. 初次辨认测量零位、两组混合运动和四组单轴正负运动。把水平位置写成 `x + i z`，滑动轴贡献位移乘单位向量，旋转轴贡献 `(R − 1) × (零位位置 − 转轴位置)`。按候选上下游顺序用上游旋转变换下游贡献。枚举转向和顺序，按实测编码器拟合各轴的向量。选择所有姿态上最大误差最小的候选，误差为平面距离加上 0.25 米乘偏航误差绝对值（弧度）。误差超过 5 毫米则中止。
4. 如已有经验，只测前三个姿态。逐一核对轴交换和反向的可能组合。残差低于 2 毫米才会沿用。否则继续完成全部七个姿态。保存的经验描述在零位附近的运动几何，不能证明此前已抓取成功。
5. 用有步长限制的数值迭代求出目标关节位置。腕部转角补偿肩肘引起的偏航。到达取件点和接收点后再次测量，发现偏差时按新位置修正。遇到奇异姿态、超出行程或无法确认位置时停止。

控制器继承[夹持策略](grip.md)的试提、摩擦估计、轻放和超载检查。使用[实体槽](socket-tray.md)时，抓取位置提高 54 毫米给槽壁留出空间。长方体和阶梯条根据第二张深度图调整朝向。轻夹状态下自适应策略在转动前把出力余量增加到每指最多 7.6 牛顿，始终遵守操作员上限。若两指行程差的一半超过 5 毫米，控制器会分 24 小步调整两指闭合目标，再次确认夹持与掌心位置。`offset` 事件记录这项修正。

## 独立验证

[策略核验器](../tools/robot_grip_decisions.py)重算每条动作和诊断，读取 `observations.jsonl`、`actions.jsonl`、`policy.stderr`、`task.json` 中的托盘名称、模式与上限，以及可选的 `prior.json`。即使移除模型、评估结果、几何参数和完整状态流，仍能核对决策。另用 KX 的完整回放检查接触、力和最终目标。可信的本地策略才适合在[进程接口](robot-agent.md)中运行，它具有普通文件访问权限。

```sh
python3 sim/robot/tests/transfer_test.py ./build/kx
python3 sim/robot/tests/socket_tray_test.py ./build/kx
python3 sim/robot/tests/evaluate_transfer.py --first 46000 --layouts 60 --jobs 4 --out "$work/paired"
```

[批量脚本](../sim/robot/tests/evaluate_transfer.py)在每个布局下运行四种机构，每种有五组记录。`learn` 用另外一件工件和普通托盘保存经验。`cold` 从零辨认新接线并进行窄槽装配。`reuse` 读取同一机构在旧接线时的经验。`wrong` 交换正交与斜交滑台、旋转伸缩臂与双转臂的经验。这三组使用完全相同的评分模型，并检查第 503 步前的受限观测一致。若旧经验被舍弃，还会比较重新辨认后的动作和审计与 `cold` 组是否逐字节相同。`swap` 单独改变槽口的随机种子，直接播放 `cold` 的动作，不再读取传感器重新决策。两个槽口偶尔会足够接近，可以让原动作通过。

本实验使用已知的基站位置、标签安装距离、同款腕部和夹爪，以及两条平面驱动。取件处通过标定球恢复相机位姿，接收处相机固定、槽与托盘同心。测距模型未考虑无线传播和遮挡。控制器仍需事先编写搬运和夹持算法。任意新工具、多物体堆叠、未知自由度和实机延迟尚未验证。
