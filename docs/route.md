# 从按键标定到绕障推送

一次任务可以连续按键、推送圆片，再按键。控制器先拍一张俯视图，按视觉位置选取物体并规划路线。推送前再看一次障碍柱，进给期间默认开启[动态避障](watch.md)。如果柱子被撞到了原来的路线上，它就需要改道。KX 在独立进程中检查接触和落点。

## 运行

在仓库根目录用 K 0.9.0、Make、CMake、C/C++ 工具链和 Python 3.9 以上版本运行。首次构建先执行 `k install --locked`。

```sh
make robot
work=$(mktemp -d build/route.XXXXXX)
task='先按红键，再把蓝色圆片推到绿色目标区，最后按金键'
python3 tools/robot_task.py scara "$task" --seed 3 --post bumped --mode plan --out "$work/changed"
python3 tools/robot_task.py polar '把最左边的圆片推到右边的目标区' --seed 26 --out "$work/left"
python3 tools/robot_task.py plotter 'push the blue puck to the gold target, then push the violet puck to the green target' --seed 42 --out "$work/both"
```

`./build/kx robot demo route --studio --view` 可观看内置的 [SCARA 回放](../sim/robot/scenes/route.json)。要看刚才生成的任务，用下列命令。去掉 `--studio --view` 就能在无 GPU 环境中复核。

```sh
./build/kx robot run "$work/changed/model.json" --script "$work/changed/actions.jsonl" \
    --studio --view --require-held > "$work/watch.jsonl"
cmp "$work/watch.jsonl" "$work/changed/audit.jsonl"
```

## 从匿名驱动开始

五种桌面机构均支持[现场辨识](discovery.md)。未指定参数文件时，[斜交滑台](skew.md)和[直滑台摆臂](compass.md)默认启用此模式。下面用第二个布局反转全部三个驱动方向。策略用新观测验证上轮经验，无法匹配时重新辨识。

```sh
python3 tools/robot_task.py compass '按红键' --discover --seed 3 --out "$work/first"
python3 tools/robot_task.py compass '按金键' --discover --seed 4 --wiring 7 \
    --load "$work/first/experience.json" --out "$work/next"
python3 tools/robot_decisions.py "$work/next"
```

`--wiring` 只用于桌面辨识。成功且未中止的桌面任务保存 `experience.json`。复用时还会保存输入副本 `prior.json`。[决策复核](decisions.md)无需 KX，物理验收仍以独立回放为准。辨识模式使用默认的动态避障策略。

## 用两次示范教一个名字

[`--depth`](depth-table.md) 启用现场辨识，相机只提供测距数据，控制器仍使用编码器和触觉。只接受左右、远近指代的按键和推片任务。[`--variant`](workshop.md) 改变工件形状、布局和配色，`--paint` 单独改变配色。两者取正数时自动开启测距模式。

下面的[教学示例](teaching.md)用两种布局区分「左边」和「最近」。教学工具只从每次示范读取 `observations.jsonl`。检查输出的 `ready`，若仍有 `questions`，请补充能区分候选的示范或给出反馈。

```sh
lesson_dir=$(mktemp -d build/teach.XXXXXX)
demo='先按左边的键，再把最近的圆片推到最远的目标区，最后按右边的键'
python3 tools/robot_task.py scara "$demo" --seed 3 --depth --out "$lesson_dir/a"
python3 tools/robot_task.py plotter "$demo" --seed 4 --depth --out "$lesson_dir/b"
python3 tools/robot_teach.py 交叉送料 --example "$lesson_dir/a/observations.jsonl" \
    --example "$lesson_dir/b/observations.jsonl" --out "$lesson_dir/two.json"
python3 tools/robot_task.py compass 交叉送料 --lesson "$lesson_dir/two.json" --expect "$demo" \
    --seed 8 --variant 3 --wiring 7 --post returning --out "$lesson_dir/transfer"
```

`--lesson` 要求名字完全一致、每步指代唯一。`--expect` 只给评测端指定任务，策略仍按学到的程序行动。省略时按所学程序评分。显式指定后可在 `task.json` 中对照 `program` 和 `scoring_program`。

如果改为送到近处，可直接告诉它该改哪一步。

```sh
python3 tools/robot_teach.py 交叉送料 --load "$lesson_dir/two.json" \
    --feedback '第2步目标区改成最近的' --out "$lesson_dir/corrected.json"
```

也可只说「第2步目标区选错了」，用 `--attempt` 依次提供上面的两次示范。每次加载上次的结果并另存文件。第一轮还剩「最近」和「最右」两个候选，第二轮才能确定「最近」。

## 输入范围

[短指令语法](instructions.md)接受中英文或 JSON 数组，展开后最多八个动作。按键可重复。推送同一枚圆片时，下一步必须有空的目的地。位置词在首次观察时绑定到对象，之后保持不变。下表列出默认彩色桌面的物体，各类别分别比较左右和远近。

| 类别 | 桌上物体 | 例子 |
|---|---|---|
| 按键 | 红、金 | 按两次金键 |
| 圆片 | 蓝、紫 | 把最近的圆片推到金色目标区 |
| 目标区 | 绿、金 | push the leftmost puck to the farthest target |

左右按相机画面横坐标比较，最近指画面下方，最远指上方。按键和目标区使用不同的金色色值。指令缺项、引用桌上不存在的物体或目的地已占用时，整个任务会在执行前拒绝。测试其他语句时可先用 `python3 sim/robot/examples/instructions.py "$task"` 查看结构化程序。

