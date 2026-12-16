# Relay · AI regression fixture / AI 回归测试

[English README](../README.md) · [中文说明](../README.zh-CN.md) · [Architecture / 引擎架构](architecture.md)

[Relay](../fixtures/relay) is the headless regression fixture for KX. The fixture owns the [grid map and mission rules](../fixtures/relay/domain), [agent, simulation and text rendering](../fixtures/relay/application), [observation format](../fixtures/relay/interfaces/observation.k) and [tests](../fixtures/relay/tests/tests.k). The commands below run from the repository root. Use `make arena` to open the desktop game.

[Relay](../fixtures/relay) 是 KX 的无图形回归测试夹具，包含专用的[地图和任务规则](../fixtures/relay/domain)、[智能体、模拟与字符渲染](../fixtures/relay/application)、[观察格式](../fixtures/relay/interfaces/observation.k)和[测试](../fixtures/relay/tests/tests.k)。以下兼容命令均在仓库根目录运行。启动桌面游戏请用 `make arena`。

[Batch / 批处理](../fixtures/relay/bin/relay.k) · [Live / 交互](../fixtures/relay/bin/live.k) · [Actions / 输入](../fixtures/relay/actions.txt) · [Expected output / 基准输出](../fixtures/relay/trace.jsonl)

```sh
make -s demo
make -s train
printf 'right\ndown\nauto\nreset\n' | make -s run
make -s live
make replay
make relay-test
```

The [fixture build rules](../fixtures/relay/relay.mk) run both the batch and live programs against the same input in `make replay`. Both outputs must match the reference trace. `make relay-test` also runs training and fixture tests.

[夹具构建规则](../fixtures/relay/relay.mk)中的 `make replay` 将同一组输入交给批处理与交互程序，分别将输出与基准记录比对。`make relay-test` 还会运行训练与夹具测试。

Move `@` to `G` around `#`. Run `make -s demo` to watch the shortest-path planner. In `run` and `live`, the first output is the initial observation. Each input line except `quit` produces one JSON object. Batch output may be buffered until EOF. Live mode replays accepted inputs in KRun and caches the latest observation.

控制 `@` 绕开 `#` 到达 `G`。用 `make -s demo` 查看最短路径规划过程。`run` 和 `live` 第一行输出初始观察，之后每行输入产生一行 JSON，退出指令除外。批处理可能等到输入结束才返回输出。交互模式在 KRun 中重放已接受的动作并缓存最新观察。

| Input / 输入 | Behavior / 行为 |
| --- | --- |
| `wait`, `right`, `down`, `left`, `up` | Actions 0–4, one step / 动作 0–4，推进一步 |
| `auto` | First step on a shortest path, wait if unreachable / 最短路径首步，无路则等待 |
| `observe` | Current observation / 当前观察 |
| `reset` | New episode / 新回合 |
| `quit` | Exit / 退出 |

Version 1 reports `tick`, `agent`, `x`, `y`, `action`, `reward`, `status`, `done` and `map`. Coordinates start at the top left. Rewards are −1 per move, −5 for a blocked move and +100 at the goal. Status 0 means running, 1 success, 2 timeout at 64 steps. Invalid actions and actions after termination leave the state unchanged.

协议 v1 返回步数、实体、位置、动作、奖励、状态、终局标记和地图。坐标从左上角开始。普通移动或等待奖励为 −1，撞墙 −5，到达目标 +100。状态 0 表示进行中，1 表示成功，2 表示 64 步超时。非法动作或终局后的动作不会改变状态。

[Training](../fixtures/relay/bin/train.k) uses [the engine’s Q-learning table](../engine/domain/learning.k) with four movement actions, learning rate 1 and discount 1. Evaluation freezes the in-memory table. The bundled map was solved in 18 steps after 80 episodes. This result applies to that map only.

[训练入口](../fixtures/relay/bin/train.k)使用[引擎的 Q 学习表](../engine/domain/learning.k)，动作限四个方向，学习率和折扣均为 1。评估时冻结内存中的表格。随附地图在训练 80 回合后可用 18 步通关，该结果仅适用于此地图。
