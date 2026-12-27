# KX 对齐 UE5 的企业 GA 执行计划

本计划以当前源码和可重放证据为唯一依据，目标是把 KX 从具备大量 UE5 类功能的纯 K 引擎推进到可发布、可支持、可回滚的企业 GA。源码数量、历史 README 数字和孤立单测都不能单独证明 GA。

## 1. GA 定义与当前真实状态

KX 只有同时满足以下六项才可以标记为 GA。

1. **可构建**。四个平台使用锁定依赖构建，构建输入包含 K、k-gfx、编译器、驱动和平台身份。
2. **可验证**。修改过的 `engine/domain/*.k` 有真实契约，内置求解器没有 counterexample、vacuous、weak_spec、unknown、failed 和 zero-obligation 假通过。并发、流式、屏障和网络状态机通过 TLC 与 planted mutant。
3. **接入主路径**。能力必须由 `Renderer3D`、`kx_cook`、`kx_world`、`kx_server` 或正式测试入口触发。只被独立示例调用的代码不计入完成度。
4. **可观测**。每帧 CPU/GPU、队列等待、显存、PSO、页驻留、网络和句柄数据进入统一报告，并绑定源码与依赖摘要。
5. **可恢复**。设备丢失、坏 artifact、坏 Cook 产物、网络版本不兼容和中断升级都能 fail-closed，完成清理或安全回滚。
6. **可支持**。API、资产格式、网络 schema、升级手册、回滚手册、SBOM、许可证和已知限制齐全。

当前工作树已经有以下本地证据。

- KX `77218a5`，k-gfx `0bd989e`。
- 176 个 domain 模块通过 `k verify`，新增 Cook 和网络模块的 obligations 均为 SMT verified，错误计数为 0。
- `v4-wiring-audit` 15/15，`engine_tests`、`kx_cook`、KPSO artifact check 和网络报告正负门禁通过。
- Cook 已支持 KCM3 source digest、依赖闭包、材质和纹理变更传播。
- Iris 已支持 64 连接、schema、sequence、baseline、field mask 和重复/乱序拒绝。

以下项目仍是 GA 阻断项。

- KX 锁文件仍指向 k-gfx 1.0.0，需要先发布 k-gfx v2 并重新生成锁文件。
- Metal、D3D12、Vulkan 的原生队列、Fence、显存堆别名、Bindless、Mesh Shader 和 Ray Query 尚未取得实机证据。
- 真实四机性能、显存、零句柄和长时间 soak 报告尚未采集。
- 当前沙箱禁止 loopback UDP bind，网络真实运行只能保留 pending，不能转成 measured。
- 全量 AOT/PSO、HLOD、真实 Virtual Texture mip 驻留、USDC、Sleep Islands、压缩 Motion Matching 和完整 Studio dock 仍需进入主路径。

为验证本地 k-gfx v2 的 K 契约，已使用 `/private/tmp` 临时项目将 `gfx` 指向本地工作树。该配置只用于开发期验证，发布候选仍必须使用 Git 依赖并重新生成正式 `k.lock`。

## 2. 第一性原理和工程约束

GA 的最小不可约闭环是 `可重现依赖 -> 确定性状态/契约 -> live 主路径 -> 可观测性 -> 跨机证据 -> 可回滚发布`。每个工作包先写不变量和失败路径，再写最快路径。

- **状态确定性**。同一源码、artifact、seed、tick 和输入必须得到相同的 checksum、Cook digest 或 replay 结果。
- **资源守恒**。创建和销毁相等，Fence 完成前不得复用资源，结束时 `all handles -> 0`。
- **可发布性**。artifact 带版本、平台、设备、编译器、backend 和内容 digest，坏产物直接拒绝。
- **并发安全**。owner、sequence、barrier、Fence 和回收 serial 显式存在，交错由 TLA+ 覆盖。
- **证据闭环**。每项能力同时具备 live call edge、runtime telemetry、E2E、性能、泄漏和硬件报告。

## 3. 依赖波次

