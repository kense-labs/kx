# 用固定基站测量工具位置

`ranges` 模拟固定基站与刚体上标签之间的直线距离。它适合在相机看不到末端工具时验证定位算法。墙壁和其他物体不会遮挡测距。模型只计算几何距离，可选加噪和掉点，未模拟无线传播、多径、时钟偏差或传播延迟。

## 配置与观测

在模型顶层添加 `ranges` 数组。下面的两个基站测量同一个标签。

```json
{
  "ranges": [
    {"id":"O","link":"tool","start":[0.3,0.2,0],"anchor":[0,0,0],"range":8},
    {"id":"X","link":"tool","start":[0.3,0.2,0],"anchor":[4,0,0],"range":8}
  ]
}
```

| 字段 | 约定 |
| --- | --- |
| `id` | 组内唯一的传感器名，由 1 至 32 个字母、数字、下划线或短横线组成 |
| `link` | 模型内已有的动态或静态刚体 |
| `start` | 标签在刚体局部坐标系中的三维位置，以刚体原点为基准 |
| `anchor` | 固定基站在世界坐标系中的三维位置 |
| `range` | 可选量程，默认 10 米，允许 0.01 至 1000 米 |

每个向量都有三个以米计的分量，各分量在 −1000 至 1000 之间。每个场景最多有 32 条测距通道。省略 `ranges` 或填空数组时，观测沿用原格式。

完整模式和 `--sensors-only` 下每个通道都仅返回 `distance`，单位为米。下面的例子中，标签与基站 O 相距 3 米，基站 X 未返回有效读数。

```json
{"ranges":{"O":{"distance":3.0},"X":{"distance":null}}}
```

标签会随刚体平移和旋转。设刚体原点为 **p**，姿态对应的旋转矩阵为 **R**，测距为 `‖p + R · start − anchor‖`。标签恰好在基站位置时，零是有效读数。真实距离超过量程时返回 `null`，恰好等于量程时仍可测。通道不提供方位、安装点、基站坐标、刚体编号或缺测原因。控制器需要预先知道基站的标定坐标。完整模式仍可通过独立的 `bodies` 字段核验结果。

## 从四个距离恢复三维坐标

令四个已知基站分别位于原点 O 和三个坐标轴上距离原点 4 米的 X、Y、Z。把同一标签到各站的距离记为 `dO`、`dX`、`dY`、`dZ`。两球的距离平方方程相减后，横坐标为 `x = (16 + dO² − dX²) / 8`。把 `dX` 换成 `dY` 和 `dZ` 即可求另两轴。

下面的例子在临时目录创建场景，仅用受限观测计算标签坐标。刚体原点在 `[1,2,1]`，绕 Y 轴旋转 90° 后，局部偏移 `[0.3,0.2,0]` 变为世界偏移 `[0,0.2,-0.3]`，预期输出为 `[1.0, 2.2, 0.7]`。

```sh
make robot
python3 - <<'PY'
import json, math, subprocess, tempfile
from pathlib import Path

h = math.sqrt(.5)
anchors = {"O":[0,0,0], "X":[4,0,0], "Y":[0,4,0], "Z":[0,0,4]}
scene = dict(version=1, name="anchors",
             bodies=[dict(id="tool", pos=[1,2,1], quat=[0,h,0,h], half=[.1]*3)],
             ranges=[dict(id=k, link="tool", start=[.3,.2,0], anchor=a, range=8)
                     for k, a in anchors.items()])
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "anchors.json"
    path.write_text(json.dumps(scene))
    row = json.loads(subprocess.check_output(
        ["./build/kx","robot","run",path,"--sensors-only"], input=b""))
d = {k: v["distance"] for k, v in row["ranges"].items()}
if any(v is None for v in d.values()):
    raise RuntimeError("缺少四站测距")
print([round((16+d["O"]**2-d[k]**2)/8, 5) for k in "XYZ"])
PY
```

一个标签只定位一个点，不能单独确定刚体朝向。一般布置下，四个基站需不共面，接近共面会放大测距误差。当几何信息不足时应停止或等待新样本。不要把缺测当成零距离。

## 噪声与重放

完整观测给出未加噪的几何距离。受限模式可以传入 `--noise-mm 5 --dropout 0.1 --seed 73`，为量程内的读数模拟 10% 掉点和约 ±5 毫米的均匀误差。掉点也返回 `null`。加噪后读数会截到零与量程之间。

采样由种子、物理步号与通道在数组中的序号共同决定。重排数组会改变噪声分配。同一物理步的重复观测、相机扫描和录制不重新抽样。重置后从第 0 步重新开始。测距使用单独的通道编号，添加或删除相机不会改变基站的随机误差，添加基站也不会改变原射线与深度图。

运行[黑盒测试](../sim/robot/tests/ranges_test.py)可复核旋转与平移、遮挡、量程边界、独立噪声、分步重放及两个 Python 策略入口的受限字段检查。

```sh
python3 -B sim/robot/tests/ranges_test.py ./build/kx
```
