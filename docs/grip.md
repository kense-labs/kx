# 根据滑移调节夹力，托盘接住后松手

同一个双指夹爪面对外观相同、质量和摩擦不同的工件。夹爪先在取件台上试提 30 毫米。若工件留在台面，它会降回原位，估计还需要多少夹力，复试通过后才越过隔板。落盘时腕部受力下降，夹爪才放手。

## 运行一次

在仓库根目录运行。需要 K 0.9.0、Make、CMake、本地 C/C++ 工具链和 Python 3.9 或更高版本。

```sh
k install --locked
make robot
work=$(mktemp -d build/grip.XXXXXX)
python3 tools/robot_grip.py 近盘 --condition slick --out "$work/run"
cat "$work/run/policy.stderr"
python3 tools/robot_grip_decisions.py "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" \
  --require-held > "$work/audit.jsonl"
cmp "$work/audit.jsonl" "$work/run/audit.jsonl"
```

`./build/kx robot demo grip --require-held` 回放[内置模型](../sim/robot/scenes/grip.json)的[固定动作](../sim/robot/tasks/grip.jsonl)。加 `--studio --view` 可打开本机窗口。上面的 [Python CLI](../tools/robot_grip.py) 会启动独立的[策略进程](../sim/robot/examples/grip_policy.py)，每轮根据观测重新计算动作。

### 换工件、相机和操作条件

| 参数 | 含义 |
|---|---|
| `近盘` 或 `near`，`远盘` 或 `far` | 每轮只设置一个托盘，中心分别为 X/Z = 1/0.36 或 1/0.04 米 |
| `--family` | `box` 长方体、`bar` 阶梯条、`drum` 圆柱、`bottle` 瓶形、`spool` 线轴 |
| `--seed`、`--view` | 工件和测距噪声种子、机位种子，均默认 7。分别可取 0 至 2147483647 |
| `--condition` | `fragile`、`standard` 或 `slick`，默认 `standard`。设置密度、摩擦和受力验收线 |
| `--mass-kg` | 可将质量单独改到 0.3 至 1.6 千克，保持形状和摩擦不变 |
| `--max-effort` | 每指电机出力上限，4 至 40 牛顿，默认 40。由引擎从第一步执行，策略也会检查 |
| `--mode` | `adapt` 自适应，`light` 固定 4 牛顿，`firm` 固定 32 牛顿。固定策略也受操作员上限约束 |
| `--noise-mm`、`--dropout` | 测距均匀噪声半幅和掉点率，默认 ±2 毫米和 5% |

[生成器](../sim/robot/examples/grip.py)随机选择直立工件的尺寸、平面位置、偏航角。下表给出三种仿真条件。摩擦列是赋给工件的求解器参数，两指摩擦均为 1.15。载荷阈值是每根手指连续 12 个物理步的法向力均值上限。超出一次就无法通过本轮验收。没有模拟材料变形或破碎。

| 条件 | 默认质量范围，千克 | 工件摩擦 | 单指阈值，牛顿 |
|---|---:|---:|---:|
| 易损 fragile | 0.36–0.60 | 0.83–1.14 | 9 |
| 普通 standard | 0.78–1.23 | 0.32–0.72 | 19 |
| 光滑 slick | 1.28–1.60 | 0.070–0.13 | 40 |

## 如何决策

1. 在空载静止时记录腕部自重。通过一张 128×96 的[深度图和四个标定球](grip-vision.md)估计相机位姿与工件几何。相机在各轮间移动，一轮内固定。到工件上方再用掌心测距核对顶面。
2. 合拢夹爪，通过双指法向力确认接触。以每指 4 牛顿试提，在静止时取多次测量的中位数。掌心间隙几乎不变且腕部增重，才视为可靠夹持。增加至少 19 毫米时按明显滑移处理。介于两者之间的信号不足以可靠估算。
3. 明显滑移时，按去皮后的竖直腕力除以双指合计法向力估计有效摩擦系数。多点接触可能导致单次触觉采样偏小，分母取实测合力与两指电机上限之和中的较大值。按 1.6 千克额定载荷、25% 余量估算每指出力。若 8.55 牛顿已能留出至少 6% 的静载余量，就先用较轻的力度。在取件台最多复试一次。估算值超过操作员上限时放开并停机。
4. 抬升、平移、下降使用平滑轨迹。重载且夹力较小时放慢速度。再次测量掌下间隙，补偿手中滑移。末段每 4 步下移 0.5 毫米。检测到[腕部反力](wrench.md)降低，暂停并复测后松指。
5. 策略仅从管道读取驱动、射线、触觉和腕部读数。除观测外，调用方只传入目标盘、控制模式和操作员出力上限。受限观测不包含机位真值、物体状态、材料、载荷阈值或验收结果。运行者需信任本地程序，进程有普通文件访问权限。

## 验收和复核

[引擎](../engine/application/robotics.k)在每个 120 Hz 物理步检查[禁触](contact-pairs.md)和[载荷](load-limits.md)。[电机出力](effort.md)和接触力可因加速度、冲击和求解误差而不同。超载时报告保留首次越界时间，`safety.pair` 可以为空。仅调整动作分段或在最后松手都不能清除超载。

| 阶段 | 要求 |
|---|---|
| `pinch` | 在取件台接触工件与两指 6 步 |
| `lift` | 举起后只有双指接触工件，连续接触到 `dock` 通过 |
| `dock` | 到达托盘上方，保持双指接触至 `land` 通过 |
| `land` | 在指定位置和姿态下接触托盘 3 步，持续接触到 `placed` 通过 |
| `placed` | 只接触托盘，直立放稳 24 步，此后禁止重夹。再满足最终保持 90 步 |

落位误差上限为 43 毫米，竖直方向偏角上限为 0.065 弧度。始终用 `--require-held` 检查当前状态。CLI 成功返回 0，参数或模型错误返回 2，控制、复现或目标未达返回 3。`summary.json` 汇总判定，`policy.stderr` 逐行给出测量和动作理由。

[离线复核](../tools/robot_grip_decisions.py)从 `task.json` 中读取目标盘、模式和上限，只用 `observations.jsonl` 重算动作和诊断。主动停机也可以复现。它不会证明每个未影响决策的输入真实。独立重放还需核对 `model.json`、`actions.jsonl`、`replay.jsonl` 和 `audit.jsonl`。详见[进程接口](robot-agent.md)。

## 对照实验

```sh
python3 sim/robot/tests/grip_release_test.py ./build/kx
python3 sim/robot/tests/evaluate_grip.py --first 41000 --layouts 100 --jobs 4 --out "$work/paired"
```

[实验脚本](../sim/robot/tests/evaluate_grip.py)对每个布局运行 12 轮。三种条件各跑三种策略，另将每种条件的重量固定为 1.6 千克再自适应搬运。它核对三种策略的模型和夹持前观测逐字节相同，再核对 12 轮除材质、质量和验收阈值之外的几何配置相同。`results.jsonl` 保留单轮校验值、力、落位偏差和失败记录，`summary.json` 汇总各组。批量运行只保留指标，重录某一轮可把种子、机位、工件、目标和模式传给上述 CLI。

这组实验采用已知夹爪、固定取件区和可见的标定球。摩擦估计假设工件在台面滑动试抓时没有其他侧向支撑。相机没有模拟全部光学误差，腕力和触觉未额外加噪。结果适用于所测的仿真范围。方法尚未验证堆叠、柔性材料、未标定工具或真实机器。
