import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_home_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerRepository repository;
  late LedgerInfo ledger;
  late Map<String, Object?> config;
  late List<String> textInputCalls;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_keyboard_');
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
    textInputCalls = <String>[];
    repository = LedgerRepository();
    await repository.createEmptyLedger(name: '键盘测试');
    ledger = (await repository.loadLastLedger())!;
    config =
        jsonDecode(await File(ledger.configurationPath!).readAsString())
            as Map<String, Object?>;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, null);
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
    // 必须在测试体内注册，setUp 里注册会被 flutter_test 的 TestTextInput 覆盖。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, (call) async {
          textInputCalls.add(call.method);
          return null;
        });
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

  FocusNode amountFocus(WidgetTester tester) =>
      tester.widget<TextField>(amountField()).focusNode!;

  Finder noteField() => find.byKey(const ValueKey('note-input'));

  FocusNode noteFocus(WidgetTester tester) =>
      tester.widget<TextField>(noteField()).focusNode!;

  /// 模拟系统软键盘弹出/收起（改变 viewInsets 并触发 didChangeMetrics）。
  Future<void> setKeyboardVisible(WidgetTester tester, bool visible) async {
    tester.view.viewInsets = visible
        ? const FakeViewPadding(bottom: 600)
        : FakeViewPadding.zero;
    await tester.pump();
  }

  Future<void> goBackground(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // 系统在退后台时强制收起键盘。
    await setKeyboardVisible(tester, false);
  }

  Future<void> goForeground(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  testWidgets('键盘开着时切后台再回来，键盘自动恢复', (tester) async {
    addTearDown(tester.view.reset);
    await pumpEditor(tester);
    expect(amountFocus(tester).hasFocus, isTrue);
    await setKeyboardVisible(tester, true);

    await goBackground(tester);
    textInputCalls.clear();
    await goForeground(tester);

    expect(textInputCalls, contains('TextInput.show'));
    expect(amountFocus(tester).hasFocus, isTrue);
  });

  testWidgets('前台手动收起键盘后切后台再回来，不自动弹出', (tester) async {
    addTearDown(tester.view.reset);
    await pumpEditor(tester);
    await setKeyboardVisible(tester, true);
    // 用户在前台手动收起键盘（例如按返回键），焦点仍在输入框上。
    await setKeyboardVisible(tester, false);

    await goBackground(tester);
    textInputCalls.clear();
    await goForeground(tester);

    expect(textInputCalls, isNot(contains('TextInput.show')));
  });

  testWidgets('手动收起后再次点开键盘，切后台再回来仍会恢复', (tester) async {
    addTearDown(tester.view.reset);
    await pumpEditor(tester);
    await setKeyboardVisible(tester, true);
    await setKeyboardVisible(tester, false);

    // 用户重新点击金额输入框，键盘再次弹出。
    await tester.tap(amountField());
    await tester.pumpAndSettle();
    await setKeyboardVisible(tester, true);

    await goBackground(tester);
    textInputCalls.clear();
    await goForeground(tester);

    expect(textInputCalls, contains('TextInput.show'));
    expect(amountFocus(tester).hasFocus, isTrue);
  });

  testWidgets('备注框键盘开着时切后台再回来，恢复到备注框', (tester) async {
    addTearDown(tester.view.reset);
    await pumpEditor(tester);

    // 模拟用户点按备注框后键盘弹出：先请求焦点，再模拟键盘可见。
    noteFocus(tester).requestFocus();
    await tester.pumpAndSettle();
    expect(noteFocus(tester).hasFocus, isTrue);
    await setKeyboardVisible(tester, true);

    await goBackground(tester);
    textInputCalls.clear();
    await goForeground(tester);

    expect(textInputCalls, contains('TextInput.show'));
    expect(noteFocus(tester).hasFocus, isTrue);
  });
}
