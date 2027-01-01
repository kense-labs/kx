# KX 对齐 UE5 顶级 3A 游戏引擎的开发与优化计划

> 基线版本：`kx` 提交 `8209cd4`，锁定依赖 `k-gfx 2.0.0@1f25c39`、`k-ui 0.8.3`、`k-physics 0.8.5`。本计划承接 [KX v4.0 深度优化与开发计划](KX_V4_PLAN.zh-CN.md)、[KX 对齐 UE5 的企业 GA 执行计划](KX_ENTERPRISE_GA_EXECUTION_PLAN.zh-CN.md) 与 [M0/M1 旗舰渲染文档](m0.zh-CN.md)，以生产主路径接线、可重放硬件实测与形式化验证为唯一完成标准。

## 1. 当前基线与核心差距

| 维度 | 当前已落地能力 | 与 UE5 顶级 3A 引擎的核心差距（Gap） |
| --- | --- | --- |
| **架构与形式化** | 178 个 `engine/domain/*.k` 模块（768 项 K SMT 义务通过）、88 个 TLA+ 规范、CBMC 与 planted mutant 验证、严格 DDD 边界审计（`tools/architecture.k`、`v4_wiring_audit.py`） | 生产渲染路径存在 **三轨割裂**：`render3d.k`（7,001 行托管 SDL_GPU）、`native_scene_frame`（最小原生 RHI 样板）、`wet_scene.k`（旗舰雨巷独立前向渲染器），`ue5_gpu.k`（3,348 行）与主渲染器尚未完全合流 |
| **RHI 与着色器** | `k-gfx 2.0.0` 已有保守 `DeviceCaps`、KPS2 PSO manifest、M5/4090 独立原生像素/扩容/分通道计时回归通过 | `rhi_native_frame_path` 默认关闭；`k-gfx` 的最新原生句柄/退役/分通道计时修复尚未发布并锁定至 `k.lock`；缺 Linux Vulkan 实机证据；托管路径仍有首次预热长尾与部分原子返回着色器排列未覆盖 |
| **旗舰画质与 UE5 渲染管线** | M1 雨巷（92,908 三角形、20 光源、原生 4K）GB10 P50 6.7ms；托管路径 100k 盒体、实例 Hi-Z 跨端逐字节通过、24 层 PBR 材质、108 探针 GI、TAA/SSR/Bloom | 雨巷为静态烘焙六面阴影 + 近似反射，缺离线路径追踪参考、物理照度标定、动态遮挡物阴影与反射运动场；Nanite 缺 RDG 同图实例+簇双 Hi-Z 与 DDC 压缩页异步流式加载；Lumen 缺动态 Surface Cache 脏区增量更新与室内漏光回归；VSM 缺 16k Clipmap 与无 CPU readback 静态/动态页池分离；SVT 缺 mip 级真按需页 I/O |
| **多核性能与帧预算** | 双上下文 `frame_pipeline`、`retire_completed` 与 `FramePipeline.tla` 已接线；4090 100k 实例托管 P99 5.44–6.53ms | **M5 Metal 100k 实例 P99 18.4–22.8ms（未达 16.67ms 门槛，88%–92% 耗在显式同步等待）**；GB10 雨巷 4K 720 帧 P99 9.506ms（23 帧超 8.33ms）；`task_scope` 当前仅做确定性区间校验，未实现真并行剔除/排序/命令编码；缺硬件级整场景 GPU 时间戳与专属显存峰值采样；M5 62GB `peak memory footprint` 异常计量待排查 |
| **世界、物理、动画、AI、音频** | 领域层已覆盖 `world_stream`、`world_ofpa`、`asset_cooker`（KCM3）、`physics_ccd`、`xpbd_joints`、`chaos_vehicle`、`anim_motion_match`、`control_rig`、`state_tree`、`gas_abilities`、`audio_metasound`、`enhanced_input` | 多数高级子系统停留在 `domain` 契约或局部测试，尚未在统一 3A 活体世界（`world_runtime` / `kx_cook` / `Renderer3D`）中形成端到端主路径闭环 |
| **联机、SDK 与交付** | Iris 64 端点回环 36,036 ACK / 紧凑 4B 头 / 256 对象分片 / 切图 / 同槽重连 + CBMC 通过；`engine/kx.k` 独立 SDK 与 `games/flagship` 已建立单向隔离 | 联机仍为单进程回环，缺跨机异步网络、外部鉴权与长稳 Soak；`engine/kx.k` 仅暴露 `preview_material` 与 `render_wet`；GitHub Actions CI 在工具链版本与依赖检查步骤存在断层 |

