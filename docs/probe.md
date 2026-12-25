# 机械臂和龙门吊怎样试动

## 复用一次标定

在仓库根目录构建 `make robot` 后执行。第一个会话在原预设上学习。第二个和第三个会话面对同一个新目标，只有第三个能读到上次标定。第四个还反转了两台电机。每个会话有独立的物理验收。

```sh
work=$(mktemp -d build/reach.XXXXXX)
python3 tools/robot_use.py arm '把末端移到目标' --seed 71 --out "$work/first"
python3 - "$work" <<'PY'
from pathlib import Path
import json,sys
directory = Path(sys.argv[1])
world = json.loads(Path("sim/robot/scenes/arm.json").read_text())
world["name"] = "other"
world["goal"]["point"] = [-1.78, 1.42, 0]
(directory/"new.json").write_text(json.dumps(world))
for drive in world["drives"][:2]:
    drive["axis"] = [0, 0, -1]
(directory/"reverse.json").write_text(json.dumps(world))
PY
python3 tools/robot_use.py "$work/new.json" 'reach the target' --seed 71 --out "$work/cold"
python3 tools/robot_use.py "$work/new.json" 'reach the target' --seed 71 --learn-from "$work/first" --out "$work/reuse"
python3 tools/robot_use.py "$work/reverse.json" 'reach the target' --seed 71 --learn-from "$work/first" --out "$work/reverse"
python3 tools/robot_use_verify.py "$work/reverse"
cat "$work/reverse/round-01/policy.stderr"
```

| 场景 | 仿真步数 | 末端三维误差 | 连续达标步数 |
| --- | ---: | ---: | ---: |
| 首次学习 | 1,100 | 4.52 mm | 230 |
| 新目标，从零试动 | 1,300 | 2.30 mm | 248 |
| 同一新目标，复用标定 | 500 | 4.58 mm | 236 |
| 同一新目标，电机反接后重学 | 1,300 | 3.21 mm | 227 |

每秒 120 步。复用节约的是模拟动作时间。物理复核、进程启动和求解也需要实际时间。上例中复用的最终误差略大，四次都满足原有 100 mm、0.07 m/s、连续 18 步的阈值。更多数据见[换机实验](probe-evaluation.md)。

## 观测与拟合

[运行器](../tools/robot_use.py)按任务目标安装基站，保留原模型的目标点和容差。测距标签在末端连杆原点。基站位于目标左右、上下各 2 m，同一基线有四对读数，使用与其他量程传感器相同的噪声和掉点机制。对同一轴，两端距离平方之差除以 8 就是标签相对于目标在该轴的偏差。每轴取有效对的中位数。所有读数缺失时只短暂等待，未恢复就停止。测距没有遮挡模型，只测平面偏差。三维位置、速度、姿态与连续保持时间由独立仿真验收。

[控制器](../sim/robot/examples/probe_policy.py)不读取场景，按名字排序两路电机以定义样本的列顺序。第一次分别试转 ±0.45 rad，通过编码器和测距记录实际转角和位移。对两种关节顺序及四种极性组合，按平面串联转动拟合两段未知的连杆向量。用残差选模型，在关节限位内搜索目标姿态并局部细化。执行后继续观测，有偏差时把新样本纳入拟合。这里只支持共面两转轴机构，不能据此保证其他结构的可达性、避障或接触安全。

`--learn-from` 只接收通过完整复核的成功机械臂会话。运行器提取已验证的角度和位移样本，把它们复制进新会话的 `job.json`。策略用一次小幅不对称试动，检查预测位移与观测能否在 22 mm 内吻合。预测不符或实际定位偏差超出 24 mm 时，`discard` 事件记录偏差，随后从头拟合。末端仍偏离平面目标超过 40 mm 会报 `out_of_reach`。新记录可独立复演。需要查明经验来源时，应同时保留并比对原会话。文件重放能检查一致性，不能证明记录者身份。

## 先测障再搬运

```sh
python3 tools/robot_use.py gantry '把工件放到目标' --seed 71 --out "$work/lift"
python3 tools/robot_use_verify.py "$work/lift"
```

龙门吊同时测量吸盘和包裹，两者各 16 路量程。先逐个试动直线电机，判断轴向和符号。沿空载路径以不超过约 12 cm 的间隔用向下射线测量高度。取测得的高度差加 13 cm 作为提升量，返回包裹上方下降，吸盘必须真实接触才能吸附。控制器确认吸附及包裹上升，搬运、对齐、降低并释放后，再检测是否脱离和落稳。`survey`、`coupled`、`lift`、`release` 和 `delivered` 都保存在同一轮的 `policy.stderr`。

该流程假设两条正交滑轨位于竖直平面，吸盘下方有深度测量，起终点在同一地面附近。过窄的障碍物可能落在测点之间。吸盘以接触后的可释放固定关节建模，无法代表真空泄漏或柔性密封。所有命令只用于 KX 仿真。
