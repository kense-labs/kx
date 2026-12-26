# KX Enterprise GA Specification & Verification Matrix

> 状态说明：本文原有 v3.0 四机矩阵属于历史记录和格式参考。v4.0 当前发布判定以 [KX 企业 GA 执行计划](KX_ENTERPRISE_GA_EXECUTION_PLAN.zh-CN.md) 及其绑定的 `kx.v4.*` 证据报告为准。没有当前 commit、锁文件、工具链、驱动、backend、场景 digest 和 `all handles -> 0` 证据的条目必须保持 `pending`，不能继承历史数字。

This document defines KX's production readiness guarantees, verified cross-platform hardware matrix, API stability tiers, operational controls, and release procedure for **KX v3.0.0** (Unified Live UE5.5-Class Pure-K Production Engine).

## 1. Verified 4-Platform Hardware & Backend Matrix

All four OS/GPU stacks below were verified against the exact same pure-K source tree (`277` modules, `959` local imports, `0` audit warnings, `0` `vendor/` copies), paired with **KX v3.0** Waves G–L (Single-Source-of-Truth Live RDG Transient Aliasing saving **48%** real frame RT VRAM across 17 live passes -> 12 physical GPU textures / `128->123` GPU handles + Async Compute Barriers & Cross-Queue Fences; Live GPU 4-LUT Hillaire Physical Sky + Streaming Nanite GPU Page Pool + 3D MDF Atlas GPU + Unified Skin+Morph Motion Vectors; Non-Blocking Concurrent `task_scope` Async IO Ring + `world_runtime` WorldPartition/OFPA/DDC Streamer + Chunked ADPCM Audio Streaming; Formal 6-Stage `UWorld` Gameplay Tick DAG + 64-player Authoritative UDP Dedicated Server `kx_server`; Unified Live-World Interactive KX Studio + 65-tool Pure-K MCP v3.0 with 42 reflected ClassDB types; Production CLI `kx_cook --world --out --platform --ddc --verify` + `gpu_frame_bench`) and **`k-gfx` v1.3** (Precompiled Shader Bytecode Loader `SHADER_FMT_SPIRV`/`DXBC`/`DXIL`/`MSL`, `gfx::compute_from_bytecode`, `gfx::vram_budget`, `gfx::shader_format_active`, Windows DXIL SM 6.0+ / FXC fallback, HDR10/PQ negotiation, Batched CopyPass, VRAM/GPU telemetry, 16 lock-free streaming audio ring voices):