## 2. 目标架构与五阶段路线图

1. **Phase 1：RHI v2 合流、零编译 PSO 与 CI/原生后端转正（G0–G4）**
   - 锁定 `k-gfx v2.1.0`（32 位代次句柄、Metal 命令退役、分通道硬件时间戳、Swapchain Resize/Capture）。
   - 补齐 Linux Vulkan 原生实机闭环（G4）与跨后端像素一致性门禁。
   - 升级 `PsoManifestV3` 覆盖全部 Graphics/Compute Pass，将 `gfx::pipeline_stats` 接入主路径，要求冷启动运行时着色器编译为 0。
   - 拆分 `render3d.k`（7,001 行）为模块化组件（遥测、后端、G-Buffer/光照/后处理通道），修复 `.github/workflows/ci.yml` 至 `klang v0.9.6`，升级 `tools/v4_wiring_audit.py` 支持从 `k.lock` 解析锁定依赖。
2. **Phase 2：旗舰画质跃升与 UE5 核心渲染管线规模化（M2 雨巷 + G6）**
   - M2 雨巷接入离线路径追踪参考图（`shaders_pathtrace.k`）、物理光强单位（lux/cd/EV100）、动态遮挡物阴影、反射运动场去重影与真实显示呈现时序（`present_rate_hz`）。
   - Nanite 2.0：实例 Hi-Z + Cluster DAG Hi-Z 合并为同一 RDG 活图双 Pass，GPU 缺页回传 `nanite_stream` + DDC 压缩页异步流式加载 + 原生 Mesh Shader / Compute 混合光栅化。
   - Lumen：动态 Surface Cache 脏区增量更新 + Radiance Cache + History Reset（`LumenHistoryCommit.tla` + 室内漏光 Golden Image 回归）。
   - VSM 16k Clipmap（静态/动态页池分离、无 CPU readback）、SVT 真按需 mip 页 I/O、Substrate 多层 BSDF 增量排列与 Niagara GPU 粒子/流体深度碰撞互通。
3. **Phase 3：多核帧流水线与极限性能优化（攻克 M5 P99 与原生 4K 120 FPS / 8.33ms，G5）**
   - 每 Frame Context 独立 Lock-Free Command/Upload Arena，解除每帧串行同步等待；Worker 线程真并行执行视锥剔除、分桶排序、实例打包与间接命令编码，按 Chunk ID 确定性合并。
   - GPU-Driven（Bindless + MDI，<50 次主场景间接调用）、Async Compute 跨队列重叠与 Transient Heap Aliasing（峰值显存降 30%+）。
   - 全场景分通道硬件 GPU 时间戳、排查 M5 62GB 异常内存计量、首帧预热与渲染解耦。
4. **Phase 4：3A 世界规模化——资产、开放世界、物理、动画、AI 与音频主路径闭环（G7–G8）**
   - KCM3 增量 Cook dirty closure、Cook 生成真实 HLOD 代理网格、World Partition 跨分区无卡顿流式装卸与断流恢复、有界 binary USDC reader。
   - `debris_sleep` 休眠岛预算 + XPBD + CCD + 层级预破碎应力图接入 `World3D` 活体物理岛。
   - 压缩动捕库 + Motion Matching + Control Rig + 全身物理混合统一在单 Animation Tick 闭环，Sequencer 音画同步与跳转确定性验证。
   - StateTree / EQS / Nav3D 动态障碍重算 / GAS 预测回滚 / MetaSound 实时 DSP 与设备热插拔 / 高 DPI SDF UTF-8 诊断面板无重叠回归。
