# KX 企业级 GA 发布与回滚操作手册（Runbook）

本手册定义 KX 签发企业 GA Tag 前必须满足的 Fail-Closed 核验步骤、四机证据互锁清单与升级/回滚演练流程。

## 1. 四机实测矩阵（必须同源码、同 `k.lock`）

| 主机 | 后端 | 必交证据 |
| --- | --- | --- |
| Apple Silicon (`mac-arm64`) | Metal | `preflight.json`、100k 性能报告、KPS3 零编译、零句柄、长稳 RSS |
| Windows 11 (`win-4090`) | D3D12 | `preflight.json`、100k 性能报告、专属 VRAM 峰值、跨端像素报告 |
| Linux (`linux-orb` / `gb10`) | Vulkan 1.3 | `preflight.json`、Vulkan 验证层 0 错、雨巷 4K 720 帧、零句柄 |
| macOS x86_64 (`macpro-d700`) | Metal / Fallback | `preflight.json`、能力降级与坏 Shader 拒绝、零句柄 |

## 2. 发布前全量门禁清单

```sh
# 1. 依赖锁、独立 SDK、架构边界与 28 项活路径接线审计
k audit
make check
make sdk-test
make v4-wiring-audit

# 2. 形式化验证（Native K SMT + TLA+/TLC + CBMC + Planted Mutants）
make verify-k
make verify
make verify-tla-mutants

# 3. 引擎、Cook（KPS3）、网络 64 端点与泄漏门禁
make engine-native-test
make test
make ue5-v2-slice-test
make gpu-hiz-test
make kx-server-pressure-test REPORT=build/network.json
make network-gate REPORT=build/network.json
make leak-test
```

## 3. GA 证据包互锁与回滚演练

1. **生成与核验 GA 证据包**：
   ```sh
   make v4-host-preflight HOST=mac-arm64 BACKEND=Metal OUT_FILE=build/preflight.json
   make v4-ga-evidence OUT_FILE=build/ga.json HOST=mac-arm64 BACKEND=Metal STATUS=measured
   make v4-ga-verify REPORT=build/ga.json
   ```
2. **SBOM 与依赖审计**：所有依赖仅通过 `k.kcl` / `k.lock` 锁定，禁止 `vendor/` 拷贝；归档 `k.lock` SHA-256 与许可证清单。
3. **升级与回滚演练**：验证旧版 `PSO1`/`KPS2` 与旧版 `.kxpak` 可读但新写走 `KPS3`/`KCM3`；模拟坏包/错后端身份注入，确认 fail-closed 拒绝并安全回滚至上一版本，退出后 `all handles == 0`。
4. **签发条件**：仅当四机报告、形式化报告、网络报告与泄漏报告的 `git` commit 与 `k_lock_sha256` 全部一致且无任何 `pending` 项时，才允许签发 GA Tag。
