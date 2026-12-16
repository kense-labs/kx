# Relay · AI regression fixture / AI 回归测试

[Actions / 输入](../examples/actions.txt) · [Expected output / 基准输出](../examples/trace.jsonl)

```sh
make -s demo
make -s train
printf 'right\ndown\nauto\nreset\n' | make -s run
make -s live
make replay
```

Move `@` to `G` around `#`. The first output is the initial observation. Each line of input returns one JSON object except `quit`. Batch output may be buffered until EOF. Live mode replays accepted inputs in KRun and caches the latest observation.

控制 `@` 绕开 `#` 到达 `G`。第一行输出初始观察，每行输入产生一行 JSON，退出指令除外。批处理可能等到输入结束才返回输出。交互模式在 KRun 中重放已接受的动作并缓存最新观察。

| Input / 输入 | Behavior / 行为 |
| --- | --- |
| `wait`, `right`, `down`, `left`, `up` | Actions 0–4, one step / 动作 0–4，推进一步 |
| `auto` | First step on a shortest path, wait if unreachable / 最短路径首步，无路则等待 |
| `observe` | Current observation / 当前观察 |
| `reset` | New episode / 新回合 |
| `quit` | Exit / 退出 |

Version 1 reports `tick`, `agent`, `x`, `y`, `action`, `reward`, `status`, `done` and `map`. Coordinates start at the top left. Rewards are −1 per move, −5 for a blocked move and +100 at the goal. Status 0 means running, 1 success, 2 timeout at 64 steps. Invalid actions and actions after termination leave the state unchanged.

协议 v1 返回步数、实体、位置、动作、奖励、状态、终局标记和地图。坐标从左上角开始。普通移动或等待奖励为 −1，撞墙 −5，到达目标 +100。状态 0 表示进行中，1 表示成功，2 表示 64 步超时。非法动作或终局后的动作不会改变状态。

[Training](../train.k) uses tabular Q-learning with four movement actions, learning rate 1 and discount 1. Evaluation freezes the in-memory table. The bundled map was solved in 18 steps after 80 episodes. This result applies to that map only.

[训练入口](../train.k)采用表格 Q-learning，动作限四个方向，学习率和折扣均为 1。评估时冻结内存中的表格。随附地图在训练 80 回合后可用 18 步通关，该结果仅适用于此地图。
