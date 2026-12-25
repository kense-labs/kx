# 用物理示范创建纯深度对齐任务

[`robot_teach_pose.py`](../tools/robot_teach_pose.py) 让 KX 从初态执行一段示范，用末帧工具刚体原点的实际世界位置和 XYZW 四元数生成目标。同一段动作必须从初态再次通过 KX 的连续保持验收。模型可以没有 `goal`，已有的普通 `goal` 会被替换，其他初始配置保持不变。

## 从示范到任务

在仓库根目录运行下面的命令。已有自定义模型和示范时，直接把第二条命令中的输入文件和 `--tool` 改成自己的。输出目录必须是新路径，父目录须已存在。

```sh
python3 tools/robot_station.py bench --seed 3 --demo --out build/teach-input
python3 tools/robot_teach_pose.py build/teach-input/model.json \
  --script build/teach-input/show.jsonl --tool tool --out build/taught
python3 tools/robot_teach_pose.py --verify build/taught
```

随后用生成的模型和参考图启动控制任务。控制器只接收参考深度图、匿名控制端口、时钟和实时深度扫描。示范动作保留在制题目录中。请使用可信的本地程序，同一用户下的进程仍有权限访问文件。

```sh
python3 tools/robot_use.py build/taught/model.json '按深度图对齐工具' \
  --reference build/taught/reference.json --out build/taught-run
python3 tools/robot_use_verify.py build/taught-run
```

## 输入与验收

- 使用 KX 能通过 `robot describe` 验证的本地 JSON 模型。需要 3 至 8 个主动的对称限位滑轨或旋转关节，不带被动驱动、三台固定相机 `v0`、`v1`、`v2`，以及一个由 `--tool` 指定的动态刚体。已有 `score` 或 `checkpoints` 的模型会被拒绝，以免混用评分条件。
- 示范只接受 KX 的 `step` 指令，每行一个 JSON 对象。可以分步设置部分电机，最后用 `{"op":"step","ticks":120}` 维持已有指令等待稳定。禁止重置和直接修改位姿。输入上限为模型 256 KiB、示范 64 KiB、128 行、每行 16 KiB、每步 1 至 2400 个物理时钟周期、总计 24000 周期。
- 最后 60 个连续物理周期内，工具位置误差须在 0.03 m 内，姿态误差须在 0.08 rad 内，线速度不超过 0.05 m/s，角速度不超过 0.10 rad/s。在 120 Hz 下这相当于半秒。制题工具不会自动延长示范。
- 同一段示范另用 `--sensors-only` 执行，末帧拍摄三幅 128×96 深度图。每幅图需有至少 24 个有效测距点。图中没有 RGB、物体编号或相机外参。制题成功证明这段示范在仿真里可达。工具遮挡、几何对称等因素仍会影响视觉控制。
- 制题和复核都可用 `--kx PATH` 指定可信 KX 二进制。退出码 0 表示成功，2 表示输入、运行或示范验收失败，3 表示保存的内容和复算结果有差异。标准输出为 JSON。

## 复核依据

`model.json` 和 `reference.json` 是控制任务的输入。目录还保存原始字节的 `original-model.json` 和 `show.jsonl`。`source.json` 记录这四份文件的 SHA-256、原始演示与新目标验收的标准输出摘要、终点速度、连续保持步数和同样时长下的空操作对照。若 `idle_success` 为真，保持默认驱动目标即可通过，评测主动控制时应留意这一点。

`--verify` 在临时目录重新执行示范并逐字节比对这五份文件。建议使用同一版本的 KX 和 Python。该检查验证本地记录的一致性，无法证明文件的作者身份。要单独查看新目标的物理评分，可运行 `./build/kx robot run build/taught/model.json --script build/taught/show.jsonl --require-held`。

回归命令为 `python3 sim/robot/tests/teach_pose_test.py ./build/kx`。
