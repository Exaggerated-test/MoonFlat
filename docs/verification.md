# MoonFlat 验证指南

本页列出从源码复现功能、测试与打包的步骤。项目验收依据为 [MoonBit 赛事章程第 5.1 节](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd#doxcnhJF38hpDWBd4wNdweX6J5b)。仓库自测和主办方验收是两个独立的步骤。

## 核对交付物

| 检查项 | 复核位置 |
| --- | --- |
| 公开源码、实际开发过程 | [仓库](https://github.com/Exaggerated-test/MoonFlat) 和 [main 提交历史](https://github.com/Exaggerated-test/MoonFlat/commits/main/) |
| 主要实现语言、核心功能 | MoonBit 的[分块扫描](../framing.mbt)、[映射与展开](../mapping.mbt)、[流式接口](../stream.mbt)、[类型检查](../project.mbt)和 [CSV 编码](../csv.mbt) |
| 使用说明与来源 | [README](../README.md) 说明目标、安装、配置、边界和引用。代码采用 [MIT](../LICENSE) |
| 可运行演示 | [Wasm GC 订单示例](../cmd/main/main.mbt) 和[三套文件输入与配置](https://github.com/Exaggerated-test/MoonFlat/tree/main/examples) |
| 自动化测试与持续集成 | 下文的测试矩阵、[工作流](https://github.com/Exaggerated-test/MoonFlat/blob/main/.github/workflows/ci.yml)与[运行结果](https://github.com/Exaggerated-test/MoonFlat/actions/workflows/ci.yml) |
| Mooncakes 发布 | [模块信息](../moon.mod)中声明版本与仓库。`moon package --list` 只生成本地包。正式发布后需在 [Mooncakes](https://mooncakes.io/) 核对命名空间、版本与可访问的包页面 |

## 1. 检查干净的源码树

安装 MoonBit 和 Node.js 22+，从全新克隆的仓库根目录开始。以下流程也适用于解压后的 MoonBit 源码包。记录版本与各命令的退出状态。

```sh
moon version
moonc -v
node --version
moon fmt --check
moon check --target wasm-gc --deny-warn
moon build --target wasm-gc --deny-warn
moon test --target wasm-gc --deny-warn
moon check --target js --deny-warn
moon build --target js --release --deny-warn
moon test --target js --deny-warn
node --test tests/*.test.mjs
```

核心包可在两个目标运行。`bridge` 只在 JavaScript 目标构建，负责把 MoonBit 的接口和错误交给 Node.js。判定通过时，所有命令的退出状态均为 0，两个目标分别通过 19 项 MoonBit 测试，Node.js 通过 13 项测试。相同的 MoonBit 测试在不同目标重跑。

| 测试 | 核对的行为 |
| --- | --- |
| [流式接口](../stream_test.mbt) | 不等全文结束就发出完整父记录的明细。逐个切分点、单字符输入、字符串转义、语法错误、无关分支、结束后调用、记录与深度限制 |
| [映射](../mapping_wbtest.mbt) | 多层数组、单级数组、类型可选、首个错误、路径转义、无效的路径与配置 |
| [类型化接口](../project_test.mbt)与 [CSV](../csv_wbtest.mbt) | 父字段后置、大整数、布尔值、畸形数据、表头、引号与换行 |
| [CLI](../tests/cli.test.mjs) | 1 字节分块、BOM、多字节字符、缓冲刷写、非法 UTF-8、文件别名、避免覆盖、并发占用和失败回滚 |
| [样例回归](../tests/examples.test.mjs) | 三个样例各在四种分块大小下逐行核对 CSV、换行符、诊断路径和原因 |
| [差分校验](../tests/differential.test.mjs) | 固定种子生成 10 份嵌套文档，每份以 3 种分块方式送入 MoonFlat。对照独立的完整文档遍历结果，核对 30 组数据 |

## 2. 运行示例并检查输出

```sh
moon run cmd/main
node cli/moonflat.mjs --config examples/orders.config.json --input examples/orders.json --output out.csv --errors rejected.jsonl --chunk-size 1
```

1. 演示程序输出应与 [expected.txt](../examples/expected.txt) 一致，比较时允许不同系统的行尾差异。
2. 文件转换应返回 `{"written":2,"rejected":1}`。检查 CSV 有表头、两条有效明细，`A,1` 是一个字段。JSONL 中只有 `/orders/0/items/1/qty`，原因为 `null`。
3. 原样重跑第二条命令。因目标文件已存在，应返回非零状态，已生成的两份文件保持原样。
4. 按 [README](../README.md) 运行设备和库存样例。设备序列号末位应为 `3`，温度 `25.60` 保留尾零。库存为 `0` 的商品应出现在最后一行。

## 3. 验证大文件和错误路径

```sh
node bench/run.mjs --sizes 1
```

CI 用上述命令生成 1 MiB 的订单文件，另起 CLI 进程运行，并核对成功行数、空的诊断文件和整个 CSV 的 SHA-256。更大文件的命令及原始数据见[基准报告](../bench/README.md)。测试不对不同机器设置相同的性能门槛。

分块读取保留 UTF-8 解码状态。MoonBit 在块间保留外层容器的状态，找到首个目标数组后逐个解析元素，再按配置遍历内层数组。读取完父对象才能确认位于明细之后的字段。因此单张订单的体积决定了这一阶段的内存需求。文件尾部若出现语法错误，即使前面已经发出了数据行，整批仍然失败。CLI 暂存输出直至校验结束，库的调用者也应采用相同的提交时机。

## 4. 打包与发布前检查

```sh
moon package --list
```

检查 `_build/publish/` 中的压缩包，确认包含 `moon.mod`、源码、测试、CLI、示例、许可证与文档。解压到空目录后重新执行前两节，确认无需本机的构建缓存或私有文件。

正式发布需要有权管理模块命名空间的 Mooncakes 账号。按[官方包管理说明](https://docs.moonbitlang.com/zh-cn/latest/toolchain/moon/package-manage-tour.html)登录，核对模块名和版本，先执行 `moon publish --dry-run`。确认内容后再执行 `moon publish`，保留实际包页面链接用于验收。登录凭据请留在本机。
