# 换过线，三个目标也全部改变

让机器从三台相机看到的深度变化估计每路电机能把工具往哪边带。学习过的机器只需重测部分方向。下面比较四种控制方式，分别测量先做校准的收益，以及使用历史观测后还节省了多少操作。全部在 KX 物理仿真中运行。

## 在极坐标检测臂上运行

在 KX 根目录用 K 0.9.0、Make、CMake、本机 C/C++ 编译器和 Python 3.9 或以上版本构建。首次安装依赖可能需要联网。保留每次任务的独立新目录。

```sh
k install --locked
make robot
work=$(mktemp -d build/motion.XXXXXX)
for v in 0 2; do
  python3 tools/robot_station.py swivel --path 3 --seed 135200 --variant "$v" --out "$work/v$v"
  python3 tools/robot_teach_path.py --verify "$work/v$v"
done
cmp "$work/v0/original-model.json" "$work/v2/original-model.json"
k task use -- "$work/v0/model.json" '按示范依次对齐工具' \
  --seed 135200 --reference "$work/v0/reference.json" --out "$work/source"
python3 tools/robot_use_verify.py "$work/source"
python3 sim/robot/examples/rewire.py "$work/v2/model.json" --seed 135200 --out "$work/new.json"
```

[三轴检测臂](novel-holdout.md)的回转、俯仰与伸缩决定工具的位置和朝向。第一套示范走 A → B → A，第二套走 E → F → G。两套示范只提供目标图。`show.jsonl` 供教师复核，`rewire.py` 输出的接线表供评测使用，均不应交给策略。还可以选 `stamp`、`indexer` 或 `rail`，见[三处新目标](novel-targets.md)。

```sh
python3 tools/robot_use.py "$work/new.json" '按示范依次对齐工具' \
  --seed 136200 --reference "$work/v2/reference.json" \
  --fit-motion --learn-from "$work/source" --out "$work/prior"
python3 tools/robot_use_verify.py "$work/prior" --learn-from "$work/source"
```

去掉 `--learn-from "$work/source"` 并换输出目录，即可测量只靠本次试动的同一算法。两种方式也能用于 `align by depth` 单站任务。`--fit-motion` 需要三台相机和 3 到 8 路行程对称的位置伺服，不与 `--view` 或 `--no-reuse` 组合。其他类型的任务不使用此开关。

## 控制器如何估计动作

1. [试动](../sim/robot/examples/depth_motion.py)记录中位图。没有经验时，每个端口分别试 +0.19 和 −0.19，每次等待 90 步。借助成功的源会话时，先检查数量和中位图，再逐个测 +0.19。与[历史响应](retarget.md)匹配时，同时判断顺序和方向。只在全部端口都有唯一、互不冲突的对应关系后，才使用历史中相反方向的观测。
2. 响应过弱、映射不唯一或中位图不一致时，丢弃整组映射，必要时先回中位，再实测全部方向。看 `rounds[0].experience.discard` 了解原因。`motion_fit.live` 和 `historical` 统计最终参与拟合的方向数。`motion_fit.tick` 包含尝试和退回重新测量的开销。扫描总数还包括复查和对齐。
3. [拟合](../sim/robot/examples/path_control.py)选取所有正反试动共有的视角，将深度残差投影到相互重叠的图像块，估计各路指令的局部变化率。通过阻尼最小二乘求有界的初始指令。新目标在 `route` 中记作 `predict`。使用过往目标的确切动作另记为 `transfer` 或 `recall`。
4. [在线校正](../sim/robot/examples/depth_control.py)检查实际画面。各视角深度差取每点至多 0.16 米，分别累加后在相机间求平均。预测残差小于 60 时从 9 像素尺度开始，60 到 100 从 16 开始，更大时从 30 开始。之后重新测量响应、调整电机并确认。大残差触发全套重新拟合。三站都通过图像和[逐站物理验收](sequence.md)才算完成。

## 怎样发现一个小凸点揭示的 90° 旋转

[方模测试](../sim/robot/tests/depth_alias_test.py)中，工具中心几乎不动。旋转四分之一圈后，38 个共同测距点相差超过 5 mm。按每台相机误差最大的 512 点求平均，两姿态看起来都很接近。直接套用原动作会错过凸点。

当两个目标的全局误差在 4 mm 内但有至少四个共同点相差超过 5 mm 时，策略先找其他更一致的记忆。没有可靠候选时进入 `contrast`，逐轴试动，对比新旧目标在这些测距点上的支持度和整体误差。即使没有旧经验，终态的三视角出现局部冲突也会触发 `inspect`。在同一位置最多追加一次这样的搜索。`ambiguous_depth_pose` 表示支持不足，`no_visible_response` 表示复测后仍看不到足够的运动。`depth_budget` 表示到达当前任务的动作或物理步数上限。请保留失败记录。

[局部形状检查](../sim/robot/examples/depth_evidence.py)把 25 mm 以上的前景深度差和单边失测视作候选，在另一幅图的 3×3 邻域查找同一表面。未获支持的近表面在同方向的 2×2 小块中占满四角，或两个视角分别至少占三角和两角，就判为冲突。策略用带噪图决定是否再观察。实时图中的缺测点可能是传感器掉点，单靠缺测不发起搜索。验收器用独立物理重放的无噪图复查，即使整体平均误差很小也可能拒绝。遮挡、完全对称、过小或只在单视角可见的特征仍可能被漏掉。搜索只沿单个端口展开，不能保证找到需要多个关节协同变化的解。

## 来源与复现

`--fit-motion --learn-from` 在宿主的顶层 `summary.json` 写入 `parent_sha256`。来源是复核私有副本中的模型、设置、目标图、输入、决策和审计等内容，不包含存储目录。策略拿不到这个标识。复核时传入 `--learn-from` 会重新计算它，结果必须同时出现 `parent_identical` 和 `experience_identical`。单独复核子目录只检查本地一致性，不证明来源。此机制也无法认证来自外部的文件。任务是否完成要看 `success`。

只在本次完成全部正反试动的成功记录上继续学习。`historical` 大于零的会话缺少独立测量的反方向，不能充当下一次的新经验来源。仍可使用原始完整会话。需要建立新的双向记录时，运行 `--fit-motion` 并省略 `--learn-from`。

在新目录执行以下评测。每个机型十个种子，模型种子 135200 到 135209，换线后传感器种子统一加 1000。噪声 ±2 mm，丢测 5%。`--keep-first` 为每台机器保留第一个种子的五个完整回合，需数 GB 磁盘空间。

```sh
python3 -B sim/robot/tests/evaluate_novel.py --jobs 4 --keep-first --out "$work/study"
```

| 模式 | 回合 | 使用的选项 |
|---|---|---|
| source | 原接线、原目标 | 默认 |
| cold | 换线、新目标 | 默认 |
| conventional | 换线、新目标 | `--learn-from` |
| live | 换线、新目标 | `--fit-motion` |
| prior | 换线、新目标 | `--fit-motion --learn-from` |

`live` 与 `prior` 才能单独比较历史试动的作用。总步数包括本次辨认和校正。首次收集经验、离线复核、编译和现实经过的时间不计入仿真步数。验证失败、无法取得经验和物理失败要分开报告。每组耗时只在两侧都成功时比较。