`--seed` 同时控制桌面布局、圆片的密度和摩擦系数及测距噪声序列。默认测距误差 ±5 毫米，掉点概率 10%。`--rig` 控制机构参数。未开启现场辨识时，`plotter`、`polar` 和 `scara` 在默认值 0 下使用随源码提供的三份[标定文件](../sim/robot/calibrations)。沿用冻结标定流程并更改机构时，先用[八张面板重新标定](calibrate.md)，再传入对应的 `--load`。冻结标定与辨识经验的格式不同。冻结标定的 `--load` 接受至多 65536 字节的常规 UTF-8 JSON 文件。启动仿真前检查矩阵、关节接口与样本数，至少需要六个样本。校验只能检查格式和接口，不能推断机械尺寸是否仍与训练时相同。

## 验证改道是否有用

`--post fixed` 使用固定障碍。`loose` 与 `bumped` 使用同一个自由刚体，初始画面一致。后者在第 84 步后施加一次水平冲量。策略看不到冲量计划。运行下面的对照，将无干扰场景的原动作直接用于受扰场景。

```sh
python3 tools/robot_task.py scara "$task" --seed 3 --post loose --mode plan --out "$work/original"
./build/kx robot run "$work/changed/model.json" --script "$work/original/actions.jsonl" \
    --require-held > "$work/stale.jsonl"
```

这组种子的旧路线在第 1077 步让蓝片碰柱，退出码为 3。查看 `$work/changed/policy.stderr`，第 72 步的首次观察和第 656 步复测相差约 336 毫米。`replan` 记录原来的直线，`route` 记录新路线。用 `--mode direct` 可关闭避障。用 `--mode hover` 可在推送时保持压头抬起，检查无接触时圆片能否自行到达。后两项用于对照，`--mode plan` 保留推送前的复测。默认 `--mode watch` 还在推送时持续检查立柱。用 `--post crossing` 或 `--post returning` 测试中途扰动。

| 文件 | 复核内容 |
|---|---|
| `task.json`、可选的 `calibration.json` | 原指令、符号动作、配置，使用冻结标定时附参数副本和 SHA-256 |
| `actions.jsonl`、`policy.stderr` | 实际动作和观察、计划、触键、复查信息 |
| `observations.jsonl`、`replay.jsonl` | 在线受限观测和全新进程的逐字节重放 |
| `model.json`、`audit.jsonl` | 改名后的独立模型、事后可查的物体状态和判定 |
| `summary.json` | 成败、检查点、首次禁触及各对接触计时 |

成功要求 `success` 和 `replay_identical` 都为真，`safety.violation_at` 为 −1，且最终 `goal.held >= goal.hold`。`robot_task.py` 还在汇总中写入 `policy_stop`，正常执行时为 `null`。若末次视觉复核因丢点中止，独立物理验收仍可能达标，检查控制器是否完成全部步骤时请同时检查此字段。`goal.success` 单独表示曾经达标。受扰后可能仍保留该历史值。要定位短接触，使用[逐步回放](expand.md)。输出目录必须是新路径。正常结束返回 0，输入或初始化错误通常返回 2，运行失败或未保持目标返回 3。

## 运动与判定

[控制器](../sim/robot/examples/route_policy.py)接收符号程序、现场辨识或冻结标定得到的运动模型、关节状态和受限传感器。它用 [RGB-D](rgbd.md) 测量顶面、从环形边缘拟合圆心，用[按键时学到的运动模型](panel.md)反解电机目标。它按圆片尺寸扩大障碍边界，在可通行的直线段组成的图上找路线。每段采用平滑的速度变化，每六个物理步给一次新电机目标。松开后复查落点，估计残差达到 56 毫米时最多补推一次。进给期间可以使用[局部扫描](crop.md)追踪立柱，移位后暂停复测。

[场景生成器](../sim/robot/examples/route.py)独立按初始坐标解析指代并生成检查点。每枚圆片是一个动态刚体，底板和十二块侧壁共同碰撞。压头进入凹槽后从内侧推。两者没有固定连接或吸附关节，控制器只能改变电机目标。目标是[纯视觉标记](visual-only.md)，印在实体桌面上。

- 一次按键要在正确位置接触六步，再抬离并稳定六步。全程限制接触次数，短暂离键后重按也会计数。
- 推送要求接触指定圆片，再让它仅由桌面支承，圆心距目标不超过 65 毫米。线速度上限 0.04 m/s，倾角上限 0.08 rad，角速度上限 0.15 rad/s，连续稳定 84 步。每枚圆片的最后一次落位要维持到最终验收。
- [接触规则](contact-pairs.md)限制压头接触各物体的阶段，禁止撞柱、两片相碰、圆片碰键。引擎检查初始状态与每个 120 Hz 步末，不能排除两个采样点之间的瞬时接触。压头最后须回到原点并保持 24 步。

[进程接口](robot-agent.md)面向可信的本地策略，未做操作系统级隔离。策略依赖指定色值、相机方向、工作台尺寸和压头结构。按键标定学到了电机到画面位置的关系。语法、绕障算法及如何推送由程序给定。实验只验证 KX 仿真。

## 批量复测

```sh
python3 sim/robot/tests/route_test.py ./build/kx
python3 sim/robot/tests/evaluate_route.py mix --seed 18000 --episodes 120 --out "$work/mix"
python3 sim/robot/tests/evaluate_route.py twins --seed 18300 --episodes 50 --out "$work/twins"
python3 sim/robot/tests/evaluate_route.py controls --seed 18500 --episodes 24 --out "$work/controls"
```

每个种子分别测试三种机构。`mix` 轮换八句指令，`twins` 检查首次扫描字节一致、重新控制与直接复用旧动作的差别。`controls` 在同一模型分别执行规划、直推和抬起压头。批量评测保存逐例结果和首个种子的完整记录，可加 `--keep` 保留所有回放。评测脚本会输出成功和失败次数，具体分数以 `summary.json` 为准。