| Platform & GPU | Graphics Backend | Static & Formal Gates | Core, v3.0 Full Integration, Dedicated Server, Bench & Production E2E | Memory / Handle & Soak |
| :--- | :--- | :--- | :--- | :--- |
| **macOS arm64** (Apple Silicon) | Apple Metal (default) | `k audit`, `k check` (`0` warnings), **175/175 (100%) `engine/domain/*.k` K SMT (`728` obligations: `5` compiler + `723` SMT, 0 bad)** (`k v0.9.3 --solver builtin`), **79 TLA+ / 158 TLC configs + 79/79 mutants** | All `Makefile` gates: `test` (`engine-test` + `voyager-test` + 34-preset Robot MCP + `udp-game-test` + `leak-test`), `ue5-v3-test` (`ue5_v3_full_integration_e2e` ALL Waves G–L + `kx_cook --world bite_size_town.kxworld --verify`), `kx-server-test` (64p authoritative UDP), `gpu-bench` (60f `p50=8.436ms`, `p95=20.728ms`, `48%` RDG VRAM saved), `ue5-v2-slice-test`, `ue5-production-test` (all 7 workstreams), `ue5-parity-test` (10 pillars), `gpu-vnext-test` (`127->0`, 48% VRAM saved), `net-ue5-test`, `mcp-smoke` (KRun Guest), `mcp-daemon-test` (**65 tools / 42 reflected types / 58 JSON-RPC**), `bench` (`vec_env4t=9.82M steps/s`, `1t==4t`), `k-gfx` v1.3 Metal (`fmt=8` live MSL compute + `vram_end=0`) | Strict zero leaks (`all handles -> 0`, `127->0`, `resource_leak_tests --native` `123->0`) |
| **macOS x86_64** (Dual **AMD FirePro D700** 6 GB) | Apple Metal (discrete AMD GPU, GPUFamily macOS 2) | Cross-compiled `Mach-O x86_64` offline locked build (isolated `K_HOME`) | `engine_tests`, `mcp_smoke_tests`, `ue5_v3_full_integration_e2e` (ALL Waves G–L), `kx_server --self-test` (64p UDP), `kx_cook --world bite_size_town.kxworld --verify`, `gpu_frame_bench` (60f `p50=15.231ms`, `p95=22.862ms`), `ue5_production_e2e_tests` (all 7 workstreams), `gpu_ue5_parity_e2e_tests` (10 pillars) | Strict zero leaks (`all handles -> 0`, `resource_leak_tests --native` `123->0`) |
| **Windows 11 x64** (**NVIDIA GeForce RTX 4090** 24 GB, Driver `610.74`) | **Default Direct3D 12** (SM 6.0+ DXIL via `dxcompiler.dll` + FXC fallback) + **Vulkan** (`SDL_GPU_DRIVER=vulkan`) | `k audit`, `k check`, **175/175 (100%) K SMT (`728` obligations, 0 bad)** (`k v0.9.4 --solver builtin`), **80/80 FXC** (`d3dcompiler_47.dll`), `k-gfx` v1.3 DXIL (`fmt=4`, `dxil=true`, `474us`, `budget_mb=65360`) + FXC fallback (`fmt=2`, `dxil=false`, `677us`) | `engine_tests.exe`, `mcp_smoke_tests.exe`, `ue5_v3_full_integration_e2e.exe` (ALL Waves G–L), `kx_server.exe --self-test` (64p UDP), `kx_cook.exe --world bite_size_town.kxworld --verify`, `gpu_frame_bench.exe` (60f **`p50=3.788ms`**, `p95=5.871ms`), `ue5_production_e2e_tests.exe` (all 7 workstreams), `gpu_ue5_parity_e2e_tests.exe` (10 pillars), dual-backend D3D12+Vulkan flagship suites | **10,000-frame D3D12 soak** (`20.55s`, **486.7 FPS**, RSS `-6.7 MB`); **Session 1 live Win32 windowed D3D12 resize + minimize/restore** (`misuse=0`); `resource_leak_tests.exe --native` (`123->0`); `all handles -> 0` |
| **Linux Ubuntu 24.04** (Clang 18.1.3) | **Vulkan 1.3** (Mesa 25.2.8 Lavapipe headless) | `k audit`, `k check`, **175/175 (100%) K SMT (`728` obligations, 0 bad)** (`k v1.0.1-rc.1 --solver builtin`) | `engine_tests`, `mcp_smoke_tests`, `ue5_v3_full_integration_e2e` (ALL Waves G–L), `kx_server --self-test` (64p UDP), `kx_cook --world bite_size_town.kxworld --verify`, `gpu_frame_bench` (60f `p50=183.149ms` SW Vulkan), `ue5_production_e2e_tests` (all 7 workstreams), `gpu_ue5_parity_e2e_tests` (10 pillars), `k-gfx` v1.3 Vulkan (`fmt=1` SPIR-V, `copy_passes=1`, `vram_end=0`) + streaming audio ring | `resource_leak_tests --native` (GPU `123->0` + Box3D `4->0` + Audio `10->0` + UDP `1->0`); `all handles -> 0` |

## 2. API Stability & SemVer Policy

KX follows **Semantic Versioning (`MAJOR.MINOR.PATCH`)** starting at `1.0.0`:

- **Tier 1 — Stable / Frozen across `1.x`**:
  - Core domain & deterministic simulation modules (`engine/domain/*`) verified by K SMT contracts and TLA+ invariants.
  - Declarative scene & interchange formats: `.kxworld` IR v2 JSON schema, OpenUSD `.usda` v2 (`UsdPreviewSurface` + `UsdSkel`) exporter/parser, and KTX2/glTF loaders.
  - AI-Native MCP JSON-RPC 2.0 tool schemas (`tools/kx_mcp_server.k` 65 tools / 42 reflected types, `tools/kx_mcp.py` 55 tools) and ClassDB reflected metadata (`engine/domain/agent_protocol.k`).
  - Robot Use stdin/stdout NDJSON protocol (`sim/robot/interfaces/protocol.k`).
