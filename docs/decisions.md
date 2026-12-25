# 只用观测复核机器人决策

[复核工具](../tools/robot_decisions.py)适用于 `tools/robot_task.py --discover` 或 `--depth` 调用 [work_policy.py](../sim/robot/examples/work_policy.py) 产生的记录。它把原始传感器数据逐帧交给当前策略，比较策略重新生成的动作、结束信号、诊断和可选经验文件。已有记录时无需 KX 二进制、模型、GPU 或网络。在仓库根目录使用 macOS 或 Linux 上的 Python 3.9 以上版本运行。

```sh
python3 tools/robot_decisions.py EPISODE
```

`EPISODE` 是一轮任务的输出目录。下面的示例先录制一次任务，再只保留复核所需的数据。录制这一步需要已构建的 `./build/kx`。

```sh
work=$(mktemp -d)
python3 tools/robot_task.py compass '按红键' --discover --kx ./build/kx \
  --seed 3 --out "$work/record"

mkdir "$work/blind"
cp "$work/record"/{observations.jsonl,actions.jsonl,policy.stderr,experience.json} "$work/blind/"
python3 - "$work/record/task.json" "$work/blind/task.json" <<'PY'
import json
import sys
from pathlib import Path

program = json.loads(Path(sys.argv[1]).read_text())["program"]
Path(sys.argv[2]).write_text(json.dumps({"program": program}))
PY
python3 tools/robot_decisions.py "$work/blind"
```

本机运行得到以下结果。38 条动作对应 39 条观测。最后一条观测得到 `done`，它不计入动作次数。

```json
{"ok":true,"actions":38,"observations":39,"tick":2460,"done":true,"stderr_identical":true,"prior":false,"experience_checked":true}
```

## 数据边界

| 文件 | 用途 |
| --- | --- |
| `task.json` | 提取并验证符号动作数组 `program`。纯测距任务还需要 `depth: true`。教学任务保留名字 `task` 和 `lesson_sha256` 来核对教学文件。原始指令、机型、布局、种子、接线方式和评分信息都不传给策略。 |
| `lesson.json` | [示范教学](teaching.md)任务保存的课件。检查摘要、名字和符号程序，评分指令不交给策略。 |
| `observations.jsonl` | 按原顺序逐条提供匿名观测，包含初始观测。要求场景名为 `episode`，相机名为 `cam`，驱动使用匿名编号。拒绝刚体、目标、图像标签或其他未授权字段。 |
| `prior.json` | 可选的本轮输入经验。保留原始字节，按策略格式检查后复制到临时目录，复核后确认副本未变。 |
| `actions.jsonl` | 只由复核进程读取。每一行都必须与重新生成的动作逐字节相同，包括键序、数字格式和换行。 |
| `policy.stderr` | 只由复核进程读取。策略正常退出后，完整诊断输出必须逐字节相同。 |
| `experience.json` | 可选的本轮输出经验。若有，必须与重新生成的文件逐字节相同。若无，结果中的 `experience_checked` 为 `false`。 |

桌面任务使用 `--load` 时，精简目录需要带上原轮次的 `prior.json`。输送线每轮重新估速，不接受先验或输出经验。模型、动作回放、完整状态、任务总结、成绩与原策略标准输出日志均可留在精简目录之外。

复核器在新的临时目录复制仓库中的策略及其 Python 依赖，以该目录为工作目录，使用空环境和 Python 隔离模式运行。录制目录里的 Python 文件不会被复制或执行。请只使用可信的本地策略源码。临时目录和 Python 隔离模式不提供操作系统沙箱，进程仍有本机用户权限。

## 如何判定一致

1. 输入第 0 步的初始观测。策略每收到一条观测，应返回一条 `step`、`scan` 或最终的 `{"op":"done"}`。
2. 复核进程先读取策略新产生的动作，再与记录中的对应行比较。下一条观测要符合该动作对应的物理步号和扫描参数。局部扫描还会核对裁区、样本数和颜色与深度的缺失位置。
3. 策略输出 `done` 后，观测和动作文件必须同时耗尽。策略必须正常退出，标准输出不能再有数据。最后核对诊断和可选经验文件。输入归档保持原样。

命令行输出一行 JSON。状态码 0 表示决策重现，2 表示输入、格式或资源限制问题，3 表示决策不一致或策略进程异常。错误结果包含已匹配的动作数、已送出的观测数和错误标识。例如，把第一次输送线扫描的颜色与深度都改成全丢失，策略可能改为重试。若第二条动作因此不同，`error` 为 `action_mismatch`，`actions` 为 1，`observations` 为 2。

文件须为常规文件，拒绝符号链接和管道。每条观测最多 1 MiB，观测文件最多 256 MiB，每条动作最多 16 KiB。程序与单份经验文件分别最多 64 KiB，诊断日志须小于 1 MiB。复核最多 4096 条动作、24000 个物理步，单条 `step` 最多推进 2400 步，策略交互限时 60 秒。

## 结果能说明什么

通过表明当前可信策略能利用给定的符号程序、观测和可选先验，重做相同决策。未达标或主动停止的任务也可能重现。未影响任何决策或诊断的观测改动可能无法被发现。工具不验证日志来源、物理真实性或原始任务成绩，也不会判断删掉的可选文件是否原本存在。策略源码或运行环境改变也可能导致差异。要确认真实物理执行，请结合[策略评测器的独立回放与验收](robot-agent.md)。

运行 `python3 sim/robot/tests/decisions_test.py ./build/kx` 可检查完整流程。测试先生成真实记录，再删除原录制目录。复核覆盖冷启动、反向接线时复用先验、输送线及丢失画面后的停止，并检查动作与观测增删、传感器扰动、诊断或经验篡改、非法字段与特殊文件。
