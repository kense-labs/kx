# k-gfx v2 发布准备

这份清单用于把本地 k-gfx v2 变成 KX 可锁定的正式 Git 依赖。发布前不能用本地 `path` 依赖替代 Git 仓库，也不能手工伪造 `k.lock`。

## 当前身份

- 包名 `gfx`
- 包版本 `2.0.0`
- 源码提交 `1f25c39f491389f32d41209788c357fe9bb88e02`
- Git 依赖内容 SHA-256 `27a85a034152705d4112cb2148ac3e0320f02d272d2de865d018d01c7fcef863`
- KX 已通过 `k update --deps` 锁定该提交，`k audit` 通过。Git main 同步不代表已发布注册表包或版本标签。

## 锁定依赖验证

```sh
cd /Volumes/GXF-Q-8T/kense/kx
k audit
k check games/voyager/bin/kx_world.k --offline --locked --stdlib .
git diff -- k.kcl k.lock
```

锁定完成后必须确认 `k.lock` 同时记录 `2.0.0`、发布提交、包 digest 和 lock digest。随后在四台目标机器分别运行 host preflight，并重新生成 `kx.v4.ga.evidence.v1`。旧的 `1.0.0` 证据不能复用。
