# 用腕部六轴力传感器称量工件

在[双指夹爪](gripper.md)的 `yaw` 关节上装一只传感器，先测空夹爪的重量，再测夹起工件后的总重量。两次读数相减，可以估算悬空工件的质量。这个实验在本地仿真中完成，称重程序只读传感器数据。

## 复现实验

在仓库根目录运行。脚本复制[夹爪模型](../sim/robot/scenes/gripper.json)到临时目录，加装传感器并回放[原有动作](../sim/robot/tasks/gripper.jsonl)。

```sh
make robot
python3 - <<'PY'
import json, subprocess, tempfile
from pathlib import Path

robot = Path("sim/robot")
scene = json.loads((robot / "scenes/gripper.json").read_text())
scene["wrench_sensors"] = [{"id": "wrist", "drive": "yaw"}]
with tempfile.TemporaryDirectory() as tmp:
    model = Path(tmp) / "scale.json"
    model.write_text(json.dumps(scene))
    output = subprocess.check_output([
        "./build/kx", "robot", "run", model, "--sensors-only",
        "--script", robot / "tasks/gripper.jsonl"])
states = list(map(json.loads, output.splitlines()))
fy = {s["tick"]: s["wrench"]["wrist"]["force"][1] for s in states
      if s["wrench"]["wrist"]["valid"]}
print(f"tare {fy[96]:.3f} N, loaded {fy[902]:.3f} N, released {fy[1908]:.3f} N")
print(f"payload {(fy[902] - fy[96]) / 9.81:.5f} kg")
PY
python3 sim/robot/tests/wrench_test.py ./build/kx
```

本机对默认动作的一次测量如下。步数只适用于这份动作文件。

| 物理步 | 工件状态 | 腕部局部 Y 轴力 |
| ---: | --- | ---: |
| 96 | 工件在台上，夹爪空载 | 36.727 N |
| 662 | 双指刚夹紧，工作台仍承重 | 30.251 N |
| 902 | 工件悬空，仅接触两根手指 | 43.401 N |
| 1908 | 放到托盘后松开双指 | 36.728 N |

使用未取整的读数，结果约为 **0.68032 kg**。独立核验时，模型的密度 45 kg/m³ 乘以尺寸 0.42 × 0.20 × 0.18 m，得到 0.68040 kg。[回归测试](../sim/robot/tests/wrench_test.py)允许这条轨迹的质量误差小于 2 g，并验证释放后的读数接近空载值。此误差范围仅适用于该用例。

## 模型与观测

在[机器人模型](robot.zh-CN.md)顶层添加 `wrench_sensors` 数组。可设置 0 至 32 个传感器。同一关节可以有多个不同朝向的传感器。省略该字段或传入空数组时，观测保持原有格式。

```json
{
  "wrench_sensors": [
    {"id": "wrist", "drive": "yaw"},
    {"id": "side", "drive": "yaw", "quat": [0.70710678, 0, 0, 0.70710678]}
  ]
}
```

| 字段 | 含义 |
| --- | --- |
| `id` | 此数组内唯一的传感器名，1 至 32 个英文字母、数字、下划线或连字符 |
| `drive` | 已定义的 `hinge`、`spin`、`slide`、`weld` 或 `suction` 关节名。传送带与推力器没有可测的双体关节 |
| `quat` | 可选单位四元数，顺序为 (x, y, z, w)，把传感器坐标系的向量旋转到刚体 `b` 的局部坐标系。默认与 `b` 对齐 |

完整观测与 `--sensors-only` 都在 `wrench.<id>` 下输出同样的三个字段。以下示意一只水平静止、承托 1 kg 居中载荷的传感器。

```json
{
  "wrench": {
    "wrist": {"valid": true, "force": [0, 9.81, 0], "torque": [0, 0, 0]}
  }
}
```

- `valid` 在第 0 步、刚重置、吸盘尚未吸附或已释放时为假。旋转关节因极端姿态无法分解力矩时也返回无效。无效样本的两组向量均为零。
- `force` 是关节施加在刚体 `b` 上的力，以牛顿为单位，按传感器 X、Y、Z 轴排列。夹爪水平时默认 +Y 朝上，支撑载荷的读数为正。随手腕翻转，重力在局部轴上的投影会改变。
- `torque` 是以 **`b` 侧关节锚点** 为参考点的力矩，单位为牛顿米，方向服从右手定则。传感器只可改变轴向。原点固定在锚点，不支持额外的 `pos`。

## 锚点、力臂与读数时刻

旋转关节和滑轨的 `anchor` 指定初始世界坐标。仿真开始后，参考点随 `b` 侧锚点移动，滑轨伸出时尤其要注意。固定焊接以初始化时 `a` 的原点为锚点，吸盘以吸附瞬间 `a` 的原点为锚点。测量的力矩已在该点定义。若要换算到另一点 P，在同一坐标系下使用 `τ_P = τ_锚点 + (锚点 − P) × F`。

举例来说，单个静止载荷的质心相对锚点偏移 r，且只有重力和该关节作用时，关节所需的支撑力矩为 `r × F`。若重心沿 +X 偏移 0.20 m，而 +Y 方向支撑力为 9.81 N，应读到约 +1.962 N·m 的 Z 轴力矩。腕部同时承受手掌和手指的重量，估算偏心时也要扣除相同姿态下空夹具的力矩。

KX 每秒推进 120 步。每步包含 N 个 Box3D 求解子步，默认 N 为 4。传感器用最后一个子步的约束冲量除以子步时长 `1/(120 × N)` 秒，默认时长为 1/480 秒。改变关节约束频率也可能改变带载姿态和局部读数，见[求解子步与下垂实验](substeps.md)。长指令只返回末步读数。逐步读取也无法恢复子步内的峰值。重复 `observe`、`scan` 不推进物理时间。测距参数 `--noise-mm` 和 `--dropout` 不影响这两组向量。

## 准确性与限制

- 称重时要等夹爪和工件停稳，确认工件完全离开台面且没有其他支撑。上述实验只绕竖直轴转腕，两次局部 Y 轴均近似竖直。其他安装角度需要先把力投影到重力反方向，再扣除同姿态空载值并除以场景的重力加速度大小。失重时不能用该方法称量。
- 腕部读数包含约束、驱动和限位传递的载荷。碰撞、加减速、约束求解误差以及多处接触都会影响结果。双指 `touch` 给出各指的法向压紧力，不能直接相加求重量。
- [实现](../engine/application/robotics.k)使用锁定的 k-physics 0.8.5 所带 Box3D 的 `constraint_force` 与 `constraint_torque`。这个版本的旋转关节接口重复计入轴向力矩，并以步初坐标表达弯矩。KX 分解后按最后求解时的轴重组。滑轨接口按 Y、Z、X 排列冲量，并把上限冲量按正值相加。KX 恢复轴顺序和限位符号，并撤销对世界系角冲量的额外旋转。升级求解器时需要重跑回归测试。
- 数值求解器存在有限刚度，连续转动越过半圈时也观察到反馈偏差。即使 `valid` 为真，高速运动中的读数也不宜直接用于称重。当前未模拟传感器温漂、饱和、滤波或量程。
