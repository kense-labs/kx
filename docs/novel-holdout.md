# Swivel 三轴极坐标检测臂

[生成器](../sim/robot/examples/novel_holdout.py)构造一台回转、俯仰、伸缩串联的检测臂。底座绕竖轴回转，支架上的横轴驱动带配重的套筒，方形滑杆沿套筒伸缩。滑杆和偏置双镜筒组成一个刚体 `tool`。回转和俯仰会同时改变检测头的位置与朝向，伸缩只改变沿光轴的距离。三轴能达到的位姿受机构约束。

三个主动伺服的行程关于零点对称。种子决定机构尺寸、关节顺序与正负方向、镜筒布局和相机位置。三台相机 `v0`、`v1`、`v2` 固定在底座上，每台采集 128×96 深度图。模型所有刚体同色，参考图不含 RGB、分割标签或关节读数。

## 在同一台机器上制题

在仓库根目录执行以下命令。每次生成需使用新输出目录。

```sh
python3 tools/robot_station.py swivel --path 3 --seed 135200 --variant 0 --out build/swivel/source
python3 tools/robot_station.py swivel --path 3 --seed 135200 --variant 2 --out build/swivel/target
python3 tools/robot_teach_path.py --verify build/swivel/target
python3 sim/robot/examples/rewire.py build/swivel/target/model.json --seed 135200 --out build/swivel/wired.json
```

`machine(seed)` 只返回机构模型。`steps(seed, variant)` 返回三条各 360 步的伺服指令。机构和示范各用独立的局部随机数生成器。同一种子下，改变路线不会更改机器或相机。

| variant | 示范 | 用途 |
| --- | --- | --- |
| 0 | A → B → A | 首次操作和回到原站 |
| 1 | C → D → A | 最后一站与首次操作相同 |
| 2 | E → F → G | 三站均未出现在前两条路线 |

[物理制题工具](../tools/robot_teach_path.py)按 120 Hz 运行示范，在第 360、720、1080 步记录实际位姿和三视图。每站需连续 60 步满足位置误差不超过 0.03 m、转角误差不超过 0.08 rad、线速度不超过 0.05 m/s、角速度不超过 0.1 rad/s。重接线后仍使用原目标图和验收条件。`rewire.py` 输出的带符号端口表供独立核验使用，表中编号从 1 开始，负号表示方向反转。不要把端口表、示范指令或模型参数发给受测策略。

## 独立物理核验

```sh
python3 sim/robot/tests/novel_holdout_test.py ./build/kx
```

[测试](../sim/robot/tests/novel_holdout_test.py)覆盖种子 0 至 4 和 135200 至 135209。对 15 台机器各生成三条路线，原接线和重接线下的等效示范共 90 次均通过。每台机器都额外用原始 A → B → A 示范尝试 E → F → G，15 次均未通过第一站。

测试用极坐标正运动学复核关节运动，再把检测头外壳单独放到测得的位姿，按原视角计算投影。全景与外壳投影的同一像素均有深度、读数相差小于 1 mm 时，计为一个可见像素。检测不计长滑杆，并覆盖初始状态和每个示范站点。

本次测得，任一相机至少有 170 个检测头像素可见。每台机器七个不同目标之间的最小中心间距为 0.100538 m，最小相对转角为 0.139455 rad。示范各站最短连续达标 305 步。这些结果只验证所列种子下的物理可达性、投影与目标分离。测试未运行控制器，不能据此推断策略迁移成功率。

评估前冻结的生成器 SHA-256 为 `d322b216e92deb5c2fd6d6902db7a4fc649ea0966dd2871b778e42189ba3746f`。
