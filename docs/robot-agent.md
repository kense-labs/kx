# 将本地策略进程接入 KX

[robot_agent.py](../tools/robot_agent.py) 可以驱动任何使用标准输入和标准输出的本地策略程序。评测器启动独立的 KX 进程，将受限观测逐行交给策略。策略正常结束后，评测器用两个新世界分别核对传感器记录和最终任务成绩。运行需要 macOS 或 Linux、Python 3.9 以上和 `make robot` 生成的 KX 可执行文件。全程无需 GPU。

若要在失败后保存策略参数，使用[跨轮练习](practice.md)。[按键实验](panel.md)演示了三种机构使用相同控制器的过程。

[指令任务](route.md)可从中英文短句或 JSON 数组启动同一个进程接口。配置了[接触检查](contact-pairs.md)的场景会在事后报告中保留 `safety` 和 `touch_pairs`，控制器看不到这些标签。

[动态避障](watch.md)和[运动分拣](belt-policy.md)使用 `scan` 的 [`crop` 参数](crop.md)。观测保留原图尺寸，数组长度为局部宽度乘高度。`contact_impulses` 在评测器完成独立物理回放后才写入报告，策略无法从受限观测得知触发时间。

[夹持任务](grip.md)的策略用 `step.effort` 调整滑台推力或铰链力矩上限。观测中的 `drives[id].effort` 记录显式设置过的值。`summary.json` 中的 [`loads`](load-limits.md) 包含实测法向力的窗口峰值和首次越界时间，仅在完整审计时提供。

[跨机构搬运](transfer.md)的控制器会读取 `ranges`，利用每个标签到固定基站的距离还原位置。运行 `python3 tools/robot_grip_decisions.py --transfer EPISODE` 可以在没有引擎或场景的情况下重算动作。若曾传入 `--load`，请保留 `prior.json`。新的标定会写入 `experience.json`。

[定时控制](rhythm.md)向策略提供消抖后的开关状态和时间戳。回位电机设为 `passive:true` 后不会出现在受限驱动中。`score` 和目标要求仅供完整审计使用。

[双轴闭环控制](motion.md)用相同程序从图像或测距学习载荷的动态响应。控制器能看到驱动范围，无法读取[电机延迟和当前生效的指令](delay.md)。保留 `reference.json` 和观测即可重算动作，完整审计负责检查最终是否停稳。

[统一操作入口](robot-use.md)将每次尝试存入独立的 `round-NN`。视觉任务中，`input.jsonl` 只给策略两路匿名控制和相机读数，`policy.log` 保留归一化请求。`observations.jsonl` 和 `actions.jsonl` 分别保存 KX 原始受限帧和换算后的动作。其他任务直接传递 KX 受限协议。

## 快速试跑

在仓库根目录运行以下命令。这段短策略先请求下视图，随后发出预先计算的起飞、制动、悬停指令，可用来检查协议和回放。

```sh
make robot
work=$(mktemp -d build/agent.XXXXXX)
cat > "$work/fly.py" <<'PY'
import json

def respond(**action):
    print(json.dumps(action), flush=True)
    return json.loads(input())

initial = json.loads(input())
image = respond(op="scan", ray="altimeter", width=5, height=3)
for ticks, thrust in [(120, 2.8275), (120, 2.0775), (240, 2.4525)]:
    target = dict.fromkeys(("fl", "fr", "rl", "rr"), thrust)
    state = respond(op="step", ticks=ticks, set=target)
print('{"op":"done"}', flush=True)
PY
python3 tools/robot_agent.py drone --kx ./build/kx --out "$work/run" \
  --seed 40 --noise-mm 2 --dropout .05 -- python3 "$work/fly.py"
```

成功时标准输出只有一行 JSON，`success` 和 `replay_identical` 都为 `true`，`actions` 为 4，`scans` 为 1，`tick` 为 480。这里的传感器噪声只改变测量数据。固定推力对质量或外力变化没有反馈能力。

## 替换成自己的策略

```sh
python3 tools/robot_agent.py MODEL --kx ./build/kx --out NEW_DIR \
  --seed 40 --noise-mm 2 --dropout .05 -- python3 PATH_TO_POLICY.py
```

`MODEL` 可以是内置名称或包含最终 `goal` 的模型 JSON 文件。`--out` 的最后一级目录必须尚未存在。评测器可以创建父目录。`--` 之后的命令和参数按原样传给策略，沿用启动评测器的工作目录，不经过 shell 解析。相对路径从该目录计算。

1. 策略从 stdin 读取第 0 步的 UTF-8 JSON 观测，一行一条。
2. 每条观测回复一行 `step` 或 `scan`，写到 stdout 后立即刷新。等待下一条观测再发下一条指令。日志写入 stderr。
3. 读完最后一条观测后，输出 `{"op":"done"}`，刷新并以状态 0 退出。评测器关闭策略输入，不再返回观测。缺少结束指令、额外输出、非零退出或超时都会判为失败。

