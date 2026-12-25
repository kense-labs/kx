# 用 Agent 操作 KX 机器人

KX 在本机模拟机器人和工业设备，命令行和图形窗口共用同一个 Box3D 世界。可以让编程 Agent 使用仓库内的 [`$kx-robot-use`](../.agents/skills/kx-robot-use/SKILL.md)，也可以自行编写控制器。示例无需模型密钥或实体设备。

[插销工位](fixture.md)支持三种机构和三种被动导轨。刚体 JSON 的 `linear_damping` 和 `angular_damping` 分别设置线速度和角速度阻尼，单位为每秒，取值 0 至 120，默认分别为 0 和 0.08。仅动态刚体可设置。自由运动时，每个物理子步的速度乘以 `1 / (1 + 阻尼 × 子步秒数)`。

## 先看一次搬运

在仓库根目录执行。首次构建需要 K、CMake、Make 和本机 C/C++ 工具链。本文示例在 K 0.9.0 上验证。已有 `build/kx` 时可直接从第三行开始。

```sh
k install --locked
make robot
./build/kx robot list
./build/kx robot demo gantry --view --visual parcel sim/robot/assets/parcel.gltf
```

龙门机下降吸附橙色箱子，将其举过障碍，移动到右侧后松开。目标区域按箱体中心位置、速度、是否已经释放和连续停稳时间一起判定。画面中的 glTF 外观跟随原有包裹刚体。运行自己的模型时，用 `--visual 刚体ID 文件名` 绑定外观，最多可给 16 个不同刚体分别指定文件和紧随其后的 `--scale` 比例。参见[四件式机械臂](robot.md#rigid-body-visuals)。外观不会改变质量和碰撞几何。

机器人查看器中的模型都使用初始网格姿态，随刚体平移和旋转。[Breach 场景文件](scene.md)可以把模型绑定到最多 16 个不同的非地面方块 UID。使用 `./build/scene edit in.kxscene out.kxscene --uid N --asset models/part.gltf`，每次编辑一个 UID，资源路径相对于输出场景。仅第一个绑定的模型会循环播放其首段动画，其他模型使用初始网格姿态。移除第一项后，下一项接替动画位置。方块碎裂时只卸载该方块的网格。已有绑定的场景无法同时使用独立预览参数 `breach --asset FILE`。

实验台背景没有实体碰撞。需要地面时在模型中添加静态刚体。默认外部视角下，名为 `floor` 的盒体上表面显示半米间距的网格。目标环按设定半径绘制，连续停稳后变为青色。

没有可用 GPU 时，去掉 `--view`、`--visual` 和截图参数。把输出存成可回放记录的方法如下。

```sh
out=$(mktemp -d build/trial.XXXXXX)
./build/kx robot describe gantry > "$out/model.json"
./build/kx robot demo gantry --record "$out/actions.jsonl" --require-success > "$out/observations.jsonl"
./build/kx robot run "$out/model.json" --script "$out/actions.jsonl" --require-success > "$out/replay.jsonl"
cmp "$out/observations.jsonl" "$out/replay.jsonl"
```

同机复跑时，`cmp` 成功且无输出表示两份记录逐字节相同。使用 `--capture "$out/end.png"` 保存最后一帧，或用 `--frames "$out/frames"` 保存开始时和每条命令执行后的画面。录制和截图请使用新文件名。需要匀速视频时，加上 `--frames 新目录 --fps 24` 可每 5 个物理步输出一帧。帧率须能整除 120。[视频编码示例](robot.md#capture-a-movie)

### 摄影棚光照

```sh
out=$(mktemp -d build/studio.XXXXXX)
./build/kx robot demo weigh --studio --capture "$out/sorted.png" --require-held > "$out/trace.jsonl"
```

`run` 和 `demo` 支持 `--studio`，需要 GPU，须配合 `--view`、`--capture` 或 `--frames`。外部视角换用连续背景、柔和阴影和零件边缘高光，隐藏目标环。物理、验收与 JSON 观测保持不变。`--camera` 指定的机载视角、`--follow-scan` 对应的扫描帧及 `--sensors-only` 自动选择的机载相机都保留原有 RGB 渲染。

使用 `--frames 新目录 --fps 24 --frame-range 48 71` 可以只保存第 48 至 71 帧。帧号从零开始，包含两端。仿真仍从头运行到末尾。参见[导出片段](studio.md)。

## 现场辨识驱动

五种桌面机构都支持 [`--discover`](discovery.md)。未指定模型时，`skew` 和 `compass` 默认现场辨识，`plotter`、`polar` 和 `scara` 在 `--rig 0` 下仍默认使用各自的冻结标定。下一轮可用 `--discover --wiring 7 --load FIRST/experience.json` 反转三个驱动方向并验证上轮经验。用 `python3 tools/robot_decisions.py EPISODE` 可在不启动 KX 的情况下[复核决策](decisions.md)。有先验时也要保留 `prior.json`。

用 [`--depth`](depth-table.md) 让相机只提供距离，控制器仍能读取编码器和接触反馈。按左右、远近选取对象。[工件变体](workshop.md)参数 `--variant` 改变形状、布局和配色，`--paint` 可单独换色。两者取正整数时自动启用测距模式。

用 `tools/robot_teach.py` [教一个新名字](teaching.md)。对同一组按键、推片操作，在两种能区分左右和远近的布局下分别提供 `--example`。工具只读取每次示范的 `observations.jsonl`。检查 `questions`，也可用 `--feedback '第2步目标区改成最近的'` 纠正选择。`ready` 为真后，在 `robot_task.py` 中使用原名和 `--lesson 文件`。可另传 `--expect` 指定评分指令，策略只收到学到的动作程序。每个名字最多对应八步桌面操作。

## 从按键失败中学习

五种机构共用[面板控制器](panel.md)。通过两次电机试探和后续观察，策略学习运动模型。练习时每个键只允许一次水平定位。若不能确认对准就停下，上一轮学到的系数可带入下一轮。

```sh
out=$(mktemp -d build/practice.XXXXXX)
python3 tools/robot_practice.py polar --out "$out/run" --noise-mm 5 --dropout .1 \
    -- python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

[练习接口](practice.md)在每轮结束后检查观测和计分。`scan` 加 `"rgb":true` 时可采集最大 128 × 96 的[颜色与距离](rgbd.md)。加入 `"crop":[左,上,宽,高]` 可只测量[局部画面](crop.md)。两个通道来自同一次碰撞查询，掉点时两者一起返回 `null`。每个检查点可通过 [`avoid_contact`](avoid-contact.md) 列出禁止碰触的刚体。对已录制的触键事件可[合成音频](sonify.md)。

## 双臂协作纠正夹持中的滑转

[双臂打印舱](dual-arm.md)在[单夹具打印舱](printer-cell.md)上增加了一条独立的双关节检测臂。第一条命令播放内置动作，第二条根据随机布局和测距重新控制两臂，第三条取消扰动，最后一条比较传感器反馈和固定动作。都可以只用 CPU 运行。

```sh
./build/kx robot demo dual_arm --require-held
python3 sim/robot/examples/dual_arm.py --seed 42 --noise-mm 2 --dropout .05
python3 sim/robot/examples/dual_arm.py --impulse 0
python3 sim/robot/examples/evaluate_grasp.py dual_arm --episodes 10 --seed 0
```

[默认模型](../sim/robot/scenes/dual_arm.json)在第 1,410 步结束后，向悬空工件两端分别施加 0.5 牛顿秒、方向相反的冲量。合冲量为零，工件在指间转动。[控制器](../sim/robot/examples/dual_arm.py)用掌心两束测距的差值判断是否发生滑转。需要纠正时，检测臂从侧下方扫描工件底面。视野不完整时会再降低一次观察位置，仍无法测量就停止搬运并报告失败。主夹具转腕后，检测臂再次扫描，确认姿态并测量通过门洞和落位时需要补偿的水平偏移。检查期间只有双指支撑工件。默认布局下取消扰动后，检测臂留在原位。

示例假设长方体尺寸和传感器安装已知，处理绕单一水平轴的转动。`--seed` 同时改变斜台姿态、工件位置、冲量和测距误差。脚本默认测距误差为 ±2 毫米，缺失率为 5%。`--impulse` 可以指定每端有符号冲量，范围为 −1 至 1 牛顿秒。[双臂测试](../sim/robot/tests/dual_arm_test.py)覆盖双向扰动、遮挡、换位复查和仅用已保存的传感器流重现动作。

### 受限观测与批量评测

- 在 `run` 或 `demo` 中启用 `--sensors-only`，观测只保留基本信息、驱动反馈、已配置的触觉、惯性、腕部力和力矩读数以及测距和可选的颜色通道。物体坐标、命中名称、深度标签、相机外参、扰动次数、任务进度和目标得分均隐藏。未命中和掉点都返回 `null`。图像默认使用第一台机载相机。这个开关过滤协议输出，拥有本地文件权限的进程仍能另行读取模型。
- `--noise-mm A` 给每个有效距离加上 ±A 毫米内的均匀误差，A 在 0 至 1000 之间。`--dropout P` 以 0 至 1 的概率丢弃返回值。`--seed N` 接受 0 至 2147483647 的整数。三者默认值都是零，只能用于受限模式。相同种子、传感器、时刻、归一化像素中心的读数可重现。重复观察同一时刻不会重抽噪声。
- 模型的 `tactile` 可列出 1 至 128 个不同刚体。`touch` 中的 `contact` 表示几何接触，`force` 用最后一个子步内（默认 1/480 秒）接触形状之间的非负法向冲量之和除以子步时长估算，单位牛顿，不含切向力。刚刚接触时，求解器可能还没有施加法向冲量，此时会返回 `contact:true` 和 `force:0`。
- 先用相同传感器参数回放并比对原始观测，再去掉这些参数，使用 `--require-held` 独立检查完整状态。[公共示例代码](../sim/robot/examples/sensor_session.py)包含录制和两次重放。

[批量评测](../sim/robot/examples/evaluate_grasp.py)支持 `gripper`、`righting`、`printer_cell` 和 `dual_arm`。从 `--seed` 起逐个取种子。同一份模型分别从初态运行反馈控制和[固定动作](../sim/robot/tasks)。`--out` 可指定新目录，也可从输出中的 `directory` 找到自动生成的目录。`results.json` 保留各轮结果和失败原因，`summary.json` 给出成功数 `solved`、固定动作成功数 `fixed_solved`、回放一致数及成功样本中的最大误差。双臂任务还对成功且实际启用了检测臂的样本进行两次对照，分别取消全部纠偏和只保留转腕。两项统计的分母为 `inspections`。反馈试验未全部通过时，批处理返回 3。

| 传感器脚本 | 实验 |
| --- | --- |
| [blind_unload.py](../sim/robot/examples/blind_unload.py) | [吸盘取件](blind-unload.md)使用两次侧扫、顶盖测距和触觉。使用独立参数 `--episodes 40 --seed 42` 批测 |
| [grasp.py](../sim/robot/examples/grasp.py) | 从无标签深度图估计平放工件的中心和偏航角 |
| [righting.py](../sim/robot/examples/righting.py) | 拟合倾斜工件的顶面，在空中扶正 |
| [printer_cell.py](../sim/robot/examples/printer_cell.py) | 结合门行程与光束检查，在打印舱内夹取、搬出并关门 |
| [dual_arm.py](../sim/robot/examples/dual_arm.py) | 检测夹持中的意外滑转，纠正姿态和水平偏移 |
| [weigh.py](../sim/robot/examples/weigh.py) | 生成两件工件，运行[称重策略](../sim/robot/examples/weigh_policy.py)，通过独立回放核对质量估计和落点 |

### 换一台机械臂，把工件转正入槽

```sh
work=$(mktemp -d build/transfer.XXXXXX)
python3 tools/robot_transfer.py scara 近盘 --out "$work/first"
python3 tools/robot_transfer.py scara 近盘 --load "$work/first/experience.json" \
    --wiring 7 --socket 17 --out "$work/fit"
python3 tools/robot_grip_decisions.py --transfer "$work/fit"
```

[跨机构搬运](transfer.md)只传给策略两条匿名水平驱动的读数与限位。它通过试动和[基站测距](ranges.md)判断手掌如何移动。槽口位姿来自第二张深度图。`summary.json` 中的 `identification` 区分复用、拒绝和重新辨认。[子步与约束频率](substeps.md)可以单独调节，前者影响积分精度，后者影响关节下垂程度。

### 先试提，再调整指力

用 `python3 tools/robot_grip.py 远盘 --family spool --condition slick --out build/grip-run` 新建实验。夹爪从一张测距图[估计相机位姿](grip-vision.md)，试提后根据滑移、腕力和双指读数调整[电机出力](effort.md)，最后确认托盘接住工件。[受力审计](load-limits.md)独立检查每个物理步，松指后仍保留超载记录。参见[自适应夹持](grip.md)。

### 夹起两件工件并按重量分拣

[称重任务](weigh.md)使用[双指夹爪](gripper.md)依次夹取两件工件。第一条命令回放固定动作，第二条随机生成工件，最后一条在默认模型中启动独立策略进程。

```sh
./build/kx robot demo weigh --require-held
python3 sim/robot/examples/weigh.py --seed 42 --noise-mm 2 --dropout .05
out=$(mktemp -d build/policy.XXXXXX)
python3 tools/robot_agent.py weigh --kx ./build/kx --out "$out/run" \
    --seed 42 --noise-mm 2 --dropout .05 -- python3 sim/robot/examples/weigh_policy.py
```

策略从两个位置扫描每条取件通道，用掌心测距确认顶面，再靠指间摩擦提起工件。空载和每次悬空停稳后，分别读取 7 次腕部向上支撑力并取中位数。带载与空载之差除以 9.81，得到以千克计的质量。按 1 千克阈值选择轻重两排托盘，按取件次序选择列。放下前再次测量工件在指间的下滑量，补偿释放高度。若估计值与阈值相差不足 0.02 千克，或读数不稳，策略会停止。策略假定工位布局、相机标定和重力已知。

每件工件按顺序通过四个阶段，包括在台面夹紧、悬空称重、运到指定托盘上方、直立放稳。从通过称重阶段到抵达托盘上方，工件只能由双指支撑。最终 90 步要求两件工件同时在各自托盘上停稳。[预设模型](../sim/robot/scenes/weigh.json)的 `goal.up` 和两个放置阶段的 `up` 均为 [0, 1, 0]。允许倾斜最多 0.055 弧度，角速度不超过每秒 0.1 弧度，偏航角不限。

KX 验收接触、位置、倾角和运动状态。[实验脚本](../sim/robot/examples/weigh.py)还会将质量误差写入 `summary.json`。脚本的 `--seed` 同时改变工件与测距采样，进程评测器的 `--seed` 只改变固定模型的测距采样。

[称重批测](../sim/robot/tests/evaluate_weigh.py)可选择五类常规工件（`stock`）、两组各四类组合形状（`unseen` 和 `holdout`）或同形工件互换质量（`twins`）。例如 `python3 sim/robot/tests/evaluate_weigh.py twins --episodes 1 --seed 0` 会运行两轮，再交换两轮的动作记录进行对照。可比较 `successes` 和 `swapped_tape_successes`。批测默认测距误差为 ±5 毫米，缺失率为 10%。

### 在独立进程中评测策略

[进程评测器](../tools/robot_agent.py)适用于 macOS 和 Linux。指定带最终目标的内置模型或文件路径，用 `--out` 指定新目录，把策略启动命令放在 `--` 之后。策略先从标准输入读取第 0 步的受限观测。每读完一行观测，只向标准输出写一行 `step` 或 `scan` 并立即刷新。日志写到标准错误。读完最后一条观测后，发送 `{"op":"done"}`，刷新并正常退出。评测器拒绝 `observe`、`reset`、`quit` 以及多余输出。策略继承本机文件和环境访问权限，能够自行读取模型快照，请只运行可信程序。

默认上限为 4096 条动作、24000 个物理步，每条回复最多 16384 字节，含复核的总时限为 60 秒。控制结束后，评测器在新世界里回放 `actions.jsonl`，逐字节比对 `replay.jsonl` 和 `observations.jsonl`。再独立回放一次，把完整观测写入 `audit.jsonl` 并检查 `--require-held`。两项复核均通过时返回 0。配置或模型错误返回 2，策略故障、回放不一致或结束时未达标返回 3。可从 `summary.json` 查看 `phase`、`error`、`replay_identical` 和任务结果。详见[进程协议与资源上限](robot-agent.md)。

### 六轴力和力矩传感器

在模型顶层加入 `"wrench_sensors":[{"id":"wrist","drive":"yaw"}]`。最多可装 32 个，每个 `id` 唯一，允许共用同一关节。`drive` 可以指向 `hinge`、`spin`、`slide`、`weld` 或 `suction`。可选单位四元数 `quat` 按 XYZW 排列，把传感器系向量转到刚体 `b` 的局部坐标系，默认两组轴对齐。

完整与受限观测都提供 `wrench.wrist.valid`、三轴力 `force`（牛顿）及三轴力矩 `torque`（牛顿米）。参考点固定在 `b` 侧关节锚点，力表示关节对 `b` 的支撑作用。夹爪水平时默认 Y 轴支撑力为正。手指 `touch` 另行报告法向夹紧力。

读数取最后一个求解子步（默认 1/480 秒）。在第 0 步、刚重置、吸盘断开或旋转关节姿态导致力矩无法分解时，`valid` 为假，两组向量填零。其他支撑和快速运动都会改变读数，称重前应让工件完全悬空并停稳。详见[标定与求解器限制](wrench.md)。运行 `python3 sim/robot/tests/wrench_test.py ./build/kx` 可复核。

### 六轴 IMU

在模型顶层加入 `"imus":[{"id":"nav","link":"frame","pos":[0,0,0],"quat":[0,0,0,1]}]`。最多可安装 32 个，名称各自唯一，可挂在动态或静态刚体上。`pos` 相对刚体原点，默认零偏移。`quat` 将传感器系向量转到刚体局部系，默认两组轴对齐。

完整和受限观测均提供 `imu.nav.valid`、三轴角速度 `gyro`（弧度每秒）及三轴比力 `specific_force`（米每二次方秒）。两组向量都在传感器系下。默认重力下水平静止时，向上的 Y 轴约为 +9.81。自由落体时，质心处的比力约为零。偏心安装还会测到切向和向心加速度。

初始化和重置后，`valid` 为假，两个向量填零。每个物理步更新一次，长动作只返回最后一步的样本。需要保留冲量响应时，按 `ticks=1` 逐步读取。`observe` 和 `scan` 不更新采样历史。测距噪声及掉点参数不影响理想 IMU。

```sh
python3 sim/robot/examples/inertial.py --seed 40 --noise-mm 2 --dropout .05
python3 sim/robot/tests/imu_test.py ./build/kx
python3 sim/robot/tests/inertial_test.py ./build/kx
```

[惯性飞行实验](imu.md)用 IMU、测高和两面已标定墙面的测距估计无人机状态，比较三次冲击下的闭环恢复和固定推力。四个平行推力点可纠正倾斜、控制升力，无法独立控制偏航。

## 让 Agent 从打印机中取件

[打印机取件示例](printer.md)按顺序检查开门、抓取、带着工件穿过门、放到托盘并释放、关门。工件位置改变后，控制器从可移动侧面探头的带标签深度图估计圆柱中心，再从吸盘下方确认对准和距离。前两条仿真命令可在 CPU 上运行。最后一条命令需要 GPU，会在两次扫描时分别切换到对应机载视角。

```sh
out=$(mktemp -d build/unload.XXXXXX)
python3 sim/robot/examples/unload.py --dx .14 --dz -.10 --out "$out/trial"
./build/kx robot run "$out/trial/model.json" --script "$out/trial/actions.jsonl" --require-held
./build/kx robot demo printer --require-held --follow-scan --frames "$out/views"
```

模型有最终目标时，还可定义 `checkpoints` 数组，包含 1 至 16 个有唯一 `id` 的阶段。各阶段沿用目标的位置、半径、速度和连续停留参数，额外支持 `contact` 指定接触刚体、`attached` 指定吸附驱动，或 `released:true` 确认已释放。当前阶段满足要求后，下一步才开始检查下个阶段。标有 `maintain:true` 的条件必须在最终验收期间持续成立。

初始化和重置后的第 0 步接触列表为空，触觉报告无接触、零载荷。完成物理步后，KX 用扩展的轴对齐包围盒向 Box3D 查询附近形状，再按当前姿态复核实际碰撞几何间距，最多允许 0.1 毫米。刚到达的物体对即使尚未生成求解器接触流形，也可计入接触。检查会排除自身、两个静态刚体之间的接触，以及由生效中的关节直接连接的刚体对。

接触列表、触觉、吸盘接合和阶段验收共用这项几何检查。若吸盘已建立临时焊接，请查看驱动的 `attached` 标记。只在两个 120 Hz 物理步之间短暂断开并恢复的情况可能无法检测。

[双臂模型](../sim/robot/scenes/dual_arm.json)在 `raised` 阶段使用以下字段，要求抬起到通过门洞期间持续夹持。

```json
{"contact":["finger1","finger2"],"exclusive":true,"contact_until":"through"}
```

- `contact` 可以写一个名称，或要求同时接触 1 至 16 个不同刚体。同一刚体的多块碰撞形状只算一个接触对象。`exclusive:true` 还禁止接触名单外的任何刚体。`exclusive` 与 `contact_until` 都要求明确提供 `contact`。
- `contact_until` 必须指向后续阶段。通过 `raised` 后，引擎以 120 Hz 检查这组接触条件，直到 `through` 连续满足要求的最后一步，长指令内部也逐步检查。这项延续规则只约束接触对象，允许搬运中改变姿态和位置。
- 首次丢失接触或碰到禁止接触的物体时，起始阶段的 `contact_lost_at` 从 −1 变为违规步数。即使重新夹住，当前阶段也无法继续通过，必须 `reset`。完整观测报告 `contact_until` 和 `contact_lost_at`，规划报告也记录违规时刻。目标阶段通过后的下一步起可以松开。

完整观测的 `passed` 给出已通过阶段数。`checkpoints` 里的 `satisfied` 表示此刻该阶段自身的条件是否成立，`completed_at` 表示何时按顺序通过，未通过时为 −1。`reset` 清除所有记录。`--follow-scan` 需要按命令输出图片，无法与 `--fps` 同时使用。图片按从零开始的观测顺序编号，普通指令恢复默认视角。

## 给目标，让引擎自己试算动作

例如让机械臂朝另一侧伸展。`plan` 从静止姿态出发，试算不同的关节角度，生成动作并在新的物理世界里复核结果。回放时带上相同的目标参数。加上 `--view` 可以观看回放。

```sh
out=$(mktemp -d build/search.XXXXXX)
./build/kx robot plan arm --goal -1.9 1.25 0 --record "$out/arm.jsonl"
./build/kx robot run arm --goal -1.9 1.25 0 --script "$out/arm.jsonl" --require-held
./build/kx robot plan arm --up 1 0 0 --angle-tolerance .01 --max-angular-speed .05
```

搬运任务需要先吸附再释放。提供动作模板，指定只调整横移距离，其余动作和时长保持不变。小车的左右轮在起步和刹车时都会收到指令，用 `@1` 只调整第一步，保留刹车。

```sh
./build/kx robot plan gantry --goal .65 .2 0 --template sim/robot/tasks/gantry.jsonl --tune rail_x
./build/kx robot plan rover --goal .7 .36 -.5 --template sim/robot/tasks/rover.jsonl --tune left@1,right@1
```

- `--orient X Y Z W` 用单位四元数指定完整世界姿态。`--up X Y Z` 用世界坐标中的单位向量指定刚体局部 +Y 轴的朝向，允许绕该方向自由转动。模型的 `goal` 和每个 `checkpoints` 条目可分别设置 `quat` 或 `up`，同一条目只能选一个。例如 `"up":[0,1,0]` 要求物体直立，偏航角不限，完全倒立的角误差为 π。四元数整体取负仍是同一姿态，方向向量取负会反转目标。
- `plan`、`run` 和 `demo` 的姿态参数只覆盖最终目标，保留各阶段自身的要求，重放时带上相同参数。`--angle-tolerance R` 对应 `angle_tolerance`，仅用于有姿态或方向要求的目标，范围 0 至 π 弧度，新增约束默认 0.1。独立的 `--max-angular-speed S` 对应 `max_angular_speed`，限制总角速度大小，范围为每秒 0 至 1000 弧度，包含绕自由轴的转速。未覆盖的上限沿用模型设置。完整观测和规划评分按约束报告 `angle_error` 和 `angular_speed`。
- `--goal X Y Z` 只改变目标坐标，保留原有容差、停留和释放要求。没有预设目标的模型可用 `--reach 刚体ID X Y Z` 创建一个目标。要求动态刚体的原点进入半径 2 厘米的区域，速度不超过 0.05 米/秒，并连续保持 24 步。
- `--budget` 允许 1 至 512 次试算，默认 96 次。报告给出初始和最佳距离、速度、连续停稳步数以及动作。`verified` 表示再次回放复现了结果。`success` 才表示结束时仍满足任务要求。成功返回 0，且只在成功时写入 `--record` 文件。返回 3 表示预算内没找到合格动作，不能据此断定目标不可达。
- 搜索通过实际步进估算每个控制量的影响，再用阻尼最小二乘法调整输入。搜索停滞时会从其他姿态重试。默认只试算一次运动再等待停稳。复杂任务需要动作模板或传感器反馈。算法没有专门的避障或最短路径目标。[参数与边界](robot.md#plan-a-motion)

## 让 Agent 读取传感器再操作

```sh
./build/kx robot run rover <<'JSONL'
{"op":"scan","ray":"front","width":33,"height":21}
{"op":"step","ticks":24,"set":{"left":4,"right":4}}
{"op":"step","ticks":60,"set":{"left":0,"right":0}}
{"op":"observe"}
JSONL
```

- 进程开始就输出一条初始观测。每次写一行 JSON 并刷新标准输入，再读一行回复。时间只在 `step` 时推进。每秒 120 步，每步 4 个求解子步。未指定的控制量保持上次的目标值。
- `bodies` 提供世界坐标、姿态、速度、质量和接触对象。`drives` 提供控制范围和反馈。`rays` 报告测距和命中对象，`hit=null` 表示量程内未检测到物体。测距丢失时先制动，检查姿态和量程。
- `scan` 可在 CPU 上生成距离与物体编号图。按从左上到右下的行序读取 `distances` 和 `ids`。编号非负时，用它索引 `labels`。以 `--camera front --frames 新目录` 启动小车，可以获取对应的机载 RGB 画面。
- `goal.success` 通常在第一次达标后保持为真。设置[定时验收](switches.md)后，多余的按压会撤销成绩。要判断最后是否仍停稳，同时检查 `distance`、`held` 和速度。`reset` 会重建世界并清空成功状态。输入结束或收到 `{"op":"quit"}` 时退出。
- `--require-success` 检查是否曾经达标，`--require-held` 检查结束时是否仍连续停稳。成功返回 0，无效输入或运行错误返回 2，目标未完成返回 3。没有目标的模型可直接用 `run`。

## 34 个可改造的内置样例

| 任务 | 重点观察 |
| --- | --- |
| [差速车 rover](../sim/robot/scenes/rover.json) | 左右轮速度、前方障碍、刹车距离 |
| [机械臂 arm](../sim/robot/scenes/arm.json) | 肩肘关节角度、力矩、末端位置 |
| [龙门机 gantry](../sim/robot/scenes/gantry.json) | 吸盘间距、真实接触、释放后的落点 |
| [分拣机 conveyor](../sim/robot/scenes/conveyor.json) | 传送带速度、检测光束、推杆位置和接收台接触 |
| [无人机 drone](../sim/robot/scenes/drone.json) | 四个局部推力、测高、垂直速度 |
| [四足 quadruped](../sim/robot/scenes/quadruped.json) | 八个关节起身、离地间隙和四足接地 |
| [打印机 printer](printer.md) | 侧面定位、吸盘测距、搬出工件、关门和五阶段验收 |
| [双指抓取 gripper](gripper.md) | 无标签定位、水平旋正、两侧指力和滑落 |
| [倾斜工件 righting](righting.md) | 估计顶面、夹起、悬空扶正、直立放置 |
| [打印舱 printer_cell](printer-cell.md) | 开门、夹紧、提起、扶正、通过门洞、放稳和关门 |
| [四足行走 walker](walker.md) | 交替对角支撑、前进 1.5 米、停稳和零摩擦对照 |
| [双臂检测 dual_arm](dual-arm.md) | 掌心双束测距、独立检测臂、底面扫描、纠正滑转与持续夹持验收 |
| [称重分拣 weigh](weigh.md) | 无标签深度定位、腕部称重、两件工件按轻重分拣和八阶段验收 |
| [直线滑轨 plotter](panel.md) | 两条直线轴和垂直压头，学习驱动顺序、正反方向并按颜色指令敲键 |
| [旋转伸缩臂 polar](panel.md) | 旋转和伸缩耦合，可跨轮积累运动模型 |
| [SCARA 机械臂 scara](panel.md) | 两个平面旋转关节与垂直压头，演示陌生机构的校准和触觉反馈 |
| [斜交滑台 skew](skew.md) | 两条不垂直的直线轴，识别移动方向和耦合位移 |
| [八键键盘 keys](rhythm.md) | 接线、按下和松开延迟、和弦、快慢反馈及实测开关演奏 |
| [八工位压机 press](keyboard.md) | 转臂按压、模座回弹和异步工位循环 |
| [四路悬锤 chimes](chimes.md) | 悬锤接触钟管、连击和松开验收 |
| [双轴球台 plate](motion-rigs.md) | 两路转轴改变倾斜角，靠接触让球滚动 |
| [桥式起重机 crane](motion-rigs.md) | 两路滑台移动悬点，抑制负载摆动 |
| [零重力推进舱 air](air-table.md) | 四个单向喷口协同加速、转向与制动 |
| [双滑轨 xy](servo-rigs.md) | 直接滑移球头 |
| [平面五杆 fivebar](servo-rigs.md) | 双肩驱动闭链机构 |
| [球面五杆 spherical](novel-rig.md) | 杆端沿球面移动，三维验收 |
| [摩擦轮速度台 roller](speed-rig.md) | 两路电机借滚动接触传递速度 |
| [跨机构搬运 transfer](transfer.md) | 双转臂试动、测距辨认与带载校正 |
| [转向入槽 fit](socket-tray.md) | 两轴换线后转腕放入实体槽，不能碰壁 |
| [自适应夹持 grip](grip.md) | 试提、测滑移、调节指力，托盘接住后松指 |
| [直滑台摆臂 compass](compass.md) | 滑台移动转轴，定长摆臂沿圆弧移动压头 |
| [绕障推送 route](route.md) | 用按键标定的参数推送自由圆片，观察立柱位移后改道，按指定顺序触键和释放 |
| [动态避障 watch](watch.md) | 压头推送途中立柱受力滑动，局部复测，停稳后重新规划路线 |
| [视觉分拣 belt_cell](belt-policy.md) | 按颜色或画面初始位置选件，估计带速，用推杆将目标送入侧盘 |

球台、起重机、推进舱及四种新设备可以使用[统一入口](robot-use.md)现场辨认控制方式。`demo` 回放固定动作。要从目标图像或测距读数现场学习，请使用[闭环控制](motion.md)，可调整[延迟、无电机关节和接触复用](delay.md)。

用[短指令](instructions.md)组合按键和推送。桌面用[纯视觉标记](visual-only.md)表示目的地。[阶段禁触和次数限制](contact-pairs.md)可防止碰柱或多按键。用[逐步回放](expand.md)定位首个违规时刻。

用 `describe` 导出独立模型，修改某个刚体的 `density` 或某个电机的 `effort`，再用同一条动作记录复跑。自定义场景可组合盒体、球体、圆柱、固定连接、旋转和直线关节、传送带、定点推力及吸盘。长度单位为米，角度为弧度，+Y 向上。`half` 是盒体的半尺寸。每个刚体可用 `shapes` 组合最多 16 个碰撞形状，整场景最多 256 个。`quat` 按 XYZW 排列。`inertial` 可指定质量、局部质心和惯量张量，与 `density` 二选一。[完整参数与协议](robot.md)列出了字段、限制和坐标系。

```sh
python3 tools/import_urdf.py sim/robot/examples/inspection.urdf -o "$out/inspection.json"
echo '{"op":"step","ticks":240,"set":{"swivel":0.4,"lift":0.25,"spindle":2.5}}' | ./build/kx robot run "$out/inspection.json"
```

[URDF 转换器](urdf.md)支持一部分刚体树，包括固定、限位旋转、直线和连续旋转关节。支持非轴对齐姿态、多个碰撞形状、偏心质心和非对角惯量。圆柱碰撞需要显式选择 32 边凸包近似。外部网格不会被下载，网格碰撞会被拒绝。下面的例子让倾斜转台的蓝色镜筒移到一个三维目标点。

```sh
out=$(mktemp -d build/tilt.XXXXXX)
python3 tools/import_urdf.py --cylinder-hull sim/robot/examples/tilted.urdf -o "$out/rig.json"
./build/kx robot plan "$out/rig.json" --reach barrel -.125 .936 -.069 --record "$out/move.jsonl"
./build/kx robot run "$out/rig.json" --reach barrel -.125 .936 -.069 --script "$out/move.jsonl" --require-held
```

静态刚体可用 `surface_velocity` 指定以自身坐标系表示的恒定表面速度，用于[物理输送带](belt-cell.md)。

在模型顶层加入 `impulses` 数组可复现外力扰动。例如 `[{"tick":120,"link":"frame","impulse":[0.45,0,0.3]}]` 会在第 120 步结束后、推进下一步之前，给机身质心施加世界坐标系下的冲量，单位为牛顿秒。可用 `point` 指定刚体局部受力点。可混用[首次接触后延迟触发](contact-impulses.md)的冲量，绝对步号保持非降序。合计最多安排 256 次，完整观测中的 `impulses_applied` 报告已施加次数。重置后将按同一时间表再次施加。

### 伺服零点偏移

在[龙门架模型](../sim/robot/scenes/gantry.json)的副本中，给 `rail_x` 驱动添加 `"zero_shift":{"tick":120,"offset":0.125}`，即可模拟伺服零点滑移。依次发送 `{"op":"step","ticks":120,"set":{"rail_x":0.5}}` 和 `{"op":"step","ticks":1}`。第 120 步结束时，伺服目标仍为 0.5 米。从第 120 步推进到第 121 步时，目标变为 0.625 米。关节仍受原有速度和出力上限约束。

每个主动 `slide` 或 `hinge` 可在模型中配置一个 `zero_shift` 对象。只接受两个必填字段。`tick` 为 0 至 1,000,000,000 的整数，`offset` 为带符号的非零偏移量，直线关节用米，旋转关节用弧度。绝对值可等于全行程 `high - low`。超出行程、用在被动关节或其他驱动类型上、通过动作命令设置偏移都会被拒绝。

每个物理步先读取经过[执行器延迟](delay.md)的请求值，再加一次已生效的偏移，最后将结果限制在关节行程内。保持原请求或发送新请求时，偏移持续生效且不会累加。`tick=0` 的偏移从第 1 步开始生效。长指令和拆成单步的指令在同一时刻触发。`reset` 清空当前偏移并重新计时。`--record` 保存请求值，回放时应使用同一模型。

两种观测的 `drives[id].target` 都保留最近的请求值。配置零点偏移后，即使没有延迟，完整观测也会报告 `zero_offset`（生效前为零）和 `applied_target`（伺服器上一步实际使用的设定值）。`--sensors-only` 隐藏这两项及 `delay_ticks`，实测位置或角度仍反映仿真中的运动。

运行 `python3 sim/robot/tests/zero_shift_test.py ./build/kx` 可[逐步对比 48 步](../sim/robot/tests/zero_shift_test.py)的实际运动和显式等效指令，并检查延迟顺序、限位、零时刻触发、重置、长指令拆分、受限观测和非法配置。

### 驱动指令冻结

在模型中给主动 `slide` 或 `hinge` 增加 `"command_hold":{"tick":120,"ticks":60}`，即可冻结伺服设定值半秒。第 121 至 180 步沿用第 120 步的实际设定值。第 181 步使用当时经过延迟、零点偏移和限位处理的输入。冻结期间请求和延迟队列持续更新，跳过的设定值不会补发。关节仍可在负载下运动，`effort` 的修改也立即生效。

每个驱动最多配置一次冻结。两个字段都必须是没有小数点和指数的 JSON 整数。起点 `tick` 为 0 至 1,000,000,000，时长 `ticks` 为 1 至 1,000,000,000，均含端点。用足够长的有限时长可覆盖整轮剩余步数。当起点为 0 时，即使同时触发零点偏移，也沿用初始设定值 0。缺失、重复或未知字段，在被动关节或其他驱动上配置冻结，以及通过动作指令设置冻结都会被拒绝。`reset` 清空设定值和延迟历史，按原计划重新计时。

配置冻结后，完整观测报告 `command_held`（初帧为假，冻结的每步为真）和 `applied_target`。冻结期间 `zero_offset` 仍可按计划变化。`--sensors-only` 提供最新的 `target` 和物理读数，隐藏冻结状态和实际设定值。匿名端口也不增加字段。运行 `python3 sim/robot/tests/command_hold_test.py ./build/kx` 可[检查运动、时序、回放、规划及可见性](../sim/robot/tests/command_hold_test.py)。

## 自动评估

```sh
python3 sim/robot/examples/park.py
python3 sim/robot/examples/recover.py
python3 sim/robot/examples/evaluate_plan.py --episodes 128 --seed 20261222
python3 sim/robot/examples/hover.py --record "$out/flight.jsonl"
python3 sim/robot/examples/pick.py --seed 0 --episodes 100
make robot-test
make robot-render-test
```

[停车示例](../sim/robot/examples/park.py)给小车焊接配重，测距丢失时制动。[悬停示例](../sim/robot/examples/hover.py)每 6 步读取一次测高和速度，按实际质量调整推力。[受扰恢复示例](recover.md)对比相同冲量下的固定推力与姿态反馈。[搬运示例](../sim/robot/examples/pick.py)按种子改变包裹位置、密度和投放点，分别运行固定脚本和扫描反馈控制器。输出目录含各轮模型、动作、观测、回放和汇总。对话中可以直接要求 Agent 使用 Skill 完成这样的任务。

> 使用 $kx-robot-use 给小车添加 15 kg 配重，保留目标区，先跑原有动作，再根据前向测距闭环停车。给我两次停车误差、录制文件和回放一致性结果。

仿真中的轮胎使用球体代理，吸盘通过临时焊接约束抓取，允许 0.1 毫米数值容差。无人机使用四点力，未建模真实旋翼气流。四足行走采用在平地上验证的固定步态。仿真结果只说明这些模型在给定条件下的行为。
