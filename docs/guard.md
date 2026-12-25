# 先试提，再搬运

在[示范摆放](arrange.md)工位，四件物体的尺寸和颜色能从相机看到，载荷和摩擦却很难从外观判断。让双指龙门机先在站板正上方试提 20 mm。滑落时放下再加力，无法夹稳就撤离。需要恢复工位时，Agent 会按相反顺序把已经搬过的工件送回原站。

## 在本地运行

先执行 `k install --locked` 和 `make robot`。以下示范把四件工件按教学图对指定的次序摆放。目标模型供引擎验收。控制器收到图像示范、测距、关节与接触传感器数据。

```sh
work=$(mktemp -d build/grip.XXXXXX)
python3 tools/robot_teach_arrange.py teach --by x --ranks 1 0 3 2 --out "$work/lesson"
python3 tools/robot_teach_arrange.py world --paint --seed 35 --by x --ranks 1 0 3 2 \
  --friction 1.15 1.15 1.15 1.15 --mass-kg 2.15 .42 1.9 .59 --out "$work/cell.json"
python3 tools/robot_use.py "$work/cell.json" '先试提再按示范摆放工件' \
  --seed 35 --demonstration "$work/lesson" --out "$work/run"
python3 tools/robot_use_verify.py "$work/run" --demonstration "$work/lesson"
```

换一个 13 kg 的工件，观察第五次搬运受阻时会怎样。该例预期任务退出码为 3，核验程序应能重现失败。

```sh
python3 tools/robot_teach_arrange.py world --paint --seed 35 --by x --ranks 1 0 3 2 \
  --friction 1.15 1.15 1.15 1.15 --mass-kg 2.15 .42 1.9 13 --out "$work/heavy.json"
python3 tools/robot_use.py "$work/heavy.json" '先试提再按示范摆放工件，超限则复原' \
  --seed 35 --demonstration "$work/lesson" --out "$work/restore" || test "$?" = 3
python3 tools/robot_use_verify.py "$work/restore" --demonstration "$work/lesson"
```

在输出的 `rounds[0].guard` 中查看试提记录 `probes`、状态 `status`、停机 `clean_stop` 和可选的 `recovery.restored`。复原也要重新观察、试提、搬回和释放。若送回途中仍遇阻，检查最后一段审计。任务中断时总结果 `success` 保持为假。

## 如何判断夹稳

- 夹爪从每指 4.5 N 的驱动上限开始，比较掌心到工件表面的测距变化，结合升降轴空载和带载时的反力。每次失败都回到原站重试，可用的更高档位有 8、10.5、14 和 22 N。驱动设定与接触冲击是不同的量。
- 独立审计以每秒 120 步重算。试提限制水平漂移 10 mm、抬升 30 mm，要求正式搬运前有至少 5 mm 离台间隙并保持稳定至少 6 步。最终需所有工件连续满足目标至少 60 步。
- 本工位用单指连续 12 步平均接触力评估持续挤压。质量不超过 0.65 kg 的限值为 12 N，较重的为 25 N。评测器知道质量。瞬间峰值另计。这些数值只用于该仿真实验，不能用作硬件额定值或真机安全标准。

## 四种策略与停止后的恢复

固定程序后，对 10 个未用于调试的布局各生成轻件、混合载荷、首件超重和中途超重四种版本。每种方法运行同一批 40 个工位，测距噪声 ±2 mm，掉点率 5%。下表取自配套实验包 `study/summary.json`。

| 策略 | 引擎完成摆放 | 符合试提与力约束的完成 | 在正确工件处按要求停止 | 违反审计的回合 |
| --- | ---: | ---: | ---: | ---: |
| 反馈调力 | 20 | 20 | 20 | 0 |
| 固定 4.5 N | 10 | 10 | 11 | 0 |
| 固定 22 N | 20 | 0 | 10 | 30 |

旧版直接搬运也能达到 20 次原生目标，但缺少低位试提，31 个回合出现持续挤压超限。反馈调力完成 117 次搬运和 262 次试提。在 10 个中途超重的例子中再启用复原，停止前的动作、传感器输入和审计与原回合一致。额外 21 次搬运后 10 个工位全部回到原站位。10 次摆放仍计失败。

## 用反馈校准闭爪速度

`tools/robot_tune_guard.py` 在标注的工位上分别试跑每种速度。仅考虑完成所有可搬任务并在指定超重件处正确停机的候选，再依次按最坏瞬时接触力、最坏持续力、总步数选取。`apply` 会重算校准结果，只降低两指的速度上限，写入新文件。默认模型保持原速。

```sh
python3 tools/robot_tune_guard.py fit --demonstration "$work/lesson" --seed 35 \
  --complete "$work/cell.json" --refuse "$work/heavy.json" part3 --out "$work/cal"
python3 tools/robot_tune_guard.py verify "$work/cal" --demonstration "$work/lesson"
python3 tools/robot_tune_guard.py apply "$work/cal" "$work/cell.json" --out "$work/tuned.json"
```

配套实验用另一组四个校准工位选择了 0.08 m/s。在相同生成器的 40 个新工位上对照原限速 0.20 m/s。两组分别完成 20 次、正确拒绝 20 次、实际搬运 115 次。最大瞬时接触力从 67.33 降至 28.44 N，超过 25 N 的接触段从 92/135 降至 4/135。最大 12 步均值从 22.13 降至 22.11 N。36 个工位的峰值下降，另 4 个首件超重工位上升，最大增幅约 9%。固定等待时间掩盖了较慢的接近速度，首触延后约 81 至 86 步。

这些结果来自同一类夹具、工件和相机配置。换成柔性工件、不同夹具或真实硬件需要重新验证。参见[与 Voyager 的对照](voyager-robot.md)。