| 回复 | 含义 |
| --- | --- |
| `{"op":"step","ticks":12,"set":{"fl":2.45}}` | 前进 12 个物理步。每步 1/120 秒，单次 1 到 2400 步，省略的驱动保留上次设定 |
| `{"op":"scan","ray":"eye","width":64,"height":48}` | 对指定测距器取一幅范围图。宽 1 到 128，高 1 到 96，不推进时间。加 `"rgb":true` 可接收最大 128 × 96 的[彩色距离图](rgbd.md) |
| `{"op":"done"}` | 停止控制，进入回放验证，不计入动作数 |

评测器拒绝 `reset`、`observe`、`quit`、重复 JSON 键和未授权指令。KX 继续校验驱动名称、取值范围、测距器名称及指令字段。详见[动作与观测协议](robot.md#actions)。

策略收到 KX 的 `--sensors-only` 输出。字段包括 `v`、`ok`、`scene`、`hz`、`tick`、`drives`、`rays`，以及按模型和动作提供的 `switches`、`ranges`、`touch`、`imu`、`wrench` 和 `scan`。图像含相机名称、尺寸、视场、宽高比、距离和可选的颜色通道。测距丢失用 `null`。策略参数和输入流均不包含模型文件路径、完整刚体位姿、冲量计划或验收分数，除非调用者自己在策略参数中添加。

### 隐去场景标签

默认保留模型名称。盲测时在 `--` 前加 `--hide-scene-name`，评测器会将运行快照的顶层 `name` 固定为 `episode`，策略输入、受限回放和完整审计都使用这个标签。原始模型另存为 `original-model.json`，复核动作时继续使用 `model.json`。**传感器和驱动名称仍会传给策略**，包括触觉传感器引用的刚体名。准备盲测时请采用中性标识符，避免在名称中编码质量、目标或类别。

评测器采用独立进程和受限数据流，没有提供操作系统沙箱。策略继承本机用户的文件、环境和网络权限，能够自行读取可访问的文件，包括测试模型和输出目录。只运行可信的本地策略。评测器会在退出时清理子进程组，主动离开进程组的程序不受这一机制约束。

## 资源上限

| 参数 | 默认 | 范围和单位 |
| --- | --- | --- |
| `--max-actions` | 4096 | 1 到 100000，`step` 和 `scan` 合计 |
| `--max-ticks` | 24000 | 1 到 1000000 个物理步 |
| `--max-line-bytes` | 16384 | 1 到 16384，单条策略输出的字节数，不含 LF 或 CRLF |
| `--timeout` | 60 | 0.01 到 3600 秒，涵盖模型检查、控制、进程退出和两次回放的总实际时间 |
| `--seed` | 0 | 0 到 2147483647 的测距噪声种子 |
| `--noise-mm` | 0 | 0 到 1000 毫米，均匀测距误差的最大绝对值 |
| `--dropout` | 0 | 0 到 1，每次测距丢失的概率 |

达到动作或步数上限时仍可回复 `done`。超出上限的动作不会交给 KX。策略行长限制仅适用于策略输出，评测器能处理完整的 128 × 96 测距响应。如果在下一条观测发出前已检测到排队的策略输出，评测器会报告 `policy_extra_output`。

## 结果和复核

退出 0 表示受限观测逐字节复现，且独立的完整回放在最后一步通过 `--require-held`。即使 `goal.success` 曾经为真，结束时失去目标也会退出 3。策略故障、超时和回放不一致同样退出 3。参数、目录和模型配置错误退出 2。

评测器在成功创建输出目录后保存 `summary.json`，内容与标准输出一致。`phase` 表示所处阶段，`error` 提供错误名称。失败时保留已产生的文件，未执行的阶段没有相应记录。

`actions_sha256` 和 `observations_sha256` 是控制期间逐行计算的原始字节摘要。评测器在回放前和审计后核对这两份文件。如有文件被替换或改写，会报告 `actions_changed` 或 `observations_changed`。摘要用于检查记录一致性，不提供身份认证。

| 文件 | 用途 |
| --- | --- |
| `model.json` | 本次运行的模型快照 |
| `original-model.json` | 开启 `--hide-scene-name` 时保留的原始模型 |
| `observations.jsonl` | 每条受限观测，包括初始帧 |
| `actions.jsonl` | KX 接受的动作，排除 `done` 和被拒绝的回复 |
| `policy.log` | 收到的原始策略输出，超长或不完整回复可能只记录前缀 |
| `policy.stderr`、`kx.stderr` | 诊断信息，策略 stderr 保留前 1 MiB |
| `rejection.json` | KX 拒绝指令时返回的错误 |
| `replay.jsonl` | 同模型、同动作、同传感器参数的独立回放 |
| `audit.jsonl` | 通过逐字节比对后进行的完整回放，含刚体、检查点和最终成绩 |

复核上方无人机例子时，可以在同一机器、同一版本下重新运行以下命令。

```sh
d="$work/run"
./build/kx robot run "$d/model.json" --script "$d/actions.jsonl" \
  --sensors-only --seed 40 --noise-mm 2 --dropout .05 | cmp - "$d/observations.jsonl"
./build/kx robot run "$d/model.json" --script "$d/actions.jsonl" \
  --require-held > "$work/second-audit.jsonl"
cmp "$work/second-audit.jsonl" "$d/audit.jsonl"
python3 sim/robot/tests/robot_agent_test.py ./build/kx
```
