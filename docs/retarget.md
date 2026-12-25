# 换过接线的机器能用上一次的经验吗？

一次成功的操作留下两类信息。第一类是每个控制口正反试动时，机器在相机里怎样变化。第二类是对准已知目标时，控制器最终使用了哪些归一化指令。KX 可以从已复核的仿真会话中提取这两类记录。在下一次操作中，控制器先检查机位和响应，再决定复用哪些动作。

若三个目标全部改变，见[拟合视觉运动与局部检查](fit-motion.md)。普通 `--learn-from` 仍执行完整正反试动。加上 `--fit-motion` 可在匹配可靠时省去一侧试动，并用父记录的摘要核对完整来源。

## 给五轴分度台换线

在 KX 根目录准备 K 0.9.0、Make、CMake、本机 C/C++ 编译器和 Python 3.9 或更高版本。首次安装依赖可能需要联网。以下程序只操作模拟器。

```sh
k install --locked
make robot
work=$(mktemp -d build/rewire.XXXXXX)
python3 tools/robot_station.py indexer --path 3 --seed 134100 --out "$work/task"
python3 tools/robot_teach_path.py --verify "$work/task"
k task use -- "$work/task/model.json" '按示范依次对齐工具' \
  --reference "$work/task/reference.json" --seed 134100 --out "$work/source"
python3 tools/robot_use_verify.py "$work/source"
```

`indexer` 是[五轴翻转分度台](variable-holdout.md)。执行 A → B → A 后，在新文件中交换驱动端口并改变极性。机械结构和物理验收目标保持不变，参考图沿用原任务。这个操作只适用于带对称限位的主动位置伺服器。

```sh
python3 sim/robot/examples/rewire.py "$work/task/model.json" \
  --seed 134100 --out "$work/rewired.json"
python3 tools/robot_use.py "$work/rewired.json" 'follow the depth path' \
  --seed 135100 --reference "$work/task/reference.json" \
  --learn-from "$work/source" --out "$work/transfer"
python3 tools/robot_use_verify.py "$work/transfer" --learn-from "$work/source"
```

[换线程序](../sim/robot/examples/rewire.py)给评测人员输出正确答案 `new_to_old`。不要将它传入控制器。这个案例的答案是 `[1,3,5,2,-4]`。从新接口依次观察，第一路连接原第一路，第二路连原第三路，第三路连原第五路，第四路连原第二路，最后一路连原第四路且极性相反。编号从 1 开始。用 `rounds[0].experience.mapping` 查看控制器实际推断的对应关系。端口的行程和单位由[适配器](../tools/robot_port.py)处理，策略不知道关节名称、类型和量程。

## 换两个新目标

再生成一条 C → D → A 路线。两条路线使用相同的机械结构、接线变化和传感器配置。仅最后一站回到旧目标。`stamp` 和 `rail` 是[四轴印章台与七轴轨道臂](variable-rigs.md)，也支持以下两条路线。

```sh
python3 tools/robot_station.py indexer --path 3 --seed 134100 --variant 1 --out "$work/next"
python3 tools/robot_teach_path.py --verify "$work/next"
python3 sim/robot/examples/rewire.py "$work/next/model.json" \
  --seed 134100 --out "$work/changed.json"
python3 tools/robot_use.py "$work/changed.json" '按示范依次对齐工具' \
  --seed 135100 --reference "$work/next/reference.json" --out "$work/alternate"
python3 tools/robot_use.py "$work/changed.json" '按示范依次对齐工具' \
  --seed 135100 --reference "$work/next/reference.json" \
  --learn-from "$work/source" --out "$work/adapted"
python3 tools/robot_use_verify.py "$work/adapted" --learn-from "$work/source"
```

`rounds[0].route` 给出起始动作的来源。`predict` 用本次试动估计新目标的初始指令，`transfer` 使用先前会话中已达成的目标和重新对应的端口，`recall` 使用本次会话里已经到达的目标。全部都要靠实时图像纠偏，最后再通过[逐站物理检查](sequence.md)。`--no-reuse` 会关闭站间复用，不能和 `--learn-from` 一起使用。比较跨回合经验的开销时，只去掉 `--learn-from` 即可。

## 如何决定是否复用

