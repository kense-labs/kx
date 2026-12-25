# 按照片调整工具的位置和朝向

控制器面对六个匿名的归一化电机通道和三台固定 RGB-D 相机。它需要把三色工具移到照片中的位置，转到相同朝向，再保持静止。两种工位共用同一个控制器、相机协议和试动方式。

## 运行

在仓库根目录构建 `k install --locked`、`make robot`。以下命令需要 Python 3.9 以上，仅访问本地仿真。`--list` 的 `tasks` 列出 34 个直接加载的预设，`generated` 列出额外的参数化工位。

```sh
work=$(mktemp -d build/pose.XXXXXX)
python3 tools/robot_station.py unseen --seed 122202 --out "$work/arm" --demo
k task use -- "$work/arm/model.json" '按照片对齐位姿' --seed 122202 --out "$work/active"
python3 tools/robot_use_verify.py "$work/active"
python3 tools/robot_use.py "$work/arm/model.json" 'match the pose' --seed 122202 --demonstration "$work/arm/show.jsonl" --out "$work/imitate"
python3 tools/robot_use_verify.py "$work/imitate"
```

| 生成器 | 结构 | 输入条件 |
| --- | --- | --- |
| [`inspection`](pose-rig.md) | 三平移轴加三轴旋转腕 | 改变布线、目标、色彩和挡板组合 |
| [`unseen`](unseen-pose.md) | 转台、肩、肘和带偏置的三轴手腕 | 六个转轴。独立建模，用于整机留出测试 |
| [`shutters`](pose-shutters.md) | 第一种工位加固定实体遮光罩 | 另设较小的工作区。每台相机都缺少一颗球 |

`robot_station.py` 的种子生成工位，`robot_use.py` 的种子控制测距噪声和掉点。命令中的 `--demo` 另存一段设计者用于检查可达性的电机指令。正常试验不加载这段动作。

## 三种参考来源

- 默认方式根据 `goal.point` 和 `goal.quat` 把目标所在的焊接组件整体放到要求的姿态，使用临时世界的第零步拍摄三张无噪图。关节链并未运动到该姿态，图中机构其余部分仍在初态。这个步骤提供几何参考，不能证明该姿态可达。
- `--demonstration FILE` 在独立世界中真实执行 JSONL 步进，再拍摄终态。示范上限为 64 KiB、128 个 `step`、共 24,000 个物理步。控制器只得到三张照片和任务文字。复演时从 `pose-source.json` 重放示范，比较重新生成的图像，并核对来源摘要。
- `--reference FILE` 接受另一份 `round-01/reference.json`。三幅图对应 `v0`、`v1`、`v2`，相机位置及场景标志须与运行环境匹配。策略报告结束后，验收端独立重放电机动作，补拍三张无噪图。外部参考中识别到的每个球在对应相机中必须可复测，偏差不得超过 18 mm。出现冲突时报告 `reference_mismatch`。这些验收照片不会反馈给策略，也不计入实时扫描次数。记录可校验一致性，无法认证外部图像来源。

环境的最终判分独立于参考图。演示与场景目标不一致，即使完全跟随演示也可能返回 `goal_not_held`。`angle_error` 单位为弧度，`distance` 单位为米，`held` 是结尾连续达标步数。复核的 `ok` 表示复算一致，`success` 才表示完成任务。

## 控制器怎样学习

1. [适配器](../tools/robot_port.py)按电机名排序，用对称的关节行程把指令映射到实际单位。策略输入只含版本、时钟、匿名控制通道和扫描图像。模型、角度、行程、位置、接线、接触标签和目标坐标都不会进入控制器。
2. [视觉模块](pose-vision.md)在三张干净图中按颜色聚合深度点，检验球面曲率并拟合半径。实时观测用相同颜色和半径估计球心。每次优先选择预计能看到最多缺失标志的镜头，缺少标志就再选一台。`--view v0`、`v1`、`v2` 可把实时观测限制到单一相机。`--view all` 每次拍三张。四组对照都和自动策略共享完整的三张目标图。
3. [控制策略](../sim/robot/examples/pose_control.py)依次试动电机。每个球只在同一相机坐标系内作差，按与当前动作的接近程度加权，拟合电机变化与相机中三维位移的局部关系。某个新视角覆盖了全部试动，却没拍过起点时，控制器会回到起点补拍。不同镜头的运动方程通过共同的电机变量合并求解。
4. 解有界最小二乘问题，限制动作变化。反馈变差时回到较好的姿态并重新探测。确认三个球都到位后再保持 120 步复测。`policy.stderr` 依次记录选镜、可见颜色、试动、补拍、修正及停止原因。若仍少一颗球，剩下两颗无法确定绕连线的转动，策略可主动停止。

## 假设和边界

相机固定，已知投影内参。使用无颜色漂移的 KX RGB 通道，三个非共线球各自同色且颜色与环境不重复，半径在 55 至 120 毫米。仿真提供射线距离和物理遮挡，未模拟透明材质、光照噪声、镜头畸变或高速运动模糊。执行器接受位置目标，算法依赖试动后近似稳定。已测试六路电机，其他三至八路接口只具备适配能力。试动没有全路径避障保证。多视角选择只切换固定镜头，尚不能自主移动摄像机。

## 验证

```sh
python3 sim/robot/tests/pose_control_test.py ./build/kx
python3 sim/robot/tests/evaluate_pose.py inspection --start 123700 --count 60 --out "$work/linear"
python3 sim/robot/tests/evaluate_pose.py unseen --start 123700 --count 60 --out "$work/elbow"
python3 sim/robot/tests/evaluate_pose.py shutters --start 124500 --count 30 --out "$work/masks"
```

每个种子进行五次独立操作并重演决策、输入和物理结果。`summary.json` 的 `passed` 要求完整结束且达到场景目标，`physical` 只看引擎终态。`any_single` 是事后在三种单镜头中逐例挑选最有利的一台。该数字不是事先能保证的结果。`results.jsonl` 保留失败种子、停止码、客观误差和原始数据摘要。脚本运行成功表示记录可复算。
