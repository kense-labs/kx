# 工作树补充验证

**原始 `make verify` 门槛保持不变。** 在这次工作树中，19 个受保护路径有 9 个与 `10ef572` 不同。原命令在 `verification/verify.py` 的整文件比较处停止，尚未执行任何求解器。复核源文件和引用行段请见[源码审计](../docs/source-audit.md)。下面三项独立检查不会刷新基线、重定向锚点或执行历史流程中的 dmoka 审核脚本。

## 复跑

需要含提交 `0bbeacdc6b9cfc3951bf492d428aba8340ecdf21` 的 Git 克隆、Python 3.9+、K 0.9.0、CBMC 6.11.0、Kissat 4.0.1 和 Java 21。本次采用 [Kani 0.68.0](https://github.com/model-checking/kani/releases/tag/kani-0.68.0) 的 macOS arm64 发行包中的两个验证程序、[Temurin 21](https://github.com/adoptium/temurin21-binaries/releases/tag/jdk-21.0.13.1%2B2) 和 [TLA+ 1.7.4](https://github.com/tlaplus/tlaplus/releases/tag/v1.7.4) 的 `tla2tools.jar`。将 `k`、`cbmc`、`kissat`、`java` 放在 PATH 中，并把 `TLA2TOOLS_JAR` 设为 jar 的路径。脚本不下载程序。

本工作区内已准备好工具时可先执行以下命令。

```sh
source build/env.sh
proof="$PWD/build/active/proof"
export PATH="$proof/kani-0.68.0/bin:$proof/java/Contents/Home/bin:$PATH"
export TLA2TOOLS_JAR="$proof/tla2tools.jar"
```

在仓库根目录运行。每次使用新目录，完整运行后在各子目录内生成 `results.json`。求解器原始日志、生成的 C、每个检查单独使用的头文件和变异副本均保存在相应目录下。

```sh
mkdir -p build/active/proof
out=$(mktemp -d "$PWD/build/active/proof/run.XXXXXX")
export TMPDIR="$out"
python3 -B verification/current_bmc.py --out "$out/bmc" --jobs 4
python3 -B verification/verify_udp.py --out "$out/udp"
python3 -B verification/recheck_models.py --jar "$TLA2TOOLS_JAR" --out "$out/tlc" --jobs 3
```

三个脚本的成功退出码均为 0。任意检查失败时以非零码退出。结果依赖编译器的代码生成形式，未知的声明、找不到预期变异位置、求解器诊断或超时都应先检查对应的日志。

## 各项结论与限制

### 原有八条规则在新生成的 C 上是否仍成立

[当前 C 检查](current_bmc.py) 按字节核对 Git 归档中的八份 [CBMC 驱动](../bmc)、规则、规则散列和原提取及验证脚本。随后以 `k -O0 --no-bce` 重新编译 `engine/tests/engine_tests.k`。K 0.9.0 在 R3、R6 和 R7 各生成两个函数，原提取器要求匹配唯一的函数正文。新脚本按生成符号逐个提取原文，并匹配各自调用的读取函数。使用 K 的检查版运算和下标检查，保留驱动中的运行时断言、原输入域和展开界限，开启循环展开断言。检查的边界见[历史规则](bmc-rules.md)。

历史驱动用反向断言验证覆盖，原始 CBMC 日志会出现 `VERIFICATION FAILED`。脚本要求 CBMC 返回 10，所有列出的 `cover:` 断言均能产生反例，所有其他性质成功，条目数与求解器总计一致，并且指定的预言机断言存在。每个变异副本必须让对应规则本身失败。此工作树实测 8 条规则、11 个编译实例，46 项覆盖按实例合计 63 次均可达，11 个定向变异均被检出。重复实例不能增加独立规则数。这项检查不涉及未被驱动调用的函数，也不代表发布版优化或运行时整体通过验证。

### 新改动的 UDP 有符号字段

[UDP 专项](verify_udp.py) 编译[小型 K 入口](udp_probe.k)，从同一生成单元提取编码、解码、字节读写、限幅和单步更新函数。三个[独立驱动](udp_properties.c) 用 CBMC 的符号输入，正常运行要求 `VERIFICATION SUCCESSFUL`，再各运行一个有指定失败断言的负对照。

| 检查 | 输入与性质 | 负对照 |
| --- | --- | --- |
| U1 | 40 字节输入包，所有 32 位有符号移动量的小端表示、解码后 ±20000 限幅、序号与 epoch 非零、确认位低 20 位 | 发送 X 时误取 Z |
| U2 | 56 字节快照，四个有符号字段在 32 位可表示范围内往返保持，含负坐标、速度以及 64 位摘要 | X 坐标按无符号扩展 |
| U3 | 从上述 32 位状态执行一步，核对整数阻尼、位置范围、速度可序列化、时钟回绕、epoch 和确认序号不变以及位置摘要更新 | 更新 Z 时再次使用 X |

编码缓冲区分别提供恰好 40 和 56 字节，保留 CBMC 指针及越界检查。测试约束的是有足够空间的内存和线上的 32 位状态，无法保证任意 64 位坐标往返无损。单步性质不覆盖整个丢包、重排、会话管理与预测重放流程。CBMC 日志也可能列出当前入口未调用的函数属性，不能将不同入口的属性计数相加解释为独立检查数量。

### 归档模型能否由 TLC 重现

[模型复跑](recheck_models.py) 核对原始规格、配置及冻结清单与 Git 对象逐字节相同，读取归档的变异数据，在新目录独立运行 TLC。保留死锁检测，要求每个状态图的待处理队列归零、冻结清单中的动作均可达、所有预设变异触发指定不变量。实测 8 份配置的生成和去重状态数均与原记录吻合，最大为 17,972,821 和 3,186,834，15 个变异均被发现。该结果只针对原抽象模型。当前 GPU、音频、物理生命周期和 UDP 状态转移仍需单独重新审查与抽象模型的对应关系。
