import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_configuration_store.dart';
import 'package:fuckssj/src/data/ledger_merge_service.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/importer/ledger_snapshot.dart';
import 'package:fuckssj/src/importer/suishouji_importer.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tool/create_merge_review_fixtures.dart' as review_fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;
  late String aPath;
  late LedgerMergeSource source;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_merge_review_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathProviderChannel,
          (_) async => tempDir.path,
        );
    final fixtureDir = p.join(tempDir.path, 'fixtures');
    await review_fixtures.main(['--output-dir', fixtureDir, '--force']);
    aPath = p.join(fixtureDir, 'merge_review_A.sqlite');
    source = await LedgerMergeService().importSqliteSource(
      sourcePath: p.join(fixtureDir, 'merge_review_B.sqlite'),
      name: '审查 B',
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  Future<LedgerInfo> prepareTarget(String id) async {
    final path = p.join(tempDir.path, '$id.sqlite');
    await File(aPath).copy(path);
    final config = await LedgerConfigurationStore().ensureConfiguration(
      ledgerId: id,
      databasePath: path,
      preferDatabase: true,
    );
    return LedgerInfo(
      id: id,
      name: '审查 A',
      path: path,
      sourceKind: LedgerSourceKind.sqlite,
      createdAt: DateTime.utc(2024),
      configurationPath: config.path,
      note: '',
    );
  }

  Future<List<String>> mergedNotes(LedgerInfo target) async {
    final snapshot = await SuiShouJiImporter().query(
      target.path,
      TransactionQuery(limit: 100),
    );
    return snapshot.transactions.map((row) => row.note ?? '').toList();
  }

  test(
    'review fixtures produce the documented full and ranged results',
    () async {
      final fullTarget = await prepareTarget('full-target');
      final full = await LedgerMergeService().merge(
        target: fullTarget,
        source: source,
      );
      expect(full.targetSelectedCount, 8);
      expect(full.sourceSelectedCount, 10);
      expect(full.duplicateCount, 2);
      expect(full.totalTransactionCount, 16);
      final fullNotes = await mergedNotes(fullTarget);
      expect(fullNotes, hasLength(16));
      expect(fullNotes.where((note) => note == 'SHARED-ID-完全重复'), hasLength(1));
      expect(
        fullNotes.where((note) => note == 'SHARED-KEY-完全重复'),
        hasLength(1),
      );
      expect(fullNotes, contains('A-03-ID冲突原记录'));
      expect(fullNotes, contains('B-02-ID冲突新记录'));
      expect(fullNotes.where((note) => note == '无稳定键同内容-两笔都应保留'), hasLength(2));
      final fullDb = sqlite3.open(fullTarget.path);
      try {
        final transfer = fullDb.select('''
          select buyer.name as buyerName, seller.name as sellerName
          from t_transaction tx
          left join t_account buyer on buyer.accountPOID = tx.buyerAccountPOID
          left join t_account seller on seller.accountPOID = tx.sellerAccountPOID
          where tx.memo = 'B-05-ID重映射'
        ''').single;
        expect(transfer['buyerName'], '现金');
        expect(transfer['sellerName'], '微信');
      } finally {
        fullDb.dispose();
      }

      final rangedTarget = await prepareTarget('ranged-target');
      final ranged = await LedgerMergeService().merge(
        target: rangedTarget,
        source: source,
        targetStart: DateTime(2024, 2),
        targetEnd: DateTime(2024, 3, 31),
        sourceStart: DateTime(2024, 1, 15),
        sourceEnd: DateTime(2024, 4, 30),
      );
      expect(ranged.targetSelectedCount, 5);
      expect(ranged.sourceSelectedCount, 8);
      expect(ranged.duplicateCount, 1);
      expect(ranged.totalTransactionCount, 12);
      final rangedNotes = await mergedNotes(rangedTarget);
      expect(rangedNotes, hasLength(12));
      for (final excluded in [
        'A-01-月初',
        'A-08-四月可排除',
        'B-04-一月十日',
        'B-10-五月可排除',
      ]) {
        expect(rangedNotes, isNot(contains(excluded)));
      }
      expect(
        rangedNotes.where((note) => note == 'SHARED-ID-完全重复'),
        hasLength(1),
      );
      expect(
        rangedNotes.where((note) => note == 'SHARED-KEY-完全重复'),
        hasLength(1),
      );
    },
  );
}
