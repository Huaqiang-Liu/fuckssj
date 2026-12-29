import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerRepository repository;
  late LedgerInfo ledger;
  late Map<String, Object?> config;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_amount_edit_');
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
    await repository.createEmptyLedger(name: '金额测试');
    ledger = (await repository.loadLastLedger())!;
    config =
        jsonDecode(await File(ledger.configurationPath!).readAsString())
            as Map<String, Object?>;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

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

  Finder amountField() => find.byKey(const ValueKey('amount-input'));
  Finder resultBox() => find.byKey(const ValueKey('amount-result-box'));

  /// 保存链路包含真实文件 IO：在 runAsync 中用真实延时等待完成，
  /// 逐帧 pump 让 fake 时钟处理路由动画。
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

  testWidgets('纯数字不显示结果框', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '12.5');
    await tester.pump();
    expect(resultBox(), findsNothing);
  });

  testWidgets('出现运算符即显示计算结果', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '2+3*4');
    await tester.pump();
    expect(resultBox(), findsOneWidget);
    expect(find.text('14.00'), findsOneWidget);

    await tester.enterText(amountField(), '(2+3)*4');
    await tester.pump();
    expect(find.text('20.00'), findsOneWidget);
  });

  testWidgets('除零显示错误且保存被拦截', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '5/0');
    await tester.pump();
    expect(find.text('除数不能为 0'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.text('记一笔'), findsOneWidget);

    final db = sqlite3.open(ledger.path);
    try {
      // 空白账本在首次保存前还没有 t_transaction 表。
      final tables = db.select(
        "select name from sqlite_master where type='table' and name='t_transaction'",
      );
      if (tables.isNotEmpty) {
        final rows = db.select('select count(*) as c from t_transaction');
        expect(rows.first['c'], 0);
      }
    } finally {
      db.dispose();
    }
  });

  testWidgets('括号不匹配给出提示', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '(1+2');
    await tester.pump();
    expect(find.text('括号不匹配'), findsOneWidget);
  });

  testWidgets('运算符按钮在光标处插入符号', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '12');
    await tester.pump();
    await tester.tap(find.text('×'));
    await tester.pump();
    var field = tester.widget<TextField>(amountField());
    expect(field.controller!.text, '12×');

    await tester.enterText(amountField(), '12×3');
    await tester.pump();
    expect(find.text('36.00'), findsOneWidget);

    await tester.tap(find.text('⌫'));
    await tester.pump();
    field = tester.widget<TextField>(amountField());
    expect(field.controller!.text, '12×');
  });

  testWidgets('表达式结果保存为计算后的金额', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '2+3*4');
    await tester.pump();
    await tapSaveAndWait(tester);

    // 保存成功后页面返回。
    expect(find.text('打开记账'), findsOneWidget);

    final db = sqlite3.open(ledger.path);
    try {
      final rows = db.select(
        'select sellerMoney, buyerMoney from t_transaction',
      );
      expect(rows, hasLength(1));
      expect(rows.first['sellerMoney'], '14.00');
      expect(rows.first['buyerMoney'], isNull);
    } finally {
      db.dispose();
    }
  });

  testWidgets('全角算式也能保存', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '（1＋2）×4');
    await tester.pump();
    expect(find.text('12.00'), findsOneWidget);
    await tapSaveAndWait(tester);

    final db = sqlite3.open(ledger.path);
    try {
      final rows = db.select('select sellerMoney from t_transaction');
      expect(rows.first['sellerMoney'], '12.00');
    } finally {
      db.dispose();
    }
  });

  testWidgets('表达式出现时币种按钮竖排收窄，金额框保留足够宽度', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '12+3×4');
    await tester.pump();
    expect(resultBox(), findsOneWidget);

    final currencyButton = find.ancestor(
      of: find.text('CNY'),
      matching: find.byType(OutlinedButton),
    );
    expect(currencyButton, findsOneWidget);
    expect(tester.getSize(currencyButton).width, lessThanOrEqualTo(56));

    // 竖排：国旗在币种代码上方。
    expect(
      tester.getCenter(find.text('🇨🇳')).dy,
      lessThan(tester.getCenter(find.text('CNY')).dy),
    );

    // 金额输入框仍比结果框宽（flex 5:4），可容纳合理长度表达式。
    expect(
      tester.getSize(amountField()).width,
      greaterThan(tester.getSize(resultBox()).width),
    );
  });

  testWidgets('结果框定宽容纳7整数2小数，超长结果横向滚动', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '12+3');
    await tester.pump();
    final shortWidth = tester.getSize(resultBox()).width;
    expect(shortWidth, greaterThan(0));

    await tester.enterText(amountField(), '99999999999+1');
    await tester.pump();
    expect(find.text('100000000000.00'), findsOneWidget);
    // 结果再长，框宽不变，改为横向滚动。
    expect(tester.getSize(resultBox()).width, shortWidth);
    expect(
      find.descendant(
        of: resultBox(),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    // 金额输入框吃掉剩余空间，明显宽于结果框。
    expect(
      tester.getSize(amountField()).width,
      greaterThan(shortWidth * 2),
    );
  });

  testWidgets('负数结果保存被拦截', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(amountField(), '5-8');
    await tester.pump();
    expect(find.text('-3.00'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.text('金额必须是大于 0 的数字'), findsOneWidget);
  });
}



