# MoonFlat

用 MoonBit 把嵌套 JSON 中的父记录和明细合并为 CSV。每条有效明细占一行，无法导出的记录会附上字段路径和原因。

目前是**内存版原型**。输入文档和输出表格都需要能装入内存。大文件分块读取、增量写出和内存基准仍在计划中。

## 运行示例

安装 [MoonBit 稳定版](https://www.moonbitlang.com/download/)，在仓库根目录运行以下命令。默认目标为 Wasm GC。

```sh
moon check --deny-warn
moon build --deny-warn
moon test --deny-warn
moon run cmd/main
```

[示例订单](examples/orders.json)把第一张订单的编号放在商品列表之后。商品数量为 `null` 的那条明细会被跳过，后续明细照常处理。

```text
order_id,sku,quantity
ORD-7,"A,1",2
ORD-8,C,1

Rows written: 2
/orders/0/items/1/qty: null
```

用 PowerShell 7.3 或更新版本传入自己的小样本。演示命令接收 JSON 文本，受系统命令行长度限制，适合公开的短样本。

```powershell
moon run cmd/main -- --json (Get-Content -Raw -LiteralPath examples/orders.json)
```

## 更换字段

演示程序固定读取 `orders[*].items[*]`。要在其他场景中使用库，可按 [cmd/main/main.mbt](cmd/main/main.mbt) 修改以下参数。

| 参数 | 用途 |
| --- | --- |
| `parents` | 根对象内的父记录数组名 |
| `children` | 每条父记录内的明细数组名 |
| `columns` | 输出列清单，按顺序指定列名、父字段或明细字段、期望类型 |

列值支持文本、数字和布尔值。程序保留数字的原始表示，不把字符串自动转换成数字。每条异常明细只报告首个失败字段，路径按 JSON Pointer 编码，数组下标从零开始。

- `Report.csv` 只含表头与成功行，行尾为 CRLF。演示命令另在同一终端打印统计和问题清单。
- `Report.problems` 区分缺失、显式空值、类型不符和结构错误。
- JSON 语法错误、重复键、根数组字段无效或列定义冲突会使整次调用失败。

CSV 保留原始文本。导入电子表格时，对不可信字段使用文本列，避免自动解释公式。

## 开发

[投影测试](project_test.mbt)覆盖父字段顺序、大整数、非法结构、字段缺失和路径转义。[CSV 测试](csv_wbtest.mbt)覆盖逗号、引号、换行和中文。

初始原型、测试和技术文档由 Codex 辅助生成。代码按 [MIT 许可证](LICENSE) 开放。
