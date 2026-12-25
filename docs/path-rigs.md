# 无标志工位的闭合检测路线

[路线生成器](../sim/robot/examples/path_rigs.py)为三种已有工位生成实体示范。每份输出只包含去掉原目标的 `model.json` 和物理电机指令 `show.jsonl`。模型保留原有的动力学、相机、接线和限位。每条命令只含 `op`、`ticks`、`set`。生成器不向传感器观测添加标志、路径编号或工具位姿。

| 工位 | 工具和机构 | 从 A 到 B 的动作 |
| --- | --- | --- |
| `bench` | [无标志扳头或驱动器](bare-tools.md)，三轴滑台与三轴转腕 | 横向扫过检测区，同时反向转动主轴 |
| `lathe` | 同一工具系列，六转动关节机械臂 | 反向摆动底座，同时反向转动主轴 |
| `mill` | 六关节臂，焊接在主轴上的单色 C 形量具 | 底座与主轴做同样的复合动作，量具随固定接头运动 |

三站路线从零位到达原单站目标 A，再到 B，最后回到 A。五站路线在第二排增加 C、D 两个位置，然后回到 A。滑台改变进深和俯仰，关节臂反转肩肘弯曲并调整腕部俯仰。所有动作从上一步实际末态连续执行，途中不复位。三站路线中第一次和最后一次停在同一位姿，单看终点无法判断是否经过 B。

## 生成和实测

从 KX 根目录运行，输出目录需要尚未存在。三个工位都使用 `tool` 作为验收刚体。

使用 [`robot_station.py`](../tools/robot_station.py) 的 `--path 3` 或 `--path 5` 可以一步生成带验收条件的路线任务。它会运行 KX 取得各站的实际位姿和深度参考图。`model.json` 是带阶段验收的模型，`original-model.json` 保留初始无目标模型，`show.jsonl` 保存示范，`reference.json` 保存深度图，`source.json` 记录来源与采样时刻。

```sh
python3 tools/robot_station.py bench --seed 71 --path 3 --out build/path-station
python3 tools/robot_teach_path.py --verify build/path-station
```

若需要在教学前修改模型或示范，可以分开执行[路线生成](../sim/robot/examples/path_rigs.py)和[教学](teach-path.md)。例如，要检验伺服参考滑移，可在教学前给无目标模型的主动直线或旋转关节配置 [`zero_shift`](robot.zh-CN.md#伺服零点偏移)。示范也会受到偏移影响。更改模型后请重新采样并核验，不能沿用旧模型生成的验收证据。

```sh
python3 sim/robot/examples/path_rigs.py bench --seed 71 --out build/path-example
python3 tools/robot_teach_path.py build/path-example/model.json --script build/path-example/show.jsonl --tool tool --out build/path-lesson
python3 tools/robot_teach_path.py --verify build/path-lesson
```

默认每段 360 步，KX 每秒推进 120 步。三次采样位于第 360、720、1080 步。每段时长包括运动和停稳两个阶段。原始模型没有验收条件，直接回放时观测中的 `goal` 为 `null`。教学工具会从连续回放中读取各段末态，验证保持条件，建立有序验收任务并保存三相机纯深度参考图。

五站路线可独立指定各段时长。以下示范的绝对采样时刻依次为第 240、560、840、1260、1620 步。

```sh
python3 sim/robot/examples/path_rigs.py mill --seed 71 --stops 5 --durations 240 320 280 420 360 --out build/path-five
python3 tools/robot_teach_path.py build/path-five/model.json --script build/path-five/show.jsonl --tool tool --out build/path-five-lesson
```

也可以将 `sim/robot/examples` 加入 Python 模块搜索路径，调用 `path_rigs.machine(kind, seed=0)` 与 `path_rigs.steps(kind, seed=0, stops=3, durations=None)`。种子范围为 0 至 2³¹−1。停靠次数支持 3 或 5。若显式传入 `durations`，每站需有一个 240 至 2400 的整数步数。

## 独立物理验证

```sh
python3 sim/robot/tests/path_rigs_test.py ./build/kx
```

[测试](../sim/robot/tests/path_rigs_test.py)先在无目标的模型中记录各站实际位姿。独立评分副本把前面的站设为有序检查点，把最后一站设为终点，沿用各工位原有的位置、朝向和速度阈值。每段最后 60 步逐步检查，拆步后的工具终态还必须与整段回放完全一致。测试同时用完整物理回放中的刚体编号核对三台相机的轮廓覆盖。对 `mill` 只计算量具头的像素，避免把主轴当作量具头。

| 工位 | 相邻站最小距离 | 相邻站最小转角 | 单视角最少工具像素 |
| --- | ---: | ---: | ---: |
| bench | 0.19202 m | 0.30591 rad | 120 |
| lathe | 0.16732 m | 0.46358 rad | 97 |
| mill | 0.16733 m | 0.46326 rad | 109 |

每个工位测试 12 条三站路线和 4 条五站路线，合计 48 条路线、168 个停靠点和 504 张深度图。每个工位另测 8 条反例，分别只发送最后一个目标或交换前两个目标。24 条反例均到达 A 且最终朝向合格，但都因遗漏或错序未获通过。

独立评分沿用 `bench` 的 0.032 m、0.08 rad 和其余两种工位的 0.035 m、0.09 rad 容差。教学命令另有统一的 0.03 m、0.08 rad 任务标准。种子 71 的三个默认示范及五站量具示范均已通过该教学命令检查。这些结果验证物理路线、图像覆盖及评分逻辑，不衡量控制器仅凭参考图重现路线的能力。
