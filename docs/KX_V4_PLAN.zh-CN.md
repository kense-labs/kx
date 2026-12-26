# KX v4.0 深度优化与开发计划

> 当前版本说明：本文的 v3.0 数字是历史基线，不能作为 v4 GA 证据。当前工作树的验证结果以 [KX 企业 GA 执行计划](KX_ENTERPRISE_GA_EXECUTION_PLAN.zh-CN.md) 和绑定 `kx.v4.*` 报告为准。旧版本、旧锁文件和旧硬件报告必须重新核验。

本文把 KX v3.0 的现有能力拆成可验证的 v4 工作包。计划以主运行时、主渲染器和主 CLI 为唯一落点。任何只被独立测试调用的模块都不能计入完成度。

## 0. 基线判定

仓库文档记录的 v3 基线包含 277 个模块、175/175 Native K SMT、79/79 TLA+、实时 RDG 复用和 65 个 MCP 工具。工作树还包含未提交的 RDG、PSO、Nanite 流式、Cook、Server 与 k-gfx v1.3 扩展。它们必须在 v4 发布前重新从源码复跑，不能只引用历史 README 数字。

本机环境已确认 K v0.9.3、Zig 0.16.0 和 macOS arm64。当前离线构建受到两项环境限制。默认 K_HOME 的锁文件不可写，新的临时 K_HOME 又没有 Git 依赖缓存。网络无法解析 GitHub，因此完整 gfx 链接构建和四台远程机器验证尚未完成。此状态按 fail-closed 处理。

已经完成的本地证据如下。

| 范围 | 结果 | 证据 |
| --- | --- | --- |
| `rdg_graph.k` Native K | 通过 | builtin solver，10/10 obligations，counterexamples、vacuous、weak_spec、unknown、failed 均为 0 |
| RDG 同步计划 | 已接入 | `rdg_runtime::compile_and_allocate` 生成并保存屏障与跨队列 fence 计划，`render3d::render_frame` 在每帧 fail-closed 校验 |
| k-gfx 能力探针 | 已接入保守字段 | async compute、heap aliasing、bindless、mesh shader、ray query 默认为 false |
| 远程实机和完整链接 | 未完成 | 需要恢复依赖缓存并连接四台物理主机 |

## 1. 目标架构

v4 以四层边界组织。

1. `k-gfx` 负责原生设备能力、离线 shader artifact、PSO cache、队列和资源句柄。
2. `kx/engine/domain` 负责有界状态机、资源生命周期、调度和可证明的选择逻辑。
3. `kx/engine/application` 负责把 domain 计划接入 live frame、cook、server 和 Studio。
4. `tools` 与 `games/voyager/tests` 负责真实 CLI、实时 GPU、网络和泄漏门禁。

任何能力都必须在四层中留下证据。K contract 只证明局部状态性质，TLA+ 负责并发、屏障、流式和网络交错，实机测试负责后端行为和性能。

## 2. 六条工作线

### A. RHI v2.0

第一阶段先完成 artifact 和能力合同。

- 为 graphics 与 compute 统一定义版本化 artifact header。记录 stage、entry point、resource layout、bytecode format、device identity、compiler identity 和内容 digest。
- 将 graphics pipeline 从首绑 lazy creation 改为 cook 或启动阶段的显式 warm。PSO manifest 通过临时文件写入，再用原子 rename 发布。
- 扩展 `DeviceCaps`。只有原生后端同时提供查询和实际操作时，`has_async_compute`、`has_heap_aliasing`、`has_bindless`、`has_mesh_shader`、`has_ray_query` 才能置 true。
- SDL_GPU fallback 保留现有 bind、Texture 和 compute path，并把 fallback 选择写入 frame telemetry。

第二阶段按后端落地。

| 后端 | 原生实现 | 关键证明 |
| --- | --- | --- |
| Metal | `MTLSharedEvent`、`MTLHeap`、argument buffer、MSL artifact | heap alignment、queue serial、argument-buffer tier |
| D3D12 | direct/compute queue、`ID3D12Fence`、placed resource、descriptor heap、DXIL | adapter feature、fence wait/signal、descriptor generation |
| Vulkan | queue family、timeline semaphore、memory alias、descriptor indexing | feature bits、memory requirements、queue ownership |

### B. 多核帧流水线

- Game frame 和 Render frame 使用双缓冲 frame context，明确提交 serial、资源 ownership 和回收 fence。
- `task_scope` 只允许在父 scope 结束前回收。Draw、Cull、Sort、Uniform 编码按稳定 chunk 分片，输出按 chunk id 合并以保持确定性。
- 每帧记录 CPU submit、queue wait、GPU duration、P50/P95/P99、峰值 VRAM、handles live count。
- 目标场景固定为 100,000 个实例、百万三角形、动态多光源 VSM 和室内多次反弹 Lumen。任何 P99 尖峰或句柄未归零都会阻断发布。

