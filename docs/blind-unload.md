# 用无标签深度图完成打印舱取件

[blind_unload.py](../sim/robot/examples/blind_unload.py) 在本地 KX [打印舱](printer.md) 上运行。控制器只能读取轴编码器、吸附状态、测距、无标签深度图和吸盘触觉。工件的真实位置、刚体状态、物体命中标签、相机外参、检查点和任务得分都不在控制输入里。实验只涉及仿真。

## 复现

在仓库根目录执行。默认种子为 42，测距噪声在 ±2 毫米内均匀分布，掉点概率为 5%。单次实验和批量实验均可在无图形设备的环境运行。

```sh
make robot
python3 sim/robot/examples/blind_unload.py --kx ./build/kx
python3 sim/robot/examples/blind_unload.py --kx ./build/kx --episodes 40 --seed 42
python3 sim/robot/tests/blind_unload_test.py ./build/kx
```

每轮实验从起始种子递增 1。评估器以该轮种子建立 Python 随机数生成器，依次抽取 X 方向 ±0.14 m、Z 方向 ±0.10 m 的均匀偏移，并把同一整数传给 KX 作为测距噪声种子。可用 `--dx` 和 `--dz` 指定各自的偏移。要手动重放一轮，可先指定一个新目录。

```sh
out=$(mktemp -d build/print-check.XXXXXX)
python3 sim/robot/examples/blind_unload.py --kx ./build/kx --out "$out/run" \
    --seed 42 --noise-mm 2 --dropout 0.05 --dx 0.12 --dz -0.07
case_dir="$out/run/42"
./build/kx robot run "$case_dir/model.json" --sensors-only --noise-mm 2 --dropout 0.05 \
    --seed 42 --script "$case_dir/actions.jsonl" > "$out/replayed.jsonl"
cmp "$case_dir/sensors.jsonl" "$out/replayed.jsonl"
./build/kx robot run "$case_dir/model.json" --script "$case_dir/actions.jsonl" \
    --require-held > "$out/scored.jsonl"
```

有图形设备时，可给示例添加 `--capture` 保存评分回放的最后一帧，或在最后一条命令加 `--view` 观看动作。省略 `--out` 时，程序自动创建 `build/blind.*`。批次根目录保存 `summary.json`，每个种子的子目录保存模型、动作、原始传感器观测、传感器回放、完整评分回放和固定动作对照。实体遮挡实验跳过固定动作对照。

## 控制器如何决定动作

1. **确认门状态。** 闭门测距应在标定值 0.215 m 附近。丢点和未命中都返回 `null`。同一时刻重复请求同一像素不会得到新测量，因此闭门重试先推进两步。开门后检查行程编码器是否超过 1.945 m，再跨四个采样时刻检查门口是否报告障碍。
2. **从两个侧视位置估算圆心。** 探头沿 +Z 测量，图像向右对应 −X。用 `inspect` 的实测位移加上导轨零点 −1.48 m 推算相机 X，镜头 Z 固定为 −0.747 m。分别在 0.40 m 和 0.56 m 行程拍摄 63×31 深度图。利用视场角和宽高比把射线距离换成光轴深度，取中央五行每列的中位数并拟合圆心和半径。有效列少于 9、轮廓残差过大或两次圆心相差达到 12 毫米时停止。
3. **检查顶盖再接触。** 吸盘零点为 X=1 m、Z=0 m。根据两次定位的均值移动横梁，待摆动衰减后采集 41×29 俯视图。中央 5×5 区域至少要有 16 个有效深度，且顶面平整、周边低于顶面。控制器先停在估计顶盖上方 12 毫米处，再逐步接近。只有吸盘触觉同时报告接触和正法向力时才开启吸附。
4. **搬运并复核。** 过门和到达托盘后额外停留，给悬挂负载留出减摆时间。搬运期间若中心测距丢失，控制器检查同一时刻的邻近像素。返回不足时停止发送后续动作，保留吸附命令。在标定的托盘中心 X=1 m、Z=0.35 m 上方，用平台与托盘等高的条件估算释放高度。松开并升起后再用顶视图核对顶盖高度，最后关门。

控制器假设只有一个直立、横截面为圆形且顶端平整的工件，导轨和相机安装已标定。视野中的相似圆柱、相机姿态偏移和意外的托盘高度变化均可能干扰定位。停止表示结束该仿真回合，物理时钟随输入中止。这里没有验证硬件急停、制动或真空保持能力。

## 遮挡和丢失

以下三条命令分别添加侧视挡板、俯视挡板和 100% 掉点。它们应当以退出码 3 结束，并在结果的 `stopped` 中给出原因。任一实验未完成，批次也返回 3。

```sh
python3 sim/robot/examples/blind_unload.py --occlude profile
python3 sim/robot/examples/blind_unload.py --occlude gap
python3 sim/robot/examples/blind_unload.py --dropout 1
```

前两种故障使用真实的静态碰撞盒遮住视线。测试会检查吸盘尚未下降、吸附动作未发出、工件仍留在打印床。另有一项离线测试在已吸附的传感器轨迹中模拟整幅测距失效，确认控制器只尝试检查邻近像素，随后拒绝继续移动或释放。

## 评分与对照

现场控制结束后，用相同种子和噪声设置逐字节比较 `sensors.jsonl` 和 `sensor-replay.jsonl`。再用独立的完整观测回放生成 `evaluation.jsonl`，检查五个关卡、最终持续保持和工件接触托盘。最后在同一模型上执行[固定动作](../sim/robot/tasks/printer.jsonl)，保存 `fixed.jsonl`。固定动作只使用预先录制的轴目标，控制器不能读取评分或对照结果。

在本机同一版本上，以种子 42–81、±2 毫米噪声和 5% 掉点运行 40 个扰动位置，反馈控制通过 40 次，固定动作通过 18 次。最大水平定位误差约 1.31 毫米，最大最终三维位置误差约 2.27 毫米。此结果只反映上述场景和采样范围。

[回归测试](../sim/robot/tests/blind_unload_test.py) 包含九个网格位置、五个随机位置、两种实体遮挡和测距丢失。它还验证噪声上限、种子变化、重置、重复测量一致性，以及只提供已录制的传感器观测并禁止读取文件或启动进程时，策略能否逐条重现动作。
