import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/app_settings_store.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerRepository repository;
  late LedgerInfo ledger;
  late Map<String, Object?> config;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_recent_limit_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            if (call.method == 'getApplicationDocumentsDirectory') {
              return tempDir.path;
            }
            return null;
          },
        );
    repository = LedgerRepository();
    await repository.createEmptyLedger(name: '最近分类测试');
    ledger = (await repository.loadLastLedger())!;
    config =
        jsonDecode(await File(ledger.configurationPath!).readAsString())
            as Map<String, Object?>;
    await appSettingsController.load();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    // 后台汇率刷新可能短暂占用文件，Windows 下删除加重试。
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

  /// 页面加载/设置写入包含真实文件 IO：在 runAsync 中用真实延时逐帧 pump。
  Future<void> settle(WidgetTester tester, {bool Function()? until}) async {
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 200; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
        if (until != null && until()) {
          return;
        }
        if (until == null && !tester.binding.hasScheduledFrame) {
          return;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> pumpEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (context) => TransactionEditPage(
                      ledger: ledger,
                      config: config,
                    ),
                  ),
                ),
                child: const Text('打开记账'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开记账'));
    await tester.pumpAndSettle();
  }

  Future<void> tapSaveAndWait(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.tap(find.text('保存'));
      for (var attempt = 0; attempt < 100; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
        if (find.text('打开记账').evaluate().isNotEmpty) {
          return;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('分类设置页顶部可调整最近分类数量并持久化', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LedgerConfigPage(
          ledger: ledger,
          title: '分类设置',
          section: 'categories',
        ),
      ),
    );
    final dropdown = find.byKey(const ValueKey('recent-category-limit'));
    await settle(
      tester,
      until: () => dropdown.evaluate().isNotEmpty,
    );
    expect(dropdown, findsOneWidget);
    expect(tester.widget<DropdownButton<int>>(dropdown).value, 8);

    await tester.tap(dropdown);
    await settle(
      tester,
      until: () => find.text('12 种').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('12 种').last);
    await settle(
      tester,
      until: () => appSettingsController.settings.recentCategoryLimit == 12,
    );

    expect(appSettingsController.settings.recentCategoryLimit, 12);
    await tester.runAsync(() async {
      final saved = jsonDecode(
        await File(
          '${tempDir.path}/settings/app_settings.json',
        ).readAsString(),
      ) as Map<String, Object?>;
      expect(saved['recentCategoryLimit'], 12);
    });
  });

  testWidgets('记账按设置数量记录最近分类', (tester) async {
    await tester.runAsync(() async {
      await appSettingsController.update(
        appSettingsController.settings.copyWith(recentCategoryLimit: 6),
      );
    });
    const names = ['早餐', '中餐', '晚餐', '买菜', '水果', '零食', '加餐'];
    for (final name in names) {
      await pumpEditor(tester);
      await tester.enterText(
        find.byKey(const ValueKey('amount-input')),
        '1',
      );
      await tester.tap(find.text('分类'));
      await tester.pumpAndSettle();
      final option = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(name),
      );
      await tester.ensureVisible(option);
      await tester.pumpAndSettle();
      await tester.tap(option);
      await tester.pumpAndSettle();
      await tapSaveAndWait(tester);
    }

    await tester.runAsync(() async {
      final stored = jsonDecode(
        await File(ledger.configurationPath!).readAsString(),
      ) as Map<String, Object?>;
      final recent = stored['recentCategories'] as Map<String, Object?>;
      final expense = recent['expense'] as List;
      expect(expense, hasLength(6));
      expect(
        expense
            .map((item) => (item as Map<String, Object?>)['label'])
            .toList(),
        ['加餐', '零食', '水果', '买菜', '晚餐', '中餐'],
      );
    });
  });

  testWidgets('最近使用展示数量跟随设置', (tester) async {
    final recentItems = [
      for (var i = 0; i < 10; i++)
        {'id': 'r$i', 'label': '分类$i', 'value': '餐饮 / 分类$i'},
    ];
    config['recentCategories'] = {'expense': recentItems};
    await tester.runAsync(() async {
      await File(ledger.configurationPath!).writeAsString(
        jsonEncode(config),
        flush: true,
      );
      await appSettingsController.update(
        appSettingsController.settings.copyWith(recentCategoryLimit: 6),
      );
    });

    await pumpEditor(tester);
    await tester.tap(find.text('分类'));
    await tester.pumpAndSettle();

    expect(find.text('最近使用'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining(' · '),
      ),
      findsNWidgets(6),
    );
  });
}
