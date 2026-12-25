# 在运行中的输送线上按颜色或位置分拣

[视觉策略](../sim/robot/examples/belt_policy.py)从顶视 RGB-D 画面选择一件工件，跟踪它沿输送线的运动，估计速度并控制推杆。输送带持续运行。策略只接收传感器观测和一个目标指代。模型、工件名称、真实带速、验收规则和物体接触列表只供外部评测使用。

## 一句话启动

在仓库根目录执行以下命令。第一条任务按初始位置选件，下一条使用内置示例的高速参数。`--seed` 在这个入口同时决定布局与测距扰动。同一输出路径不可重复使用。

```sh
make robot
work=$(mktemp -d build/belt.XXXXXX)
python3 tools/robot_task.py belt_cell '把中间的积木送到收集槽' --seed 4 --out "$work/position"
python3 tools/robot_task.py belt_cell '请把传送带上的红色工件推入侧盘' --speed .78 --spacing .88 --seed 0 --dropout .12 --out "$work/predict"
./build/kx robot demo belt_cell --require-held
```

默认 `--mode intercept` 预测抵达时刻。加 `--mode late` 并更换输出目录，可以复现等工件对齐才出杆的对照。`--speed` 和 `--spacing` 只影响生成的工作站。策略进程收到[指令](instructions.md)中的颜色或位置词。`policy.stderr` 记录实际选色、采样点、估计速度与出杆步号。`summary.json` 记录实际碰撞、阶段和终态保持。若跟踪失败或错过时机，`policy_stop` 说明原因。`demo` 播放内置动作，可加 `--studio --view` 观看。

## 运行与复现

在仓库根目录构建 `make robot`，然后用下面的命令运行一轮。需要 Python 3.9 以上，无需 GPU。评测器要求每轮使用新目录。

```sh
work=$(mktemp -d)
python3 sim/robot/examples/belt_cell.py red --seed 0 --speed .78 --spacing .88 > "$work/fast.json"
python3 tools/robot_agent.py "$work/fast.json" --kx ./build/kx \
  --out "$work/tracked" --hide-scene-name --seed 0 --noise-mm 5 --dropout .12 \
  -- python3 sim/robot/examples/belt_policy.py red
```

可以换成 `red`、`green`、`blue`，或相机画面中的 `leftmost`、`middle`、`rightmost`。若要按位置选择，请在生成任务和调用策略时都传位置指代。下面的任务让策略从首个完整清晰画面中自行判断中间是哪种颜色。

```sh
python3 sim/robot/examples/belt_cell.py middle --seed 4 > "$work/middle.json"
python3 tools/robot_agent.py "$work/middle.json" --kx ./build/kx \
  --out "$work/middle" --hide-scene-name --seed 31 --noise-mm 5 --dropout .12 \
  -- python3 sim/robot/examples/belt_policy.py middle
```

场景生成器的 `--seed` 决定初始顺序、起点和未指定的输送参数。评测器的 `--seed` 仅控制传感器噪声和掉点。参见[工作站物理模型](belt-cell.md)和[策略评测器](robot-agent.md)。

## 何时出杆

1. 相机位于世界坐标 `[-0.85, 4.0, 0.10]`，垂直向下，图像向右为世界 +X，向下为 +Z。策略使用 128×96 的[局部扫描](crop.md)。按颜色选择时，先扫描覆盖上游的 100×22 像素带。按位置选择时，先测整幅，必须同时看到三种颜色并能将三件工件按 X 排序。选定颜色后不再更换。
2. 对目标颜色的每个有效像素，先恢复全图像素坐标，再利用视场角、宽高比和射线距离恢复三维位置。保留靠近输送线中心且高度在 0.51 至 0.57 米之间的顶面样本。至少需要 5 个样本，并检查可见宽度。左右边沿的中点给出工件中心 X 的估计。
3. 用上一次的像素位置更新 30×22 的扫描窗口，给向右移动留出更多空间。跳过启动后的前 24 个物理步，取最近至多 6 个合格观测点做直线拟合。最早和最晚两点需相隔至少 36 步。斜率乘以仿真频率得到米每秒。估计不可信时停止。
4. 推杆中心位于 X 等于 0 的位置。预计等待秒数为 `-拟合位置 / 估计速度 - 0.26`，提前量包括推杆接近工件和横推过程的一部分。距离较远时会继续扫描并更新预测，每次最多推进 84 步。最后 12 步以内才直接等待到出杆时刻。若拟合出的出杆时机已错过 6 步以上，或按最近一次位置和估计速度计算，到达推杆还剩不足 0.15 秒，则终止本轮。推杆伸至行程上限 62 步后收回，继续仿真 1550 步，等待目标在料盘、另两件在输送线末端稳定。
5. [评测器](robot-agent.md)在新进程中逐字节核对传感器回放，再用完整物理观测和 `--require-held` 验收。只要推杆误触任何其他工件，就算目标已经进入料盘也会失败。

