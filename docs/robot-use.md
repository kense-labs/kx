# 一条指令操作 KX 机器

[MCP 接入与回放](agent-mcp.md)覆盖逐步电机控制、传感器读取、任务指令和 V7 世界快照。

在 KX 根目录用 K 0.9.0、Make、CMake、本机 C/C++ 编译器和 Python 3.9 以上版本构建。以下命令仅控制仿真，控制器与评测器只需 Python 标准库。每次用一个新目录。

```sh
k install --locked
make robot
work=$(mktemp -d build/use.XXXXXX)
k task use -- spherical '移到目标并停稳' --out "$work/aim"
python3 tools/robot_use_decisions.py "$work/aim"
python3 tools/robot_use_verify.py "$work/aim"
```

也可直接调用 `python3 tools/robot_use.py MODEL 'INSTRUCTION' --out DIR`。这一路径只在标准输出打印一份 JSON，适合另一个 Agent 调用。`MODEL` 可以是内置模型名或自定义 KX JSON 路径。`k task use` 在此之前还会执行 `make robot` 并打印构建消息。

`python3 tools/robot_use.py --list` 输出 JSON 任务清单。读取 `tasks[].model` 和同一行的 `zh` 或 `en` 即可组装命令。`optional_metres` 包含测量定义、默认值、上下限和带单位示例。`accepts_experience` 标明机械臂可以复用已复核的会话。查询清单无需启动 KX。

关于通用性、主动观察和真机迁移的边界，见 [KX 与 Voyager 对照](voyager-robot.md)。

[试提与复原](guard.md)使用清单里的 `arrange.guard`、`arrange.guard.recovery` 和 `arrange.guard.calibrate`。复原成功时，原摆放任务仍然失败。

## 看示范摆放四件工件

读取清单顶层的 `arrange`。可用 `teach` 按顺序教学，或让 Agent 先观察候选桌面再挑选示范。下例只给后者两次教学机会。测试目录的模型定义评分目标，策略只看到指令、示范图对和仿真传感器。

```sh
work=$(mktemp -d build/arrange.XXXXXX)
python3 tools/robot_ask_arrange.py --pool 8 --budget 2 --out "$work/ask"
python3 tools/robot_teach_arrange.py world --paint --seed 35 --out "$work/table.json"
python3 tools/robot_use.py "$work/table.json" '按示范重新摆放工件' --seed 35 --demonstration "$work/ask/lesson" --out "$work/run"
python3 tools/robot_use_verify.py "$work/run" --demonstration "$work/ask/lesson"
```

英文指令为 `arrange the parts as demonstrated`。从 `rounds[0].lesson` 读取还剩几种摆法、计划与确认的搬运次数。`rounds[0].arrange` 是独立的接触和离台检查。出现 `ambiguous_examples` 时应补充有区分度的示范。采集自己的动作、核验教学来源和复跑盲测见[示范教学指南](arrange.md)。

## 插销驱动被动工件

从清单顶层的 `fixture` 读取生成器、机型、导轨和中英文指令。下面用旋转伸缩臂推动一个蓝色环形手柄。也可以换成 `cart` 或 `skew`。生成器加 `--locked` 可将行程限制在正负 4 毫米，检验卡死后是否卸力和退销。

```sh
work=$(mktemp -d build/guide.XXXXXX)
python3 sim/robot/examples/fixture_cells.py arm left --seed 177100 --out "$work/cell.json"
k task use -- "$work/cell.json" '把手柄移到绿标并退销' --seed 177100 --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
```

英文指令是 `move the handle to green and retract the pin`。仿真器和离线校验器都会检查工件几何。控制器每次只收到相机、销的接触与力值、时钟和匿名控制通道。会话成功取决于原生目标和[逐步物理验收](fixture.md)。查看 `rounds[0].fixture.reasons` 可区分过载、侧面接触、提前离孔和撤离后滑移。

组合示例可以在 [插销实验结果](fixture.md) 中找到。录制影片用的是关闭精细容差的早期场景，复演时应使用对应会话内的 `model.json`。新生成的工位默认使用精细容差，逐步数值会有变化。

## 托盘高度未知时轻放

在 `tasks[].gentle_place` 里查找[轻放指令](landing.md)。可用 `python3 tools/robot_use.py dual_arm '把工件摆正并轻放' --out build/seat`。执行后用 `python3 tools/robot_use_verify.py build/seat` 独立复核。检查顶层 `success`、复核的 `ok` 以及 `rounds[0].landing`。`physical` 代表场景原始终点，`gentle` 另外检查途中夹持、触盘、松手与撤离。缺少落点或承重证据时应保留停机记录。

