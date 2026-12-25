# 用深度识别不同形状的桌面工件

让同一台机器依次按键、推片、按键并归位。先用全灰桌面，再更换几何和布局，最后只改颜色。后两次的传感器记录和动作可以逐字节比较。

在仓库根目录[构建 KX](robot.zh-CN.md) 后运行。每次任务需要新目录。

```sh
work=$(mktemp -d build/workshop.XXXXXX)
task='先按最左边的键，再把最远的圆片推到最远的目标区，最后按最右边的键'
python3 tools/robot_task.py plotter "$task" --depth --seed 0 --out "$work/base"
python3 tools/robot_task.py plotter "$task" --variant 6 --seed 0 --out "$work/shape"
python3 tools/robot_task.py plotter "$task" --variant 6 --seed 0 --paint 13 --out "$work/repaint"
cmp "$work/shape/observations.jsonl" "$work/repaint/observations.jsonl"
cmp "$work/shape/actions.jsonl" "$work/repaint/actions.jsonl"
```

实测这三轮均通过 6 个检查点且独立回放一致。单色场景用 4141 步，变体及其重涂版各用 4103 步。后两轮的观测与动作分别完全相同，观测中没有 `rgb` 字段。这个对照只检验指定任务和种子。

## 控制实验变量

| 参数 | 改变的内容 |
|---|---|
| `--depth` | 启用[机构辨认](discovery.md)，相机只提供距离。默认所有刚体及工具统一为 RGB (148, 148, 148) |
| `--seed` | 选择原桌面的左右、前后方向及物理参数，同时控制测量扰动和驱动编号置换 |
| `--variant N` | 正整数单独控制工件、键和目标的形状与位置，以及整台设备的随机配色。两个按键的远近次序可能交换 |
| `--paint N` | 用另一组随机颜色覆盖全部刚体，保持几何、质量、驱动和任务不变 |

`--variant` 或 `--paint` 为正数时自动启用 `--depth`，上限均为 2147483647。使用单色基准时请显式指定 `--depth`。桌面支持 [五种机构](discovery.md) 和 [立柱变化](watch.md)。指令只接受按键、推片及左、右、近、远等[位置指代](instructions.md)，近表示俯视画面的下方。物体身份按初始位置确定。重推同一件时，工具要从它上一次的落点重新接触。颜色指令和输送带分拣会被拒绝。

## 几何和验收

[生成器](../sim/robot/examples/workshop.py) 提供 `workshop.machine(kind, seed, program, rig=0, post="fixed", variant=0)`。传入的 `program` 是符号动作列表。它沿用 [route](route.md) 的检查点、禁触时段、按键触碰次数上限和归位要求，随位置重算目标与接触对象。模型中的颜色名称仅用作物体标识，和渲染颜色没有绑定。

- 单色基准沿用原几何，仅把两个目标中心升到 0.227 米。目标顶面高 0.247 米，比桌面高 31 毫米，方便测距。[纯视觉标记](visual-only.md)不会挡住工件。
- 正数变体在桌面两侧重新取样位置。按键和目标可为圆形或正方形，按键顶面保持 0.300 米。立柱保持圆形，顶面高 0.428 米。
- 工件由实体底盘和 10、11、13、14 或 15 片独立侧壁组成。底盘半径 147 至 153 毫米，内孔半径 98 至 103 毫米，工具半径 55 毫米。改变壁数、尺寸和角度会改变实际碰撞与质量分布。落位仍要求中心偏差不超过 65 毫米，并在满足速度、姿态与接触约束时保持 84 步。

```sh
python3 sim/robot/tests/workshop_test.py ./build/kx
```

[生成器测试](../sim/robot/tests/workshop_test.py) 对照 25 个原场景，按新坐标独立解析 50 组变体的指代和安全约束，再用已知坐标控制正交滑台完成 36 次真实 KX 物理试验。物理试验选择立柱另一侧的空闲通道，覆盖两件工件和 10 到 15 片侧壁。视觉和控制效果请用开头的在线任务单独复核。
