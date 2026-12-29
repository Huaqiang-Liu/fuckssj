import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerInfo ledger;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_rate_info_');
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
    final repository = LedgerRepository();
    await repository.createEmptyLedger(name: '汇率标识测试');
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

  Future<void> pumpCurrencies(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LedgerConfigPage(
          ledger: ledger,
          title: '外币管理',
          section: 'currencies',
        ),
      ),
    );
    final info = find.byKey(const ValueKey('exchange-rate-info'));
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 200; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
        if (info.evaluate().isNotEmpty) {
          return;
        }
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets('外币管理页显示汇率来源与上次刷新时间', (tester) async {
    const updatedAt = '2026-12-29T08:00:00Z';
    await tester.runAsync(() async {
      final cacheFile = File(p.join(tempDir.path, 'ledgers', 'exchange_rates.json'));
      cacheFile.parent.createSync(recursive: true);
      await cacheFile.writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'source': 'frankfurter.app',
          'base': 'CNY',
          'updatedAt': updatedAt,
          'refreshAfterHours': 12,
          'rates': {'CNY': 1.0, 'JPY': 24.326},
        }),
        flush: true,
      );
    });

    await pumpCurrencies(tester);
    final expected = DateFormat('yyyy-MM-dd HH:mm')
        .format(DateTime.parse(updatedAt).toLocal());
    final text = tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('exchange-rate-info')),
            matching: find.byType(Text),
          ),
        )
        .data!;
    expect(text, contains('frankfurter.app'));
    expect(text, contains('上次刷新 $expected'));
  });

  testWidgets('从未刷新时显示尚未刷新', (tester) async {
    await pumpCurrencies(tester);
    expect(find.textContaining('尚未刷新'), findsOneWidget);
  });
}
