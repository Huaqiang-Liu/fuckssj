import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerInfo ledger;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_sort_mode_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
    final repository = LedgerRepository();
    await repository.createEmptyLedger(name: '排序模式测试');
    ledger = (await repository.loadLastLedger())!;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<void> pumpCategories(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LedgerConfigPage(
          ledger: ledger,
          title: '分类管理',
          section: 'categories',
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('config-mode-toggle'));
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 200; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
        if (toggle.evaluate().isNotEmpty) {
          return;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('默认长按编辑，点击切换为长按拖动排序并可切回', (tester) async {
    await pumpCategories(tester);
    final toggle = find.byKey(const ValueKey('config-mode-toggle'));
    expect(find.text('长按编辑'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('长按拖动排序'), findsOneWidget);
    expect(find.text('长按编辑'), findsNothing);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('长按编辑'), findsOneWidget);
  });

  testWidgets('编辑模式长按一级分类弹出编辑对话框', (tester) async {
    await pumpCategories(tester);
    await tester.longPress(find.text('餐饮'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });
}
