# 用 CPU 扫描对齐的颜色与距离

在[机器人协议](robot.zh-CN.md)的 `scan` 命令中加入 `"rgb":true`，即可同时取得每束射线的距离和命中刚体的模型颜色。两个通道来自同一次碰撞查询，无需 GPU。扫描不会推进物理时间。

## 读取一帧

在仓库根目录运行。程序先输出初始观测，再输出带 `scan` 的观测。

```sh
make robot
./build/kx robot run rover --sensors-only <<'JSONL'
{"op":"scan","ray":"front","width":3,"height":3,"rgb":true}
JSONL
```

[小车模型](../sim/robot/scenes/rover.json)初始时，第二行中的 `scan` 如下。

```json
{
  "ray": "front",
  "width": 3,
  "height": 3,
  "fov_y": 0.96,
  "aspect": 1.6,
  "distances": [null, null, null, null, 4.06, null, 1.8253473, 1.6164124, 1.8253473],
  "rgb": [null, null, null, null, 15239480, null, 7045784, 7045784, 7045784]
}
```

使用[局部扫描](crop.md)时，`width` 与 `height` 仍为原图尺寸，数组只包含矩形内的像素。下列函数传入全图坐标。

全图像素从左上角开始，按行排列。列号 x 和行号 y 从 0 开始，索引为 `y * width + x`。例中的中心像素索引为 4，前方 4.06 米处的墙呈橙色。颜色值 15239480 等于 `0xE88938`，对应红、绿、蓝三个通道 [232, 137, 56]。

```python
def pixel(scan, x, y):
    left, top, width, height = scan.get("crop", [0, 0, scan["width"], scan["height"]])
    if not (left <= x < left + width and top <= y < top + height):
        raise IndexError("Point outside scan")
    i = (y - top) * width + x - left
    value = scan["rgb"][i]
    if value is None:
        return None
    return scan["distances"][i], (value >> 16, (value >> 8) & 255, value & 255)
```

| 命令字段 | 宽度 | 高度 | 返回通道 |
| --- | --- | --- | --- |
| 省略 `rgb` 或传 `false` | 1 至 128 | 1 至 96 | 保持原有距离图格式，省略 `scan.rgb` |
| `"rgb":true` | 1 至 128 | 1 至 96 | `distances` 和 `rgb` 各含 `width × height` 个元素 |

`rgb` 只接受布尔值，其他值返回 `bad_rgb`。尺寸必须为范围内的整数，否则返回 `bad_resolution`。单条命令仍限制为 16 KiB。128 × 96 的观测可能超过 200 KiB，读取时应一直读到换行。[本地进程评测器](robot-agent.md)给引擎单条回复预留 1 MiB，策略每次只需发送一行简短的动作。

## 颜色和缺失值

- `distances` 给出沿单位射线到最近碰撞表面的距离，单位为米。未命中、超出量程或测距丢包时，该像素的距离和颜色同时为 `null`。黑色的值是整数 0，判断缺失要显式检查 `null`。
- 命中时，`rgb` 是刚体模型 `rgb` 数组打包后的十进制整数，范围为 0 至 16777215。模型未指定颜色时默认为 [107, 130, 152]。同一刚体的所有碰撞形状共用此颜色。不同刚体可以同色。
- `--sensors-only` 只返回示例中的扫描字段，隐藏 `ids`、`labels` 和相机世界位姿。完整模式还会返回这些调试字段。模型颜色仍可能暗示物体类别。评测依赖形状或重量的策略时，可将候选工件设为相同颜色。
- `--noise-mm` 只扰动有效距离，`--dropout` 同步遮去颜色和距离。两个参数都需要 `--sensors-only`。相同模型、种子、传感器、时刻和归一化像素中心会得到同样的噪声和缺失结果。
- 这里读取的是碰撞几何的基础颜色。灯光、阴影、纹理、外观网格和 `--studio` 均不参与采样。要查看光栅化 RGB 画面，可另用 `--follow-scan --frames 新目录`，其图像受实际渲染几何和裁剪面影响。

## 标定与坐标

相机使用模型顶层 `rays` 数组中的一个测距器。可挂在静态支架或运动刚体上。`start` 和 `axis` 均以挂载刚体的局部坐标表示，分别给出射线起点和前向。起点应避开自身碰撞几何。下例把一台朝正下方看的相机挂在名为 `stand` 的刚体上。

```json
{"id":"top","link":"stand","start":[0,-0.12,0],"axis":[0,-1,0],"range":3}
```

将局部单位前向变换到世界坐标得到 F。参考向量一般取局部 +Y，当归一化后的局部方向满足 `abs(axis.y) > 0.999` 时改用局部 −Z。将参考向量也旋转到世界坐标得到 V。图像右方向为 `R = normalize(F × V)`，上方向为 `U = R × F`。未旋转的正下视相机中，向右是世界 +X，向下是世界 +Z。

垂直视场固定为 0.96 弧度，投影宽高比固定为 1.6。图像分辨率只改变采样密度。已知相机标定和起点 O 时，按下式还原有效像素对应的三维点。使用返回的 `aspect`，不要用像素宽高之比代替。

```text
s = tan(fov_y / 2)
u = ((2*x + 1) / width - 1) * aspect * s
v = (1 - (2*y + 1) / height) * s
P = O + distances[y * width + x] * normalize(F + u*R + v*U)
```

## 回归检查

```sh
python3 sim/robot/tests/rgbd_test.py ./build/kx
```

[测试](../sim/robot/tests/rgbd_test.py)用已知色块和距离核对正向、竖直、旋转及运动相机，检查遮挡、组合碰撞形状、黑色、丢包、尺寸上限和重置。最大分辨率的回复同时经过[控制器辅助模块](../sim/robot/examples/sensor_session.py)及[进程评测器](../tools/robot_agent.py)，校验受限观测和逐字节重放。
