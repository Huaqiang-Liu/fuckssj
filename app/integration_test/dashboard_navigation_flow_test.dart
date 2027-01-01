import 'package:fuckssj/main.dart' as app;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> waitFor(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) return;
  }
  fail('Condition not reached');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('看板日期切换和单页分页', (tester) async {
    await app.main();
    await waitFor(
      tester,
      () =>
          find.text('创建空白账本').evaluate().isNotEmpty ||
          find.byTooltip('返回首页').evaluate().isNotEmpty,
    );
    if (find
        .byKey(const ValueKey('restore-prompt-skip'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('restore-prompt-skip')));
      await tester.pumpAndSettle();
    }
    if (find.byTooltip('返回首页').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('返回首页'));
      await waitFor(tester, () => find.text('创建空白账本').evaluate().isNotEmpty);
    }
    await tester.tap(find.text('创建空白账本'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).last,
      '看板测试-${DateTime.now().microsecondsSinceEpoch}',
    );
    await tester.tap(find.text('继续'));
    await waitFor(
      tester,
      () => find.textContaining('本月 ·').evaluate().isNotEmpty,
    );
    final card = find.textContaining('本月 ·');
    await tester.ensureVisible(card);
    await tester.tap(card);
    await waitFor(tester, () => find.text('上一月').evaluate().isNotEmpty);
    await waitFor(
      tester,
      () => find.textContaining('第 1 / 1 页').evaluate().isNotEmpty,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '尾页',
            ),
          )
          .onPressed,
      isNull,
    );
    final now = DateTime.now();
    final previous = DateTime(now.year, now.month - 1);
    String date(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    await tester.tap(find.text('上一月'));
    await waitFor(
      tester,
      () => find.textContaining(date(previous)).evaluate().isNotEmpty,
    );
    await tester.tap(find.text('下一月'));
    await waitFor(
      tester,
      () => find
          .textContaining(date(DateTime(now.year, now.month)))
          .evaluate()
          .isNotEmpty,
    );
  });
}