| 波次 | 目标 | 生产入口 | 退出条件 | 前置 |
| --- | --- | --- | --- | --- |
| G0 | 证据、依赖和版本闭环 | `k.kcl`、`k.lock`、GA tools | k-gfx v2 已发布，四机 preflight 可重放，证据 schema 生效 | 无 |
| G1 | Artifact/PSO v2 | `k-gfx`、`kx_cook`、`Renderer3D` | graphics/compute AOT 覆盖 100%，坏 artifact 拒绝，首帧 runtime compile 为 0 | G0 |
| G2 | Metal 原生后端 | Metal backend interface | queue、Fence、heap、argument buffer 成功和负路径通过 | G1 |
| G3 | D3D12 原生后端 | D3D12 backend interface | direct/compute queue、Fence、Placed Resource、descriptor heap、DXIL/FXC 通过 | G1 |
| G4 | Vulkan 原生后端 | Vulkan backend interface | queue family、timeline semaphore、memory alias、descriptor indexing、SPIR-V 通过 | G1 |
| G5 | 多核帧和回收 | `frame_pipeline`、`render3d`、`gpu_frame_bench` | Draw/Cull/Sort/Uniform 真并行，Fence retire 正确，100k 实例 P99 达标 | G2–G4 至少一个后端 |
| G6 | Nanite/Lumen/VSM/SVT/材质 | live RDG passes、page IO、telemetry | 1M triangles、室内多反弹、64 动态光源、VT mip 驻留和显存预算通过 | G5 |
| G7 | Cook/HLOD/USDC/物理/动画 | `kx_cook`、`world_runtime`、physics/animation tick | dirty closure、代理网格、USDC binary、Sleep Islands、Motion Matching 由 live CLI/World 使用 | G0、G5 |
| G8 | Studio 生产创作 | `kx_world` | asset browser、node/timeline、Perfetto、GPU/VRAM dock、UTF-8/SDF、高 DPI 无重叠通过 | G5–G7 |
| G9 | 64 客户端网络 | `kx_server` | 丢包、抖动、乱序、重复、分片重组、版本协商、无缝切图和 handles 通过 | G0、G5 |
| G10 | 四机 RC 与 GA | 全部入口 | 四台完整报告、长时间 soak、升级/回滚、SBOM 和签名证据通过 | G1–G9 |

G2、G3、G4 在 G1 后并行。G7、G8、G9 在 G5 后并行。关键路径是 `G0 -> G1 -> G5 -> G6/G7/G8/G9 -> G10`。

## 4. 工作包执行细节

### G0 证据与依赖闭环

- 发布 `klang >= 0.8.5` 和 k-gfx v2，禁止用本地 path 依赖替代发布依赖。
- 更新 `k.kcl`、`k.lock`，记录包版本、Git commit、package digest 和 lock digest。
- 生成 `kx.v4.ga.evidence.v1`。报告包含 `git`、`k_lock_sha256`、`k_gfx_commit`、`compiler`、`driver`、`host`、`backend`、`scene`、`test_digest`、`metrics`、`handles` 和 `status`。
- 报告使用临时文件、fsync、rename。身份不一致、过期或 pending 报告自动拒绝。

### G1 Artifact 与 PSO

- 定义 `ArtifactHeaderV2` 和 `PsoManifestV3`，记录 stage、entry、resource layout、compiler、device、backend、bytecode format、content digest 和 schema version。
- graphics 和 compute permutation 由 Cook 生成，按 backend、driver、device 和 compiler digest 分桶。
- 启动时只加载匹配 artifact。缺失、过期、格式不支持或 layout 不匹配直接拒绝，不回退到运行时编译。
- 将当前 PBR G-buffer warm 路径扩展到所有正式 pass，并记录 hit、miss、reject 原因。

### G2–G4 原生 RHI

统一接口包含 `backend_probe`、`queue_submit`、`fence_signal`、`fence_wait`、`heap_allocate`、`placed_resource` 和 `descriptor_table`。每个句柄绑定 owner、generation 和 release serial。

- Metal 使用 `MTLCommandQueue`、`MTLSharedEvent`、`MTLHeap`、argument buffer 和 MSL artifact。
- D3D12 使用 direct/compute queue、`ID3D12Fence`、Placed Resource、heap alias、descriptor heap、DXIL 和 FXC fallback。
- Vulkan 使用 queue family、timeline semaphore、memory requirements/alias、descriptor indexing、SPIR-V artifact 和 queue ownership。
- capability 只有在探针、成功操作和非法操作负测试都通过后才置 true。否则继续 SDL_GPU fallback，并记录原因。

### G5 多核帧流水线

1. 为每个 frame context 增加 command arena、upload arena、submit serial、retire Fence 和 owner state。
2. Draw、Cull、Sort、Uniform 编码拆成稳定 chunk，worker 只写自己的 arena。
3. 父 `task_scope` 结束前禁止回收输出，按 chunk id 稳定合并。
4. 只有 retire serial 完成后才能复用 frame context。
5. 记录 CPU submit、queue wait、GPU duration、P50/P95/P99、VRAM 和 live handles。

当前实现已将 `begin_frame` 和 `retire_completed` 分离。submitted context 不会再被隐式当作已完成，SDL fallback 只使用显式 frame boundary 回收，原生后端接入后必须由真实 Fence completion serial 驱动回收。`FramePipeline.tla` 同步建模了 serial、FenceComplete 和 Reclaim 约束。

固定验收场景包含 100,000 个实例、百万级三角形、动态 VSM 多光源和室内 Lumen 多次反弹。四机 60 FPS 硬门槛为 P99 `<=16.67ms`，任何帧尖峰 `<=33.34ms`。RTX 4090 和 Apple Silicon 的目标档为 120 FPS，CPU submit P99 `<=8ms`。

### G6 图形规模化

- Nanite 将实例 Hi-Z 与 cluster Hi-Z 作为同一 RDG 的两个 pass，GPU request buffer、压缩 page、ancestor fallback 和异步 IO 共同接入。
- Lumen 增加动态网格 Surface Cache dirty region、page ownership、版本和 teleport/material-change history reset，室内漏光使用固定相机和 golden image 回归。
- VSM 扩展为 16k clipmap，静态和动态 page pool 分离，移除每帧 CPU readback 依赖。
- SVT 使用带 mip、压缩格式、来源 digest 和 Fence owner 的 tile manifest，支持预算、预取、eviction 和损坏 tile 回退。
- Substrate permutation key 进入 PSO manifest，材质增量烘焙只触发受影响 permutation。