## 用上一次的视觉经验操作换过线的机器

使用 [`--learn-from` 和分度台示例](retarget.md)在单站深度对齐与多站路径之间传递经验。旧记录要完整、成功，且具备可用的正反试动。检查新会话的 `rounds[0].experience`，映射不可靠时策略会丢弃旧经验。复核时也传入 `--learn-from 源会话目录`，要求 `experience_identical` 为真。新任务的 `success` 仍需单独判断。

`stamp`、`indexer`、`rail` 和 `swivel` 支持 `--path 3`。`--variant 0` 示范 A → B → A，`--variant 1` 换掉前两站，`--variant 2` 则改变全部三站。用 [`--fit-motion`](fit-motion.md) 校准后预测新目标。与 `--learn-from` 搭配时，显式核对原会话要检查 `parent_identical` 和 `experience_identical`。用 `python3 sim/robot/examples/rewire.py MODEL --seed 134100 --out NEW.json` 生成换线副本。保留制题模型和参考图。

## 跟随多站示范

[三站立柱臂示例](sequence.md)用一段独立的物理示范生成各站深度图和验收点。读取清单的 `trajectory.preset_stops` 选择机型与站数，用 `trajectory.zh` 或 `trajectory.en` 发出指令。`tower` 仅支持三站。`bench`、`lathe`、`mill` 支持三站和五站。也可[从自己的动作记录制题](teach-path.md)，选取 2 至 8 个相继停稳的姿态。

`--reference` 必填，指向制题目录的 `reference.json`。`--no-reuse` 用于测量关闭跨站记忆的效果。输出中的 `rounds[0].arrivals` 记录每次确认时的位置、朝向、停留与画面误差。最终请读取最外层的 `success` 并运行 `robot_use_verify.py`。只有内层物理目标通过时，仍有可能因中途停留不足或画面不符被判失败。

## 对齐没有颜色标记的工具

[纯深度对齐](geometry.md)新增 `bench`、`lathe` 和 `mill` 三种参数化配置。用 `python3 tools/robot_station.py mill --seed 126700 --demo --out build/gauge` 生成工位，再运行 `k task use -- build/gauge/model.json '按深度图对齐工具' --demonstration build/gauge/show.jsonl --seed 126700 --out build/gauge-run`。只有参考图时使用 `--reference`。如果自定义机器没有目标，可[用示范生成目标](teach-depth.md)。

## 从三张照片学会操作六轴机构

查询结果中的 `generated` 单独列出 [带彩色标志的参数化工位](pose.md)。运行 `python3 tools/robot_station.py unseen --seed 122202 --out build/arm-station` 后，用 `python3 tools/robot_use.py build/arm-station/model.json '按照片对齐位姿' --seed 122202 --out build/arm-result`。策略通过试动学习电机与图像位移的关系。它不读取机构布局、执行器类型、目标坐标或编码器。可用 `--demonstration` 从另一段动作生成三视图，或用 `--reference` 指定已保存的三视图。机器的三维位置、四元数朝向、线速度、角速度和连续保持时间由独立的物理回放验收。

## 已验证的 34 个预设

[同一策略进程](../sim/robot/examples/use_policy.py)接收任务和传感器。操作者不用指定控制器。下面的指令对应预设现有的物理验收要求。也可用[底层 CLI](robot.zh-CN.md)直接发送动作或开发新控制器。

