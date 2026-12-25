# 从深度图找到带挡边的装配槽

把工件从取件台搬到一个位置和方向会变化的槽内。槽底在目标托盘中央，四条实体挡边高 45 毫米、厚 40 毫米。按工件最宽外廓留出每侧 16 毫米的空隙。工件或手指碰到挡边会留下禁触记录，即使工件后来滑入槽内也会失败。

## 运行

在仓库根目录[构建 KX](robot.zh-CN.md) 后执行。下面让[双转臂](transfer-rigs.md)搬运一个易滑的长方体。

```sh
work=$(mktemp -d build/socket.XXXXXX)
python3 tools/robot_transfer.py scara near --rig 0 --wiring 7 --seed 7 --view 7 \
  --family box --condition slick --socket 51 --out "$work/run"
./build/kx robot run "$work/run/model.json" --script "$work/run/actions.jsonl" \
  --require-held > "$work/replay.jsonl"
```

`--socket` 是装配槽的独立种子，可取 0 至 2147483647。省略此参数时沿用普通托盘。装配槽中心 X 在 0.86 至 1.09 米之间，Z 在近盘或远盘标称位置的 ±70 毫米内，绕 Y 轴转角在 ±0.65 弧度内。查看 `policy.stderr` 的 `seat` 事件可读到视觉估计。查看 `summary.json` 中的 `safety`、`checkpoints`、`goal` 和 `replay_identical` 可核对接触、落位和回放。

## 视觉与验收

[场景安装函数](../sim/robot/examples/socket_tray.py) `install(scene, seed)` 在夹爪和水平机构配置完成后调用一次。它移动托盘与底座，重建挡边并更新悬停、落盘、释放和最终目标。悬停目标比落位高 30 毫米。四处的中心距离容差均为 14 毫米。长方体和阶梯条按槽的完整四元数检查方向，容差 0.055 弧度。圆筒、瓶状件和线轴使用正方形槽，检查直立姿态，允许任意偏航。

`locate(scan)` 只接收 `seat` 的 128×96 全幅测距图，返回世界坐标 `(x, z, yaw)`。圆形工件的 `yaw` 为 `None`。与[取件相机](grip-vision.md)不同，装配相机的内外参已知，眼点固定在 (1.12, 1.85, 0.32) 米，瞄准 (1, 0.25, 0.2) 米。轻微斜视可以减少边缘与像素行列重合时的定位误差。

定位时先用高度区分托盘、挡边和背景。把射线投影到托盘平面，利用已知的 1.12 × 0.96 米矩形外廓估计中心和角度。再用外沿附近落到地面的射线约束边界，并在 0.295 米高度检查四条挡边的长度、可见性和中央开口。定位依赖已知托盘尺寸、槽与底盘同心、空槽无遮挡等条件。缺边、缺帧或混入物体标签时拒绝定位。

## 独立检查

```sh
python3 sim/robot/tests/socket_tray_test.py ./build/kx
python3 sim/robot/tests/socket_tray_test.py ./build/kx --samples 2000
```

[测试](../sim/robot/tests/socket_tray_test.py) 默认检查 40 组布局。扩大到 2,000 组时，四种水平机构和五类工件轮换，使用 ±2 毫米测距噪声和 5% 掉点。实测最大槽中心误差 1.64 毫米，长槽最大角度误差 0.00134 弧度。

另有 35 次直接落槽试验，仅保留最终放置检查点和原目标。每类工件分别测试对中、偏心 15 毫米、偏转 0.06 弧度，以及朝四面各偏移 33 毫米。它们验证物理挡边和验收阈值。完整搬运成功率需要从实际夹取开始单独评估。