5. **Phase 5：64+ 联机专用服、独立 SDK 生态与企业级 GA 交付（G9–G10）**
   - 跨物理机 64–128 并发异步 UDP 压测、外部鉴权与 24h Soak；维护 Iris CBMC 与变异验证。
   - 扩展 `engine/kx.k` 独立 SDK 至版本化 3A 公共 API（`World / Scene / Camera / Light / Asset / Physics / Anim / Audio / Net`），保持严格单向依赖边界。
   - 四机（M5 Metal / Win 4090 D3D12 / Linux Vulkan / macOS x86_64）同资产同视角 UE5.5 公平对照基准、SBOM 与可回滚企业 GA 发布包。

## 3. 性能与质量硬门槛

| 目标场景与硬件 | 指标 | 当前基线 | 目标硬门槛 |
| --- | --- | --- | --- |
| **100k 实例 + 1M 三角形 + VSM + Lumen**（Apple M5 Metal） | 整帧 P99 / 单帧峰值 | 18.4–22.8ms / 90–96ms | **P99 ≤ 16.67ms（60 FPS），峰值 ≤ 25ms，CPU 提交 P99 ≤ 4ms** |
| **100k 实例 + 1M 三角形 + VSM + Lumen**（RTX 4090 D3D12 / Linux Vulkan） | 整帧 P99 / CPU 提交 P99 | 5.4–6.5ms（仅盒体子集） | **P99 ≤ 8.33ms（120 FPS），CPU 提交 P99 ≤ 3ms** |
| **M2 旗舰雨巷 原生 3840×2160**（旗舰单卡） | 720 帧 P99 / 超 8.33ms 帧数 | 9.506ms / 23 帧 | **P99 ≤ 8.33ms，0 帧超时，附真实 `present_rate_hz` ≥ 119.5 Hz** |
| **长稳内存与句柄**（全平台 1,500+ 帧） | RSS 增长 / 退出句柄 | Breach +0.32% / 0 | **RSS 增长 ≤ 5%，专属 VRAM 稳态无爬升，`all handles == 0`** |

## 4. 统一验证门禁

```sh
k audit && make check && make sdk-test && make v4-wiring-audit
make verify-k && make verify && make verify-tla-mutants
make engine-test && make test && make gpu-hiz-test && make gpu-box-views-test && make leak-test
```

## 5. 已落地工程证据台账（Wave 1–23 / WP1–WP110）

