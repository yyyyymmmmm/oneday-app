# xcstrings 三方合并自测样本

从仓库根目录使用 Python 3.10 或以上版本运行 `python3 -B Scripts/merge_xcstrings.py --self-test`。样本用于验证[合并工具](../../merge_xcstrings.py)的确定性行为，不依赖特定分支或提交记录。

## 输入与预期

- [base.xcstrings](base.xcstrings)、[ours.xcstrings](ours.xcstrings) 和 [theirs.xcstrings](theirs.xcstrings) 分别提供共同基线、当前分支和待合入分支。
- [expected-merged.xcstrings](expected-merged.xcstrings) 和 [expected-conflicts.json](expected-conflicts.json) 是人工维护的预期结果。调整合并规则时独立核对这两份文件，避免直接用工具输出覆盖预期。

## 检查范围

工具按条目元数据 `(entry)` 和每种语言分别合并。单方修改采用改动方，双方改成相同值时保留共同结果。一方删除、另一方未改时删除。双方改成不同值或删除与修改相撞时，输出暂取当前分支并列出冲突供人工处理。

样本覆盖新增、保留、删除和修改。名称以「构造样本」开头的键专门覆盖已有键的修改及删除冲突。预期报告包含三项。

| 键 | 冲突单元 |
| --- | --- |
| 构造样本·删与改相撞 | `zh-Hans` |
| 构造样本·双方异改 | `zh-Hans` |
| 默认服务商（经网关） | `zh-Hant` |

实际合并时，有冲突会写出合并结果并返回退出码 2。人工裁定后另跑 `python3 -B Scripts/validate_i18n.py --check-code` 检查项目词库与界面文案。
