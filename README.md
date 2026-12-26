# MoonFlat

[![MoonFlat CI](https://github.com/Exaggerated-test/MoonFlat/actions/workflows/ci.yml/badge.svg)](https://github.com/Exaggerated-test/MoonFlat/actions/workflows/ci.yml)

MoonFlat 用 MoonBit 将嵌套 JSON 转成 CSV。一张订单有多件商品时，每件商品占一行，订单号随行输出。即使订单号写在商品列表之后，也能正确关联。遇到缺失、空值或类型不符的字段，工具会记录出错的位置，继续处理下一条明细。

- **处理文件**可用 Node.js 命令行工具。用一份 JSON 配置指定要展开的数组和导出的列。
- **嵌入应用**可直接调用 MoonBit 库。`Stream` 按块接收文本、按行回调，`project` 适合一次取回小样本的完整结果。
- **大文件**按第一层选中数组的元素逐个处理。单个元素仍须装入内存。详见[资源限制](#资源限制)和 [1 MiB 到 5 GiB 实测](bench/README.md)。

## 从源码运行

安装 [MoonBit 工具链](https://www.moonbitlang.com/download/) 和 [Node.js](https://nodejs.org/) 22 或更高版本。仅运行 Wasm GC 示例时只需 MoonBit。以下命令在仓库根目录执行，无需安装 npm 依赖。

```sh
git clone https://github.com/Exaggerated-test/MoonFlat.git
cd MoonFlat
moon run cmd/main
```

[这个示例](cmd/main/main.mbt)在终端显示 CSV、成功行数和错误位置。要生成文件，先构建 JavaScript 目标，再运行命令行工具。

```sh
moon build --target js --release --deny-warn
node cli/moonflat.mjs --config examples/orders.config.json --input examples/orders.json --output out.csv --errors rejected.jsonl
```

终端应显示 `{"written":2,"rejected":1}`。[原始订单](examples/orders.json)中商品 `B` 的数量为 `null`，后面的订单 `ORD-8` 仍能导出。`out.csv` 中包含以下内容。

```csv
order_id,sku,quantity
ORD-7,"A,1",2
ORD-8,C,1
```

`rejected.jsonl` 中只有一条记录。下标从 0 开始，错误在第一张订单的第二件商品。

```json
{"pointer":"/orders/0/items/1/qty","reason":"null"}
```

**重复运行请更换两个输出文件名**。输入和配置须为不同的 UTF-8 普通文件，均可带 BOM。两个输出路径须不同且尚不存在，父目录须已存在并支持硬链接，例如 NTFS 或 ext4。可用 `node cli/moonflat.mjs --help` 查看参数。

## 编写映射

[订单配置](examples/orders.config.json)指定每条明细取一个父字段和两个自身字段。

```json
{
  "records": "orders[*].items[*]",
  "columns": [
    { "name": "order_id", "source": "parent.id", "type": "string" },
    { "name": "sku", "source": "item.sku", "type": "string" },
    { "name": "quantity", "source": "item.qty", "type": "number" }
  ]
}
```

| 配置 | 规则 |
| --- | --- |
| `records` | 用点连接对象键，`[*]` 按输入顺序展开数组。路径必须以 `[*]` 结束。根数组可直接写 `[*]` |
| `columns` | 非空列表，按声明顺序输出。每列的 `name` 必须唯一且不能全为空白 |
| `source` | `parent` 表示第一个 `[*]` 选中的对象，`item` 表示最后一个。只有一级时两者相同。可用 `parent.info.serial` 这样的嵌套路径 |
| `type` | 可选，限定 `string`、`number` 或 `boolean`。省略时接受这三类标量。不会将文本 `"3"` 自动转换成数字 |

路径采用上述有限语法。含有 `.`、`[`、`]`、`*` 的键名、连续的 `[*][*]`、任意下标、过滤表达式及中间层字段引用均不支持。未知配置项、重复键、非法路径和重名列会触发错误。

### 另两个可运行样例

```sh
node cli/moonflat.mjs --config examples/devices.config.json --input examples/devices.json --output devices.csv --errors devices.jsonl
node cli/moonflat.mjs --config examples/inventory.config.json --input examples/inventory.json --output inventory.csv --errors inventory.jsonl
```

| 数据与映射 | 观察重点 | 写入 / 诊断 |
| --- | --- | ---: |
| [订单](examples/orders.json) · [配置](examples/orders.config.json) | 父编号后置，商品编码含逗号，数量为空 | 2 / 1 |
| [设备](examples/devices.json) · [配置](examples/devices.config.json) | 展开设备、分组和读数三层数组，保留 `9007199254740993`、`25.60` 和布尔状态 | 2 / 1 |
| [库存](examples/inventory.json) · [配置](examples/inventory.config.json) | 根数组下的仓库与商品。库存 `0` 有效，缺失、空值和类型不符分别报告 | 2 / 3 |

## 输出与错误处理

CSV 使用 UTF-8、无 BOM、逗号分列及 CRLF 行尾。字段含逗号、双引号或换行时用双引号包围，字段内的双引号写两次。数字按 JSON 中的原始文本写出。电子表格可能自动改写大整数或把文本当成公式，导入不可信数据时请将相关列设为文本。

| 情况 | 处理方式 |
| --- | --- |
| `missing`、`null`、`type` | 跳过该行。按列顺序报告首个失败字段，分别表示缺失、空值和类型不匹配 |
| `expected object`、`expected array` | 跳过结构错误的分支，记录一次诊断。空数组不会产生行或错误 |
| 非法 JSON、重复键、无效 UTF-8、找不到第一个目标数组、资源超限、文件错误 | 整次转换失败。CLI 在标准错误输出原因并返回非零退出码 |

每条诊断占 JSONL 的一行，`pointer` 是 JSON Pointer，键中的 `~` 和 `/` 分别写作 `~0` 和 `~1`。成功时进程退出码为 0，`written` 不含表头，`rejected` 表示诊断条数。需要完全无错误的数据时，同时检查 `rejected` 是否为 0。

CLI 将两份输出分批写入各自目录里的临时文件。完成全文校验后，才用硬链接创建最终文件。可捕获的失败会触发清理和回滚。两份文件分别创建，进程被强制终止或断电时可能留下临时文件或一份输出。

## 资源限制

| 参数 | 默认值 | 可配置范围 |
| --- | ---: | --- |
| CLI 参数 `--chunk-size` | 65,536 字节 | 1 到 1,048,576 字节 |
| 配置根字段 `max_record_units` | 4,194,304 | 1 到 67,108,864 个 UTF-16 代码单元 |
| 配置根字段 `max_depth` | 128 | 1 到 256 层对象或数组，包含最外层 |

两个配置上限使用十进制正整数。CLI 配置文件最大 1 MiB。记录上限适用于第一个 `[*]` 选中的单个元素及外层跳过的单个标量，按原始 JSON 文本计数。为检查重复键，外层每个键的原始长度、以及尚未闭合的外层对象的键总预算均限制在 1,048,576 个代码单元内，总预算对每个解码后的键额外计 1。

例如 `orders[*].items[*]` 会缓存一整张订单以便取到后置的订单号。许多小订单可以逐张处理，单张超大订单可能触发上限。峰值内存还受解析后的对象、列宽、运行时和输出缓冲影响。缩小读取块不会改变单张订单的上限。

## 作为 MoonBit 库使用

查看[公开接口](pkg.generated.mbti)及[可运行的分块调用](stream_test.mbt)。在本模块内导入 `"Exaggerated-test/moonflat" @flat` 后，可按以下方式连接输入与输出。

```moonbit
fn convert(
  chunks : Iter[String],
  config : String,
  csv : (String) -> Unit,
  problem : (String, String) -> Unit,
) -> Unit raise {
  let stream = @flat.Stream::create(config, csv~, problem~)
  for chunk in chunks {
    stream.feed(chunk)
  }
  stream.finish()
}
```

`create` 校验配置并回调一次表头。`feed` 接收已解码的连续文本块，输出回调同步执行。实际集成时可从输入源逐块读取，并为数据与诊断指定不同的接收器。必须等 `finish` 成功后再确认整批结果。发生异常或完成后，请创建新实例。

小样本也可用 [`project`](project.mbt) 指定两个数组的字面键名和列类型，一次取回 `Report.csv`、`written` 和 `problems`。这个接口会保留完整的结果。

## 开发与验证

```sh
moon fmt --check
moon check --target wasm-gc --deny-warn
moon build --target wasm-gc --deny-warn
moon check --target js --deny-warn
npm test
moon package --list
```

`npm test` 会构建 JS 版本、在两个目标执行 MoonBit 测试、再运行 Node.js 测试。Windows PowerShell 禁止执行 npm 脚本时可用 `npm.cmd test`。详见[验证步骤和测试覆盖](docs/verification.md)、[基准说明](bench/README.md)和 [GitHub Actions](https://github.com/Exaggerated-test/MoonFlat/actions/workflows/ci.yml)。

## 来源与许可证

本项目按 [MIT 许可证](LICENSE) 开放。核心逻辑使用 MoonBit 实现，依赖 [MoonBit 标准库](https://github.com/moonbitlang/core) 的 JSON 和环境接口。命令行文件处理、测试驱动和基准脚本使用 Node.js 内置模块。项目没有移植其他转换器的源码。开发、测试及技术文档使用了 Codex 辅助。
