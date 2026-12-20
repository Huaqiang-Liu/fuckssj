import 'dart:io';

import 'package:fuckssj/main.dart' as app;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fuckssj/src/data/ledger_merge_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('startup clears a source left by an interrupted merge wizard', (
    tester,
  ) async {
    final source = await LedgerMergeService().createBlankSource(
      name: '上次退出留下的账本 B',
    );
    final database = File(source.databasePath);
    final configuration = File(source.configurationPath);
    expect(database.existsSync(), isTrue);
    expect(configuration.existsSync(), isTrue);

    await app.main();
    await tester.pumpAndSettle();
    expect(database.existsSync(), isFalse);
    expect(configuration.existsSync(), isFalse);
  });

  testWidgets('creates A, merges a temporary blank B and returns home', (
    tester,
  ) async {
    await app.main();
    await _pumpUntil(
      tester,
      () =>
          find.text('创建空白账本').evaluate().isNotEmpty ||
          find.byTooltip('返回首页').evaluate().isNotEmpty,
    );
    if (find.byTooltip('返回首页').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('返回首页'));
      await _pumpUntil(tester, () => find.text('创建空白账本').evaluate().isNotEmpty);
    }

    // 首次启动可能出现“从备份恢复”提示，先关闭。
    for (var attempt = 0; attempt < 20; attempt++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('restore-prompt-skip'))
          .evaluate()
          .isNotEmpty) {
        await tester.tap(find.byKey(const ValueKey('restore-prompt-skip')));
        await tester.pumpAndSettle();
        break;
      }
    }

    final suffix = DateTime.now().microsecondsSinceEpoch;
    final targetName = '合并测试A-$suffix';
    final sourceName = '临时B-$suffix';

    await tester.tap(find.text('创建空白账本'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, targetName);
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await _pumpUntil(
      tester,
      () => find.byTooltip('返回首页').evaluate().isNotEmpty,
    );

    await tester.tap(find.byTooltip('返回首页'));
    await _pumpUntil(tester, () => find.text(targetName).evaluate().isNotEmpty);
    final targetTile = find.ancestor(
      of: find.text(targetName),
      matching: find.byType(ListTile),
    );
    await tester.tap(
      find.descendant(of: targetTile, matching: find.byTooltip('账本操作')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('合并账本'));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('merge-blank-source'))
          .evaluate()
          .isNotEmpty,
    );

    await tester.pumpAndSettle();
    expect(find.text('从 SQLite 创建'), findsOneWidget);
    expect(find.text('从随手记本地备份导出的 KBF 文件创建'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('merge-blank-source')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('merge-source-name')),
      sourceName,
    );
    await tester.tap(find.widgetWithText(FilledButton, '继续'));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('merge-confirm-button'))
          .evaluate()
          .isNotEmpty,
    );

    await tester.pumpAndSettle();
    expect(find.text(targetName), findsWidgets);
    expect(find.text(sourceName), findsOneWidget);
    expect(find.textContaining('结果取并集'), findsOneWidget);
    expect(find.text('该账本没有流水，无需选择日期范围。'), findsNWidgets(2));

    await tester.tap(find.byKey(const ValueKey('merge-confirm-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('被排除日期中的账目将无法查看'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '确认合并'));
    await _pumpUntil(
      tester,
      () => find.textContaining('合并完成').evaluate().isNotEmpty,
    );

    await tester.pumpAndSettle();
    expect(find.text(targetName), findsOneWidget);
    expect(find.text(sourceName), findsNothing);
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) {
      await tester.pumpAndSettle();
      return;
    }
  }
  throw StateError('Timed out waiting for the expected app state.');
}