这些参数适用于本工作站的相机、固定色卡、工件尺寸和执行器。策略依赖每种颜色只对应一件工件，按近似恒速直线运动预测。遮挡、改变标定、改变色卡或突然改变速度都可能使它失去目标。出杆后按固定行程和时间执行，不根据接触信息修正。

## 关闭估速的对照

沿用第一条命令生成的模型和相同的噪声参数，增加 `--no-velocity`。这个对照仍反复观察目标，等估计位置到达推杆中心才启动。此命令预期返回状态码 3。

```sh
python3 tools/robot_agent.py "$work/fast.json" --kx ./build/kx \
  --out "$work/untracked" --hide-scene-name --seed 0 --noise-mm 5 --dropout .12 \
  -- python3 sim/robot/examples/belt_policy.py red --no-velocity
```

本机在上述模型与参数下记录到以下结果，每秒 120 个物理步。

| 模式 | 估计速度 | 开始出杆 | 首次接触红件 | 首次误触蓝件 | 验收 |
| --- | ---: | ---: | ---: | ---: | --- |
| 局部跟踪并估速 | 0.768 米/秒 | 152 | 169 | 无 | 4 个阶段通过，推杆归位 |
| 关闭估速 | 无 | 185 | 202 | 265 | 退回时碰到下一件，失败 |

两次都接触了红件。关闭估速后晚了 33 步，推杆回程占用了下一件经过的时间。这是一个特定的高速、短间距用例。低速、间距较大或目标位于队列最后时，关闭估速也可能通过。不要从这个对照推断总体成功率。

## 查看证据和异常

- `policy.stderr` 是策略写出的 JSON。正常跟踪会记录 `reference`、解析出的 `target`、各次定位的 `samples`（步号与 X 米数）、`speed_mps` 和 `fire_tick`。关闭估速时速度为 `null`。
- `actions.jsonl`、`observations.jsonl` 和 `replay.jsonl` 可用于检查每次局部扫描、推杆命令及受限观测的重现性。`audit.jsonl` 和 `summary.json` 提供独立验收结果，包含首次违规时刻和各对物体的接触历史。
- 将评测器参数改为 `--dropout 1` 可模拟全部测距和颜色丢失。位置指代最多等到第 24 步确认三件工件。按颜色跟踪最多尝试 48 帧。未可靠识别时，策略在标准错误中写出 `stop` 原因并在标准输出发出 `{"op":"done"}`。没有推杆动作，评测器仍保存回放和失败证据。
- 进程内调用 `belt_policy.sort(request, target, estimate_velocity=True)` 时，`request()` 先读取初始观测，后续调用以关键字参数发送动作。丢失目标时函数抛出 `RuntimeError`，命令行入口负责转成上述结束信号。

执行 `python3 sim/robot/tests/belt_test.py ./build/kx` 可验证表面速度坐标系、无效模型、三色和三种位置选择、实际观测与速度误差、逐条重建策略决策、误触对照以及全掉帧下的安全停止。

## 验证速度与任务是否影响动作

```sh
work=$(mktemp -d build/belt-eval.XXXXXX)
python3 sim/robot/tests/evaluate_belt.py --suite random --seed 22200 --episodes 180 --jobs 6 --out "$work/random"
python3 sim/robot/tests/evaluate_belt.py --suite speed --seed 22500 --episodes 60 --jobs 6 --out "$work/speed"
python3 sim/robot/tests/evaluate_belt.py --suite instruction --seed 22700 --episodes 60 --jobs 6 --out "$work/instruction"
python3 sim/robot/tests/evaluate_belt.py --suite dropout --seed 22800 --episodes 120 --jobs 6 --out "$work/dropout"
```

[评测器](../sim/robot/tests/evaluate_belt.py)在前三个对照实验中逐组检查首次受限观测与首幅图像的字节。各实验使用 ±5 毫米测距误差，常规实验使用 10% 掉点，保存 `results.jsonl` 和 `summary.json`，默认保留每组首个种子的完整记录。使用 `--keep` 可保留全部原始文件。

- `random` 轮换三条按颜色和三条按位置的指令。每种布局分别用预测和等待对齐两种策略运行。
- `speed` 只改变带面速度，间距固定 0.88 米，目标是最右侧工件。分别以 0.40 和 0.78 米/秒执行，将两种带速下录制的动作互换，用全新的物理世界验证终态。高速还运行一次等待对齐的策略。
- `instruction` 保持所有刚体和带速不变，分别指定最左、中间、最右。再循环互换动作，用另一个目标的规则重新验收。`swapped_passed` 统计直接复用其他条件下动作的通过次数。
- `dropout` 在 0.78 米/秒带速和 0.88 米间距下分拣红件，分别让 90%、92%、94%、96% 的测距点随机缺失。各组共用布局，图像不同。`stopped_before_firing` 表示策略停止且没有出杆，这些轮次计为失败。`violations` 统计推杆误碰其他工件的次数，不能据此推断其他环境的安全性。
