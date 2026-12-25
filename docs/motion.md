# 从目标图像学会控制运动中的载荷

同一份[策略](../sim/robot/examples/motion_policy.py)操作三种设备。控制器先短暂试动每个电机，再根据载荷在传感器坐标系里的位移学习控制方向、增益、回摆和延迟。KX 以 120 Hz 推进，控制器每 12 步测量一次。

| 设备 | 载荷如何运动 | 验收半径 |
| --- | --- | ---: |
| [plate 双轴球台](motion-rigs.md) | 两个电机倾斜台板，球在摩擦和重力作用下滚动 | 50 mm |
| [crane 桥式起重机](motion-rigs.md) | 滑台移动悬点，吊杆绕两根无电机转轴摆动 | 50 mm |
| [air 零重力推进舱](air-table.md) | 四个单向喷口沿两对斜轴施力，制动必须主动反推 | 45 mm |

## 现场试验

在仓库根目录运行。依赖 K 0.9.0、原生编译工具链、Make 和 Python 3.9 以上版本。控制器只用标准库。

```sh
k install --locked
make robot
work=$(mktemp -d build/motion.XXXXXX)
python3 tools/robot_motion.py plate --rig 8 --wiring 5 --view 3 --seed 71 --delay 8 --kick .34 --out "$work/closed"
python3 tools/robot_motion_decisions.py "$work/closed"
python3 tools/robot_motion.py plate --rig 8 --wiring 5 --view 3 --seed 71 --delay 8 --out "$work/calm"
./build/kx robot run "$work/closed/model.json" --script "$work/closed/actions.jsonl" --require-held > "$work/fresh.jsonl"
cmp "$work/closed/audit.jsonl" "$work/fresh.jsonl"
./build/kx robot run "$work/closed/model.json" --script "$work/calm/actions.jsonl" --require-held > "$work/open.jsonl"
```

最后一条是预期失败的对照，退出码应为 3。两次回放使用同一份带冲击的场景。第一条用现场纠偏的指令，第二条用无冲击时录下的成功指令。将 `plate` 改为 `crane` 或 `air` 即可换机器。也可运行 `./build/kx robot demo crane --studio --view` 看内置版本，它只播放相应闭环试验中的 130 条步进指令。

每次控制都需要一个尚不存在的输出目录。`--rig` 改机械参数，`--wiring` 改接线，`--task` 改起点和目标，`--view` 改安装角度和位置。各参数为非负 31 位整数。球台和起重机只有 8 种接线。`--seed` 控制传感器误差与外力。默认用视觉、2 mm 深度噪声、5% 掉点、零额外延迟、无外力。可通过 `--noise-mm`、`--dropout` 调整。

- `--delay 8` 让每个可控驱动延迟 8 步，约 67 ms。引擎允许 0 至 120 步。控制器只拟合 0 至 42 步的有效延迟，其中还包括机械响应。见[时序与接触](delay.md)。
- `--kick .34` 在第 691 至 743 和第 1017 至 1074 步各施加一次随机水平方向的冲量。大小为载荷质量乘以 0.34 m/s，实际速度变化受接触和关节约束。参数范围 0 至 1。策略看不到时间、方向和大小。
- 每轮共 1,560 步或 13 秒。结尾必须连续至少 60 步在目标半径内并且总速度不超过 0.06 m/s。`completed_at` 只表示首次通过的时刻，后续可能再被撞离。以 `--require-held` 和最终的 `goal.held` 为准。

## 策略知道什么

[启动程序](../tools/robot_motion.py)在一个独立的世界里把载荷放在要求的位置，仿真开始前拍一张无噪声目标图或记录一组测距，保存在 `reference.json`。实际世界仍从原始起点开始。策略通过标准输入读取 `--sensors-only` 帧，场景名统一为 `episode`。它只用电机名和上下限以及所选传感器，无需读取电机类型、位置、力矩或载荷世界坐标。协议依然会报告驱动类型和关节反馈。进程没有做文件系统隔离，只运行可信代码。

