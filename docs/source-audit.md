# 核对历史验证所引用的源码

本文记录 V7 之前的 8 条规则与历史命令。当前分支请查看 [V7 对应检查](../verification/current-v7.md)。运行 `make verify` 复核 V7，`make verify-frozen` 按上游历史入口核对原文。

[源码审计](../verification/audit_sources.py) 比较当前工作树与两个固定的 Git 提交，报告哪些片段仍可在原处找到，哪些需要重新审查。脚本不运行 TLC 或 CBMC，不更新基线，JSON 的 `formal_verification_run` 始终为 `false`。即使所有文本一致，也不能据此声称当前编译器和可执行文件已经通过形式验证。

## 生成报告

需要 Python 3 和包含下面两个提交及其文件对象的完整 Git 克隆。只解压源码压缩包时缺少历史对象。请在仓库根目录执行。

```sh
mkdir -p build/motion
python3 verification/audit_sources.py > build/motion/anchors.json
```

| 退出码 | JSON `status` | 含义 |
|---:|---|---|
| 0 | `same` | 所列文件和声明的文本均一致 |
| 1 | `different` | 审计完成，发现差异，完整报告仍可读取 |
| 2 | `error` | 缺少历史对象、必需文件缺失、路径涉及符号链接或其他读取错误，审计未完成 |

从 `summary` 查看计数，再按 `sources`、`proof_inputs`、`tla_anchors` 和 `cbmc` 查路径、行号及变化类型。整文件比较保留原始字节和换行。报告提供基线 SHA-256，变动文件另列当前 SHA-256。工作树文件内容相同时，输出中没有随运行时间变化的字段。

## 参照与范围

- **源码**采用 `10ef572d2bd890c308e3a69b28357866c80bd528`。受保护的 19 条路径来自历史 [verify.py](../verification/verify.py) 的 `verified_sources`，与原快照守卫一致。
- **验证输入**采用紧随其后的 `0bbeacdc6b9cfc3951bf492d428aba8340ecdf21`。该提交包含 R7、R8 与更新后的锚点。比较范围包括 `bmc/`、`specs/tla/`、`verification/verify.py`、冻结规则及其散列，共 32 个文件。清单和锚点都从该提交读取，删改当前文件中的条目不会缩小审计范围。
- **TLA+** 比较 50 个引用 K 源码的历史行段，跳过仅存在于模型内的 `model-only` 注释。原行号仍匹配时记为 `same`。否则在同一文件中逐行搜索完整原文，唯一匹配为 `moved`，多处匹配为 `ambiguous`，找不到为 `changed`。例如只引用函数签名的锚点只能说明该签名是否还在。
- **CBMC** 按 [R1–R8](../verification/bmc-rules.md) 比较 8 个 K 函数以及显式列出的 30 项依赖，包括常量、结构体和两个 `read_u32_le`。代码按原始格式识别顶层声明、单行常量和以独占一行的右大括号结束的块。缺失或重复声明记为 `unresolved`。新增依赖、作用域和语义变化、K 运行时、生成的 C、编译器和求解器均须另查。

初次审计发现 10 份源码一致、9 份变动，32 份验证输入一致。50 个锚点中 37 个原位一致，8 个移位，5 个原文改变，涉及 UDP 预测同步和图形、物理、音频资源生命周期。8 个目标函数及 30 项依赖原文一致。对此工作树，审计退出 1，[原有形式验证](../verification/README.md) 的 `make verify` 仍在整文件守卫处停止。

## 检查审计器

```sh
python3 verification/audit_sources.py --self-test
```

自测在临时目录还原固定文件，先检查完整一致的样例，再分别改动依赖常量、函数正文、声明数量、行号、锚定代码和当前 TLA+ 文件，并移除一个必需文件。预期输出 `self_test_ok`，退出 0。自测只验证审计器的分类行为。

## 当前工作树的补充结果

修复预测器跨轮次的首条输入序号后，50 个 TLA+ 引用中 34 处原地一致、8 处移动、8 处内容改变。19 份源码仍有 9 份变化。8 个 CBMC 目标与 30 项列出的依赖保持一致。[逐条审查](../verification/anchor-review.md)列出实际差异，[独立验证说明](../verification/independent-checks.md)包含新生成的 C、UDP 专项与归档模型的复跑命令。原始 `make verify` 仍在源码核对时停止。
