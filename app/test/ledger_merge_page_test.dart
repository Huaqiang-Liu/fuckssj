import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_merge_service.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/features/ledger/ledger_merge_page.dart';

void main() {
  testWidgets('merge wizard selects B, reviews ranges and confirms', (
    tester,
  ) async {
    final service = _FakeMergeService(
      targetBounds: LedgerMergeBounds(
        DateTime(2024, 1, 1),
        DateTime(2024, 3, 31),
      ),
      sourceBounds: LedgerMergeBounds(
        DateTime(2024, 2, 15),
        DateTime(2024, 4, 2),
      ),
    );
    LedgerMergeResult? result;
    await tester.pumpWidget(
      _MergeTestHost(service: service, onResult: (value) => result = value),
    );

    await tester.tap(find.byKey(const ValueKey('open-merge')));
    await tester.pumpAndSettle();
    expect(find.text('选择要并入的账本 B'), findsOneWidget);
    expect(find.byKey(const ValueKey('merge-blank-source')), findsOneWidget);
    expect(find.byKey(const ValueKey('merge-sqlite-source')), findsOneWidget);
    expect(find.byKey(const ValueKey('merge-kbf-source')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('merge-blank-source')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('merge-source-name')),
      '测试账本 B',
    );
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();

    expect(find.text('账本 A（现有账本）'), findsOneWidget);
    expect(find.text('账本 B（待合并）'), findsOneWidget);
    expect(find.text('测试账本 B'), findsOneWidget);
    expect(find.textContaining('首笔：2024-01-01'), findsOneWidget);
    expect(find.textContaining('首笔：2024-02-15'), findsOneWidget);
    expect(find.textContaining('结果取并集'), findsOneWidget);
    expect(find.textContaining('账户、收入/支出分类和外币也取并集'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('merge-confirm-button')));
    await tester.pumpAndSettle();
    expect(find.text('确认合并到“我的账本”？'), findsOneWidget);
    expect(find.textContaining('被排除日期中的账目将无法查看'), findsOneWidget);
    final confirmButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('merge-final-confirm')),
    );
    final dialogContext = tester.element(
      find.byKey(const ValueKey('merge-final-confirm')),
    );
    expect(
      confirmButton.style?.backgroundColor?.resolve({}),
      Theme.of(dialogContext).colorScheme.error,
    );

    await tester.tap(find.byKey(const ValueKey('merge-final-confirm')));
    await tester.pumpAndSettle();

    expect(service.mergeCalls, 1);
    expect(service.targetStart, DateTime(2024, 1, 1));
    expect(service.targetEnd, DateTime(2024, 3, 31));
    expect(service.sourceStart, DateTime(2024, 2, 15));
    expect(service.sourceEnd, DateTime(2024, 4, 2));
    expect(result?.totalTransactionCount, 9);
    expect(service.discarded, contains('b.sqlite'));
  });

  testWidgets('empty ledgers do not show date controls and can merge', (
    tester,
  ) async {
    final service = _FakeMergeService(
      targetBounds: const LedgerMergeBounds.empty(),
      sourceBounds: const LedgerMergeBounds.empty(),
    );
    await tester.pumpWidget(_MergeTestHost(service: service));
    await tester.tap(find.byKey(const ValueKey('open-merge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('merge-blank-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();

    expect(find.text('该账本没有流水，无需选择日期范围。'), findsNWidgets(2));
    expect(find.text('恢复全部日期'), findsNothing);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('merge-confirm-button')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('leaving the wizard discards temporary B', (tester) async {
    final service = _FakeMergeService(
      targetBounds: const LedgerMergeBounds.empty(),
      sourceBounds: const LedgerMergeBounds.empty(),
    );
    await tester.pumpWidget(_MergeTestHost(service: service));
    await tester.tap(find.byKey(const ValueKey('open-merge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('merge-blank-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(service.mergeCalls, 0);
    expect(service.discarded, contains('b.sqlite'));
  });
}

class _MergeTestHost extends StatelessWidget {
  const _MergeTestHost({required this.service, this.onResult});

  final LedgerMergeService service;
  final ValueChanged<LedgerMergeResult>? onResult;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              key: const ValueKey('open-merge'),
              onPressed: () async {
                final result = await Navigator.of(context)
                    .push<LedgerMergeResult>(
                      MaterialPageRoute(
                        builder: (_) =>
                            LedgerMergePage(target: _target, service: service),
                      ),
                    );
                if (result != null) {
                  onResult?.call(result);
                }
              },
              child: const Text('打开合并'),
            ),
          ),
        ),
      ),
    );
  }
}

final _target = LedgerInfo(
  id: 'a',
  name: '我的账本',
  path: 'a.sqlite',
  sourceKind: LedgerSourceKind.sqlite,
  createdAt: DateTime.utc(2024),
  configurationPath: 'a.json',
  note: '',
);

class _FakeMergeService extends Fake implements LedgerMergeService {
  _FakeMergeService({required this.targetBounds, required this.sourceBounds});

  final LedgerMergeBounds targetBounds;
  final LedgerMergeBounds sourceBounds;
  final discarded = <String>[];
  int mergeCalls = 0;
  DateTime? targetStart;
  DateTime? targetEnd;
  DateTime? sourceStart;
  DateTime? sourceEnd;

  @override
  Future<LedgerMergeBounds> readBounds(String databasePath) async {
    return databasePath == _target.path ? targetBounds : sourceBounds;
  }

  @override
  Future<LedgerMergeSource> createBlankSource({required String name}) async {
    return LedgerMergeSource(
      id: 'merge-b',
      name: name,
      databasePath: 'b.sqlite',
      configurationPath: 'b.json',
      sourceKind: LedgerSourceKind.blank,
      stagingDirectory: 'b-staging',
    );
  }

  @override
  Future<LedgerMergeResult> merge({
    required LedgerInfo target,
    required LedgerMergeSource source,
    DateTime? targetStart,
    DateTime? targetEnd,
    DateTime? sourceStart,
    DateTime? sourceEnd,
  }) async {
    mergeCalls++;
    this.targetStart = targetStart;
    this.targetEnd = targetEnd;
    this.sourceStart = sourceStart;
    this.sourceEnd = sourceEnd;
    return const LedgerMergeResult(
      targetSelectedCount: 4,
      sourceSelectedCount: 6,
      duplicateCount: 1,
      totalTransactionCount: 9,
    );
  }

  @override
  Future<void> discardSource(LedgerMergeSource source) async {
    discarded.add(source.databasePath);
  }
}
