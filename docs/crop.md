# 局部深度与 RGB-D 扫描

给 `scan` 命令增加可选字段 `crop`，可以在同一张全图的像素网格上只测量一个矩形。适合先用全图找物体，再跟踪小范围。模拟器只对矩形内的像素投射扫描射线。相机位置、视场、像素间距和模拟时间均保持不变。

```sh
printf '%s\n' '{"op":"scan","ray":"altimeter","width":128,"height":96,"rgb":true,"crop":[62,46,2,3]}' | ./build/kx robot run drone --sensors-only
```

应用上例后，最后一行观测中的 `scan` 部分如下。六个距离值按行排列，单位为米，颜色按 `0xRRGGBB` 整数编码。

```json
{
  "ray":"altimeter","width":128,"height":96,"fov_y":0.96,"aspect":1.6,
  "crop":[62,46,2,3],
  "distances":[0.05001615,0.05000768,0.050010268,0.050001796,0.050010268,0.050001796],
  "rgb":[7045784,7045784,7045784,7045784,7045784,7045784]
}
```

## 坐标和返回值

`crop` 按 `[left, top, width, height]` 排列。左上角为零点，列向右递增，行向下递增。矩形包含左上像素，右、下边界取开区间。上例选择第 62、63 列和第 46 到 48 行。外层 `width`、`height` 始终表示完整的像素网格。纯深度和彩色距离图都支持最大 128×96 的网格。局部扫描不会提高这些上限。

响应原样回传 `scan.crop`。省略时，响应中没有该字段，沿用原有整幅扫描格式。局部扫描的 `distances`、可选的 `rgb` 和完整观测中的 `ids` 同样只包含矩形内的样本。完整观测中的标签表 `labels` 保留全局编号。受限观测依然不提供对象编号、标签或相机世界位姿。

下列 Python 代码将返回的每个样本还原为全图的像素位置。使用像素中心做投影时，将 `x + 0.5`、`y + 0.5` 分别除以全图宽高。深度表示沿射线的距离。

```python
def samples(scan):
    left, top, w, h = scan.get("crop", [0, 0, scan["width"], scan["height"]])
    assert len(scan["distances"]) == w * h
    for index, distance in enumerate(scan["distances"]):
        x, y = left + index % w, top + index // w
        yield x, y, distance
```

在同一世界状态、相机、物理步、完整分辨率和噪声参数下，局部数组逐项等于整幅图对应的切片。测距噪声和掉点按全图像素位置确定。重复扫描同一位置不会重采样。未命中和掉点时，距离和颜色均为 `null`。不同视窗可重叠，后续请求不会继承上一次的裁区。

`crop` 仅影响 `scan` 数据。普通 `rays` 读数和 `--capture`、`--follow-scan` 导出的 GPU 图像保持原有行为。[本地策略评测器](robot-agent.md)和 `sensor_session.run_policy` 都会验证返回的裁区、样本数与颜色对齐。一次局部扫描仍计为一次策略动作。

## 错误与回归

裁区必须为恰好四个 JSON 整数，不能用布尔值、浮点数或字符串。起点必须非负，宽高必须为正。超出整幅范围或类型不合法会返回 `bad_crop`。整幅分辨率越界仍返回 `bad_resolution`。无效请求不推进时间，不改变驱动目标，也不会写入已接受动作记录。

运行 `python3 sim/robot/tests/crop_test.py ./build/kx`，可检查边角与奇数分辨率、移动前后、噪声和掉点、全图字节格式、无效输入、两种策略接口与回放。无需 GPU。
