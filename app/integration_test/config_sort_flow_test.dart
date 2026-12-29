import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/main.dart' as app;
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:integration_test/integration_test.dart';

/// 分类/账户长按拖动排序回归测试。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('拖动排序：一级整组移动、二级组内移动、跨组拒绝', (tester) async {
    Future<List<Map<String, Object?>>> expenseRoots() async {
      final ledger = (await LedgerRepository().loadLastLedger())!;
      final config =
          jsonDecode(await File(ledger.configurationPath!).readAsString())
              as Map<String, Object?>;
      for (final g in config['categories'] as List) {
        if (g is Map && g['direction'] == 'expense') {
          return (g['items'] as List).cast<Map<String, Object?>>();
        }
      }
      return [];
    }

    Future<TestGesture> startDrag(Finder f) async {
      final g = await tester.startGesture(tester.getCenter(f));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 200));
      return g;
    }

    await app.main();
    await _pumpUntil(
      tester,
      () =>
          find.text('创建空白账本').evaluate().isNotEmpty ||
          find.byTooltip('返回首页').evaluate().isNotEmpty,
    );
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
    if (find.byTooltip('返回首页').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('返回首页'));
      await _pumpUntil(
        tester,
        () =>
            find.text('创建空白账本').evaluate().isNotEmpty ||
            find.byType(ListTile).evaluate().isNotEmpty,
      );
    }
    final suffix = DateTime.now().microsecondsSinceEpoch;
    if (find.text('创建空白账本').evaluate().isNotEmpty) {
      await tester.tap(find.text('创建空白账本'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '排序回归-$suffix');
      await tester.tap(find.widgetWithText(FilledButton, '继续'));
      await _pumpUntil(
        tester,
        () => find.byTooltip('返回首页').evaluate().isNotEmpty,
      );
    } else {
      await tester.tap(find.byType(ListTile).first);
      await _pumpUntil(tester, () => find.text('新建').evaluate().isNotEmpty);
    }

    await tester.tap(find.byTooltip('账本设置'));
    await _pumpUntil(tester, () => find.text('分类管理').evaluate().isNotEmpty);
    await tester.tap(find.text('分类管理'));
    await _pumpUntil(
      tester,
      () => find.byKey(const ValueKey('config-mode-toggle')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('config-mode-toggle')));
    await tester.pumpAndSettle();

    // 二级组内排序。
    final before = await expenseRoots();
    final canyin = before.firstWhere((e) => e['name'] == '餐饮');
    final childBefore = (canyin['children'] as List)
        .map((e) => (e as Map)['name'])
        .toList();
    var g = await startDrag(find.text('三餐'));
    await g.moveTo(tester.getCenter(find.text('中餐')));
    await tester.pump(const Duration(milliseconds: 200));
    await g.up();
    await tester.pumpAndSettle();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final childAfter = ((await expenseRoots())
            .firstWhere((e) => e['name'] == '餐饮')['children'] as List)
        .map((e) => (e as Map)['name'])
        .toList();
    expect(childAfter, isNot(childBefore));
    expect(
      childAfter.indexOf('三餐'),
      childAfter.indexOf('中餐') - 1,
    );

    // 跨组拖动被拒绝并提示。
    g = await startDrag(find.text('早餐'));
    await g.moveTo(tester.getCenter(find.text('交通')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('应拖在「'), findsOneWidget);
    await g.moveTo(tester.getCenter(find.text('餐饮')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('应拖在「'), findsNothing);
    await g.up();
    await tester.pumpAndSettle();

    // 一级整组排序。
    final rootsBefore = (await expenseRoots()).map((e) => e['name']).toList();
    g = await startDrag(find.text('餐饮'));
    await g.moveTo(tester.getCenter(find.text('购物')));
    await tester.pump(const Duration(milliseconds: 200));
    await g.up();
    await tester.pumpAndSettle();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final rootsAfter = (await expenseRoots()).map((e) => e['name']).toList();
    expect(rootsAfter, isNot(rootsBefore));
    expect(
      rootsAfter.indexOf('餐饮'),
      rootsAfter.indexOf('购物') - 1,
    );
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) {
      await tester.pumpAndSettle();
      return;
    }
  }
  throw StateError('Timed out waiting for the expected app state.');
}