当前 live SVT pass 已将 feedback 数量、上传数量、预算、cache hit/miss 和 eviction 进入 Renderer3D 及 Studio telemetry。真实 mip 级资产驻留和跨后端 Fence 证据仍是 G6 退出条件。

### G7 资产、物理和动画

- HLOD 由 Cook 生成代理网格、简化参数和 digest，由 WorldPartition 加载。
- Virtual Texture 真实按 mip 驻留，统一 page IO、预算、eviction、GPU Fence 和句柄回收。
- 增加有界 binary USDC reader，验证 magic、版本、字节序、长度、composition 依赖和 digest。旧 USDA 只读兼容。
- `debris_sleep` 接入 live rigid-body island，增加大规模睡眠、唤醒、跨岛约束和层级预破碎应力图。
- Motion Matching 使用压缩动捕 chunk、索引、预取、解压和全身物理混合 ownership，统一在 animation tick 中完成。

### G8 Studio

- Asset Browser 直接读取 Cook manifest、DDC、WorldPartition 和 live load state。
- Node graph、timeline、undo/redo、selection、material graph 使用统一 dock layout。
- UTF-8 文本使用 SDF glyph atlas，禁止 ASCII sanitize 作为生产路径。
- Perfetto trace、RDG pass、PSO hit/miss、queue wait、VRAM、page residency 和 handles 直接读取 live runtime telemetry。
- 高 DPI 布局使用固定约束，截图回归检查控件边界、字体覆盖和无重叠。

### G9 网络

- 在现有 Iris schema 上增加客户端最低兼容版本协商、字段 schema digest、分片/重组、重传预算和 replay window。
- 无缝切图保留认证会话、复制 baseline、输入序列和 deterministic replay anchor。
- 压测使用 64 个真实 endpoint，固定记录 loss、jitter、reorder、duplicate、RTT、tick skew、snapshot bytes、resend 和 handles。
- schema mismatch、超长包、尾随字节、旧 baseline、重复 sequence 和重组超时都必须拒绝并可观测。

## 5. 统一门禁

每个 PR 执行以下命令。

```sh
k audit
make v4-wiring-audit
K_HOME=/writable/khome make verify-k
make engine-test
make ue5-v2-slice-test
```

每个波次执行以下命令。

```sh
make verify-tla-mutants
make ue5-v3-test
make kx-server-test
make gpu-bench FRAMES=900 REPORT=performance.json BACKEND=<backend> HARDWARE_EVIDENCE=1
make v4-gate REPORT=performance.json
make leak-test
```

发布候选执行以下命令。

```sh
make v4-host-preflight HOST=mac-arm64 BACKEND=Metal OUT_FILE=preflight.json
make v4-host-preflight HOST=win-4090 BACKEND=D3D12 SSH_TARGET=4090 OUT_FILE=preflight.json
make v4-host-preflight HOST=linux-orb BACKEND=Vulkan SSH_TARGET=orb OUT_FILE=preflight.json
make v4-host-preflight HOST=macpro-d700 BACKEND=Metal SSH_TARGET=macpro OUT_FILE=preflight.json
make kx-server-pressure-test REPORT=network.json
make network-gate REPORT=network.json
```

四台机器必须使用相同的场景、测试 digest 和锁文件。报告至少包含身份、渲染、artifact、资源、网络和完整性六组字段，且每组都带 provenance。

## 6. 企业运营和发布规则

- K API、Cook manifest、PSO manifest、复制 schema 和 Studio plugin 使用独立 schema version。旧产物可读但不能写回新格式。
- 错误日志包含 operation、resource/sequence、schema、backend、device、digest 和 recovery action。
- 设备丢失、shader reject、Cook reject、网络 schema reject 和内存预算超限进入可查询事件流，并保留 crash dump、GPU marker、Perfetto trace、frame capture 和 deterministic replay anchor。
- 生成 SBOM 和许可证清单，依赖只通过 `k.kcl`/`k.lock` 获取，禁止 `vendor/` 拷贝。
- P0 阻断包括错误 lock、硬件身份不匹配、运行时 shader compile、unknown 验证结果、TLC mutant 未命中、P99 超标、句柄泄漏、报告篡改和不可回滚升级。
- P1 阻断包括后端能力缺失、Cook 闭包不可复现、Studio telemetry 脱离 live runtime、网络重组不完整和缺少 device-lost 恢复。
- 任何证据缺失都保持 `pending`，不得以源码数量、历史报告或合成样例替代。

最终 GA 包包含源码 commit、k.lock、k-gfx commit、四机 preflight、四机性能报告、TLC/mutant 报告、E2E 日志、leak 报告、SBOM、升级/回滚演练记录和已知限制清单。只有这些文件的 digest 全部相互匹配，才允许打 GA tag。
