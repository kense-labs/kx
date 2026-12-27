# k-gfx v2 发布准备

这份清单用于把本地 k-gfx v2 变成 KX 可锁定的正式 Git 依赖。发布前不能用本地 `path` 依赖替代 Git 仓库，也不能手工伪造 `k.lock`。

## 当前身份

- 包名 `gfx`
- 包版本 `2.0.0`
- 源码提交 `0bd989e5ca3bb416e1d8ae4a75eeb6874e704ed0`
- `k publish --dry-run` 生成的本地包 SHA-256 `6138f2f494475192d21efb71bb7d08e3060545af766c75a9bfca12da08a3a1e9`
- KX 当前正式 `k.lock` 仍锁定 `gfx 1.0.0`

## 网络恢复后的执行顺序

```sh
cd /Volumes/GXF-Q-8T/kense/k-gfx
k audit
k verify test/rhi_v4_artifact_test.k --solver builtin --stats
k publish
git tag v2.0.0
git push origin main --tags

cd /Volumes/GXF-Q-8T/kense/kx
k remove gfx
k add --name gfx kense-labs/k-gfx --version '>=2.0.0'
k lock
k audit
git diff -- k.kcl k.lock
```

锁定完成后必须确认 `k.lock` 同时记录 `2.0.0`、发布提交、包 digest 和 lock digest。随后在四台目标机器分别运行 host preflight，并重新生成 `kx.v4.ga.evidence.v1`。旧的 `1.0.0` 证据不能复用。

## 当前阻断

本环境无法解析 `github.com`，`k lock` 和 `git push` 均无法访问远程 refs。因此本地只保留 dry-run 身份和 fail-closed 证据，不把本地包标记为已发布，也不修改正式 `k.lock`。
