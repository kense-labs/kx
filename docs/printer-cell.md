# 从打印舱取出歪斜的工件

[控制器](../sim/robot/examples/printer_cell.py)通过 KX 的本地管道操纵舱门、龙门机构、转腕和两根手指。目标是把斜台上的长方体夹起，在空中扶正，送出舱门，直立放到托盘上并关门。工件有独立质量和碰撞体，搬运过程中仅靠接触和摩擦支撑。物理引擎不为它创建吸附、焊接或跟随约束。

## 运行和复查

先在仓库根目录执行 `k install --locked` 和 `make robot`。第一行重放内置动作，加 `--view` 可打开 GPU 画面。接下来的动作由控制器根据新的测量生成。

```sh
./build/kx robot demo printer_cell --require-held
out=$(mktemp -d build/cell.XXXXXX)
python3 sim/robot/examples/printer_cell.py --seed 42 --noise-mm 2 --dropout .05 --out "$out/run"
./build/kx robot run "$out/run/model.json" --script "$out/run/actions.jsonl" \
  --sensors-only --seed 42 --noise-mm 2 --dropout .05 > "$out/check.jsonl"
cmp "$out/check.jsonl" "$out/run/observations.jsonl"
./build/kx robot run "$out/run/model.json" --script "$out/run/actions.jsonl" \
  --require-held > "$out/audit.jsonl"
cmp "$out/audit.jsonl" "$out/run/audit.jsonl"
```

省略 `--seed` 使用原始布局和测距种子 0。这个示例脚本的默认误差上限为 2 毫米，掉点概率为 5%。KX 命令行本身默认无噪声。相同构建、同一主机上的两份 `cmp` 比较应无差异。

## 控制器看到了什么

- 开门后检查电机编码器和穿过门洞的斜向光束。门未到位、测得距离不符或连续丢失时停止。关门前再次检查。单束光线只能检测与它相交的障碍物。
- 顶部传感器产生 64×48 的无标签距离图。按相机标定反投影，拟合斜面，再依据已知工件尺寸和支承高度推算夹取位姿。下降后由掌心测距复核间隙。每段搬运结束时检查两指接触和法向载荷。[测量与抓取方法](righting.md)
- `--sensors-only` 隐藏刚体状态、命中名称、物体编号、相机外参和评分。物理引擎在每个 120 Hz 时间步检查任务。控制器退出后，[评估程序](../sim/robot/examples/sensor_session.py)独立重建世界并回放。测试还只用已保存的传感器流重新运行控制器，逐条核对它发出的动作。

## 默认布局实测

| 通过时刻，单位为仿真步 | 验收事件 |
| ---: | --- |
| 184 | 滑门全开并停稳 |
| 902 | 工件同时接触双指和斜台，保持原倾角 |
| 1084 | 工件抬起时仍保持斜姿和双指接触 |
| 1316 | 工件在两指间恢复竖直 |
| 1644 | 夹持工件直立通过门洞 |
| 2223 | 工件在托盘上保持直立 |
| 2681 | 门回到关闭位置 |
| 2771 | 放置和关门的条件同时连续满足 90 步 |

本机原始布局工件倾斜约 34.38°。第 1206 步只接触两指，角误差约 34.30°。第 1446 步仍只接触两指，角误差约 0.62°。第 2874 步结束时只接触托盘，位置误差 1.65 毫米，角误差 0.119°。验收门限分别是 55 毫米、0.08 弧度、0.04 米每秒及 0.1 弧度每秒。回放过程中即使工件已经到达托盘，漏掉关门动作也不能通过。

## 对照试验

```sh
python3 sim/robot/examples/evaluate_grasp.py printer_cell --episodes 120 --seed 0
python3 sim/robot/examples/evaluate_grasp.py righting --episodes 120 --seed 0
python3 sim/robot/examples/evaluate_grasp.py gripper --episodes 120 --seed 0
python3 sim/robot/tests/printer_cell_test.py ./build/kx
```

每个种子生成一个新世界。反馈策略和固定动作分别从相同初态开始。`results.json` 保留每次成败、最终误差和检查点记录，未全部通过时批处理退出码为 3。打印舱与斜台任务的倾角范围为 0.4 至 0.74 弧度，支承位置 X 在 −0.88 至 −0.82 米之间，工件 Z 在 ±0.13 米内。另一个[双指任务](gripper.md)测试绕竖直轴的旋转。可以用 `--dropout 1` 检查测距完全丢失时能否及时停止。

这个仿真从工件打印完成、打印头停放在侧面时开始。它假定工件形状、摩擦条件、支承面高度和相机安装已知，仅处理单轴倾斜。没有模拟挤出材料、软体指垫、真实相机成像或硬件控制。双指属于同一机械夹具。
