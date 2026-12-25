# 在 KX Voyager V7 里操作机器人

同一个本地 MCP 连接可以操作 34 个内置机器、运行自定义 KX 模型、导出经过核验的三维快照和调用 V7 渲染器。机器人动力学由 KX 的 Box3D 仿真进程以 120 Hz 推进。Python 标准库负责 MCP 消息、任务控制器和回放核验。整个流程只操作仿真。

## 构建和连接

在仓库根目录使用 K 0.9.0、Make、CMake、C/C++ 编译器和 Python 3.9 以上版本。已在 macOS arm64 测试。进程管理使用 POSIX 管道。世界渲染需要 SDL3 支持的图形设备。

```sh
k install --locked
make agent
python3 tools/kx_mcp.py
```

最后一行启动 stdio 服务，等待调用方逐行发送 JSON-RPC。也可用 `make mcp` 构建并启动。只需要物理仿真时，用 `make robot` 和 `python3 tools/kx_mcp.py --robot-only`。原生 `./build/kx_world --mcp` 仅提供 44 个世界工具。整合入口提供这 44 个工具和下表的 11 个机器人工具。使用世界工具时才初始化图形设备。

下面是支持 `mcpServers` 配置的客户端示例。将脚本路径替换为本机绝对路径。使用 `python3 -c 'from pathlib import Path; print(Path("tools/kx_mcp.py").resolve())'` 可从仓库根目录获取。服务会自行定位两个二进制文件。

```json
{
  "mcpServers": {
    "kx": {
      "command": "python3",
      "args": ["-B", "/absolute/path/to/KX-Voyager/tools/kx_mcp.py"]
    }
  }
}
```

连接后先调用 `initialize` 和 `tools/list`。每个工具的结构化结果同时以 JSON 文本返回。一次连接共用一个世界编辑器，可以同时保有四个独立的实时机器人会话。每个连接都会在 `build/mcp` 下创建新目录。`--output DIR` 可指定其他父目录。会话 ID 只在当前连接有效，磁盘中的回放可用 CLI 继续核验。

| 工具 | 作用 |
| --- | --- |
| `robot_list` | 列出所有预设、可用中英文指令和可选距离 |
| `robot_describe` | 检查模型的驱动器、上下限、传感器和物理目标 |
| `robot_use` | 根据任务指令运行控制器，保存每轮记录并返回 `session` |
| `robot_open` | 从预设名或内联模型对象创建物理世界，返回初始帧和 `session` |
| `robot_step` | 设定电机目标和可选驱动上限，推进 1 至 2400 步 |
| `robot_observe` | 读取当前观测，时间保持不变 |
| `robot_scan` | 使用指定光线采集深度图，可带 RGB 和裁剪区域 |
| `robot_reset` | 重置实时世界，保留重置前的操作记录 |
| `robot_verify` | 复跑命令并比对完整观测。对任务会话再核验每轮决策、物理审计与判分 |
| `robot_snapshot` | 复核后写出当前状态或最后一轮末态的 `.kxworld`，可加载进 V7 |
| `robot_close` | 关闭实时物理进程，保留模型和命令记录 |

## 让 Agent 操作一台机器

1. 读取 `robot_list` 返回的 `tasks`。在 `robot_use` 中传 `{"model":"dual_arm","instruction":"取出工件并关门","seed":71}`。指令由受限语法解析。其他任务先查清单。
2. 在 `robot_verify` 中传 `{"session":"上一步返回的实际 ID"}`。`ok` 表示工具执行成功，`success` 才是任务结果。若失败仍应保留会话并核验。`decisions_identical`、`replay_identical` 与 `audit_identical` 分别反映决策、传感器和物理重算结果。
3. 需要画面时调用 `robot_snapshot`，传入同一 ID 和 `"load":true`。这会替换该连接当前的 V7 场景。默认只导出文件。可用 `scene_tree` 查看刚体位置，再用 `render_view` 和 `{"camera":0,"aov":"beauty","warmup":12,"out":"arm.png"}` 出图。结果的 `artifact` 是实际文件路径。

## 直接控制电机

下面列出 `tools/call` 的 `params`，每行是一条独立请求。把 `ID` 换成第一条调用返回的 `session`。小车先行驶 190 步，再制动 320 步，最后检查是否停稳。该例使用正常观测模式，可在操作后导出快照。

```jsonl
{"name":"robot_open","arguments":{"model":"rover"}}
{"name":"robot_step","arguments":{"session":"ID","expected_tick":0,"ticks":190,"set":{"left":10,"right":10}}}
{"name":"robot_step","arguments":{"session":"ID","expected_tick":190,"ticks":320,"set":{"left":0,"right":0}}}
{"name":"robot_scan","arguments":{"session":"ID","ray":"front","width":12,"height":8,"rgb":true}}
{"name":"robot_verify","arguments":{"session":"ID"}}
{"name":"robot_snapshot","arguments":{"session":"ID","load":true}}
{"name":"robot_close","arguments":{"session":"ID"}}
```

- 先通过 `robot_describe` 核对电机名称和单位。未指定的电机保持原目标。`expected_tick` 可以防止旧指令在时间已经前进后重复执行。非法驱动、超界目标和无效裁剪会被拒绝。重置后从第 0 步重新计时。
- 仅使用机载观测时传 `"sensors_only":true`，可指定 `seed`、`noise_mm`、`dropout`。该模式隐藏刚体位置和验收目标，也禁止从会话导出快照。它约束会话的返回值。要隔离评测对象，还需由调用方限制对模型、完整观测及本机文件的访问。
- 内联 `model` 采用[机器人模型协议](robot.zh-CN.md)，最大 256 KiB。机器人工具不接受任意文件路径或外部策略命令。复杂教学、学习历史和 URDF 转换请用[本地 CLI](robot-use.md)。
- 世界文件和输出使用当前连接内的简单文件名。可直接 `load_world` 加载 `wet_forest_rally.kxworld` 或 `bite_size_town.kxworld`。渲染输出需要新名字。服务只适合本地受信客户端。
- 快照把刚体形状、位置和朝向转换成观察用网格。可用 `query_group` 按刚体名查看复合几何。世界编辑、导航与 `step_physics` 不会改变机器人仿真。继续用 `robot_step` 推进并再次导出，就能在新位置观察。传感器盲测不能使用这些外拍画面。

## 用 CLI 复核某个时间点

```sh
work=$(mktemp -d build/v7.XXXXXX)
python3 tools/robot_use.py arm '把末端移到目标' --out "$work/run"
python3 tools/robot_use_verify.py "$work/run"
python3 tools/robot_world.py --session "$work/run" --tick 0 --out "$work/start.kxworld"
python3 tools/robot_world.py --session "$work/run" --out "$work/end.kxworld"
./build/kx_world --world "$work/end.kxworld" --render-all --out-dir "$work/render" --report "$work/report.json"
```

`--tick` 必须命中已记录的审计帧。多轮任务可用 `--round` 选择从 1 开始的轮次。使用 `--model FILE --state AUDIT.jsonl` 直接查看未核验的观测时结果带有 `verified:false`。

运行 `make mcp-test` 可复核双语任务、手动控制、非法输入、回放篡改、位姿转换和实际 GPU 出图。仅 CPU 环境可在 `make robot` 后执行 `python3 -B sim/robot/tests/mcp_test.py`。
