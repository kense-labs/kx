# 从八张按键板重新标定机械臂

[标定脚本](../sim/robot/examples/calibrate.py)让[按键控制器](panel.md)从空参数开始，学习电机目标与俯视相机中笔尖位置之间的关系。标定同一台机构后，可以在另一张面板上按键，或将学到的参数交给推片控制器。

## 复现仓库里的三份标定

在仓库根目录运行。每次指定一个新的输出目录，原始观测和回放也会保存在里面。省略 `--out` 时脚本在 `build/` 下创建临时目录，并在结果中返回路径。

```sh
make robot
python3 sim/robot/examples/calibrate.py --kx ./build/kx --out build/cal/base
for kind in plotter polar scara
do
  cmp "build/cal/base/$kind.json" "sim/robot/calibrations/$kind.json"
done
```

省略机型时，脚本分别训练三台机构。每台机构在 8 张布局不同的板上各按 5 个键。先按下、再抬起，每张板需通过 10 个阶段，最后保持目标位置。完成某一机型的全部训练后，脚本才会读取该机型的参考文件做逐字节比较。

| 机构 | 输出文件 | 本机复现的累计位置样本数 | 与参考文件逐字节比较 |
| --- | --- | ---: | --- |
| 直角坐标滑轨 | `plotter.json` | 53 | [一致](../sim/robot/calibrations/plotter.json) |
| 旋转伸缩臂 | `polar.json` | 54 | [一致](../sim/robot/calibrations/polar.json) |
| 双旋转关节臂 | `scara.json` | 56 | [一致](../sim/robot/calibrations/scara.json) |

默认机构种子为 `--rig 0`。此时任一文件不同都会使脚本以状态码 3 退出，生成的文件仍会保留。字节比较覆盖序列化后的浮点数，不保证其他平台、编译器或 Python 版本一定产生相同字节。查看 `summary.json` 中各机型的 `matches_reference`、`samples`、`sha256` 和各轮记录可以定位差异。

## 标定另一台机构并推片

`--rig` 控制机构参数，取值为 0 至 2147483647。它与决定布局的种子分开。使用非零值时仍从空参数学习，`matches_reference` 为 `null`。单独指定机型时，输出文件统一叫 `calibration.json`。

```sh
python3 sim/robot/examples/calibrate.py scara --rig 4 \
  --kx ./build/kx --out build/cal/scara

python3 tools/robot_task.py scara '先按红键，再把蓝色圆片推到绿色目标区，最后按金键' \
  --rig 4 --seed 42 --kx ./build/kx \
  --load build/cal/scara/calibration.json --out build/cal/push
```

这个例子中，标定累计获得 57 个位置样本。[推片任务](../tools/robot_task.py)使用相同机构和新布局，保持参数不变。本机实测 2194 个物理步通过 6 个阶段，回放一致，未触发[全程禁触](contact-pairs.md)。笔尖接触蓝片累计 517 步，未碰到紫片。以上是单个布局的结果。

更换机型或 `--rig` 后请重新标定。不同机构可能有相同的驱动名称和限位，但连杆长度、关节顺序或方向不同。参数文件不会自动识别所有这类变化。

## 每轮的输入和验收

1. 与[按键迁移实验](../sim/robot/tests/evaluate_panel.py)相同，依次使用布局种子 0 至 7。机构种子保持不变，测距噪声为 ±5 毫米，丢包率为 10%。每次重新创建物理场景。
2. [控制器](../sim/robot/examples/panel_policy.py)只接收按键顺序、上一轮标定参数与受限观测。它通过 [RGB-D 图像](rgbd.md)定位笔尖和按键，每个键最多修正 9 次，触觉用于确认按下与释放。首轮没有参考参数。
3. [传感器会话](../sim/robot/examples/sensor_session.py)用记录的动作在新进程中逐字节复核受限观测，再执行一次带 `--require-held` 的完整回放。训练程序检查所有阶段和误触时间后才保存本轮参数。下一轮只读取这个参数文件。

每个 `train-机型-种子/` 目录都包含场景 `model.json`、动作 `actions.jsonl`、受限观测 `observations.jsonl`、受限回放 `replay.jsonl`、完整回放 `audit.jsonl` 和参数 `memory.json`。最终文件与第 8 轮的 `memory.json` 内容相同。参数只描述驱动接口、累计样本数、回归权重与逆矩阵，不含键位或推片路线。