| 能力域 | 已落地改动 | 实测状态（Fail-Closed） |
| --- | --- | --- |
| **CI 与编译质量** | `.github/workflows/ci.yml` 升级 `klang v0.9.6` + 官方 SHA-256；清理 `render3d.k` / `pso_manifest.k` / `cook_manifest.k` 全部冗余强转告警 | 已验证（KX 本仓 0 告警） |
| **RHI / PSO / RDG / 多核帧** | `render_telemetry.k` & `render_cull_plan.k` 零 `gfx` 抽离；`pso_manifest.k` KPS3 后端身份校验 + `kx_cook --verify` 实跑；`frame_pipeline.k` + `FramePipeline.tla` 3-in-Flight；`task_graph::run_chunked_work`；`rdg_runtime::build_ue5_aaa_frame_graph` 跨队列活图；`async_io_ring.k` 完成排空预算；`gameplay_tick.k` 自适应物理子步 | 已验证（SMT + `kx_cook --verify` + `engine-native-test`） |
| **G6 图形规模化** | `surface_cards.k` Lumen 脏面/历史重置、`mesh_sdf_bake.k` MDF Brick 分帧烘焙、`irradiance_probe.k` SH9 探针重照预算、`vsm_pages.k` 16k 动静分离、`virtual_tex.k` SVT 坏块回退、`substrate_slab.k` 增量 PSO 排列键、`niagara_fx.k` 距离 LOD、`restir_lights.k` 失遮挡重置、`bvh_gpu.k` BLAS Refit 预算、`nanite_stream.k` VRAM 压力上传预算、`het_volume.k` 体积步进预算、`sky_lut.k` 4-LUT 更新节流、`celestial_sky.k` 夜空极光帧率降载、`biome_foliage.k` 风场动画 LOD、`spline_mesh.k` 距离细分 LOD、`landscape_lod.k` 地形上传预算、`movie_queue.k` MRQ 子帧×AOV 预算、`post_volume.k` 后处理体积混合预算、`post_accessibility.k` 无障碍晕动上限、`measure_rain.py` 120 FPS 预算统计 | 已验证（SMT + 运行时正负例回归） |
| **G7 世界/物理/资产/动画/角色/AI/PCG** | `physics3d.k` 活体 `debris_sleep`、`physics_ccd.k` 扫掠预算、`trimesh_bvh.k` 可变形网格 Refit、`ballistics.k` 弹道步进预算、`mesh_slice.k` 网格切割预算、`chaos_field.k` 力场求值预算、`water_buoyancy.k` 浮力子步、`xpbd_joints.k` 关节 LOD 迭代、`usdc_reader.k` 有界二进制 PXR-USDC + `usd_stage.k`、`asset_registry.k` 增量扫描分片、`mesh_uv_check.k` QA 三角形预算、`ddc_cache.k` 单帧驱逐预算、`pak_archive.k` 预读预算、`world_ofpa.k` 脏 Actor 落盘批、`stream_sources.k` 多源区块提升预算、`world_partition_io.k` HLOD 代理与断流容错、`anim_motion_match.k` 压缩块预取与物理混合所有权、`anim_inertial.k` IK 距离 LOD、`anim_dynamics.k` 次级骨骼 LOD、`anim_montage.k` Notify 派发预算、`pose_warp.k` 足锁释放门限、`control_rig.k` 指令预算、`facial_rig.k` FACS 距离 LOD、`groom_hair.k` 距离 LOD、`pcg_graph.k` 每帧生成预算、`blueprint_vm.k` 帧图调度预算、`state_tree.k` 转移预算、`mass_crowd.k` 单帧 Tick 上限、`nav_hpa.k` 导航查询预算、`smart_object.k` 槽位预约限流、`squad_tactics.k` 掩体评估预算、`ai_director.k` 强度平滑步进、`gas_abilities.k` 预测回滚、`gameplay_cues.k` 突发预算、`attr_aggregator.k` Modifier 预算、`sequencer.k` 48kHz 音画同步、`chaos_vehicle.k` 湿地 TCS、`runtime_object.k` 热卸载抗 ABA | 已验证（SMT + `engine-native-test` + `gltf_tests`） |
| **G8–G10 音频/输入/UI/网络/存档/MCP/LiveOps** | `audio_metasound.k` 热插拔重连、`audio_acoustics.k` 声学射线探测预算、`audio_convolve.k` 卷积混响 LOD、`audio_ducking.k` 侧链闪避保底、`voice_chat.k` 并发说话人上限、`enhanced_input.k` 防卡键与重映射、`ui_control.k` 高 DPI 无重叠审计、`loc_table.k` UTF-8 审计、`dedicated_server.k` 准入令牌与限流、`rep_graph.k` 拥塞降载预算、`net_lobby.k` 大厅补位准入、`patch_manifest.k` 热更新带宽限流、`save_game.k` 自动存档安全轮转、`replay_stream.k` 回放时间轴钳位、`crash_report.k` v2 取证锚点、`profiler.k` Perfetto JSON、`engine/kx.k` 版本化 3A SDK、64 端点 Iris 压测、真实 UDP 端到端回归、65 工具 MCP 守护进程实测 | 已验证（**100/100 `v4-wiring-audit`** + **全仓 179 模块 849 项形式化义务全绿**） |
| **原生 GPU 实机链接与四机 GA** | `make sdk-test` / `make gpu-hiz-test` / `multi_asset_tests` / `sphere_tests` / 四机实测性能与 UE5.5 同条件对照 | **`pending`**（需联网预热 `k-gfx` SDL3/Nuklear FetchContent 缓存并接入四机实测） |
