# 同一个控制器学习操作三种机械臂

给控制器一串颜色，让它依次按下对应的键并抬起压头。只告诉它颜色顺序、识别标记的方法、相机名称和垂直压头的操作方式。面板上的键位、传动方向、轴的顺序、臂长和机械臂的初始关节安装角均由模拟器保留。每轮开始时，三个场景在控制器看来都叫 `episode`。

| 预设 | 机构 | 定位时需要学习的量 |
|---|---|---|
| [plotter](../sim/robot/scenes/plotter.json) | 直角坐标滑轨 | 两个直线轴的方向、顺序和零点 |
| [polar](../sim/robot/scenes/polar.json) | 旋转伸缩臂 | 旋转与伸缩在不同角度的耦合 |
| [scara](../sim/robot/scenes/scara.json) | 平面双旋转关节 | 关节顺序、旋转方向和两段连杆的有效偏移 |

## 先观察一次练习

按[中文构建说明](robot.zh-CN.md)准备 K 0.9.0 及锁定依赖。以下命令在仓库根目录运行，只需要 CPU。练习和评测使用 macOS 或 Linux 上的 Python 3.9 以上版本。

```sh
make robot
work=$(mktemp -d build/panel.XXXXXX)
python3 tools/robot_practice.py polar --out "$work/learn" --rounds 8 \
    --seed 0 --noise-mm 5 --dropout .1 -- \
    python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

每个键只允许一次水平定位。首次校准时的两个电机试探单独计算。估计横向误差达到 31 毫米时，控制器停止下压并保存本次学到的关系。引擎对实际落点的容差是 67 毫米。控制器给视觉误差和机械挠度留出余量。

在 macOS arm64 上，下面四轮使用同一场景、目标和噪声设置。每轮重启模拟器及控制器。唯一从上一轮传递的策略信息是运动模型。

| 轮次 | 已完成阶段 | 发生的事 |
|---:|---:|---|
| 1 | 0/8 | 第一次定位后距红键约 479 mm，没有下压 |
| 2 | 0/8 | 红键定位误差降到约 198 mm，仍未下压 |
| 3 | 6/8 | 已完成红、蓝、金三个键，绿键定位误差约 325 mm |
| 4 | 8/8 | 完成四次接触和抬起，最后停稳 |

`summary.json` 保留所有轮次的通过阶段数和记录摘要。各轮目录中的 `policy.stderr` 包含定位结果、实测力和停机原因。`memory.json` 保存最后一次通过回放检查的经验。见[练习接口](practice.md)。删除经验并用原种子重跑会复现第一轮失败。

## 在新面板上使用经验

保持 `--rig 0`，改变种子和颜色顺序。下面依旧使用旋转伸缩臂。`--fixed` 禁止更新模型参数，仍允许根据当前图像调整。默认每键最多调整九次，`--attempts 1` 可进一步收紧限制。改变臂长、接线或机械安装后，应重新校准。仅凭公开的轴名称、类型和限位无法发现所有接线变化。

```sh
python3 sim/robot/examples/panel.py polar --seed 42 --rig 0 \
    --order violet green blue red > "$work/new.json"
python3 tools/robot_agent.py "$work/new.json" --out "$work/use" \
    --hide-scene-name --seed 42 --noise-mm 5 --dropout .1 -- \
    python3 sim/robot/examples/panel_policy.py violet green blue red \
    --load "$work/learn/memory.json" --fixed
```

`panel.py` 支持一到八个键，可以重复。传给评测器与控制器的颜色顺序必须相同。用 `scara` 在没有经验时试一次。

```sh
python3 tools/robot_agent.py scara --out "$work/cold" \
    --hide-scene-name --noise-mm 5 --dropout .1 -- \
    python3 sim/robot/examples/panel_policy.py red blue gold green \
    --save "$work/scara.json"
./build/kx robot run "$work/cold/model.json" --script "$work/cold/actions.jsonl" \
    --require-held > "$work/audit.jsonl"
cmp "$work/audit.jsonl" "$work/cold/audit.jsonl"
```

GPU 可用时，执行 `./build/kx robot demo scara --studio --view` 观看固定演示。要为自己的演示配音，可从具名接触记录[合成音符](sonify.md)。下例在首次观察到接触时发声。需要精确到物理步时，将长动作拆分为逐步回放，并核对原始观测时刻。

```sh
python3 tools/robot_sonify.py "$work/audit.jsonl" --out "$work/keys.wav" \
    --pair tip red C5 --pair tip blue D5 --pair tip gold E5 \
    --pair tip green G5 --pair tip violet A5
