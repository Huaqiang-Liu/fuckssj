import 'package:fuckssj/main.dart' as app;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('app launches and shows ledger actions', (tester) async {
    await app.main();

    var loaded = false;
    for (var attempt = 0; attempt < 150; attempt++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
          find.text('创建空白账本').evaluate().isNotEmpty) {
        loaded = true;
        break;
      }
    }

    expect(
      loaded,
      isTrue,
      reason: 'The ledger home page did not finish loading.',
    );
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
    expect(find.text('账本'), findsOneWidget);
    expect(find.text('创建账本'), findsOneWidget);
    expect(find.text('创建空白账本'), findsOneWidget);
    expect(find.text('从 SQLite 创建'), findsOneWidget);
    expect(find.text('从随手记本地备份导出的 KBF 文件创建'), findsOneWidget);
  });
}

