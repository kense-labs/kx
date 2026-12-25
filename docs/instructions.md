# 从短指令生成机器人任务

在仓库根目录运行下列命令。只需 Python 3 标准库，编译过程中不会启动模拟器，也不会向机器人发送动作。

```sh
python3 sim/robot/examples/instructions.py '先按红键，再把蓝色圆片推到绿色目标区，最后按金键'
python3 sim/robot/examples/instructions.py 'press red, then push the blue puck to the green target, then press gold'
```

两条命令都以状态码 0 退出，并输出同一份可检查的 JSON 程序。

```json
{"ok":true,"program":[{"op":"press","key":"red"},{"op":"push","puck":"blue","target":"green"},{"op":"press","key":"gold"}]}
```

可以直接传入 JSON **数组**。省略参数或用 `-` 时，从标准输入读取一个完整任务。

```sh
printf '%s' '[{"op":"press","key":"red"},{"op":"press","key":"blue"}]' | python3 sim/robot/examples/instructions.py -
python3 sim/robot/examples/instructions.py '把最左边的圆片推到右边的目标区'
python3 sim/robot/examples/instructions.py '把紫色圆片推到金色目标区，再把蓝色圆片推到绿色目标区'
```

## 可用句式

输入最长 4096 个字符，包括空白。每个任务展开后必须包含 1 到 8 个动作。英文短句忽略大小写。

| 意图 | 中文 | 英文 |
| --- | --- | --- |
| 按一个键 | 按红键、按下蓝色按钮 | press red、press the blue button |
| 按多个键 | 按红、蓝、金、绿 或 依次按红蓝金绿 | press red and blue and gold and green |
| 重复按同一个键 | 按两次紫键、按红键三下、连续按金键 4 次 | press violet twice、press red three times、press gold 4 times |
| 推一枚圆片 | 把蓝色圆片推到绿色目标区 | push the blue puck to the green target |
| [分拣一个工件](belt-policy.md) | 分拣蓝色方块、把中间的积木送到收集槽 | sort the blue block、divert the middle part into the side tray |
| 组合动作 | 先按红键，再按蓝键，最后按绿键 | first press red, then press blue, finally press green |

- 每一步都要包含动作。中文步骤可用逗号、句号或“然后”“接着”“再”“最后”分隔。英文可用逗号、句号、`then`、`and then`、`next`、`finally` 或两个动词之间的 `and`。标点后可加连接词。
- 中文按键允许省略“键”“按键”“按钮”，英文允许省略 `key` 或 `button`。同一次按键指令列举多个键时，中文用顿号，英文用 `and`。只有“依次按”可直接连写单字颜色。
- 次数可写 1 到 8、中文“一”到“八”及“两”，或英文 `one time`、`two times` 等，也可写 `once`、`twice`、`thrice`。重复只作用于单个按键。要重复推送或一组动作，请把每一步写全。
- 中文推送可用“把”或“将”，也可省略，圆片可称为“圆盘”，目的地要写“目标”“目标区”或“目标区域”。英文要写 `puck`、`disc` 或 `disk`，目的地要写 `target`，可再加 `area` 或 `zone`。圆片与目标各用一个指代。

## 传送带指令

`belt_cell` 每轮只接受一次 `sort`，不与按键或推送圆片混用。按颜色可指定红、绿、蓝，按初始画面位置可指定最左、中间、最右。编译后的 `part` 字段只接受 `red`、`green`、`blue`、`leftmost`、`middle` 或 `rightmost`。例如“把中间的积木送到收集槽”生成 `[{"op":"sort","part":"middle"}]`，由控制器在画面中判断颜色。

```sh
make robot
work=$(mktemp -d build/belt.XXXXXX)
python3 tools/robot_task.py belt_cell '把中间的积木送到收集槽' --seed 4 --out "$work/one"
```

## 指代与程序格式

`key`、`puck` 和 `target` 都使用下表中的规范值。颜色或位置各选其一。位置按相机画面中同类物体的相对位置解释，近和远按画面纵坐标判断。

| JSON 规范值 | 中文示例 | 英文示例 |
| --- | --- | --- |
| `red`、`blue`、`gold`、`green`、`violet` | 红、蓝、金、绿、紫，可加“色” | red, blue, gold, green, violet 或 purple |
| `leftmost` | 最左边、左侧 | leftmost, left |
| `rightmost` | 最右边、右边 | rightmost, right |
| `nearest` | 最近、最下方 | nearest, closest, bottommost |
| `farthest` | 最远、最上方 | farthest, furthest, topmost |

“把最左边的圆片推到右边的目标区”会生成 `[{"op":"push","puck":"leftmost","target":"rightmost"}]`。编译器保留这些指代。执行端仍需依据传感器确认具体物体、唯一性与可达性。编译成功无法保证场景里一定有指定的键、圆片或目标。

JSON 数组里的每一项必须恰好包含 `op` 和对应动作的参数。`press` 只接受 `key`，`push` 只接受 `puck` 与 `target`，`sort` 只接受 `part`。JSON 直接使用小写规范值，别名只适用于自然语言。禁止额外字段、重复字段、坐标或嵌套控制流。

## 错误与 Python API

出现未知成分、缺少动作、次数超限或歧义时拒绝整个任务。例如“按红、蓝键两次”不能确定要重复哪个键。“按两次红键，再按白键”的第三步无法识别，命令行退出码为 2，只输出下面的错误。

```json
{"ok":false,"error":"invalid_key","step":3}
```

把 `sim/robot/examples` 加入 `PYTHONPATH` 后可直接调用。两种入口成功时均返回新的动作列表，失败时抛出 `TaskError`（继承自 `ValueError`）。`code` 是错误标识，`step` 是可以定位时从 1 开始的动作序号，其余情况为 `None`。

```python
from instructions import compile_task, validate, TaskError

try:
    program = compile_task("按红键两次，再按蓝键")
    assert validate(program) == program
except TaskError as exc:
    print(exc.code, exc.step)
```

`compile_task(text)` 接受自然语言或原始 JSON 文本。`validate(program)` 只接受已解析的 Python 动作列表。如需识别 JSON 重复字段，请把原始文本交给 `compile_task`，普通的 JSON 字典解码会丢掉重复项。

运行 `python3 -B sim/robot/tests/instructions_test.py` 可独立检查两种语言、展开上限、全部指代组合、错误处理和命令行输出。