```

## 控制器怎样学习

[控制程序](../sim/robot/examples/panel_policy.py)通过[进程接口](robot-agent.md)接收无标签传感器数据。它不读取模型、场景生成器、物体坐标、目标点或任务成绩。符号颜色和压头标记的色值已知。

1. 从俯视相机读取 [128 × 96 的 RGB-D 图像](rgbd.md)。按颜色取出像素，用射线长度和相机视场还原横向坐标，排除较深的侧壁点，估算键帽和压头标记中心。键位只在初始俯视时记录，以免随后被机械臂遮住。
2. 冷启动时依次试探两个水平电机。线性关节使用位移，旋转关节使用正弦和余弦，交叉项描述一个关节如何改变另一个关节的运动方向。用递归最小二乘更新两组回归权重和逆矩阵。保存文件还包括驱动接口和样本数，没有键位、颜色顺序、动作记录或随机种子。
3. 用学习到的正向关系做逆向搜索。先在关节限位内粗搜，再用阻尼最小二乘细化。重新观察标记后修正误差。预测落在已测范围之外时，限制单次试探的旋转量。重试时可以越过已掌握的区间。丢失压头标记时沿上次动作退回重看，最多三次。
4. 对已保存的双旋转关节经验，控制器还会比较两种关节顺序和四种旋转方向组合。根据历史统计量拟合平面串联臂的两个有效连杆向量和原点。最优解与次优解难以区分时继续使用通用回归。这一结构假设由开发者提供。
5. 确认对准后下压。控制器要求压头触觉有效且法向力不低于 2 N，抬起后必须脱离。每个按键有按下和抬起两个阶段，各保持六步。按下必须只接触指定键。两个阶段都启用[误触检测](avoid-contact.md)，一旦触及其他键，该轮无法再达标。末尾要求继续停稳 24 步。检测频率为 120 Hz。

## 复现实验

[批量评测](../sim/robot/tests/evaluate_panel.py)对三种机构提供相同顺序、键位和测距种子。每次使用五个不同颜色。`--episodes` 表示每种机构的面板数。默认仅保留各组首个案例的原始文件及所有训练记录。加 `--keep` 可保留全部原始回放。程序完成后按 `summary.json` 和 `results.json` 判断各条件成功率，对照组可以正常失败。

```sh
python3 sim/robot/tests/evaluate_panel.py generalize --seed 8100 --episodes 120 --workers 4
python3 sim/robot/tests/evaluate_panel.py practice --seed 12400 --episodes 60 --workers 4
python3 sim/robot/tests/evaluate_panel.py transfer --seed 14500 --episodes 60 --workers 4
python3 sim/robot/tests/panel_test.py ./build/kx
```

| 条件 | 滑轨 | 旋转伸缩臂 | SCARA |
|---|---:|---:|---:|
| 新布局和机构参数，无初始经验，允许多次视觉修正 | 120/120 | 120/120 | 120/120 |
| 新练习任务，每键一次定位，第一轮 | 17/60 | 0/60 | 0/60 |
| 相同练习任务，最多八轮 | 60/60 | 60/60 | 60/60 |
| 新布局，机构固定，无经验，每键一次定位 | 14/60 | 0/60 | 0/60 |
| 同一批新布局，使用预先学好并冻结的模型 | 60/60 | 60/60 | 60/60 |

第一组在三个机构上合计 1800 次按键，最大实测误差 43.2 mm。第二组 180 个任务历经 559 轮，实际最多七轮。第三组在每种机构上用种子 0 到 7 依次学习八块面板，测试时读取固定模型，完成后核对其字节。训练与测试布局分离，三个机构各自拥有校准文件。所有测试均使用 ±5 mm 测距误差和 10% 掉点概率。

### 初次失败和验证边界

最初保留 SCARA 作为未见机型。第一次测试种子 7000–7119 通过 96/120 次，24 次因旋转过大导致压头标记部分或全部移出视野。改进旋转试探后原批次通过 120/120 次。后续发现练习中可能重复停在同一位置，增加已测区间判断和串联臂拟合后重新验证。已用于开发的样本只作回归，表中三种机构的形态均已知。

这里学习的是平面关节运动与压头位置的关系。场景使用固定俯视相机、色值已知的刚性键帽和统一压头接口。颜色来自仿真材质，音符由接触事件触发。测试未覆盖真实光照、未知相机姿态、柔性键帽、实机延迟、从自然语言学习全新任务或任意机械结构。
