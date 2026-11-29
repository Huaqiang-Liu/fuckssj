# 本地开发工具

## 合并账本审查样本

在 `app` 目录运行：

```powershell
dart run tool/create_merge_review_fixtures.dart
```

生成 `artifacts/merge-review/merge_review_A.sqlite` 和 `merge_review_B.sqlite`，以及包含已知合并结果的 `README.md`。样本覆盖日期边界、重复流水、主键冲突、双账户引用、分类与账户 ID 冲突、同名配置、隐藏引用、多币种和缺失扩展表记录。

已有输出时脚本默认停止；只有确认覆盖这些合成文件时才使用 `--force`。可用 `--output-dir` 指定其它输出目录。不要把这些样本改名后放入真实账本备份目录。