### C. Nanite、Lumen、VSM 与材质规模化

- Nanite 把实例 Hi-Z 和簇 Hi-Z 变成同一 RDG live graph 的两个 pass，page fault 由 GPU request buffer 回传到 `nanite_stream`，压缩页进入 DDC。
- Lumen 以 surface-cache dirty region 为增量单位，进入稳定的 temporal denoise history。室内漏光场景必须有可复现的误差阈值。
- VSM 使用 16k clipmap，静态页和动态页分离，页预算进入显存 profiler。
- Material permutation 由 cook 生成增量 cache，Substrate 多层 BSDF 的 permutation key 必须进入 PSO manifest。

### D. 资产、物理和动画

- `kx_cook` 读取真实 source digest、依赖 manifest、toolchain、platform 和 cook flags。dirty closure 决定增量重烘焙。
- HLOD、Virtual Texture mip、Nanite page、USDC artifact 都使用同一 DDC key 规则。USDC 先支持有界 binary reader，再支持 composition。
- `debris_sleep` 的 island budget 必须接入 World3D rigid-body island，而不是只在 MCP pool 中模拟。
- Motion Matching 增加压缩动捕库索引、块级预取和实时解压。全身物理混合必须在同一个 animation tick 中记录 ownership。

### E. Studio 创作体验

- `kx_world` 增加资产浏览器、节点图、时间轴、Perfetto trace、GPU frame timeline 和 VRAM profiler dock。
- 所有 dock 使用统一高 DPI layout，UTF-8 文本走 SDF glyph atlas。布局审计必须保证控件边界不重叠。
- Studio 的 telemetry 直接读取 live `RdgPool`、`gfx::frame_stats`、PSO hit/miss、queue wait 和 handle table，不读取独立模拟数据。

### F. 联机和 dedicated server

- `kx_server` 从 logical sessions 扩展到 64 个真实 UDP endpoints。测试驱动注入 loss、jitter、reorder、dup 和延迟分布。
- 属性反射增量同步使用 schema version、field mask 和 monotonic sequence。无缝切图必须保留 authenticated session 与 replay window。
- 每个 endpoint 输出发送、接收、丢弃、重排、重传、快照大小和 tick skew。测试结束后 server、client、线程、socket 和 GPU handles 都必须为 0。

## 3. 交付波次

| 波次 | 内容 | 退出条件 |
| --- | --- | --- |
| v4.0-P0 | 基线冻结、依赖缓存、四机采集脚本 | 四台机器各有可审计 JSON，记录 compiler、driver、backend、handles 和 P99 |
| v4.0-P1 | RHI artifact、PSO manifest、保守 capability contract | 首帧 source compile 为 0，坏 cache 被拒绝，fallback 可复现 |
| v4.0-P2 | Game/Render 双缓冲和 task_scope 编码 | 100k 实例场景 CPU submit P99 达标且无未回收 context |
| v4.0-P3 | Nanite、Lumen、VSM、Substrate 规模路径 | 目标场景通过图像误差、显存、GPU 时间和 leak gates |
| v4.0-P4 | Cook、USDC、VT、HLOD、sleep island、motion DB | 改一个源资产只重烘焙 dirty closure，真实 world CLI 产物可加载 |
| v4.0-P5 | Studio docks 和 64 endpoint network harness | Studio telemetry 来自主路径，网络 impairment 报告可复现 |
| v4.0-P6 | 四机全量验证与发布报告 | 所有 gate 通过，`all handles -> 0`，否则发布阻断 |

## 4. 验证合同

每个新增或修改的 `engine/domain/*.k` 都必须包含有意义的 `requires`、`ensures` 或 `invariant`。`make verify-k` 要改为自动枚举受影响模块，并记录每个 entry 的 obligations。零 obligations、unknown、timeout、vacuous、weak spec 和 counterexample 都是失败。

并发和流式状态必须配套 TLA+ 模型和 planted mutant。首批模型包括 `RhiArtifactPublication`、`PsoWarmup`、`FrameContextOwnership`、`NanitePageStreamV4`、`LumenHistoryCommit`、`CookDirtyClosure`、`SleepIslandWake` 和 `NetImpairmentReplication`。

建议每次波次都运行以下门禁。

```sh
K_HOME=/writable/khome k audit
K_HOME=/writable/khome k verify engine/domain/<changed>.k --solver builtin --stats
make verify-tla-mutants
make ue5-v3-test
make kx-server-test
make gpu-bench
make leak-test
```

完整门禁还要在四台物理主机上执行。

