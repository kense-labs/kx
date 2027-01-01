# KX 与 UE5.5 公平对照基准方法学

本文定义 KX 与 Unreal Engine 5.5+ 进行画质、性能与长稳对比的统一科学口径。缺少同条件实测数据时，一律保持 `pending`，禁止以估算值或不同配置数据作排名。

## 1. 同条件锁定项（强制一致）

| 维度 | 强制要求 |
| --- | --- |
| **硬件与驱动** | 同一物理机、同一 GPU 驱动版本、同一操作系统版本、关闭无关后台负载并记录电源档位 |
| **内容与资产** | 同一组 3D 几何（glTF/USD）、同一材质贴图、同一灯光物理单位（lux/cd）与 EV100 曝光参数 |
| **相机与分辨率** | 同一双精度相机轨迹、同一视场角（FOV）；原生 3840×2160 与 1920×1080 分别建档，**超分/动态分辨率/插帧单独建档，不得混入原生 4K 120 FPS 结果** |
| **构建与校验** | 均使用 Release 优化构建；性能计时关闭验证层与截图回读，画质/正确性校验单独运行 |

## 2. 必采指标与统计口径

1. **冷启动与预热**：分别记录进程启动、PSO 预热（要求运行时着色器编译为 `0`）、首帧耗时与初始化至首帧结束总耗时。
2. **稳态帧时延分位数**：至少连续采样 720–900 帧，保留全部原始逐帧微秒样本，输出 `P50 / P95 / P99 / Max` 与超过预算帧数（60 FPS 为 `16.67ms`，120 FPS 为 `8.33ms`）。
3. **CPU 提交与硬件 GPU 时间**：分别记录 CPU 编码/提交耗时、队列等待耗时与真实硬件 GPU 时间戳（分通道：G-Buffer / Shadow-VSM / Nanite / Lumen / Post），附真实显示呈现频率 `present_rate_hz`。
4. **内存与显存**：同时记录进程峰值 RSS、专属显存峰值与 1,500+ 帧长稳斜率，退出时要求 `all handles == 0`。
5. **画质客观误差**：相对同一机位离线多采样路径追踪参考图（RGBA16F EXR），报告 FLIP、RMSE、PSNR 与最大误差坐标。

## 3. 复现命令

```sh
make rain-check
make rain-reference
make rain-profile RAIN_FRAMES=720
make gpu-bench FRAMES=900 REPORT=build/performance.json BACKEND=Metal HARDWARE_EVIDENCE=1
make v4-gate REPORT=build/performance.json
```
