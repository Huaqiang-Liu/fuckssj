# 账本合并规则与审查样本

## 合并规则

- 从现有账本 A 的操作菜单进入，B 是本次向导中的临时账本，不会注册到首页。
- A、B 分别选择保留日期范围，默认覆盖各自全部流水。日期按设备本地的自然日计算，开始和结束日期都包含在内。
- 最终流水是“A 选中流水 + B 选中流水”的并集；账户、收入/支出分类和币种不受日期筛选影响，始终取并集。
- 交易 ID 相同且内容一致，或非空来源键相同且内容一致时，只保留一笔。ID 相同但内容不同、或没有稳定键的相同内容流水都会保留，避免误删真实发生的重复消费。
- 分类按收支方向和名称路径去重，账户按名称去重，币种按代码去重。跨账本的数据库 ID 冲突会重新分配，流水引用同步更新。
- 合并先写入 A 的临时副本，执行 SQLite 完整性检查后再替换 A；写回失败时恢复原数据库和配置。

## 自动测试

```powershell
cd app
flutter test test/ledger_merge_service_test.dart
flutter test test/ledger_merge_page_test.dart
flutter test integration_test/ledger_merge_flow_test.dart -d emulator-5554
```

## 构造审查样本

```powershell
cd app
dart run tool/create_merge_review_fixtures.dart
```

生成文件位于 `app/artifacts/merge-review/`，该目录已被 Git 忽略。模拟器中的 `/sdcard/Download/merge_review_A.sqlite` 和 `merge_review_B.sqlite` 与它们对应，均为合成数据。

- A 有 8 笔，范围为 2024-01-01 至 2024-04-01。
- B 有 10 笔，范围为 2024-01-10 至 2024-05-01。
- 双方均保留全部日期时，合并后应为 16 笔。
- A 选择 2024-02-01 至 2024-03-31，B 选择 2024-01-15 至 2024-04-30 时，合并后应为 12 笔。

样本包含稳定来源重复、同 ID 不同内容、无稳定键的同内容流水、分类和账户 ID 冲突、同名配置、隐藏分类/账户引用、多币种和缺失币种扩展记录。精确备注及预期见 `app/artifacts/merge-review/README.md`。

人工审查时可以先将 A 导入为“合并审查A”，再回到首页，从它的菜单选择“合并账本”，将 B 导入为“合并审查B”。检查默认范围和推荐范围后再点击底部按钮，确认弹窗应为红色确认按钮并包含数据不可查看的警示。若要重复审查，删除合成 A 后重新从样本文件导入即可；不要对真实账本做这套试验。