| 预设 | 可以直接使用的指令 | 选择依据 |
| --- | --- | --- |
| `xy`、`fivebar`、`spherical`、`roller`、`plate`、`crane`、`air` | 移到目标并停稳 / move to target and hold | 试动与 RGB-D 球心位移 |
| `grip`、`transfer`、`fit` | 放到近盘 / place in the near tray | 手指、腕力、测距标签和槽口相机 |
| `weigh` | 按重量分拣 / sort by weight | 两道夹持、腕力与顶视深度 |
| `keys`、`chimes`、`press` | 按节奏操作 / follow the score | 开关边沿、按下与松开时间 |
| `plotter`、`polar`、`scara` | 依次按红蓝金绿 / press red, then press blue, then press gold, then press green | 图像中检测到五色按键，抬起后停在末键上方 |
| `route`、`watch`、`skew`、`compass` | 先按红键，再把蓝色圆片推到绿色目标区，最后按金键 | 看到按键、圆片、目标和立柱，推送后回原点 |
| `belt_cell` | 请把传送带上的红色工件推入侧盘 / sort the red part | 单推杆、彩色图像与来料速度 |
| [`arm`](probe.md) | 把末端移到目标 / reach the target | 试转两路铰链，拟合正运动学 |
| [`gantry`](probe.md) | 把工件放到目标 / deliver the parcel | 直线轴试动、测障、吸附与释放确认 |
| [`gripper`、`righting`、`printer_cell`、`dual_arm`](landing.md) | 把工件摆正并轻放 / orient and gently place the part | 用深度估计托盘高度，用升降轴负载确认承重，分段松爪 |
| [`gripper`、`righting`](handling.md) | 摆正工件 / orient the part | 手腕转轴、顶视和双指触觉 |
| [`dual_arm` 主动观察](active-view.md) | 换视角检查工件并取出关门 / inspect from another angle, unload and close the door | 双指保持夹持，副臂根据近处遮挡寻找视点，底面复核通过后搬运 |
| [`printer`、`printer_cell`、`dual_arm`](handling.md) | 取出工件并关门 / unload and close the door | 吸盘或夹爪、门、测距和可用的侧视观察 |
| [`rover`](transit.md) | 停到墙前 / park | 前向测距与轮速 |
| [`drone`](transit.md) | 起飞并悬停 / hover | 机底测高与推力响应 |
| [`conveyor`](transit.md) | 把包裹送到目标 / transport | 检测过闸和推出位移 |
| [`quadruped`](leg-control.md) | 站起来 / stand up | 地面深度与关节姿态 |
| [`walker`](leg-control.md) | 走到目标并停下 / walk | 对角步态、地面倾角和前方基站距离 |

`arm`、`gantry` 的任务运行器会加装目标周围的虚拟测距基站。`walker` 预设通过同一入口运行时增加前方基站。原始 JSON 文件不变，复核使用会话里实际装配的模型。这三项与下方只接收图像的七种设备采用不同的观测条件。

可指定 `停到墙前 0.96 米`、`起飞并悬停 1.55 米`、`把包裹送到目标 1.08 米`、`走到目标并停下 1.5 米`。改变数字只影响控制目标，验收仍取决于世界文件。要复用机械臂经验，给新任务加 `--learn-from 之前的成功会话目录`，详见[机械臂试动与换机实验](probe-evaluation.md)。

指令采用有限的中英文语法。[按键、推送和分拣语法](instructions.md)也支持 JSON 动作数组。模型内的验收要求独立于操作者的请求。向 `grip` 发出 `放到远盘` 会执行放置动作，原来的近盘目标依然约束验收。若没有匹配设备或无法可靠测量，查看最后一个 `round-NN/policy.stderr` 事件。遇到歧义请检查请求和传感器。程序不解析任意自然语言。

```sh
python3 tools/robot_use.py grip '放到近盘' --out "$work/pick"
python3 tools/robot_use.py fit '放到近盘' --out "$work/socket"
python3 tools/robot_use.py keys '按节奏操作' --out "$work/keys"
python3 tools/robot_use.py route '先按红键，再把蓝色圆片推到绿色目标区，最后按金键' --out "$work/route"
python3 tools/robot_use_verify.py "$work/keys"
```

时间表任务默认从模型读取请求的 `score`，可用 `--score FILE` 另给一份。策略依靠开关边沿调整，最多尝试 `--rounds` 轮，默认 6，取值 1–12。只有这类任务重开模拟器练习。`prior` 由上一轮测出的接线和时序产生。其他任务在一个物理世界内执行。工作站控制可进一步参考[夹持](grip.md)、[跨机构搬运](transfer.md)、[称重](weigh.md)、[运动分拣](belt-policy.md)和[节奏练习](rhythm.md)。

## 视觉控制为何能换机器

[端口适配器](../tools/robot_port.py)把两路对称电机映射到 `a`、`b`，范围都为 −1 到 1。对四个单向喷口，适配器读取配置，把同一刚体、同一作用点、反向且等量的喷口配成一对。它根据正负号分配推力。它使用驱动配置完成接线，策略进程收不到这些数据。

