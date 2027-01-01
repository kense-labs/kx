# KX

[English](README.md) · **简体中文** · [MIT](LICENSE)

KX 是用纯 [K](https://github.com/kense-labs/klang) 编写的确定性 2D 与对标寒霜（Frostbite）的 3D 游戏引擎。纯领域层通过 [KRun](https://github.com/kense-labs/krun) 执行确定性固定步长模拟；3D 运行时集成了 Box3D 多线程刚体破坏、实时可形变弹坑地形、`JOINT_WHEEL` 装甲载具、多通道 SDL3 GPU 渲染器（CSM + PBR + SSAO + Bloom/ACES + 16k GPU 计算粒子）、射线遮挡 HDR 空间音频，以及可交互展示游戏 **`KX Breach`（破壁靶场）**（`games/breach`）。

[机器人仿真](#robot-use-机器人仿真) · [构建与测试](#构建引擎) · [UE5 3A 演进路线图](docs/KX_UE5_AAA_ROADMAP.zh-CN.md) · [KX v4 企业 GA 执行计划](docs/KX_ENTERPRISE_GA_EXECUTION_PLAN.zh-CN.md) · [k-gfx v2 发布准备](docs/KX_GFX_V2_RELEASE_PREP.zh-CN.md) · [KX Breach 3D 展示](#kx-breach-3d-展示) · [形式化验证](#形式化验证) · [引擎架构](#引擎架构) · [AI 与回放](#ai-与回放) · [架构图集](docs/architecture/README.zh-CN.md)

## M1 旗舰项目雨巷

`make rain-preview` 打开实时运镜，空格暂停，R 切换干湿，Esc 退出。
参见[雨巷渲染、4K 实测与采样对照](docs/rain.zh-CN.md)。当前场景已通过 Linux Vulkan 离屏验证，照片级真实感与稳定 120 FPS 仍待验收。

## M0 独立引擎与旗舰项目

引擎包位于 `engine/`，旗舰项目位于 `games/flagship/`，通过 `import kx;` 调用公开接口。
从 [M0 构建、4K 采集与验收说明](docs/m0.zh-CN.md) 开始。当前样板用于校验材质和帧采集，照片级实时画质仍待验证。

## KX v4.0 第一垂直切片

当前工作树已把版本化 Shader/PSO artifact、带 SHA-256 的 KPS2 PSO envelope、KCM3 增量依赖 manifest、实时 G-buffer PSO 预热、双上下文帧流水线、确定性 chunk 工作和 100,000 实例基准接入生产渲染器。`kx_cook` 会在 cooked pak 中写入两类带版本 digest 的 manifest，并在 `--verify` 路径回读校验。

SDL_GPU fallback 仍是当前实际后端。运行时 PSO manifest 已接入 `Renderer3D` 和 `kx_world --pso-manifest`，错误记录会在首帧前拒绝。Metal、D3D12、Vulkan 的原生队列、显存堆别名、descriptor、Mesh Shader 和 Ray Query 必须完成实现并取得四机证据后才能开启。

发布证据采用 fail-closed 规则。运行 `make v4-baseline` 会记录 KX 与 `k-gfx` 提交、锁文件摘要、domain 模块数量和主机工具链，并保留真实性能字段为空。运行 `make kx-server-pressure-test` 会构建 live server，使用 64 个真实 loopback UDP endpoint 注入丢包、抖动、重复包和乱序，任何 socket handle 未归零都会失败。Metal、D3D12、Vulkan 和 AMD D700 的四机性能字段仍需实机采集后才能填充。

`make gpu-bench FRAMES=900 REPORT=performance.json BACKEND=Metal HARDWARE_EVIDENCE=1` 可以生成 `kx.v4.performance.v1` 报告。真实采样报告必须通过 `make v4-gate REPORT=performance.json`。门禁会拒绝 identity-only 报告、缺失指标、运行时 Shader 编译、帧时间超预算、句柄泄漏和缺少硬件证据的报告。

实机采样前运行 `make v4-host-preflight HOST=mac-arm64 BACKEND=Metal OUT_FILE=preflight.json`。远程主机增加 `SSH_TARGET=4090` 或其他已配置的 SSH 目标。预检只记录真实工具链和驱动探针，任一必需探针缺失都会返回非零。

使用 `make v4-ga-evidence OUT_FILE=ga.json HOST=mac-arm64 BACKEND=Metal STATUS=pending` 生成 fail-closed GA 证据包，再用 `make v4-ga-verify REPORT=ga.json` 校验。只有当前 commit、干净工作树、通过的 preflight、实测性能、全部门禁和零句柄同时存在时，报告才允许标记为 measured。

`make kx-server-pressure-test REPORT=network.json` 会把真实 64 UDP endpoint 压测写成 `kx.v4.network.v1` 报告。`make network-gate REPORT=network.json` 要求报告包含丢包、乱序、重复包、抖动、无缝切图、空间增量同步和零 socket handle 证据。

新增的 Iris 复制 envelope 使用 schema、单调 sequence、baseline 和 field mask，报告还必须包含 `replication_schema_version`、`replication_packets`、`replication_fields`、`replication_bytes` 与 `replication_acks`。`make v4-wiring-audit` 会从生产源码检查 RHI、RDG、帧上下文、Nanite、Lumen、VSM、SVT、Cook、PSO、Server 的 live 调用边。Cook 的 KCM3 manifest 会拒绝零 source digest、非法记录、重复 ID、越界边和 reachability 不一致，并在旧 manifest 不可读时全量重烘焙。

### macOS GitHub 访问

如果 macOS resolver 无法解析 `github.com`，请在真实 Terminal 中运行 `tools/fix_github_dns_macos.sh "Wi-Fi"`。脚本会先检查 resolver，只有解析失败时才修改 DNS，随后刷新缓存并验证 Git remote。确需强制刷新时再设置 `FORCE_DNS=1`。浏览器或 VPN 可能使用独立网络路径，浏览器能打开 GitHub 并不能证明沙箱终端可以建立 SSH 或 HTTPS socket。如果 DNS 已恢复但 SSH 的 22 端口仍被阻断，可显式把 remote 改为 `https://github.com/kense-labs/kx.git`，再使用已配置的 GitHub credential helper。

## Robot Use 机器人仿真

**[把 Agent 接入 KX Voyager V7](docs/agent-mcp.md)**。运行 `make agent` 构建，再用 `python3 -B tools/kx_mcp.py` 启动本地 MCP。11 个机器人工具和 44 个世界工具共用一个连接。用 `robot_use` 执行任务，或通过 `robot_step` 以 120 Hz 操作电机。回放核验后可把当前姿态加载到 [V7 世界](docs/voyager.md)中观察。只需 CPU 时加 `--robot-only`。

[统一操作入口](docs/robot-use.md)覆盖全部 34 个预设。运行 `python3 tools/robot_use.py --list` 可查看中英文指令、可选参数和单位。试试 `k task use -- roller '移到目标并停稳' --out build/first-run`。七种机器使用同样的两路匿名控制，策略从相机画面中测量位移，再决定采用位置、速度或加速度控制。

[先试提再搬运](docs/guard.md)。夹爪先在原地试提 20 毫米，滑落时逐级加力，仍夹不稳就停止。可让机器把先前搬过的工件逐件送回，也可用已知工况校准闭爪速度。

[看示范摆工件](docs/arrange.md)。同一句指令、同一张开局图，换几组示范就能让双指龙门机按长度排、配对颜色或两两交换。Agent 可以主动挑选下一次示范，借一个空位解开循环，每放一件都重新拍照。

[插销推动手柄](docs/fixture.md)使用直角滑台、斜轴滑台和旋转伸缩臂。Agent 先试探三路匿名电机，再用相机和接触反馈确定手柄能向哪里移动。相同起点和终点可以配不同导轨，另有卡死对照和逐步回放验收。

[摆正并轻放](docs/landing.md)让四种夹爪机器把工件放上不同高度的托盘。运行 `python3 tools/robot_use.py dual_arm '把工件摆正并轻放' --out build/seat`。控制器从深度图估算下放距离，感到托盘接住工件后分段减力，回放会检查每一步接触和松爪。

[双臂主动观察](docs/active-view.md)使用夹持间隙、两处关节角和深度图估计遮挡，选择新的相机位置并复查倾斜工件。运行 `python3 tools/robot_use.py dual_arm '换视角检查工件并取出关门' --out build/inspect`。手册中可生成有挡板的测试工位。

[拟合机器的运动响应](docs/fit-motion.md)可以把上一回合的试动观测用于三个新目标。`--fit-motion` 先做视觉校准，搭配 `--learn-from` 可用历史观测补足另一方向。遇到外形相似的小特征，控制器会主动试动，再核对局部深度差。新增[三轴极坐标检测臂](docs/novel-holdout.md)。

[换线后的经验复用](docs/retarget.md)支持三到八路匿名位置伺服。让四轴印章台、五轴分度台或七轴轨道臂完成一次任务，改变接线顺序和方向后，Agent 会重新试动、核对旧经验，再决定是否复用。默认自适应策略复测后仍看不到运动，就会停止发出动作。

[多站示范](docs/sequence.md)让 Agent 按顺序对齐工具，回访旧位置时利用之前的试动结果，伺服零点突变后再看图修正。用 `python3 tools/robot_station.py tower --path 3 --seed 130800 --out build/tower` 生成一台立柱臂。把生成的模型和参考图交给 `按示范依次对齐工具`，引擎逐站检查是否停稳。

[纯深度模仿](docs/geometry.md)可以对齐没有标志的扳头、直角驱动器和 C 形量规。在 `bench`、`lathe` 或 `mill` 工位使用 `按深度图对齐工具`。还可用[示范制题工具](docs/teach-depth.md)从物理回放生成验收目标和三幅深度图。

[三维位姿控制](docs/pose.md)可生成两种六轴工位。只给出匿名电机与参考照片，策略会选择相机、试动，再根据图像调整工具的位置和朝向。可用 `--demonstration` 从另一段实际仿真中拍摄目标姿态。

[机械臂](docs/probe.md)能通过试动与测距学习关节响应，换目标后复用标定，遇到电机反接会重新标定。龙门吊在搬运前先扫描障碍高度。

可让 Agent 使用仓库里的 [`$kx-robot-use`](.agents/skills/kx-robot-use/SKILL.md)，也可直接通过标准输入输出控制。引擎、模型解析、协议和渲染使用 K，Python 标准库用于示例控制器、URDF 转换和黑盒测试。构建使用 K 0.9.0、CMake、本机 C/C++ 编译器和 Make。默认仿真无需打开图形设备。

```sh
k install --locked
make robot
./build/kx robot list
./build/kx robot demo weigh --require-held
work=$(mktemp -d build/agent.XXXXXX)
python3 tools/robot_use.py spherical '移到目标并停稳' --out "$work/aim"
python3 tools/robot_use_verify.py "$work/aim"
python3 tools/robot_motion.py crane --delay 8 --kick .34 --seed 71 --out "$work/crane"
python3 tools/robot_motion_decisions.py "$work/crane"
python3 tools/robot_rhythm.py keys --wiring 7 --out "$work/keys"
python3 tools/robot_rhythm_decisions.py "$work/keys"
python3 tools/robot_grip.py 近盘 --condition slick --out "$work/grip"
python3 tools/robot_grip_decisions.py "$work/grip"
python3 tools/robot_task.py scara '先按红键，再把蓝色圆片推到绿色目标区，最后按金键' \
    --post crossing --seed 3 --out "$work/route"
python3 tools/robot_task.py belt_cell '把中间的积木送到收集槽' --seed 4 --out "$work/belt"
python3 tools/robot_practice.py polar --out "$work/practice" --noise-mm 5 --dropout .1 \
    -- python3 sim/robot/examples/panel_policy.py red blue gold green --attempts 1
python3 tools/robot_agent.py weigh --out "$work/sort" --noise-mm 2 --dropout .05 \
    -- python3 sim/robot/examples/weigh_policy.py
./build/kx robot demo dual_arm --require-held
python3 sim/robot/examples/dual_arm.py
python3 sim/robot/examples/inertial.py
./build/kx robot demo printer_cell --require-held
python3 sim/robot/examples/printer_cell.py --seed 42 --noise-mm 2 --dropout .05
./build/kx robot plan arm --goal -1.9 1.25 0
./build/kx robot demo walker --require-held
python3 sim/robot/examples/unload.py --dx .14 --dz -.1
./build/kx robot demo gantry --require-success
./build/kx robot demo gantry --view --visual parcel sim/robot/assets/parcel.gltf
python3 sim/robot/examples/park.py
python3 sim/robot/examples/recover.py
python3 sim/robot/examples/pick.py --episodes 100 --seed 0
make robot-test
make robot-verify
```

[同一个控制器](docs/transfer.md)能试动正交滑台、斜交滑台、旋转伸缩臂和双转臂，利用[基站测距](docs/ranges.md)学习水平驱动与掌心位置的关系。换接线后可复核旧经验，换位置和角度后可从测距图重新找到[实体槽](docs/socket-tray.md)。运行 `./build/kx robot demo fit --studio --view` 看装配，或用 `python3 tools/robot_transfer.py scara 近盘 --wiring 7 --socket 17 --out build/fit-run` 在新目录重新决策。

[自适应夹持](docs/grip.md)让双指夹爪在相机位置改变后重新定位，先试提 30 毫米，打滑时根据实测受力加力复试。放置时等托盘接住工件才松指。引擎逐步检查两指承受的载荷。用 `./build/kx robot demo grip --view --studio` 看固定回放，或运行上面的 Python 命令重新决策。

传送带持续运行时，[视觉分拣](docs/belt-policy.md)从俯视图中选取指定颜色或位置的工件，估计带速并控制侧向推杆。机械臂在[推送途中](docs/watch.md)也能用[局部扫描](docs/crop.md)发现障碍移动，暂停再绕行。用 `./build/kx robot demo belt_cell --studio --view` 或 `./build/kx robot demo watch --studio --view` 看两段记录。

五种桌面机构都支持 [`--discover` 现场辨识](docs/discovery.md)，包括[斜交滑台](docs/skew.md)和[直滑台摆臂](docs/compass.md)。第二轮可加 `--wiring 7 --load FIRST/experience.json`，反转三个驱动方向后重新验证经验。用 `python3 tools/robot_decisions.py EPISODE` 可在没有 KX 的情况下[复核策略决策](docs/decisions.md)。原有三套冻结标定仍可使用。

按左右、远近选键和推片时，用 [`--depth`](docs/depth-table.md) 让相机只测距。`--variant` [改变形状和布局](docs/workshop.md)，`--paint` 可单独换色。用 `tools/robot_teach.py` [把一组动作命名为「交叉送料」](docs/teaching.md)，示例只用两种布局下的示范观测 `observations.jsonl`，还可用人工反馈纠正。用 `--lesson` 按名字执行，`--expect` 单独指定评分目标。

用[中英文短指令](docs/instructions.md)让机械臂连续按键、推送圆片、回到原位。[绕障推送](docs/route.md)可使用现场辨识的参数，也可沿用按键面板上学到的冻结标定。首次观察后立柱受冲量移动，控制器再次测量并改道。引擎逐步检查[碰撞与重复触键](docs/contact-pairs.md)。用 `./build/kx robot demo route --studio --view` 看固定回放。

让[同一个控制器](docs/panel.md)操作直线滑轨、旋转伸缩臂和 SCARA 机械臂。策略从[颜色与深度](docs/rgbd.md)找到按键，试探电机，学习压头位置随关节目标变化的规律。`robot_practice.py` 在每次尝试后重建仿真，带着[上轮学到的运动模型](docs/practice.md)继续练习。`./build/kx robot demo scara --studio --view` 可观看预录演示。

[传感器闭环控制](docs/motion.md)用同一套程序操作双轴球台、起重机和零重力推进舱。提供一张目标图像，控制器会先试动电机，再根据 RGB-D 图像预测载荷运动。也可以用 `--sensor ranges` 改用测距读数。试试改变[电机延迟](docs/delay.md)或冲量，观察它如何重新停稳。

[定时练习](docs/rhythm.md)让同一个控制器从失败中辨认[八键键盘、八工位压机](docs/keyboard.md)和[四路悬锤](docs/chimes.md)的接线与延迟。可以用 `--imitate` 读取另一台机器的开关示范，用 `--respond` 接受快慢反馈，也能[合成实测琴音](docs/music.md)。引擎按每个[物理开关](docs/switches.md)闭合、断开的时刻独立评分。

[有界验收测试](docs/robot-verify.md)使用两件刚体的 8192 条运动序列，核对阶段顺序、持续达标、回放和重置。

试试[称重分拣](docs/weigh.md)。夹爪通过无标签深度图定位工件，再用[腕部六轴力传感器](docs/wrench.md)称重。运行 `python3 sim/robot/examples/weigh.py --masses 1.32 .58`，观察外形不变的两件工件如何交换目的地。可以接入[自己的策略进程](docs/robot-agent.md)，也可以用 `./build/kx robot demo weigh --studio --view` 观看[内置演示](docs/studio.md)。

[双臂取件与纠偏](docs/dual-arm.md)。工件在空中受扰时，夹爪用掌下测距发现偏转，另一条机械臂移动深度相机，主臂据此转腕并调整落点。运行 `python3 sim/robot/examples/dual_arm.py --impulse 0` 可对比无扰动时的动作。[无人机抗扰](docs/imu.md)演示如何用六轴 IMU 和测距恢复悬停。

[基础打印舱](docs/printer-cell.md)使用单个夹爪。`demo` 播放固定动作。Python 示例根据本次无标签深度测量估计倾角，检查双指受力，在空中扶正后送出舱门，最后放稳并关门。

34 个内置预设涵盖差速车停车、机械臂到位、龙门机搬运、传送带分拣、四点推力悬停、四足起身与[行走](docs/walker.md)、[吸盘取件](docs/printer.md)、[双指旋正](docs/gripper.md)、[空中扶正](docs/righting.md)、打印舱综合作业、双臂取件、称重分拣、五种机构的按键任务、绕障推送、动态避障、视觉分拣、夹持装配、定时按压、滚珠平衡、吊载防摆、多向推进、双滑轨、平面及球面五杆和摩擦轮速度台。用 `robot plan` 让引擎试算并回放验证动作。用 JSON 修改结构、负载和目标，以 120 Hz 固定步长求解刚体，读取关节、接触、机载视角和距离扫描，再录制动作复跑。这里使用简化碰撞几何，未提供实体硬件驱动。

[中文操作指南](docs/robot.zh-CN.md) · [完整协议与模型参数](docs/robot.md) · [URDF 支持范围](docs/urdf.md)

## 构建引擎

构建需要 K 编译器（`>= 0.8.5`）、Make 和 [Zig](https://ziglang.org/download/)。运行无头 KRun 测试与联机内核裁决还需要 [KRun](https://github.com/kense-labs/krun) 与 [knix](https://github.com/kense-labs/knix)。[Makefile](Makefile) 会自动查找同级目录 `../krun` 和 `../knix` 的构建产物，也可用 `KRUN` 和 `KRUN_KNIX_BIN` 指定路径。

```sh
git clone https://github.com/kense-labs/kx.git
cd kx
k install --locked
make                # 构建无头 KRun engine_tests
make test           # 模块边界 + KRun 引擎测试 + relay + breach 端到端、反僵尸/泄漏与 GPU 冒烟测试
make native-test     # 无需 KRun 的原生测试
make native-gpu-test # SDL3 GPU 和双进程回环验证
make leak-test       # 进程、资源回收与 RSS 稳定性
```

本机验证使用 K 0.9.0、Zig 0.14.1 和 KRun 2.2.0。macOS arm64 上某些优化后的 Linux 客体会异常退出，因此 Makefile 通过 `-Xclang -disable-llvm-passes` 跳过客体的 LLVM 中间代码优化，保留 K 和机器码优化。V7 引擎测试客体单独使用 C 编译选项 `-O0 -falign-functions=64 -fsanitize=undefined -fsanitize-trap=undefined`，触发未定义行为检测时直接中止。同时在本机开启调试检查执行同一组测试。这可能影响客体速度，原生 3D 引擎不受此设置影响。

## KX Breach 3D 展示

使用 [`$kx-scene-author`](.agents/skills/kx-scene-author/SKILL.md) 可让 Agent 导出蓝图、按 UID 修改对象、对照焊点和未选对象，再渲染修改前后的画面。

`games/breach` 是完全用纯 K 编写的寒霜风格 3D 破坏沙盒 MVP：

```sh
k task dev                               # 构建并启动交互式 3D 破坏靶场（1440x900）
make breach                              # 等价 Make 命令
make breach-bundle                       # 打包已签名 macOS build/KX-Breach.app
make breach-server                       # 启动由 KRun 内核裁决的局域网联机服务
k task dev -- --connect 127.0.0.1 18766  # 1-2 个客户端实时接入局域网房间
```

- **结构与地形**。焊接结构断裂后，按原物体的局部坐标、撞击位置和材料分级切分箱体或圆柱带。碎片继承颜色、材质和动量。可形变区域使用高度场进行碰撞检测。
- **驾驶与天气**。按 `V` 驾驶，按 `C` 切换驾驶舱，按 `L` 切换天气。执行 `make crossing-test` 可比较晴天和暴雨下各 20 秒的驾驶轨迹。[轮地遥测和雨刷验证](docs/vehicle.md)
- **场景与资产**。按 `F2` 编辑场景，用 `make build/scene` 构建离线编辑器。工具按 UID 定位方块并保存到新文件。草木与岩石按分区装卸，动态物理场景仍常驻。一个场景最多可将 16 个 glTF/GLB 按 UID 绑定到不同刚体，分别设置偏移和缩放。首个模型可以播放动画，其余模型保持初始姿势并随刚体运动。[场景编辑](docs/scene.md) · [资产格式](docs/gltf.md)
- **联机**。HTTP 局域网继续使用 KRun 裁决。本机双进程可选 UDP 模式，传递位置和有序事件，各自模拟刚体。[联机范围和验收](docs/network.md)
- **渲染、SSR、体积聚光、实时 GI、贴花、TAA 与 HDR 音频**：2 级 2048² Vogel-PCF 级联阴影、`RGBA16F` 13 材质三平面 PBR + Kaplanyan 高光抗锯齿 + 数据驱动材质 SSBO、64 盏动态光源 SSBO（爆炸、弹坑余火、RPG 尾焰、IFV 双大灯聚光、黄昏/暴雨探照灯）、实时 108 探针 3D 辐照度网格 GI（`DEBUG_GI`）、128 个持久化世界空间贴花（`DEBUG_DECALS`）、Halton(2,3) 抖动 TAA（`prev_view_proj` 重投影 + 3×3 YCoCg 钳制）、24 步湿面水洼屏幕空间反射（SSR）、8 采样屏幕空间接触阴影、3D 体积聚光光锥与 32 采样平滑丁达尔光柱、黄金/暴雨/黄昏天气预设（`L`）、16 采样 IGN SSAO、Bloom + FXAA + CAS + ACES、16k GPU 计算粒子以及峡谷早反射遮挡寒霜 HDR 音频。

## 形式化验证

[上游验证报告](verification/README.md)覆盖八个 TLA+ 规范（含 `PipeModelPipeline`）和 `R1`–`R15` CBMC 规则。`make verify` 运行[当前版本检查](verification/current-v7.md)，核对源文件、重跑模型并验证当前生成的 C。`make verify-frozen` 保留冻结证明入口，并会拒绝 Robot Use 带来的源文件变化。[早期独立检查](verification/independent-checks.md)与[模型审查](verification/anchor-review.md)基于 V7 之前的分支。[机器人合约](docs/robot-contracts.md)单独检查指定前置条件下的计时和检查点函数。

## 第一个系统

在仓库根目录将以下代码保存为 `movement.k`。示例给一个实体添加位置、碰撞体和速度组件，调用一次内置运动系统，验证实体从 (0, 0) 移动到了 (3, 0)。

```k
import engine.domain.ecs;
import engine.domain.spatial;

fn main() {
    var world = ecs::World { .. };
    let id = ecs::spawn(world);
    ecs::put(world, id, spatial::LOCAL, 0, 0);
    ecs::put(world, id, spatial::BODY, 1, 1);
    ecs::put(world, id, spatial::VELOCITY, 3, 0);
    spatial::integrate(world);
    let position = ecs::get(world, id, spatial::LOCAL);
    assert(position.x == 3 && position.y == 0);
    print("ok movement");
}
```

```sh
k run movement.k --stdlib .
```

## 引擎架构

KX 用领域驱动设计（DDD）划分模块职责，用实体组件系统（ECS）管理运行时状态。

![KX 整体架构与模块边界](docs/architecture/architecture.zh-CN.svg)

[13 个模块的架构与业务流程](docs/architecture/README.zh-CN.md) · [单帧调度](docs/architecture/frame.zh-CN.svg) · [输入记录与回放验证](docs/architecture/workflow.zh-CN.svg)

| 引擎分层 | 职责 |
| --- | --- |
| [领域层](engine/domain) | 纯 KRun 可确定执行的领域规则：ECS、快照、空间、动画、输入、会话、Q 学习、3D 破坏与焊接、粒子、HDR 音频、弹坑地形、`.obj` 解析与联机 `net_sync` |
| [应用层](engine/application) | 2D 插件/调度/精灵，以及 3D `physics3d`（Box3D）、`render3d`（SDL3 GPU PBR/CSM/SSAO/Bloom/Compute）与 `audio_mix`（48 kHz 过程式 HDR 混音） |
| [基础设施层](engine/infrastructure) | 网络请求、响应与 KRun 子进程调用 |
| [公开接口](engine/interfaces) | `engine.k`（二维管线）与 `engine3d.k`（寒霜风格三维组合根） |

[二维管线测试](engine/tests/engine_tests.k)中的 `engine_pipeline` 展示了完整流程。先调用 `engine::install_2d` 安装空间、动画和精灵系统，再用 `app::add` 注册自定义系统，调用 `app::compile_schedule` 编译调度表。每帧调用 `engine::update` 推进模拟并绘制精灵。系统串行执行，延迟命令在阶段边界生效。详见[架构说明](docs/architecture.md)。

## AI 与回放

- **策略学习**　[表格 Q 学习](engine/domain/learning.k)适用于状态和动作空间有限的任务。用 `learning::init` 初始化表格，调用 `learning::best` 选择动作，再用 `learning::learn` 根据奖励和下一状态更新表格。动作编号从 1 开始。
- **输入回放**　用[输入历史](engine/domain/input.k)按模拟步记录和查找输入。从相同的初始状态开始，按原顺序重新提交输入，即可验证确定性模拟结果。
- **状态恢复**　在阶段边界清空待处理命令后，调用 [`snapshot::capture`](engine/domain/snapshot.k) 保存内置组件，用 `snapshot::restore` 恢复世界。调度器、消息和外部类型化组件列由调用方另行保存。

## 参与开发

修改模拟逻辑时，请在 [引擎测试](engine/tests) 中补充回归用例，运行 `make engine-test` 和 `make boundaries`。如果修改了快照或输入格式，请说明对已有回放的影响。

## 许可证

[MIT 许可证](LICENSE) · Copyright © 2026 Kense Labs.
