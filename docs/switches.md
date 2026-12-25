# 从实体接触读取开关并验收节拍

KX 可以把两个刚体之间的接触映射为一个开关。引擎在 120 Hz 物理步末检查接触，连续多个样本一致后才确认按下或释放。可选的 `score` 用这些时刻验收多键演奏、顺序冲压等任务。一次指令跨过多个完整按键周期时，引擎仍会逐步计分。

## 一个可以直接运行的例子

一个 1 kg 方块从接触支座的状态开始。初态不采样，第 1、2 步均接触，开关在第 2 步确认按下。前 4 步结束后，方块受到 25 N 向上推力。第 5、6 步均脱离支座，开关在第 6 步确认释放。第 10 步到期。

```sh
make robot
python3 - <<'PY'
import json, subprocess, tempfile
from pathlib import Path

model = dict(
    version=1, name="timed",
    bodies=[dict(id="stop", pos=[0,0,0], half=[1,.1,.4]),
            dict(id="key", pos=[0,.2,0], half=[.1]*3, density=125, dynamic=True)],
    drives=[dict(type="thrust", id="push", a="key", anchor=[0,0,0], axis=[0,1,0], high=25)],
    switches=[dict(id="k0", pair=["key","stop"], debounce=2)],
    score=dict(end=10, tolerance=0, events=[dict(key="k0", start=2, stop=6)]),
    goal=dict(link="key", point=[0,.2,0], radius=.5, max_speed=5, hold=2))
actions = [dict(op="step", ticks=4), dict(op="step", ticks=6, set=dict(push=25))]
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "timed.json"
    path.write_text(json.dumps(model))
    data = "".join(json.dumps(a)+"\n" for a in actions).encode()
    result = subprocess.check_output(
        ["./build/kx","robot","run",path,"--require-held"], input=data)
    for row in map(json.loads, result.splitlines()):
        print(row["tick"], row["switches"]["k0"], row["score"]["success"])
PY
```

末帧开关读数为 `{"down":false,"count":1,"pressed_at":2,"released_at":6}`。将动作末尾的 6 步缩短到 5 步，即使已经正确松开，整段仍未到期，`--require-held` 会返回 3。

## 配置接触与回位机构

`switches` 可省略。提供时必须是含 1 至 32 个对象的数组。

| 字段 | 规则 |
| --- | --- |
| `id` | 组内唯一名称，长度 1 至 32，只用英文字母、数字、短横线或下划线 |
| `pair` | 两个不同的物理刚体名称，至少一个动态，不能用 `visual_only`。同一对刚体即使换序也不能重复配置 |
| `debounce` | 按下与释放所需的连续物理步数，整数 1 至 24，默认 2 |

开关沿用[具名接触对](contact-pairs.md)的几何检查。接触表面相距不超过 0.1 毫米即可计入，不需要达到特定压力。通过同一个活动关节直接相连的两个刚体不计为相互接触。要测键帽触底，应把独立挡块作为接触对象。若还需限制按压力，可另加[触觉载荷验收](load-limits.md)。

开关在初态和重置时均为松开，`count=0`，两个时刻均为 −1。从第 1 步开始，只有连续 N 步与当前开关状态相反，才在第 N 步改变状态。中途回到原状态会清空这段待确认记录。每次按下只增加一次 `count`。持续按住不会重复计数。`observe`、`scan` 与增加[求解子步](substeps.md)均不会增加样本数。

可在 `slide` 或 `hinge` 上加 `"passive":true`，制作不可控回位电机。电机始终追踪零位，仍受速度、驱动力与机械行程限制。它使用现有速度控制器，未模拟弹簧力随位移变化的材料特性。它在完整观测的 `drives` 中标记为 `passive:true`，在 `--sensors-only` 中隐藏。通过 `step.set`、`step.effort` 或规划器 `--tune` 控制它都会被拒绝，自动规划也不会将其选为可调参数。

## 节拍和验收

`score` 需要已配置的 `switches` 和物理 `goal`。下例要求两键同时按下、先后释放，再按一次 k0。

```json
{
  "score": {
    "end": 240,
    "tolerance": 3,
    "events": [
      {"key":"k0","start":40,"stop":68},
      {"key":"k1","start":40,"stop":86},
      {"key":"k0","start":112,"stop":148}
    ]
  }
}
```