1. 评测器在独立世界里把 `payload` 放到目标位置，拍一张干净的参考图。也可以提供 `--reference FILE`，内容为仅含 `scan` 的完整 RGB-D 参考帧。正式世界仍从初始位置开始。
2. 策略只看到统一的第一帧 `{"v":1,"tick":0,"hz":120,"controls":["a","b"]}`、后续时钟与相机扫描。扫描沿用 `cam` 射线，128×96 全幅，跟踪时按上一帧裁剪。没有关节类型、编码器、坐标、质量、接触、外参或延迟字段。世界画面可以不同。[视觉定位](motion-vision.md)使用一个可见的红橙色球面和已知成像模型。
3. 前 31 次步进均为相同的双轴小幅探测，每次 12 个物理步。相机裁剪范围随画面变化。3.1 秒后，[响应拟合](../sim/robot/examples/response_control.py)在传感器坐标系中比较位置、速度和带可选回复力的加速度模型。以均方根残差除以观测位移的均方根，取误差最小且通过可信度检查的模型。可用候选、误差、选择结果和实际采用的控制方法都写入 `identify` 事件。
4. [双滑轨及平面五杆](servo-rigs.md)和[球面五杆](novel-rig.md)能在每小段移动后修正局部位置映射。[摩擦轮台](speed-rig.md)需要估计速度并提前制动。[球台、桥式起重机](motion-rigs.md)和[推进舱](air-table.md)使用带延迟补偿的[动态控制](motion.md)。策略的选择由本轮位移决定，比较模型的代码没有设备名称。
5. 结束时由 KX 核对三维位置、速度和连续达标时间。每轮 1,560 步，最后至少 60 步应在规定的 45 或 50 mm 半径内且速度至多 0.06 m/s。策略看不到这些成绩。在重复测试中，可以用 `--seed`、`--noise-mm`、`--dropout` 改变传感器随机性。默认 0、2、0.05。

用已有的相机与模型建立自定义试验，检查指令能否重现。

```sh
python3 tools/robot_use.py "$work/aim/round-01/model.json" 'match the reference' \
    --reference "$work/aim/round-01/reference.json" --out "$work/copy"
cmp "$work/aim/round-01/actions.jsonl" "$work/copy/round-01/actions.jsonl"
```

控制假设包括起点静止、动作空间可逆、两路独立控制和目标可见。球面运动也可能在投影平面内局部可逆。相机视线方向上的自由度无法仅凭这个控制律任意设定。机制强非线性、长延迟或超出训练探测范围的情况可能失败。摄像机之外的任务仍使用专用传感器规范和控制方法。

## 如何验收

- 控制命令退出码 0 表示完成，2 表示输入或配置错误，3 表示任务未通过。`summary.json` 中 `attempts` 和 `rounds` 保留每次尝试，包含失败和早停。任务是否通过读 `success`，不要只看是否到过目标。
- `round-NN/input.jsonl` 和 `policy.log` 保存策略收到与发出的原始消息。`observations.jsonl` 和 `actions.jsonl` 保存完整的受限传感器流和送进 KX 的物理命令。视觉任务把端口映射另存 `ports.json`，其他任务直接转发。`audit.jsonl` 为动作完成后的完整物理回放。
- [离线复核](../tools/robot_use_decisions.py)用参考、任务、观测和端口映射重算每条动作与日志，并验证跨轮经验。可以指定单轮目录。它不运行 KX，不能仅凭剩余轮次发现删除了整个末轮。
- [完整复核](../tools/robot_use_verify.py)需要完整目录，检查记录轮数和摘要，重新执行传感器回放与物理验收。复核命令 `ok:true` 说明结果一致，记录中的 `success:false` 仍表示任务失败。这些检查不对记录来源做签名认证。同一组数据在不同浮点平台可能有差异。只运行可信本地程序，进程没有沙箱。

## 控制方法对照

```sh
python3 sim/robot/tests/use_test.py ./build/kx
python3 sim/robot/tests/evaluate_use.py --count 60 --jobs 6 --out "$work/paired"
```

[对照脚本](../sim/robot/tests/evaluate_use.py)用 113000 至 113059 的种子生成七种结构，每台改变接线、负载或几何、目标、相机和 0 至 12 步额外延迟。模型名统一为 `unknown`。同一场景分别自动选择和强制选择三种方法，记录初始测量、指令和目标图片的散列。`--override position`、`--override velocity`、`--override acceleration` 仅供对照。即便固定控制方法，仍然重新估计本机参数。无法拟合指定方法时，记录停止原因，计入总数。脚本中的 `novel` 对应内置 `spherical`。`--rigs novel --laws auto` 可只测试球面五杆。参数化重复样本存在关联，结果不代表任意新设备或硬件表现。
