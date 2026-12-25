# 四轴印章台与七轴轨道臂

[`variable_rigs.py`](../sim/robot/examples/variable_rigs.py) 生成两种单色设备。每种设备都有三台固定相机和名为 `tool` 的动态末端。控制端可以用同样的三视角深度图观察动作。模型没有预置目标、检查点、被动关节或彩色标志。

| 设备 | 从底座到工具的自由度 | 可见的机械结构 |
| --- | --- | --- |
| `stamp` | 两个水平摆臂转角、竖直滑动、印头自转 | 卷材托台、双连杆、套筒和带偏置卷轴的矩形印头 |
| `rail` | 横向滑台、底座转动、肩肘俯仰、前臂旋转、腕部两轴转动 | 横梁、倒挂机械臂、双镜筒与散热片 |

任务验证末端在空间中的位置和朝向。印章台的示范让印头停在台面上方。轨道臂的双镜筒用于形成可辨认的几何轮廓，两种设备的测距都来自固定的 `v0`、`v1`、`v2`。

## 在同一设备上换路线

从仓库根目录运行以下命令。将 `stamp` 换成 `rail` 即可使用七轴设备。

```sh
work=$(mktemp -d build/rigs.XXXXXX)
python3 sim/robot/examples/variable_rigs.py stamp --seed 7 --out "$work/first"
python3 sim/robot/examples/variable_rigs.py stamp --seed 7 --variant 1 --out "$work/second"
cmp "$work/first/model.json" "$work/second/model.json"
./build/kx robot run "$work/first/model.json" --script "$work/first/show.jsonl"
./build/kx robot run "$work/second/model.json" --script "$work/second/show.jsonl"
```

每个新目录内的 `model.json` 保存机器初态，`show.jsonl` 保存三条 `step` 示范。每条持续 360 个物理步，在 120 Hz 下为 3 秒。默认路线依次到 A、B、A。第二条路线先访问两个新位姿 C 和 D，最后回到相同的 A。保持机型和种子一致时，两份模型逐字节相同，回到 A 的电机设定也相同。

直接回放可检查各站的物理状态。要生成带有序检查点、目标和三视角纯深度参考图的任务，见[多站制题](teach-path.md)。

## Python 接口与验证

- `KINDS` 包含 `stamp`、`rail`。`machine(kind, seed=0)` 返回全新的 KX 场景字典。`steps(kind, seed=0, variant=0)` 返回三条命令组成的列表。
- `seed` 为 0 到 2147483647 的整数，影响连杆尺寸、末端几何、端口排列、正方向、机位编号和示范幅度。`variant` 取 0 或 1。端口从 `m0` 开始连续编号，每个驱动都有对称限位。端口编号不能用来推断具体关节。
- 三台固定相机的量程为 4 m。使用 `--sensors-only` 请求 128×96 深度图时，返回的图像不含物体 ID、标签、相机外参或颜色。

执行 `python3 sim/robot/tests/variable_rigs_test.py ./build/kx` 可运行[独立物理与视野测试](../sim/robot/tests/variable_rigs_test.py)。测试先按关节轴、锚点和指令计算理想工具位姿，再用 KX 的有序检查点与 `--require-held` 验证两条路线。每站必须连续保持至少 60 步，位置误差不超过 0.03 m，角度误差不超过 0.08 rad，线速度和角速度分别不超过 0.05 m/s 与 0.10 rad/s。

视野测试在初态、运动途中和各站末端抽样。它借助完整状态下的物体 ID 检查工具轮廓，并逐像素核对受限模式下的深度值。抽样范围是两条示范经过的位姿，未穷举全部关节限位组合。测试不调用视觉控制器。