时间以物理步计，均须为整数。`end` 在 1 至 1,000,000 之间，`tolerance` 在 0 至 `end` 之间。事件共 1 至 256 个，按 `start` 非降序排列。每个事件必须引用一个开关并满足 `1 ≤ start < stop ≤ end`。同一键的下一次按下必须严格晚于上一次释放，不同键可以同时或交叠演奏。

每个键的第 n 次按下和随后的释放只对应该键第 n 条期望事件。计分比较消抖后确认的边沿，不会为提高成绩跳过错误事件或在键之间调换次序。按下与释放的绝对时间误差均须小于或等于容差，且释放不得晚于 `end`。因此把最后一次释放安排在到期步时，正向容差不能延长截止时间。

完整观测和 `robot plan` 的结果提供以下 `score` 字段，省略逐条目标事件。

| 字段 | 含义 |
| --- | --- |
| `matched` | 已确认释放且两个边沿均合格的事件数 |
| `wrong` | 有对应期望事件、已经释放，但至少一个边沿时间不合格的次数 |
| `extra` | 超过各键期望总次数的额外按下次数，确认按下时立即累计 |
| `down` | 当前仍处于按下状态的开关数 |
| `total`、`end`、`tolerance` | 总事件数、到期步、允许误差步数 |
| `success` | 已到期，全部事件合格，没有额外按下，全部开关均已释放 |

漏掉的事件不会增加 `wrong`，但会使 `matched` 达不到 `total`。在 `score.success` 为真之前，`goal.held` 为 0，`goal.success` 为假。物理目标的连续保持时间可以与最后的静默段重叠，若到期时已经保持足够久，可直接在到期步通过。即使节拍正确，任务仍需要满足原有检查点、安全条件和物理目标。

**曲终后再次按下会撤销成功。** 已有成功记录会被清除，`completed_at` 恢复为 −1，`--require-success` 与 `--require-held` 均返回 3。单纯离开物理目标仍按原规则区分历史成功与当前保持。使用 `reset` 可从初态重新计分。未配置 `score` 的模型不改变原有验收规则。

受限模式只提供各开关的状态、累计次数和最近两类边沿时间，不提供评分、期望事件和刚体对。若在两个观测之间出现多次按下，累计次数仍然正确，但无法从末帧还原每个中间边沿。需要逐个核对时间时应缩短控制间隔或逐步重放。模型的 `score` 不接受通过动作脚本写入。

## 黑盒与有界枚举验证

```sh
python3 -B sim/robot/tests/switches_test.py ./build/kx
python3 -B sim/robot/tests/verify_switches.py ./build/kx
```

[黑盒测试](../sim/robot/tests/switches_test.py)验证接触抖动、长动作、回位电机、和弦、重复键、漏按、多按、到期、复位、规划与错误输入。满容量用例以实际冲量让 32 个自由刚体同时离开支座并重新落下，先分段读取八轮按下与释放，再用一条 232 步指令重演，要求全部 256 个事件通过。脚本打印本机耗时，包含启动 CLI 的开销。

[有界枚举](../sim/robot/tests/verify_switches.py)在零重力下用电机驱动 1 kg 球沿滑轨移动 2 毫米，使它们与支座接触或分离。测试根据完整观测的球心位置和接触名单确认真实运动，每个前缀另用连续接触区间计算边沿和应有分数。消抖时间不同的两个键也可以形成和弦。

| 开关数 | 枚举长度 | 消抖步数 | 短轨迹数 |
| ---: | ---: | --- | ---: |
| 1 | 8 步 | 1、2、3 各一组 | 3 × 256 |
| 2 | 5 步 | (1,1) 与 (1,2) | 2 × 1024 |

共穷举 2,816 条短轨迹，逐一检查 16,384 个非空前缀。每条轨迹另有初态和一次保持末状态的 24 步长指令，合计对照 22,016 组完整与受限观测。把相同控制合并后，脚本回放与逐步运行在 20,160 个共同边界逐字节一致。此组固定谱例中，32 条轨迹最终合格，208 条曾成功后被撤销。批内轨迹以 `reset` 隔离。

该枚举覆盖表中给定长度、消抖和脚本内固定的节拍目标，不构成对任意机械结构、任意碰撞轨迹或任意长度曲谱的证明。
