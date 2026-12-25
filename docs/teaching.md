# 从示范和反馈学习一条桌面指令

同一个圆片可能既是最靠近机械臂的圆片，又是最靠右的圆片。看一次示范，无法知道操作者按哪条规则选中了它。KX 可以先记下两种解释，再在另一张桌面上观察同一个任务。两个例子都符合的解释才保留下来。如果还有多个候选，运行工具会在启动仿真前返回错误。

示范由 KX 记录。在本例中，两个已有的控制器运行回合充当示范，操作者把它们命名为“分料出库”。[教学工具](../tools/robot_teach.py)只读取各次的 `observations.jsonl`。可以单独把这两个文件复制到新目录。学习时不需要原指令、动作文件、场景、引擎、策略日志和评分。

## 生成示范并学习

在仓库根目录运行，首次使用须先安装[构建工具和依赖](robot.zh-CN.md)。

```sh
k install --locked
make robot
d=$(mktemp -d build/teach.XXXXXX)
old='先按左边的键，再把最近的圆片推到最远的目标区，最后按右边的键'
python3 tools/robot_task.py scara "$old" --seed 3 --depth --out "$d/a"
python3 tools/robot_task.py plotter "$old" --seed 4 --depth --out "$d/b"
python3 tools/robot_teach.py 分料出库 --example "$d/a/observations.jsonl" --out "$d/one.json"
python3 tools/robot_teach.py 分料出库 --load "$d/one.json" --example "$d/b" --out "$d/before.json"
```

第一轮 `ready=false`。按键、圆片和目标区的选择共有四处歧义，见 `questions`。第二轮 `ready=true`，程序应为左键、近片送到远区、右键。`--example` 可以重复，传目录时只读其中的观测文件。`--load` 延续上次的教学记录。`--out` 要用新路径。

## 只说两次“选错了”

现在希望同名任务把圆片送到近侧。教师回看两个原始示范，对同一个动作各给一次负反馈。每个物体类别只有两个成员，所以能排除刚用过的那个。第一次反馈后，“最近”和“最右”仍然都符合要求。第二张桌面上它们指向了不同的落点。

```sh
python3 tools/robot_teach.py 分料出库 --load "$d/before.json" --attempt "$d/a" \
  --feedback '第2步目标区选错了' --out "$d/partial.json"
python3 tools/robot_teach.py 分料出库 --load "$d/partial.json" --attempt "$d/b" \
  --feedback '第2步目标区选错了' --out "$d/after.json"
```

两次都只给错误位置所属的步骤和字段。也可以[直接指定方向](route.md)，如 `--feedback '第二步目标区改成最近的'`、`--feedback 'step 1 key should be leftmost'`。负反馈需要 `--attempt`，正向指定方向时无需失败记录。每条纠正只能更新已有操作的对应字段。序号从 1 开始，支持键、圆片、目标区和对应英文。一次调用可用多条反馈修改不同字段。工具拒绝重复改写同一处或猜测不支持的语句。

## 换机器独立验收

把任务交给第三种机构。下列两轮都按“近片送到近区”评分。第一轮仍使用旧程序，预期只过 3 个阶段并返回状态码 3。第二轮加载纠正后的版本，预期完成 6 个阶段。两次使用完全相同的模型。

```sh
new='先按左边的键，再把最近的圆片推到最近的目标区，最后按右边的键'
python3 tools/robot_task.py compass 分料出库 --lesson "$d/before.json" --expect "$new" \
  --seed 8 --variant 3 --wiring 7 --post returning --out "$d/old" || test $? = 3
python3 tools/robot_task.py compass 分料出库 --lesson "$d/after.json" --expect "$new" \
  --seed 8 --variant 3 --wiring 7 --post returning --out "$d/new"
cmp "$d/old/model.json" "$d/new/model.json"
python3 tools/robot_decisions.py "$d/new"
```

- `--lesson` 必须和任务名匹配。它提供学习得到的符号程序，自动启用[纯测距](depth-table.md)和[现场辨认](discovery.md)。任务工具的 `--load` 仍用于可选的电机经验。它与教学工具的 `--load` 用途不同。
- `--expect` 只交给建立物理环境和验收条件的程序。省略时引擎按学习到的程序验收，能检查是否做到所学动作，不能据此判断学到的意图是否正确。独立对照需指定 `--expect`。任务变化可能改变触发扰动的工件，本例只改变目标区。
- `task.json` 的 `program` 是策略指令。`scoring_program` 是独立验收指令。`lesson.json` 保存本轮教学文件原文。[决策复核](decisions.md)重查它的摘要、名字和程序。策略子进程只收到自己的程序、观测和可选电机经验。
- 旧程序把圆片推向错误目标后，落位条件未成立。继续按最后一个键会被记为提前触键。`summary.json` 的 `safety.violation_at` 和 `passed` 可定位这一失败。该对照仅用于仿真。

## 如何从传感器学习

[推断代码](../sim/robot/examples/lesson.py)核对初始零位、时序、传感器字段、驱动量程、工具接触与释放、最后回零时的编码器和速度。结束前需要两次相隔至少 24 步的静止零位读数。根据按压行程识别每次操作，用压下前的深度图定位工具，再从之前的俯视测量判断它对准了哪个物体。有足够试探数据时还会独立拟合运动关系，拒绝工具图像和编码器相互矛盾的示范。推送后根据没有移动的圆片复原工件身份，再测量新落点。相对指代始终以最初的场景为准。

程序保存每一步的候选、示范摘要、接触行程的时间点和反馈记录。新增正例按对应字段求交集。收到负反馈时先移除对应物体的两个方向描述。如果旧规则全部被否定，就重新考虑对侧物体的两个方向。系统允许改变任务要求。相互矛盾的正例会被拒绝。传感器日志不能单独证明来源真实、任务完整或物理验收成功。选取正例时仍须核对来源及回放。

目前只支持 KX 桌面采样流程、固定俯视相机、已知高度范围、归零的三轴机构和[两件式桌面布局](workshop.md)。`--lesson` 学到的名字按原文匹配，程序最多八步，可组合既有按键和推片动作。这里没有训练自由语言模型或新关节控制器。没有让程序接触实体设备。

## 重做实验

```sh
python3 sim/robot/tests/teaching_test.py ./build/kx
python3 sim/robot/tests/evaluate_teaching.py workshop --episodes 80 --seed 38000 \
  --rig 9500 --variant 1400 --jobs 6 --out "$d/workshop"
python3 sim/robot/tests/evaluate_teaching.py feedback --episodes 36 --seed 38200 \
  --rig 9700 --variant 1600 --jobs 6 --out "$d/feedback"
```

[评测程序](../sim/robot/tests/evaluate_teaching.py)只用种子 3 和 4 的两个示范学习。两次负反馈由脚本提供。`workshop` 在五种机器上轮换八种中英文指令，`feedback` 对每个新模型分别测试纠正前、纠正后和纠正后换色。换色实验逐字节比较观测、动作、策略诊断和完整审计。测距噪声 ±5 毫米，掉点率 10%。各组种子是显式可重复的工程测试。每种机构的每个条件默认保留第一轮完整文件，所有结果写入 `results.jsonl` 和 `summary.json`。加入 `--keep` 保留全部记录。