- **Tier 2 — Evolving / Additive**:
  - Internal shader uniforms and render-graph pass layout (`engine/application/shaders_*.k`, `engine/application/render3d.k`).
  - Showcase game binaries (`games/breach`, `games/voyager`).
- **Deprecation Window**: Breaking changes to Tier 1 APIs require a major version bump and at least one minor release with deprecation notices in [CHANGELOG.md](../CHANGELOG.md).

## 3. Production Operations Runbook

- **Graphics Backend Selection**:
  - Default on macOS: Metal. Default on Windows: Direct3D 12. Default on Linux: Vulkan.
  - Override explicitly when needed via `SDL_GPU_DRIVER=vulkan|direct3d12|metal`.
  - Force headless CI/server rendering with `K_GFX_HEADLESS=1` (and `SDL_AUDIODRIVER=dummy` on Linux servers without audio devices).
- **Windows Direct3D 12 DXIL SM 6.0+ & DXBC Disk Cache (`k-gfx` v1.2)**:
  - `k-gfx` dynamically probes `dxcompiler.dll` (`%K_GFX_DXC_PATH%`, `PATH`, Windows SDK `x64`) using `LOAD_WITH_ALTERED_SEARCH_PATH` for native Shader Model 6.0+ DXIL compilation, with automatic fallback to `d3dcompiler_47.dll` FXC DXBC (forceable via `K_GFX_FORCE_FXC=1`).
  - Compiled DXIL/DXBC bytecode is cached under `%TEMP%\k_gfx_dxbc_cache\` using 128-bit FNV-1a keys, atomic temp-file + `MoveFileExW` replacement, and magic-header validation.
  - Set `K_GFX_NO_DXBC_CACHE=1` to bypass disk caching for clean cold-compile audits; set `K_GFX_HDR10=1` to request HDR10/PQ (`BT2020_ST2084`) swapchain negotiation when supported.
- **GPU Device Lost & Window Lifecycle**:
  - `k-gfx` detects `DEVICE_LOST` errors, marks the device lost, and exits the `gfx::frame()` loop cleanly without spinning; minimized `0x0` window extents are clamped safely to `1x1` and swapchains resize dynamically with zero misuse errors.
- **Profiling & Observability**:
  - `engine/domain/profiler.k` provides both rolling `p95`/`p99` JSON telemetry (`profiler::to_json`) and **Perfetto / `chrome://tracing`** compatible flamegraph JSON export (`profiler::export_chrome_trace_json`).
- **Zero-Leak Gate**:
  - Run `./build/resource_leak_tests --native` on any target OS to assert strict handle reclamation (`GPU 123->0` with live RDG 48% transient VRAM aliasing, `Box3D 4->0`, `Audio 10->0`, `UDP 1->0`).

## 4. Enterprise Release Sequence (3-Repo Closure)

Because KX strictly forbids `vendor/` copies and locks dependencies declaratively via `k.kcl` / `k.lock`, cut a GA release in this exact order:

1. **Publish `klang` (`>= v0.9.4`)**: includes the `cute_spirv.h` HLSL 3-arg `Interlocked*` fix + `core_unit_test.c` regression test.
2. **Publish `k-gfx` (`>= v1.3.0`)**: includes precompiled shader bytecode loader (`compute_from_bytecode`, `shader_format_active`, `vram_budget`), Windows DXIL SM 6.0+ compiler + FXC fallback, HDR10/PQ negotiation, batched CopyPass, `DeviceCaps`/`vram_bytes`/`gpu_finish_us`, and 16 lock-free streaming audio ring voices.
3. **Update & Tag `kx` (`v3.0.0`)**: run `k lock` against the published `k-gfx` v1.3 commit, run the full `.github/workflows/ci.yml` 3-OS CI matrix (`macos-arm64-metal`, `windows-x64-d3d12-vulkan`, `linux-vulkan`), and tag `v3.0.0`.
