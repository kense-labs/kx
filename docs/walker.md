# Walker 四足行走与停车

[Walker](../sim/robot/scenes/walker.json) 在水平地面上起身、沿世界坐标 +X 方向行走 1.5 米，再以四足站姿停稳。一次演示为 1,140 个物理步，共 9.5 秒。使用 [KX Robot Use](robot.md) 的本地模拟器即可运行。

## 运行和回放

在仓库根目录执行以下命令。默认使用 CPU。可在 `demo` 命令中加入 `--view` 打开窗口，或使用 `--capture "$out/finish.png"` 保存终点截图。这两种显示方式都需要 GPU。

```sh
make robot
out=$(mktemp -d build/walker.XXXXXX)
./build/kx robot describe walker > "$out/model.json"
./build/kx robot demo walker --require-success --record "$out/actions.jsonl" > "$out/observations.jsonl"
./build/kx robot run "$out/model.json" --require-success --script "$out/actions.jsonl" > "$out/replay.jsonl"
cmp "$out/observations.jsonl" "$out/replay.jsonl"
python3 sim/robot/tests/walk_test.py ./build/kx
```

## 步态

每条腿有两个绕 Z 轴转动的伺服关节。长 0.315 米的大腿连接髋与膝，长 0.335 米的小腿连接膝与足心。半径 0.066 米的球形足垫固定在小腿上，无法独立转动。机身和全部腿部刚体均可自由运动，唯一的静态物体是地面。

[walk.py](../sim/robot/examples/walk.py) 用平面二连杆逆运动学把相对髋部的目标足心位置换算为八个关节角。伺服器有速度和扭矩上限，因此实际足迹由动力学和接触共同决定。脚在支撑期相对机身向后运动，通过地面摩擦推动机身前进。摆动期按余弦轨迹向前收脚，抬脚高度按正弦平方变化。

| 时段 | 控制方式 |
| --- | --- |
| 第 0 至 186 步 | 落地、逐步展开腿部、保持站姿 |
| 第 186 至 834 步 | 六个周期，每周期 108 步。左前与右后同相，右前与左后错开半周期。每条腿的目标支撑期占 62.5%，两组脚换步时有重叠 |
| 第 834 至 1,140 步 | 恢复并保持站姿，观察机身速度和足部接触 |

物理模拟以 120 Hz 运行，行走时每 6 步更新一次目标。下面的命令可以从角度计算重新生成内置的 [动作文件](../sim/robot/tasks/walker.jsonl)。修改步态参数后可直接运行新动作，检查落脚时刻和最终目标是否仍然满足。

```sh
python3 sim/robot/examples/walk.py > "$out/generated.jsonl"
cmp "$out/generated.jsonl" sim/robot/tasks/walker.jsonl
./build/kx robot run walker --script "$out/generated.jsonl" --require-success > "$out/trial.jsonl"
```

## 验收依据

[回归测试](../sim/robot/tests/walk_test.py) 在原始动作之间插入逐步观察，逐一比对原有采样时刻。每个行走步至少有两足触地，只有足垫可以接触地面。两组对角支撑需反复交替，持续至少 8 个物理步才计作一次。机身倾角必须低于 6°，横向偏差小于 0.12 米。目标是机身中心到 (1.5, 0.61, 0) 的距离不超过 0.09 米，且速度连续 120 步不超过 0.04 米每秒。测试还单独检查最后一秒四足持续接地、位置漂移小于 1 厘米、角速度小于 0.05 弧度每秒。

本机 Apple Silicon 的一次验收记录如下。切换机器或工具链后应重新运行验证。

| 指标 | 实测 |
| --- | --- |
| 最终机身中心 (x, y, z) | (1.49452, 0.60716, 0.01719) 米 |
| 到目标距离 | 0.01826 米 |
| 首次满足连续保持条件 | 第 1,023 步，结束时已连续保持 237 步 |
| 对角支撑次数 | 12 次 |
| 行走中机身最大倾角 | 2.60° |
| 最后一秒最大线速度 | 0.01443 米每秒 |
| 同一版本、同一机器回放 | 观测逐字节一致 |

作为对照，仅将四个足垫的摩擦系数从 0.9 改成 0，再播放同一组关节指令。机身最终仅前移约 0.13 毫米，未到达目标。这说明该场景依赖足地摩擦。当前步态按固定时间表运行，针对这台模型和平整地面调节，未包含坡面适应、受扰恢复或实机控制。
