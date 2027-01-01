import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';
import 'package:fuckssj/src/importer/ledger_snapshot.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  for (final range in ['今天', '本周', '本月', '本年']) {
    testWidgets('$range card queries dates and preserves other filters', (
      tester,
    ) async {
      final root = Directory.systemTemp.createTempSync('dashboard_query_');
      addTearDown(() => root.deleteSync(recursive: true));
      tester.view.physicalSize = const Size(1000, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => root.path,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      Directory('${root.path}/ledgers').createSync();
      File('${root.path}/ledgers/exchange_rates.json').writeAsStringSync(
        jsonEncode({
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
          'rates': {'CNY': 1.0},
        }),
      );
      final config = File('${root.path}/config.json')
        ..writeAsStringSync(
          jsonEncode({
            'accounts': [
              {'id': 'ssj_account_20', 'name': '现金', 'children': []},
              {'id': 'ssj_account_21', 'name': '银行卡', 'children': []},
            ],
            'categories': [
              {
                'direction': 'expense',
                'items': [
                  {'id': 'ssj_1', 'name': '餐饮', 'children': []},
                  {'id': 'ssj_2', 'name': '交通', 'children': []},
                ],
              },
            ],
            'currencies': [
              {'code': 'CNY', 'name': '人民币', 'enabled': true, 'isBase': true},
              {'code': 'USD', 'name': '美元', 'enabled': true},
            ],
          }),
        );
      final path = '${root.path}/ledger.sqlite';
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final start = switch (range) {
        '今天' => today,
        '本周' => today.subtract(Duration(days: today.weekday - 1)),
        '本月' => DateTime(today.year, today.month),
        _ => DateTime(today.year),
      };
      final db = sqlite3.open(path);
      db.execute(
        'create table t_category (categoryPOID integer primary key, name text, parentCategoryPOID integer, depth integer, path text, type integer)',
      );
      db.execute(
        "insert into t_category values (1, '餐饮', null, 1, '/-1/1/', 0)",
      );
      db.execute(
        'create table t_transaction (transactionPOID integer primary key, type integer, tradeTime integer, sellerCategoryPOID integer, sellerMoney text, buyerCategoryPOID integer, buyerMoney text, memo text)',
      );
      void record(
        int id,
        DateTime date, {
        int type = 0,
        String amount = '20',
        String note = '匹配',
      }) {
        db.execute(
          'insert into t_transaction values (?, ?, ?, 1, ?, 1, ?, ?)',
          [id, type, date.millisecondsSinceEpoch, amount, amount, note],
        );
      }

      record(1, start);
      record(2, today.add(const Duration(hours: 23, minutes: 59)));
      record(3, start.subtract(const Duration(milliseconds: 1)));
      record(4, today.add(const Duration(days: 1)));
      record(5, today, type: 1);
      record(6, today, amount: '5');
      record(7, today, amount: '50');
      record(8, today, note: '其他');
      db.execute(
        'create table t_account (accountPOID integer primary key, name text)',
      );
      db.execute("insert into t_account values (20, '现金'), (21, '银行卡')");
      db.execute(
        'alter table t_transaction add column sellerAccountPOID integer',
      );
      db.execute(
        'alter table t_transaction add column buyerAccountPOID integer',
      );
      db.execute(
        'update t_transaction set sellerAccountPOID = 20, buyerAccountPOID = 20',
      );
      db.dispose();
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: LedgerPage(
              ledger: LedgerInfo(
                id: 'test',
                name: '测试',
                path: path,
                sourceKind: LedgerSourceKind.blank,
                createdAt: today,
                configurationPath: config.path,
                note: '',
              ),
              snapshot: LedgerSnapshot(
                databasePath: path,
                transactions: const [],
                hasSuiShouJiTables: true,
              ),
              loading: false,
              errorMessage: null,
              onBackToHome: () {},
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();
      }
      Future<void> selectFilter(String label, String option) async {
        await tester.tap(find.widgetWithText(InputChip, '$label：全部'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('全选'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(option),
          ),
        );
        await tester.tap(find.widgetWithText(FilledButton, '确定'));
        await tester.pumpAndSettle();
      }

      await selectFilter('账户', '现金');
      await selectFilter('分类', '餐饮');
      await selectFilter('币种', 'CNY · 人民币');
      await tester.tap(find.widgetWithText(FilterChip, '收入'));
      await tester.enterText(find.widgetWithText(TextField, '最低金额'), '10');
      await tester.enterText(find.widgetWithText(TextField, '最高金额'), '30');
      await tester.enterText(find.widgetWithText(TextField, '备注关键字'), '匹配');
      final card = find.textContaining('$range ·');
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.byType(TransactionListPage), findsOneWidget);
      final result = tester.widget<TransactionListPage>(
        find.byType(TransactionListPage),
      );
      expect(result.query.startDate, start);
      expect(result.query.endDate, today.add(const Duration(days: 1)));
      expect(result.query.includeIncome, isFalse);
      expect(result.query.includeExpense, isTrue);
      expect(result.query.minAmount, 10);
      expect(result.query.maxAmount, 30);
      expect(result.query.noteKeyword, '匹配');
      expect(result.query.accountIds, [20]);
      expect(result.query.categoryPaths, ['expense\u0000餐饮']);
      expect(result.query.currencyCodes, ['CNY']);
      expect(
        result.snapshot.transactions.map((record) => record.id),
        unorderedEquals(['1', '2']),
      );
      for (final label in ['首页', '上一页', '下一页', '尾页']) {
        expect(
          tester
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (widget) => widget is IconButton && widget.tooltip == label,
                ),
              )
              .onPressed,
          isNull,
        );
      }
      final unit = switch (range) {
        '今天' => '天',
        '本周' => '周',
        '本月' => '月',
        _ => '年',
      };
      await tester.tap(find.text('上一$unit'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }
      final previousStart = switch (range) {
        '今天' => DateTime(start.year, start.month, start.day - 1),
        '本周' => DateTime(start.year, start.month, start.day - 7),
        '本月' => DateTime(start.year, start.month - 1),
        _ => DateTime(start.year - 1),
      };
      String date(DateTime value) =>
          '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
      expect(find.textContaining(date(previousStart)), findsWidgets);
      await tester.tap(find.text('下一$unit'));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }
      expect(find.textContaining(date(start)), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
