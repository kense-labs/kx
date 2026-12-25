# 让机器人自己辨认电机和机构

先让一台双关节臂按一次红键。随后换桌面、改变任务、给电机重新编号，并把三个驱动方向全部反转。第二次操作只带上第一次测量的编码器和笔尖位置。机器要自己找出哪个电机负责按压，再验证旧经验是否仍可用。

## 运行一次

在源码根目录执行。需要 K、Python 3.9 或更新版本，以及[构建环境](robot.zh-CN.md)。

```sh
k install --locked
make robot
work=$(mktemp -d build/discovery.XXXXXX)
task='先按红键，再把蓝色圆片推到绿色目标区，最后按金键'
python3 tools/robot_task.py scara '按红键' --discover --seed 3 --out "$work/start"
python3 tools/robot_task.py scara "$task" --seed 43 --wiring 7 --post returning \
  --load "$work/start/experience.json" --out "$work/reuse"
python3 tools/robot_decisions.py "$work/reuse"
./build/kx robot run "$work/reuse/model.json" --script "$work/reuse/actions.jsonl" \
  --require-held --studio --view
```

最后的 3D 回放需要图形设备。前面三次 Python 调用可以无窗口运行。每轮指定新目录。上例在 macOS arm64 上的第二轮于第 775 步准备就绪，通过 6 个阶段，最终在原位保持 148 步。两次任务不同。比较准备耗时，请用下方成对测试。

| 参数 | 作用 |
|---|---|
| `plotter`、[`skew`](skew.md)、`polar`、[`compass`](compass.md)、[`scara`](panel.md) | 选择正交滑台、斜交滑台、旋转伸缩臂、直滑台摆臂或双转臂。选择只用于建立物理世界 |
| `--discover` | 打乱驱动编号并从测量辨认运动。`skew` 和 `compass` 在没有输入标定时默认启用。其他三种桌面机构仍可直接用[既有标定](route.md) |
| `--seed`、`--rig` | 分别决定布局、测量噪声与编号置换，以及机构参数。不同种子可能产生相同置换 |
| `--wiring` | 0 至 7 的位掩码。打乱编号前，按位反转两个定位驱动和按压驱动的物理轴及限位。非零只适用于辨认模式的桌面 |
| `--load` | 识别 `experience.json` 的格式后自动启用辨认。也支持原有冻结标定，二者的数据结构和使用方式不同 |
| `--post returning` | 推送中工件受到工具接触后，立柱移动并再次变向。[避障控制](watch.md)持续检查局部图像 |
| `belt_cell` | 配合 `--discover` 和[分拣指令](belt-policy.md)使用同一入口。单推杆由专用控制逻辑估算出杆时机，不加载或生成桌面经验 |

## 策略怎么知道机器会怎样运动

[任务工具](../tools/robot_task.py)把[有限的指令语法](instructions.md)转为按键、推片或分拣操作。策略收到符号程序和 `episode` 的观测。桌面上的三个驱动名为 `j0`、`j1`、`j2`，相机名为 `cam`。可见信息包括关节类型、限位、编码器、速度、接触反馈和带内参的 RGB-D。机型、连杆长度、连接顺序、轴方向、随机种子、物体真值和完成评分不传给策略。

1. [辨认程序](../sim/robot/examples/identify.py)在零位静置，扫描 128×96 的深度和颜色，找青色工具标记。各驱动单独试动，最大为 0.085 米或弧度。标记在平面内移动不足 25 毫米且深度增加超过 45 毫米的唯一轴作为按压轴。轴不明确、工具接触或读数不收敛都会停机。
2. 冷启动使用零位、两个定位轴的小步响应及八个更远的位置，共 11 对编码器与平面位置样本。传感器能看出关节类型，但同样的直线轴和旋转轴可能有不同顺序。程序枚举关节顺序与旋转符号，用复数表示平面向量。直线位移沿未知向量累加，旋转会同时改变下游向量方向。每个候选用最小二乘拟合，取视觉残差最小者，均方根误差超过 12 毫米就停止。
3. 有旧经验时，先尝试交换两个轴及反转符号。根据当前零位和小步响应筛选映射，要求最大偏差不超过 22 毫米。候选还要到两个独立位置验证。预测与相机测量相差超过 26 毫米、达不到验证点或丢失标记时，拒绝旧经验并重新测量。新模型也必须通过独立验证。回到原点时再核对一次位置。
4. [控制程序](../sim/robot/examples/work_policy.py)把已辨认的接口交给路径规划与接触控制。真实运动由 KX 的关节、刚体与接触求解器计算。工具误碰、阶段先后、圆片落位、回零保持由引擎事后独立检查。几何分离时的误报修正见[组合碰撞体](separation.md)。

## 看记录

- `summary.json` 的 `success` 是物理验收结果，`policy_stop` 是策略自行停止的原因。分别查看 `safety.violation_at`、`passed`、`goal.held` 和 `replay_identical`。成功且策略没有报停的桌面任务才会通过任务工具导出经验。
- `identification.ready_at` 是回零并通过验证的仿真步数，除以 120 得到仿真秒数。`reused`、`discarded` 分别记录沿用与拒绝。`validation_m` 是位置预测相对相机测量的误差，可能含被拒绝的尝试。具体过程在 `policy.stderr`。
- `experience.json` 只含版本、定位轴类型和测量样本。`prior.json` 保存本轮输入的原始字节。没有物体布局、动作或得分。`robot_decisions.py` 可[仅凭观测重算决策](decisions.md)，再对照动作、退出信号、日志和可选经验。执行策略仍需信任本地代码，观测过滤不提供操作系统隔离。

## 成对实验

```sh
run=$(mktemp -d build/compare.XXXXXX)
python3 sim/robot/tests/evaluate_discovery.py cold --seed 31000 --rig 6100 \
  --episodes 80 --jobs 6 --out "$run/cold"
python3 sim/robot/tests/evaluate_discovery.py twins --seed 31500 --rig 6500 \
  --episodes 40 --jobs 6 --out "$run/twins"
python3 sim/robot/tests/evaluate_discovery.py transfer --seed 31800 --rig 6800 \
  --episodes 32 --jobs 6 --out "$run/transfer"
```

[实验程序](../sim/robot/tests/evaluate_discovery.py)按机构分别计轮数，默认保留每个条件的首轮完整记录和每轮的摘要。`--keep` 会占用更多磁盘。默认深度噪声 ±5 毫米，掉点率 10%。策略退出后才对比两次验证位置与引擎内实际的笔尖平面坐标。

| 实验 | 变化与对照 |
|---|---|
| `cold` | 五种机构各 80 轮，轮换八种指令与八个接线掩码。立柱两次移动 |
| `twins` | 四种有对称行程的机构各 40 对，只反转一个驱动。检查两份导出模型的差异、首帧颜色和深度。互换动作后再次验收 |
| `transfer` | 五种机构各 32 组。先按红键，再换任务和布局并反转三轴。同一目标场景分别重新辨认和带经验辨认。另用同关节类型的不同机构测试旧经验失效 |

机构名称被隐藏，机构所属的范围仍然已知。实验假定从零位开始，工具下方有空间，两个定位关节构成平面串联链，且相机、颜色、工件形状和按压行程符合任务约定。没有对自由语言、未知外观、任意机械结构或实机安全作出保证。
