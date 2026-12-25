# 八键键盘与八工位压机

[场景生成器](../sim/robot/examples/keyboard.py) 的 `machine(kind="keys", rig=0, wiring=0)` 返回一个可直接运行的 KX 模型。两种机构各有八个独立通道，指令 `0` 回位，`0.18` 按下。物理步长为 1/120 秒。

| 机构 | 主动驱动 | 被动物体 | 行程 |
|---|---|---|---|
| `keys` | 直线下落的铜色柱塞，目标 0.18 米 | 以琴键后部为支点旋转的白键 | 柱塞初始间隙 14–54 毫米，挡块间隙 42–72 毫米 |
| `press` | 摆动的双臂压头，目标 0.18 弧度 | 沿竖直导向移动的模座 | 压头初始间隙 11–35 毫米，挡块间隙 24–45 毫米 |

从左到右的开关 `k0..k7` 在键盘上依次对应 C4、D4、E4、F4、G4、A4、B4、C5。五个黑键为固定装饰。两种机构都通过压头与活动件之间的碰撞传力。活动件 `key0` 和独立挡块 `stop0` 持续接触两步时，开关 `k0` 闭合。压头撤回后，被动回位电机抬起活动件，持续分离两步时开关断开。其余通道同理。

`rig` 和 `wiring` 为 0 到 2³¹−1 的整数。前者控制质量、驱动力、回位力、速度和间隙。后者为 0 时 `m0` 对应 `k0`，依此类推，非零时独立洗牌接线。受限传感流把主动驱动按 `m0..m7` 排列，隐藏被动电机。查看 `switches.k0` 的 `down`、`count`、`pressed_at` 和 `released_at` 可获知状态、按下次数及最近两种边沿的物理步。

## 同时驱动三路

从仓库根目录执行。以下脚本先静置 40 步，然后同时驱动第 1、3、5 路，再同时松开。在两份日志中可比较相同命令产生的实际接触时间。

```sh
work=$(mktemp -d build/keys.XXXXXX)
PYTHONPATH=sim/robot/examples python3 -B - "$work" <<'PY'
import json,sys
from pathlib import Path
import keyboard
for kind in keyboard.KINDS:
    (Path(sys.argv[1]) / (kind + ".json")).write_text(json.dumps(keyboard.machine(kind)))
PY
printf '%s\n' '{"op":"step","ticks":40,"set":{}}' '{"op":"step","ticks":60,"set":{"m0":0.18,"m2":0.18,"m4":0.18}}' '{"op":"step","ticks":96,"set":{"m0":0,"m2":0,"m4":0}}' > "$work/chord.jsonl"
for kind in keys press; do
    ./build/kx robot run "$work/$kind.json" --script "$work/chord.jsonl" --require-held > "$work/$kind-log.jsonl"
done
```

裸模型的 `goal` 只检查第一路活动件回到初始位置、姿态稳定并保持 12 步。要检查全部通道的按放时刻，请用 [robot_rhythm.py](../tools/robot_rhythm.py) 加入 `score`。例如运行 `python3 tools/robot_rhythm.py keys --wiring 7 --out "$work/practice"`，练习目录必须尚不存在。

## 重现机械测试

```sh
python3 sim/robot/tests/keyboard_test.py ./build/kx --rigs 220
```

[回归测试](../sim/robot/tests/keyboard_test.py) 会逐路核对接线，移走一个挡块验证开关失效，检查加上评分前后的受限观测一致，再对每种机构做八路同步测试。每个机构种子先长按 350 步，接着短按 7 次，松开间隔包含 10、20、30 步。以下为本地种子 0–219、每种机构 14,080 次按放的实测范围，单位为从发出命令到消抖边沿的物理步。其他种子与按法可能不同。

| 机构 | 首次闭合 | 重复闭合 | 断开 |
|---|---:|---:|---:|
| 键盘 | 7–18 | 5–18 | 2–5 |
| 压机 | 6–20 | 5–20 | 2–4 |
