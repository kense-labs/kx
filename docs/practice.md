# 跨轮练习与经验复用

[robot_practice.py](../tools/robot_practice.py) 让本地策略反复尝试同一项任务。每轮都重启策略和模拟器，恢复初始姿态，使用同一模型、测距种子、噪声幅度和丢失概率。策略自行决定要保存什么经验。评测器负责检查本轮动作、观测、最终成绩和经验文件，首次成功后立即停止。

## 在按键面板上练习

在仓库根目录构建 KX。以下示例要求策略依次按红、蓝、金、绿四个键。评测器最多运行 8 轮，策略参数 `--attempts 1` 表示每个按键最多进行一次水平定位，初始试探单独计算。

```sh
make robot
work=$(mktemp -d build/practice.XXXXXX)
python3 tools/robot_practice.py polar --out "$work/run" --rounds 8 --noise-mm 5 --dropout .1 -- \
  python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

如果已生成 `memory.json`，无论上次是否达标，都可以带着它开启新的练习。指定不同的输出目录，保存原有记录。

```sh
python3 tools/robot_practice.py polar --kx ./build/kx --out "$work/resume" \
  --rounds 8 --load "$work/run/memory.json" --seed 0 --noise-mm 5 --dropout .1 -- \
  python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
```

同一场景的重复练习衡量经验复用能力。要评估对新设备的适应能力，需另选留出机型并单独记录初始经验、任务和测距参数。

## 接入自己的策略

```sh
python3 tools/robot_practice.py MODEL --kx ./build/kx --out NEW_DIR \
  --rounds 8 --seed 40 --noise-mm 5 --dropout .1 -- python3 POLICY.py
```

`MODEL` 可以是内置模型名或含最终目标的本地 JSON 文件。路径相对调用者的工作目录。每次调用都要使用新的输出目录。策略使用[单轮评测协议](robot-agent.md)，从 stdin 逐行接收受限观测，向 stdout 逐条输出 `step` 或 `scan`，读完最后一帧后输出 `{"op":"done"}` 并正常退出。每条回复都要刷新缓冲区。日志写到 stderr。

评测器自动给策略追加两个路径参数。请不要在 `--` 之后自行传入它们。

| 参数 | 约定 |
| --- | --- |
| `--save FILE` | 每轮必有，指向一个新文件。策略退出前要写入完整的 UTF-8 JSON 对象，即使本轮未达标 |
| `--load FILE` | 有初始经验或上轮经验时提供。文件是独立副本，策略只读。首轮从零开始时没有这个参数 |

例如，策略可将从图像和编码器估计的运动关系保存到 `--save`。下面给出参数处理和读写方式，`run_episode` 代表策略自己的控制逻辑。

```python
import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--load", type=Path)
parser.add_argument("--save", type=Path, required=True)
args = parser.parse_args()
memory = json.loads(args.load.read_bytes()) if args.load else {}
updated = run_episode(memory)
with args.save.open("x", encoding="utf-8") as stream:
    json.dump(updated, stream, allow_nan=False)
print('{"op":"done"}', flush=True)
```

经验文件最大 1 MiB，顶层必须是非空 JSON 对象。拒绝重复键、非有限数、符号链接、硬链接和特殊文件。评测器只验证格式、来源轮次和记录一致性。策略负责检查模型版本、内容含义和跨任务适用性。

默认启用 `--hide-scene-name`，策略看到的场景名为 `episode`。如需原名可用 `--show-scene-name`。传感器名称、驱动名称、路径和策略自带参数仍然可见。盲测请使用中性名称。评测器不提供操作系统沙箱，只运行可信程序。策略通常仍可自行访问当前用户有权读取的文件。

## 验收和预算

每轮由 [robot_agent.py](../tools/robot_agent.py) 独立执行。策略结束后，用新世界逐字节核对受限观测，再用完整回放和 `--require-held` 验证最后一步。评测器只传递策略写出的经验，不会自动把得分或完整状态加到经验中。

- 完成任务且经验有效时，接受这份经验并停止，退出 0。
- 若受限回放一致，完整回放仅报告 `goal_not_held` 且经验有效，接受经验并继续。轮数用尽仍未成功时退出 3。
- 遇到超时、动作超限、协议错误、回放差异、改写输入或无效经验时立即停止，拒绝本轮候选经验，退出 3。已经通过验证的经验仍然保留。
- 输入模型、初始经验、命令参数或输出路径无效时退出 2。

`--rounds` 范围为 1 到 64，默认 8。其余预算按轮重置，默认 `--max-actions 4096`、`--max-ticks 24000`、`--max-line-bytes 16384`、`--timeout 60`。每轮时限包含模型检查和两次回放。测距默认使用 `--seed 0 --noise-mm 5 --dropout .1`，同一物理步的同一测距束在各轮使用相同的噪声采样。

## 查阅结果

标准输出是一行 JSON，正常创建输出目录后同一结果保存在顶层 `summary.json`。其中 `attempts` 是实际尝试轮数，`success` 表示是否达标并保存有效经验，`rounds` 逐轮列出动作数、步数、得分、回放状态、接受情况和 SHA-256 摘要。某轮 `accepted=true` 且 `success=false` 表示这份经验可以继续使用，任务仍未完成。

| 位置 | 内容 |
| --- | --- |
| `round-01/`、`round-02/` 等 | 单轮模型快照、受限观测、动作、回放、完整审计、诊断和单轮评分 |
| `round-*/input.json` | 本轮载入的经验备份。无输入时省略 |
| `round-*/candidate.json` | 策略本轮写出的候选经验。是否可用以顶层逐轮记录的 `accepted` 为准 |
| `memory.json` | 最后一次接受的经验。若没有新经验通过验证，保留有效初始经验。两者皆无时省略 |

可用以下命令运行独立的无人机回归测试。它覆盖从未达标到成功、续跑、输入保护、拒绝无效经验、动作预算与超时处理。

```sh
python3 sim/robot/tests/practice_test.py ./build/kx
```