1. [独立复核器](../tools/robot_use_verify.py)检查旧任务的决策、输入、回放和物理验收。在它自己的临时副本中，提取中位图、各端口正反试动的深度图、历史参考图以及控制器实际确认时的归一化指令。每像素用 16 位无符号整数保存毫米数，65535 表示失测，65534 为最大记录值。示范电机指令、模型几何、物理坐标和判分均不进入这份经验。
2. [视觉匹配](../sim/robot/examples/depth_memory.py)要求端口数相同。机器在中位时，实时画面必须与历史画面匹配。每一视角至少有 24 个共同测距点，且共同点数不低于两图各自有效点数较大者的 78%。误差按每点 80 毫米截断，取最差 256 点的平均值，点数不足就取全部。中位阈值是 8 毫米。
3. 每个活动端口先分别给出 +0.19、−0.19 的归一化指令，各等待 90 个物理步。按历史试动时观察到的视角，对所有候选端口的正向和反向分别比对。最好的候选误差不得超过 11 毫米，要比第二名至少好 1 毫米。不同活动端口不能指向同一个旧端口。无法判断时，记录 `discard`，返回中位重新试动。
4. 对[目标深度图](sequence.md)的匹配另有 4 毫米阈值。在此范围内，有四个或以上共同测距点相差超过 5 mm 时，先寻找其他更可靠的候选，必要时试动来[区分两种姿态](fit-motion.md)。当前回合到过的姿态优先。取回旧指令后，按新的顺序和极性转换，再看实时图像。精确对齐结果由模拟器检查。

`--learn-from` 可以在[单站纯深度任务](geometry.md)和多站任务之间复用。源记录必须成功，含三个初始视角和至少两个视角的完整正反探测。若首站就在起点，可以使用后续站点从中位开始的完整试动。遇到缺少完整试动的源记录，请保留错误并在新目录从中位运行。指定经验时不能强制 `--view`。两关节测距机械臂另有[独立的经验格式](probe.md)。

只对新会话执行 `robot_use_verify.py` 能检查所录入的经验、策略和动作是否相互一致。要核对来源，在复核命令中再加 `--learn-from 原会话目录`，程序会独立重做一次源任务复核并比对提取结果。检查 `experience_identical`。源目录与被核对目录必须不同，指向同一目录的别名也会被拒绝。多次传递时，每一对父子分别执行。该机制无法认证外部文件来源，工作区也不提供进程隔离。

## 驱动失去响应

用 `--hold 1 10308 450` 可以让这个示例的第一路驱动从第 10308 步结束起，沿用上次的实际设定值 450 步。这个时刻取自上面五轴分度台在换线后、不使用旧回合经验时确认 B 的时刻。换模型或传感器种子，需要先运行无冻结的对应条件，读取 `arrivals[1].tick`。例如下面设置长期冻结并复核一次失败。

```sh
python3 sim/robot/examples/rewire.py "$work/task/model.json" \
  --seed 134100 --hold 1 10308 60000 --out "$work/held.json"
python3 tools/robot_use.py "$work/held.json" 'follow the depth path' \
  --seed 135100 --reference "$work/task/reference.json" --out "$work/held" || test "$?" -eq 3
python3 tools/robot_use_verify.py "$work/held"
```

[引擎](robot.zh-CN.md)仍按 120 Hz 积分，关节受力、延迟队列和请求继续更新。默认的自适应模式和固定三视角模式（`--view all`）在粗尺度试动时都会比较正负两个方向。强制单视角时不执行此项检查。共同有效且变化超过 5 毫米的像素少于 4 个，就用三台相机各方向再等 225 步后复测。仍无足够响应则记录 `no_visible_response`，停止发新动作。`responses` 里有对应端口、物理时刻和像素数。看不到运动可能与遮挡、机械限位、控制延迟或关节失动有关。传感器完全无读数时记录 `no_depth`。阈值针对当前的 2 毫米噪声和 5% 丢测条件，无法保证检测所有异常。停止发动作也没有执行真实硬件急停。

## 完整实验

从根目录执行 `python3 sim/robot/tests/evaluate_retarget.py --jobs 4 --out "$work/batch"`。使用 `--keep-first` 额外保留各机型第一个种子的七个完整会话，需数 GB 空间。[评测](../sim/robot/tests/evaluate_retarget.py)使用每种机型各 10 个种子，含原接线、换线后同路线、换线后变更路线、两种冻结时长。比较开销时只统计两侧都成功的配对。传感器种子在旧任务与新任务间相差 1000。每次复用都重新复核源会话，这一部分计算不计入仿真步数。

同一条电机控制记录若按物理单位重放，可能因轴类型和限位变化而直接被拒绝。另一个对照把原策略的归一化命令按新量程转换，确保有效输入下也能测量偏差。两个结果分别记录。测试范围限于固定机位的视觉位姿任务，不包含加工、抓取力、碰撞路径规划或实物验证。
