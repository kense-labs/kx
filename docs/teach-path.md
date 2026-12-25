# 从物理示范提取多站位姿任务

[`robot_teach_path.py`](../tools/robot_teach_path.py) 把 KX 里的一次操作转换为 2 到 8 个按顺序停留的目标。每一站都取自指定工具刚体在仿真中实际达到的世界位置和朝向。考核的是经过各站的次序和稳定停留，站间路径与耗时由控制器决定。单个目标可用[单姿态制题](teach-depth.md)。

## 生成与复核

在仓库根目录准备好 `./build/kx`。以下示例使用 [path_rigs.py](../sim/robot/examples/path_rigs.py) 创建一个先到 A、再去 B、最后回 A 的示范。自有设备可以直接使用第二条 Python 命令，换成自己的模型、动作带和工具 ID。

```sh
work=$(mktemp -d build/teach-path.XXXXXX)
python3 sim/robot/examples/path_rigs.py bench --seed 0 --out "$work/input"
python3 tools/robot_teach_path.py "$work/input/model.json" \
  --script "$work/input/show.jsonl" --tool tool --out "$work/task"
python3 tools/robot_teach_path.py --verify "$work/task"
./build/kx robot run "$work/task/model.json" \
  --script "$work/task/show.jsonl" --require-held
```

模型保留初始状态和动力学。工具把中间站依次写成 `path1`、`path2` 等 KX 原生检查点，末站写成 `goal`。上例中，即使最终位置是 A，若跳过 B 也无法通过。

默认从后往前检查每条 `step` 的结束时刻，跳过未停稳的中间时刻，连续重复的位姿保留最晚的一次。位置差不超过 0.03 m 且朝向差不超过 0.08 rad 时视为同一姿态。不同站之间允许回访。最后一帧必须稳定。自动识别超过 8 站时，请用 `--at` 明确选站。

### 指定采样时刻

```sh
python3 tools/robot_teach_path.py "$work/input/model.json" \
  --script "$work/input/show.jsonl" --tool tool \
  --at 245,606,1080 --out "$work/cuts"
```

`--at` 使用从零开始的绝对物理步数，120 步为 1 秒。第一个值至少为 60，后续各值至少增加 60，末值必须等于整段示范的总步数。可以选在一条长 `step` 内部。取样时从初态重放到该点，只截短最后一条指令的持续时间，保留原有的 `set` 和 `effort`。完整验收始终使用未经修改的示范。

每个采样点都用 KX 单独检验至该时刻的连续 60 步。位置误差最多 0.03 m，朝向误差最多 0.08 rad，线速度最多 0.05 m/s，角速度最多 0.10 rad/s。随后整段重放必须通过 `--require-held`，每一站须在对应采样时刻或之前完成。

## 交给视觉控制器

```sh
k task use -- "$work/task/model.json" '按示范依次对齐工具' \
  --reference "$work/task/reference.json" --out "$work/run"
```

英文指令为 `follow the depth path`。控制与评测流程见[多站控制](sequence.md)。`reference.json` 仅包含版本 `v=1` 和按站排序的 `frames`。每帧仅有固定相机 `v0`、`v1`、`v2` 的 128×96 纯深度扫描，来自 KX 的 `--sensors-only` 回放。图中没有 RGB、刚体标识、关节参数、示范动作和采样时间。示范通过物理验收并不能保证所有站位都能通过视觉区分。

## 输入范围与记录

- 使用本地 KX 模型，使用 3 至 8 个主动的对称限位滑轨或旋转关节，不带被动驱动。工具须为动态刚体，每幅参考图至少有 24 个有效测距点。普通 `goal` 可以省略或替换。已有 `score` 或 `checkpoints` 的模型会被拒绝。
- 模型和动作带上限分别为 256 KiB 和 64 KiB。示范只接受 JSON Lines 格式的 `step`，最多 128 条，每条最多 16 KiB、1 至 2400 步，合计最多 24000 步。禁止重置。输出目录必须为新路径，且父目录已存在。
- `original-model.json`、`show.jsonl` 保留原始字节。`source.json` 记录工具、采样方式、各站时刻 `at`、每段独立验收的连续保持步数 `held`、整段验收的首次完成时刻 `completed_at`，以及文件、各站图像和两次完整物理输出的 SHA-256。
- `--verify` 会重新制题并逐字节比对，建议使用相同版本的 Python 和 KX。这项检查可复核记录的一致性，无法证明文件来源。可用 `--kx PATH` 指定可信 KX 程序。命令输出 JSON，退出码 0 表示成功，2 表示输入或运行失败，3 表示比对发现差异。

回归命令为 `python3 sim/robot/tests/teach_path_test.py ./build/kx`。
