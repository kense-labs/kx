# 四种夹爪搬运机构

[transfer_rigs.configure](../sim/robot/examples/transfer_rigs.py) 给一份新生成的 [grip 场景](../sim/robot/examples/grip.py) 更换水平运动机构。它原地修改并返回场景，保留工件、托盘、测距、夹爪、载荷限制和任务检查点。所有机构初始掌心为 (−0.4, 1.34, 0) 米，朝向为零。重力和关节约束会使实际静止位置稍有偏移。

| `kind` | 机械结构 | `rig` 改变的部分 |
|---|---|---|
| `cart` | 正交 XZ 滑台 | 横梁跨度和纵轨长度 |
| `skew` | 两条非正交直线轨道 | 两轴夹角、倾斜方向和梁长 |
| `polar` | 立柱旋转，腕座沿径向梁移动 | 基座位置、初始伸长和梁长 |
| `scara` | 双梁肩臂和单梁前臂绕两根竖轴转动 | 基座、两臂长度和肘的折叠方向 |

两个旋转机构的基座在桌面负 Z 侧。SCARA 上臂用间隔开的两根梁承担前臂和悬挂夹爪引起的扭矩。每台机构都保留 `lower`、`yaw`、`jaw1`、`jaw2`，腕部偏航范围扩至 ±3 弧度。肩、肘旋转也会改变掌心的世界朝向。

`configure(scene, kind, rig=0, wiring=0)` 接受 0 到 2147483647 的机构种子。`wiring` 取 0 至 7，先按第 2 位决定是否交换两轴，再按第 0、1 位分别反转 `m0`、`m1` 的正方向和限位。滑轨位置以米计，转角以弧度计。两个轴在零位都能独立向正负方向探测 0.22。

```sh
python3 sim/robot/tests/transfer_rigs_test.py ./build/kx
python3 sim/robot/tests/transfer_rigs_test.py ./build/kx --substeps 8
```

[回归测试](../sim/robot/tests/transfer_rigs_test.py) 每种机构运行八组接线和几何组合。测试从真实轴和锚点求解逆运动学，在 KX 内逐轴试动，依次到达取件区四角和两处托盘，再回原位。另在第 111 步用[纯深度定位](grip-vision.md)检查初始视野。默认每步四个子步，32 组空载试验的最大水平误差约 1.50 毫米，最大高度误差约 3.29 毫米。测试只覆盖静置后的到位精度与可达性，未知机构辨识和带载搬运需要另行验证。
