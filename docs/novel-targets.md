# 同一工位的三处新目标

固定机型和种子，用 `tools/robot_station.py --path 3 --variant 2` 生成 E → F → G。工位的几何、动力学、三台相机、电机名称和极性都保持不变。切换路线只改变物理示范、验收目标和参考深度图。

| 参数 | 路线 | 可检查的能力 |
| --- | --- | --- |
| `--variant 0`（默认） | A → B → A | 回到已经到过的站点 |
| `--variant 1` | C → D → A | 换两个目标后回到 A |
| `--variant 2` | E → F → G | 三站都未在前两条路线中出现，末站也要重新定位 |

支持 `stamp`、`indexer`、`rail` 和 `swivel`。这四种机型都使用三站模式。可用 `python3 tools/robot_use.py --list` 查看 `trajectory.variants`。原先的 `variable_rigs.py` 和 `variable_holdout.py` 保留原接口，前三种机型的新路线由公共工位生成器提供。

## 生成和复核

从仓库根目录运行。示例用相同种子生成两条路线，比较原始机器，最后让 KX 重放新路线。

```sh
work=$(mktemp -d)
for v in 0 2; do
  python3 tools/robot_station.py stamp --path 3 --variant "$v" --seed 0 \
    --kx ./build/kx --out "$work/v$v"
done
cmp "$work/v0/original-model.json" "$work/v2/original-model.json"
python3 tools/robot_teach_path.py --verify "$work/v2" --kx ./build/kx
./build/kx robot run "$work/v2/model.json" --script "$work/v2/show.jsonl" --require-held
```

教师用关节命令驱动实体机构。KX 在每次停稳后测量工具中心和四元数，并记录三张 128 × 96 的深度图。每站要求位置误差不超过 3 厘米、朝向误差不超过 0.08 弧度、线速度不超过 0.05 米每秒、角速度不超过 0.10 弧度每秒，连续保持 60 步。工位生成失败时不会导出残缺路线。文件格式见[路径示教](teach-path.md)。

要让策略执行，按[路径控制](sequence.md)使用 `model.json` 和 `--reference "$work/v2/reference.json"`。示范指令 `show.jsonl` 供物理复核，不能作为经验来源。使用 `--learn-from` 时提供另一次已完成的策略运行目录。

## 独立物理回归

```sh
python3 sim/robot/tests/novel_targets_test.py ./build/kx
```

测试覆盖 `stamp`、`indexer`、`rail` 的开发种子 0 至 4，每台机器都跑三条路线。它按字节核对原始模型和旧版指令，独立重放每条示范并核对验收记录。每个新目标中心与旧目标、其他新目标和初始工具中心的距离都必须大于 9 厘米。种子 0 还会通过命令行再生成一次，核对全部文件。

这项检查只验证示范可达、目标分离和生成可复现。它不运行学习控制器，也不使用任务成功率挑选目标。其覆盖范围不包括 `swivel` 或其他种子。