| 主机 | 后端 | 必采数据 |
| --- | --- | --- |
| macOS arm64 | Metal | MSL artifact、heap/argument buffer capability、P50/P99、handles |
| Windows 11 `ssh 4090` | D3D12 | DXIL、FXC/DXC cache、direct/compute fence、VRAM |
| Linux `ssh orb` | Vulkan 1.3 | SPIR-V、queue family、timeline semaphore、descriptor indexing |
| macOS x86_64 `ssh macpro` | AMD D700 | fallback capability、shader rejection、zero leak |

## 5. 当前已实施的最小闭环

- `rdg_graph.k` 提供有界 pass/resource graph、dead-pass culling、transient slot coloring 和跨队列 barrier/fence 计划。
- `rdg_runtime.k` 在分配 transient texture 前编译同步计划，并把固定容量快照保存到 live pool。动态 root owner 不再嵌套，避免 K 类型系统阻断 Studio 主路径。
- `render3d.k` 在 live frame 前调用 `validate_sync_plan`，非法 queue、资源、步骤或 fence 关系立即 fail-closed。
- `k-gfx` 的 `DeviceCaps` 已有保守的 async compute、heap aliasing、bindless、mesh shader 和 ray query 字段。SDL_GPU v1 下这些字段保持 false。
- `k-gfx` 已接入第一垂直切片的 `ShaderArtifact`、`PsoArtifact`、纯 K SHA-256 digest、v1 兼容读取、compute artifact 加载和 live `pipeline_from_pso_artifact` warm 路径。坏 artifact 在进入 C backend 前被拒绝，PSO warm 失败会释放新句柄并返回失败。
- `render3d::init` 现在针对真实四 MRT G-buffer 目标执行主 PSO 预热，`Renderer3D.pso_warm_ok` 作为启动门禁。`pso_cache::Cache` 记录主路径 shader key，`kx_cook` 将版本化 PSO manifest 写入 `.kxpak` 并在 `--verify` 路径回读校验。`render3d::load_pso_manifest_file` 和 `kx_world --pso-manifest` 已把 manifest 校验接入 live 启动路径，错误 manifest 会在首帧前拒绝。
- `engine/infrastructure/pso_manifest.k` 在 legacy PSO1 body 外增加 KPS2 envelope、SDL backend/device/compiler identity 和 k-gfx SHA-256 body digest。Cook、runtime loader 和 UE5 vertical slice 共用同一 codec，旧 PSO1 只读兼容。
- `engine/infrastructure/cook_manifest.k` 已接入 `kx_cook` 主路径。KCM3 使用 SHA-256 记录平台、完整资产依赖边、可达闭包、源场景 digest 和 body digest，写入 `.kxpak` 并在 `--verify` 中执行损坏负测试，增量重烘焙可以据此拒绝陈旧 graph。
- `frame_pipeline.k` 提供两个固定上下文、提交 serial 和显式软件回收点。`render3d::render_frame` 直接调用 begin、并行确定性 chunk hash、record、submit。`gpu_frame_bench.k` 固定生成 100,000 个实例，执行 60 帧并硬断言 P99 ≤16.67ms、尖峰 ≤33.34ms、句柄归零。
- 新增 `FramePipeline.tla` 与 planted mutant，覆盖双上下文所有权、提交/回收守恒和最多两个 live context。Native K builtin 验证对 `frame_pipeline.k` 为 6/6 obligations，unknown、counterexample、vacuous、weak_spec、failed 均为 0。
- `k-gfx/RHI_V2_PLAN.md` 记录了原生后端的 API 边界、artifact 格式和硬件退出条件。
- `tools/v4_baseline.py` 现在生成 `kx.v4.baseline.v3`，同时记录 KX/k-gfx 提交、工作树状态、两份 lockfile 摘要和当前 domain 模块数。性能字段保持空值，直到对应硬件完成真实采样。
- `make kx-server-pressure-test` 显式暴露 64 endpoint 压力门禁。它复用 live `kx_server`，在真实 UDP socket 上注入确定性丢包、抖动、重复包和乱序，并要求所有 socket handles 最终归零。

这组改动建立了 v4 的第一真实接入边界。SDL_GPU 仍报告单 graphics queue，逻辑 Texture slot 仍使用兼容资源路径，原生多队列、placed-resource heap、Bindless、Mesh Shader 和 Ray Query 继续由 capability bits fail-closed 控制。k-gfx 已提供 SHA-256 artifact digest 和 manifest codec，Metal/D3D12/Vulkan 原生操作、四机实测和完整链接门禁仍是硬阻断。

## 6. 发布判定

只有当所有波次的源码、契约、TLA+、live E2E、性能报告和泄漏报告相互对应时，KX v4.0 才能标记完成。任何报告缺少主路径调用、硬件证据或句柄归零证据，都保持未完成状态。未经明确指令不执行 `git commit` 或 `git push`。
