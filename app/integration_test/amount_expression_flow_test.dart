import 'package:fuckssj/main.dart' as app;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 200,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) {
      return;
    }
  }
  fail('Condition not reached in time.');
}

Future<void> _expectText(WidgetTester tester, String text) async {
  await _pumpUntil(tester, () => find.text(text).evaluate().isNotEmpty);
  expect(find.text(text), findsOneWidget);
}

/// live 模式下点过其它控件后输入框会失焦，直接 enterText 可能写不进去；
/// 先点输入框重建输入连接，再输入。
Future<void> _enterAmount(WidgetTester tester, String text) async {
  final field = find.byKey(const ValueKey('amount-input'));
  await tester.tap(field);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.enterText(field, text);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _dismissRestorePrompt(WidgetTester tester) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (find.byKey(const ValueKey('restore-prompt-skip')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('restore-prompt-skip')));
      await tester.pumpAndSettle();
      return;
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('表达式金额实时计算并保存，除零被拦截', (tester) async {
    await app.main();
    await _pumpUntil(
      tester,
      () =>
          find.text('创建空白账本').evaluate().isNotEmpty ||
          find.byTooltip('返回首页').evaluate().isNotEmpty,
    );
    await _dismissRestorePrompt(tester);
    if (find.byTooltip('返回首页').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('返回首页'));
      await _pumpUntil(
        tester,
        () => find.text('创建空白账本').evaluate().isNotEmpty,
      );
    }

    final name = '金额测试-${DateTime.now().microsecondsSinceEpoch}';
    await tester.tap(find.text('创建空白账本'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, name);
    await tester.tap(find.text('继续'));
    await _pumpUntil(tester, () => find.text('新建').evaluate().isNotEmpty);

    // 1. 纯数字：不显示结果框。
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '12.5');
    expect(find.byKey(const ValueKey('amount-result-box')), findsNothing);

    // 2. 表达式：右侧实时显示结果。
    await _enterAmount(tester, '2+3*4');
    await _expectText(tester, '= 14.00');

    // 3. 除零：显示错误，保存被拦截。
    await _enterAmount(tester, '5/0');
    await _expectText(tester, '除数不能为 0');
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('记一笔'), findsOneWidget);

    // 4. 修正为合法表达式并保存，流水按计算结果入账。
    await _enterAmount(tester, '(2+3)*4');
    await _expectText(tester, '= 20.00');
    // 等步骤3的 SnackBar 自动消失，避免盖住“保存”按钮。
    await _pumpUntil(
      tester,
      () => find.text('除数不能为 0').evaluate().isEmpty,
    );
    // SnackBar 退出动画仍可能短暂遮挡按钮，多等一帧再点。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 500));
    await _pumpUntil(tester, () => find.text('新建').evaluate().isNotEmpty);
    expect(find.text('记一笔'), findsNothing);

    // 5. 查询流水，确认按计算结果 20.00 入账。
    await tester.tap(find.text('查询'));
    await _pumpUntil(
      tester,
      () => find.textContaining('-20.00 CNY').evaluate().isNotEmpty,
    );
  });
}




