# 可见且不碰撞的静态标记

给机器人模型的静态刚体加上 `"visual_only": true`，可以在桌面上标出彩色目标区，让相机和测距射线看见它，同时让圆片照常经过。承重桌面仍需单独建模。标记不会施加碰撞力、摩擦力或支撑力，也不会出现在刚体的 `contacts` 中。

字段位于 `bodies` 的单个对象上，对该对象的所有几何体生效。可以使用盒子、球、圆柱或组合几何。省略字段与写 `false` 等效，保留常规碰撞行为。只接受 JSON 布尔值。

## 试一试

将下面的模型另存为 `marker.json`。地板顶面在 0 米，红色圆柱的顶面在 0.30 米。方块从相机中心射线旁边落下，途中会穿过圆柱。

```json
{
  "version": 1,
  "name": "marks",
  "bodies": [
    {"id":"floor","pos":[0,-0.1,0],"half":[2,0.1,2]},
    {"id":"camera","pos":[0,2.2,0],"half":[0.1,0.1,0.1]},
    {"id":"probe","pos":[0.2,0.85,0],"half":[0.1,0.1,0.1],"dynamic":true,"density":125},
    {"id":"marker","pos":[0,0.15,0],"radius":0.45,"height":0.3,"rgb":[238,34,17],"visual_only":true}
  ],
  "rays": [{"id":"eye","link":"camera","axis":[0,-1,0],"start":[0,-0.2,0],"range":5}],
  "tactile": ["probe"]
}
```

在仓库根目录运行下面的命令，先读取彩色深度图，再模拟一秒。

```sh
printf '%s\n' '{"op":"scan","ray":"eye","width":3,"height":3,"rgb":true}' '{"op":"step","ticks":120}' | ./build/kx robot run marker.json
```

- 相机射线从 2 米处垂直向下，`rays.eye.hit` 为 `marker`，距离约 1.70 米。`scan.distances[4]` 与它一致，中心色 `scan.rgb[4]` 为 `0xEE2211` 对应的整数。
- 一秒后，`bodies.probe.p[1]` 约为 0.10 米，`bodies.probe.contacts` 只有 `floor`。触觉力来自地板。将 `visual_only` 改为 `false` 后，方块中心会停在约 0.40 米处，接触对象改为 `marker`。
- 加上 `--sensors-only` 可检查受限观测。距离和 RGB 仍可见，命中对象名称、标签表、像素对象编号和刚体状态均不输出。GPU 机载画面可用 `--camera eye --capture view.png` 导出。

标记对测距可见，会遮挡后面的几何体。若想模拟桌面的薄涂层，可将大部分标记埋入桌面，只露出很薄的一层。测距结果对应露出的标记表面。请避免让两者的顶面完全重合，以免出现深度相同的命中或画面闪烁。

## 模型校验

纯视觉标记不能成为动力学端点或接触验收条件。下列引用会在加载时被拒绝，命令行以状态码 2 退出。

| 无效设置 | 错误码 |
| --- | --- |
| `dynamic: true` 与 `visual_only: true` 同时存在，或 `visual_only` 写成数字、字符串等 | `bad_body` |
| 驱动的 `a` 或 `b`，包括输送带和焊接关节 | `bad_drive` |
| `impulses[].link` 或 `tactile` 列表 | `bad_impulse` 或 `bad_tactile` |
| `goal.link` | `bad_goal` |
| 检查点的 `link`、`contact`（单名或数组）、`avoid_contact` | `bad_checkpoint` |
| 全场景 `avoid_pairs` 或 `touch_pairs` 中的任一端 | `bad_avoid_pairs` 或 `bad_touch_pairs` |

要判断圆片是否到达标记区，可将检查点的 `link` 设为真实圆片，用 `point`、`radius` 和 `hold` 判断圆片中心是否稳定在目标附近。高度应按圆片在实际承重面上静止时的中心高度填写。

## 独立回归

第一条命令逐步比较有标记与无标记的动力学、触觉和验收结果，并核对测距、RGB-D 和非法引用。第二条只运行 GPU 测试，检查同色图像可复现、改变标记颜色会改变机载画面。

```sh
python3 -B sim/robot/tests/visual_only_test.py ./build/kx
python3 -B sim/robot/tests/visual_only_test.py ./build/kx --gpu
```
