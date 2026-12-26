# Changelog

All notable changes to KX are documented in this file. KX follows [Semantic Versioning](https://semver.org/).

## [1.0.0-rc.1] — 2026-12-26

### Pure-K UE5.5 + AI-Native Engine Parity (Waves 1–19)
- **Rendering & Virtual Geometry**: 2-Pass Hi-Z Nanite HW + SW Compute VisBuffer rasterizer, End-to-End Virtual Shadow Maps (VSM), 2-Clipmap Denoised Lumen GI + 6-face Surface Cards, live Streaming Virtual Texturing (SVT) + KTX2 BC7, Temporal Super Resolution (TSR) with Reactive Mask, live Material Graph VM hot-reload (0 shader stalls), 3×4 rotated TLAS GPU Path Tracer v3 (soft sun NEE + Russian Roulette), Heterogeneous Volumes, Substrate thin-film iridescence & local fog volumes, PostProcessVolume color grading, Depth Outline + CVD accessibility matrix, and Celestial Sky (aurora/stars/moon phase).
- **Physics, Destruction & Audio**: Multi-threaded Box3D rigid-body & welded structural destruction, continuous collision detection (CCD TOI), deformable TriMesh BVH refit, XPBD breakable joints, Chaos Debris sleep/budget pool, tearable Verlet cloth with self-collision, AnimDynamics/RBAN secondary bone chains, Control Rig VM, 52-channel FACS facial rig + lipsync, IMA-ADPCM 4:1 streaming audio, FIR convolution reverb, FM/ADSR/granular MetaSounds synth, and sidechain audio ducking + voice stealing.
- **Networking & Gameplay**: UE5 Iris delta replication + 64-tick server lag-compensation rewind over real UDP, Replication Graph spatial grid + dormancy budgeting, deterministic NetLobby host migration, GAS abilities + multi-layer Attribute Aggregator + ref-counted GameplayCueManager, HPA* hierarchical navigation with off-mesh links, Squad Tactics, World Partition multi-source union streaming, AssetRegistry bitmask queries, OpenUSD (`.usda` v2 with `UsdPreviewSurface` + `UsdSkel`) roundtrip, and Perfetto / `chrome://tracing` JSON profiler export.
- **AI-Native Interface**: 50 unified engine MCP tools (`kx_mcp_server`), 36 ClassDB reflected schemas, 44 World MCP tools, 55 unified Robot+World MCP tools, `.kxworld` IR v2 full roundtrip serialization + semantic scene diff, autonomous visual/narrative/craft/GAS diagnostics, deterministic headless AI playtest, and AI pacing director.
- **Formal Verification**: 256 K modules / 832 local imports (0 audit warnings), **129 K modules `570/570` native K SMT-Verified** (`--solver builtin`), and **72 TLA+/TLC specifications (144 configs, 72/72 planted mutants caught)**.

### Cross-Platform Hardening (macOS Metal, Windows D3D12 + Vulkan, Linux Vulkan)
- **Shader Portability & Cold FXC Performance**:
  - Fixed real GPU out-of-bounds vertex read in `shaders_nanite.k` (`v_base` double-addition & `tri_cnt` metadata index) that triggered `DXGI_ERROR_DEVICE_HUNG` on Direct3D 12.
  - Resolved all HLSL reserved keyword/intrinsic collisions (`shaders_pbr.k`, `shaders_post.k`, `shaders_nanite.k`, `shaders_hiz.k`, `sim/robot/presentation/studio.k`) — **80/80 embedded HLSL shaders pass Windows `d3dcompiler_47.dll` FXC**.
  - Eliminated FXC SSA inlining explosions in `shaders_texgen.k` (>45s → 2.88s) and `shaders_pbr.k` (Material Graph VM + 4-tap `perturb_normal` dynamic loop; paired with `k-gfx` 128-bit DXBC disk cache, warm D3D12 startup drops from 65.05s → **1.97s**).
- **Windows Portability**:
  - Fixed `games/breach/bin/breach.k` high-FPS UDP convergence timing and added `--native` zero-leak entry to `games/breach/tests/resource_leak_tests.k`.
  - Added Windows pipe-queue I/O, `CREATE_NEW_PROCESS_GROUP` + `taskkill /F /T` process-tree cleanup, safe `os.O_*` lookups, and LF stdout/stderr normalization across `tools/robot_*.py` and `sim/robot/examples/*_policy.py`.
- **CI/CD**: Added 3-OS GitHub Actions matrix (`.github/workflows/ci.yml`) covering macOS arm64 Metal, Windows x64 D3D12/Vulkan, and Linux Vulkan.
