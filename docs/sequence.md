# 让机器按示范逐站停稳

目标是一条 A → B → A 的路线。第三站与第一站重合。控制器如果只走到终点，或途中掠过 B，都应该失败。下面的 [立柱臂](path-holdout.md)有旋转塔、升降滑台、伸缩梁和三轴腕。试验考核末端工具的位置、朝向和停留时间，滚轮与支架视作一个刚体。仅用于本地仿真。

自定义机构支持 3 至 8 路对称位置伺服。除下列六轴立柱臂外，还可使用 `swivel`、`stamp`、`indexer` 和 `rail` 生成三、四、五、七轴工位。三站均为新姿态时可以[拟合运动响应](fit-motion.md)。要跨回合复用或模拟驱动信号冻结，见[换线、诊断和经验复用](retarget.md)。

## 第一次运行

在仓库根目录使用 K 0.9.0、Make、CMake、本机 C/C++ 编译器和 Python 3.9 或更高版本。

```sh
k install --locked
make robot
work=$(mktemp -d build/path.XXXXXX)
python3 tools/robot_station.py tower --path 3 --seed 130800 --out "$work/task"
python3 tools/robot_teach_path.py --verify "$work/task"
k task use -- "$work/task/model.json" '按示范依次对齐工具' \
  --reference "$work/task/reference.json" --seed 130800 --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

先看 `$work/run/summary.json` 的 `success`。再看复核器的 `ok`，它表示决策、传感器和物理记录都可重现。失败的回合也可以被完整复现。`rounds[0].arrivals` 列出每一站确认时的误差、连续保持步数和三幅图的比对结果。`round-01/policy.stderr` 按物理时刻记录每次观察与动作选择。

英文指令为 `follow the depth path`。读取 `python3 tools/robot_use.py --list` 的 `trajectory` 字段可获得机型、站数及指令。用 [bench、lathe、mill](path-rigs.md) 可生成三站或五站。要换成自己的机器，使用[从示范制题](teach-path.md)选取 2 至 8 个停稳时刻。相邻目标和相邻深度图必须可区分。控制器不会收到示范动作或采样时刻。

## 记忆帮了什么忙

1. [制题程序](../tools/robot_teach_path.py)在独立仿真中执行动作，拍下每站的三幅 128×96 深度图。末端的实际位姿写入检查点和最终目标。控制器只获得有序的深度图、时钟、匿名的归一化控制口和实时深度图。关节名、极性、限位、工具位姿、验收结果和故障配置留在仿真与复核侧。
2. [控制器](../sim/robot/examples/path_control.py)在第一站保存静止时的画面，并记录各个控制口正反方向试动的效果。如果新目标与以前目标的每个视角误差都不超过 4 毫米，先试用最近一次到达该姿态的指令（`recall`）。对于新姿态，尝试用初始试动估计各方向的响应，预测一组起始指令（`predict`）。资料不足时从中位开始（`neutral`）。
3. 之后都重新拍图。[单站算法](geometry.md)根据当前图像与目标的差异，分几轮调整并确认。未传 `--learn-from` 时，记忆只保留到本次任务结束。`--no-reuse` 让每次换站都从中位重新试动，物理世界持续运行。用同一任务和种子比较总步数与拍摄数。

```sh
python3 tools/robot_use.py "$work/task/model.json" 'follow the depth path' \
  --seed 130800 --reference "$work/task/reference.json" --no-reuse --out "$work/fresh"
python3 tools/robot_use_verify.py "$work/fresh"
```

## 在回程中制造故障

例子按控制器在 B 站确认的时刻安排[零点偏移](robot.zh-CN.md)。从该边界后的第一步起，伺服器把请求目标加上偏移，再按限位截断。该效应在 KX 的物理步进中生效。实时画面反映实际运动，策略没有故障通知。

```sh
python3 - "$work" <<'PY'
import json, sys
from pathlib import Path
w = Path(sys.argv[1])
scene = json.loads((w / "task/model.json").read_bytes())
result = json.loads((w / "run/summary.json").read_bytes())
onset = result["rounds"][0]["arrivals"][1]["tick"]
motor = next(d for d in scene["drives"] if d["id"] == "m0")
motor["zero_shift"] = dict(tick=onset, offset=-0.2 * motor["high"])
(w / "slipped.json").write_text(json.dumps(scene) + "\n")
with (w / "run/round-01/actions.jsonl").open() as src, (w / "steps.jsonl").open("x") as dst:
    dst.writelines(line for line in src if json.loads(line)["op"] == "step")
PY
python3 tools/robot_use.py "$work/slipped.json" 'follow the depth path' \
  --seed 130800 --reference "$work/task/reference.json" --out "$work/slipped"
python3 tools/robot_use_verify.py "$work/slipped"
```

下列对照在同一故障环境中重放无故障时的全部电机命令。种子 130800 的这条命令预期返回 3，原动作到不了合格的末站。查看末行 `goal.distance`（米）、`goal.angle_error`（弧度）和 `goal.held`。物理步长为 1/120 秒，包含大量等待稳定的时间，不代表硬件响应速度。

```sh
./build/kx robot run "$work/slipped.json" --script "$work/steps.jsonl" \
  --require-held >"$work/replayed.jsonl" || test "$?" -eq 3
tail -n 1 "$work/replayed.jsonl" | python3 -c 'import json,sys; print(json.load(sys.stdin)["goal"])'
```

## 为什么要逐站重放

KX 按顺序累计检查点。任务可能在试动期间偶然经过某一站，原生计数器一旦通过就会保留记录。[独立复核](../tools/robot_path.py)把每次到达前的最后 60 个物理步拆开检查，确保确认当下仍然停稳，而且已经离开上一站的容差范围。制题默认容差为 30 毫米和 0.08 弧度，线速度上限 0.05 米/秒，角速度上限 0.10 弧度/秒。复核始终要求连续 60 步。自定义模型可采用较短的原生停留要求。

每次确认后还要在同一物理时刻重新拍摄三幅无噪声图像，每个视角单独合格。比较两幅图至少一方命中的所有像素，只有一方命中时按 80 毫米误差计。误差不超过 25 毫米的比例必须达到 85%。逐点截到 80 毫米后，最差 512 个像素的平均误差不能超过 8 毫米。有效点不足 512 个就取全部。这样可以降低静态大背景对局部误差的掩盖。物理位置合格仍可能因为其他连杆的轮廓不同而失败。

## 批量复现

```sh
python3 sim/robot/tests/evaluate_path.py --jobs 4 --out "$work/evaluation"
```

[评测程序](../sim/robot/tests/evaluate_path.py)在四个工位各取 130800 到 130811 的种子。每个种子按编号选择一个驱动，故障值为正向限位的 ±20%，每六个种子换一次符号。触发点来自正常回合的第二次确认，缺失时使用第 8000 步。每种条件都使用 2 毫米测距噪声参数和 5% 丢测率。程序核对故障之前的动作与观测，分别统计任务通过和物理通过，保存源码摘要、逐项结果和汇总。只在两种算法都成功时比较开销。另测完整示范、直接执行最后一条示范命令、在故障环境重放原动作。

这是已知传感器接口下的视觉反馈实验。相机固定，臂与工具的形状会变，站间的速度和轨迹没有被示范约束。未测试避障、加工中的接触力、连续视频理解或真机迁移。参见 [Voyager 对照](voyager-robot.md)。