**视觉。** `--sensor vision` 使用一台俯视或仰视的 RGB-D 相机。第一帧为 128×96，随后根据上一帧裁剪。跟丢时尝试回到全画幅。[定位器](motion-vision.md)由红橙色球面像素拟合球心和半径，输出相机平面内的米制坐标。不要求外参，已知成像模型、载荷外观和运动平面与成像面的关系。它无法识别任意物体。

**测距。** `--sensor ranges` 使用载荷中心的 32 路距离。每组 8 对基站，组内方向相同。每对的水平位置相对原点为 −2 和 +2 米，高度相同。两距离平方之差除以 8 是沿该方向的投影。每组只平均完整对。两组方向未知且可以不正交。同一控制器在这个坐标系中工作，无法从这些投影确定完整的三维姿态。

**控制。** [求解器](../sim/robot/examples/motion_control.py)将水平位移近似为两个方向共用回复系数的二阶系统。先发幅度受限的探测序列，对每组候选延迟和回复系数按最小二乘求二维增益。若自由运动模型的均方根残差仅高出 1.5 mm 以内，优先采用自由运动模型。控制器用过去两次采样间隔的位移和已发指令估计速度，预测队列中尚未生效的指令，依据位置、速度和累计误差分配有界电机指令。距目标小于 2 cm 且估计速度低于 0.025 m/s 时，限制相邻归一化指令的变化幅度，减少噪声引发的急剧反向。

**自定义模型。** 给策略提供 2 至 4 路连续驱动。范围须全部关于零对称或全部从零开始。指令组合需要能向两个独立方向加速和制动。视觉模型只配置 `cam` 射线，测距模型只配置上述 `r0` 至 `r31`。按顺序提供 16 对距离。自定义参考文件只含 `scan` 或 `ranges` 一个字段，格式同受限观测，要求与场景的相机或基站匹配。直接在 JSON 中设置冲量和驱动延迟。

```sh
python3 tools/robot_motion.py "$work/closed/model.json" --reference "$work/closed/reference.json" --seed 71 --out "$work/custom"
cmp "$work/closed/actions.jsonl" "$work/custom/actions.jsonl"
python3 tools/robot_motion.py air --sensor ranges --view 7 --kick .31 --out "$work/ranges"
```

## 验证

`summary.json` 记录终态和两次回放结果，`policy.stderr` 保存试动、拟合和逐帧预测。`experience.json` 记录本轮辨认出的响应，不跨轮加载。相机不可用、整组测距丢失或无法辨认出两个独立方向时，策略会发出结束指令。检查 `policy_stop` 和实际运行步数。结束是停止模拟，不会替设备执行制动。

[决策复核器](../tools/robot_motion_decisions.py)只读参考、受限观测、动作、策略日志和已生成的响应文件。它用当前策略逐字节重算指令和学习结果。物理正确性单独用 KX 回放核对。两种复核都不认证数据来源。复现浮点结果时需留意平台、编译器与版本差异。

```sh
python3 sim/robot/tests/motion_test.py ./build/kx
python3 sim/robot/tests/motion_decisions_test.py ./build/kx
python3 sim/robot/tests/evaluate_motion.py --start 92000 --count 100 --jobs 6 --out "$work/pairs"
```

[配对试验](../sim/robot/tests/evaluate_motion.py)对每个种子生成三台机器和两种传感器。每组运行无冲击闭环、有冲击闭环和有冲击的固定动作对照，扰动大小在 0.24 至 0.36 m/s 之间，额外延迟为 0 至 16 步。输出 `results.jsonl` 和 `summary.json`。首先比较两份场景是否仅外力不同，再核对两次闭环动作首次分歧是否发生在外力之后。重复使用的种子产生关联样本。这些是指定参数范围内的仿真实验，尚无实机或开放环境验证。
