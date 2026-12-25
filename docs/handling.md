# 用测距和接触反馈取件、摆正

在仓库根目录运行下面任一命令。每次试验使用新的输出目录。默认测距噪声幅度为 2 毫米，掉点概率为 5%。

```sh
python3 tools/robot_use.py printer      '取出工件并关门' --seed 71 --out build/handled-printer
python3 tools/robot_use.py gripper      '摆正工件'       --seed 71 --out build/handled-block
python3 tools/robot_use.py righting     '摆正工件'       --seed 71 --out build/handled-lean
python3 tools/robot_use.py printer_cell '取出工件并关门' --seed 71 --out build/handled-cell
python3 tools/robot_use.py dual_arm     '取出工件并关门' --seed 71 --out build/handled-pair
```

也可使用英文指令 `orient the part` 和 `unload and close the door`。模型名供仿真器加载场景。统一入口隐藏场景名，控制器根据指令、关节名称与类型、测距和触觉通道选择操作。控制时只使用 `--sensors-only` 观测，策略不读取模型、目标分数或预录动作。

| 操作 | 传感与控制 |
| --- | --- |
| `vacuum_unload` | 检查门位和门口测距，移动探头从两处拟合圆柱中心，再测顶盖高度。配有触觉的吸盘先确认接触力。普通吸盘依靠实际吸附开关确认锁定，搬运中持续检查，释放后重新测量托盘上的顶盖。 |
| `square` | 从俯视深度图拟合长方形的中心与偏航角，转腕夹取，在空中回正后放入托盘。 |
| `upright` | 从顶面斜率估计工件倾角和底部位置，按斜角夹取，提起后转至直立。 |
| `gated_upright` | 先开门，核对编码器与光路，完成扶正搬运，复查通道后关门。 |
| `inspected_upright` | 夹持时比较掌心两侧间距。出现明显不对称时伸出副臂，扫描底面、修正姿态，再次扫描验证并折回副臂。 |

双指搬运在各阶段检查两侧的接触力及掌心间隙。测量不足、抓取失效或通道被挡时，控制器停止发出后续命令。停止可能发生在开门或提升后，仿真不自动复位。各操作依赖既有机构标定、已知托盘位置和支持的工件几何。自定义 JSON 场景即使通道名相同，也需符合这些条件。

## 视线被挡时

`inspected_upright` 保留原来的两个固定观察位置。对 `dual_arm` 或其带挡板的变体使用 `换视角检查工件并取出关门`，可让副臂根据测距图寻找位置，必要时用高分辨率复查。如何生成窄窗口、核对中间接触和重放两种策略见[主动观察](active-view.md)。

## 如何复核

`summary.json` 给出回放检查点、保持时长与成功状态。`round-01/policy.stderr` 中的 `handled` 记录测得的位置与角度、夹持力或吸盘证据。无触觉时 `touch_force_n` 为 `null`。受扰动时可通过 `side_scans` 查看复查次数。验收由独立的 `--require-held` 物理回放完成。

```sh
python3 tools/robot_use_decisions.py build/handled-pair
python3 sim/robot/tests/handling_test.py ./build/kx
```

第一条命令用保存的传感观测重做决策并比对动作和事件。第二条测试五种预设、变更工件位置或姿态、取消双臂扰动、全部测距缺失和通道遮挡。它还核对传感器回放逐字节一致、触觉吸盘与原入口动作一致，以及所有正常试验的托盘接触和终态保持。
