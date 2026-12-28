import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_configuration_store.dart';
import 'package:fuckssj/src/data/backup_service.dart';
import 'package:fuckssj/src/data/backup_storage.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/data/ledger_transaction_repository.dart';
import 'package:fuckssj/src/importer/ledger_snapshot.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// 真机（模拟器）上验证：选择同步目录后的备份包含最近记账条目，
/// 且恢复到全新数据容器后流水完整。覆盖 WAL 模式账本。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('同步备份包含最近记账条目并可恢复', (tester) async {
    final repository = LedgerRepository();
    final suffix = DateTime.now().microsecondsSinceEpoch;
    await repository.createEmptyLedger(name: '备份测试-$suffix');
    final ledger = (await repository.loadLastLedger())!;
    final ledgerFileName = p.basename(ledger.path);

    final tempRoot = await getTemporaryDirectory();
    final backupDir = Directory(p.join(tempRoot.path, 'backup_test_$suffix'));
    final freshRoot = Directory(p.join(tempRoot.path, 'fresh_test_$suffix'));
    freshRoot.createSync(recursive: true);

    // 保持一个连接打开并启用 WAL，模拟导入账本的运行状态。
    final holder = sqlite3.open(ledger.path);
    holder.execute('pragma journal_mode=WAL');
    // 写入一次让 WAL 模式持久化到数据库头，对其它连接生效。
    holder.execute('create table if not exists t_probe(x)');
    try {
      Future<void> saveEntry(String amount, String note) {
        return LedgerTransactionRepository().save(
          databasePath: ledger.path,
          record: null,
          draft: LedgerTransactionDraft(
            kind: TransactionKind.expense,
            amountText: amount,
            tradeTime: DateTime(2026, 12, 28, 10, 0),
            category: const LedgerTransactionChoice(
              id: 'c1',
              label: '餐饮',
              value: '餐饮',
            ),
            account: const LedgerTransactionChoice(
              id: 'a1',
              label: '现金',
              value: '现金',
            ),
            currencyCode: 'CNY',
            note: note,
          ),
        );
      }

      await saveEntry('23.5', '备份前最近一笔');
      await saveEntry('8', '更早一笔');

      // 模拟旧版配置：写入最近使用分类并降级 schemaVersion，
      // 验证迁移重建与备份恢复后都不丢失。
      const recentCategories = {
        'expense': [
          {'id': 'ssj_1', 'label': '餐饮', 'value': '餐饮', 'sqliteId': 1},
        ],
      };
      final configFile = File(ledger.configurationPath!);
      final configJson =
          jsonDecode(await configFile.readAsString()) as Map<String, Object?>;
      configJson['schemaVersion'] = 1;
      configJson['recentCategories'] = recentCategories;
      await configFile.writeAsString(jsonEncode(configJson), flush: true);
      await LedgerConfigurationStore().ensureConfiguration(
        ledgerId: ledger.id,
        databasePath: ledger.path,
        preferDatabase: false,
      );
      final migratedConfig =
          jsonDecode(await configFile.readAsString()) as Map<String, Object?>;
      expect(migratedConfig['recentCategories'], recentCategories);

      final storage = DirectoryBackupStorage(backupDir);
      final result = await BackupService().sync(storage: storage, force: true);
      expect(result.synced, isTrue);
      expect(await storage.listFileNames(), contains(ledgerFileName));

      // 备份出的主数据库文件本身必须包含最近条目（不依赖本地 WAL）。
      final mainBytes = await storage.readFile(ledgerFileName);
      expect(mainBytes, isNotNull);
      final copyPath = p.join(tempRoot.path, 'verify_copy_$suffix.sqlite');
      File(copyPath).writeAsBytesSync(mainBytes!);
      final copyDb = sqlite3.open(copyPath);
      try {
        final rows = copyDb.select(
          'select sellerMoney, memo from t_transaction order by memo',
        );
        expect(rows, hasLength(2));
        expect(
          rows.map((row) => row['sellerMoney']).toList(),
          containsAll(['23.5', '8']),
        );
      } finally {
        copyDb.dispose();
        File(copyPath).deleteSync();
      }

      // 恢复到全新数据容器（模拟卸载重装）。
      final restoreResult = await BackupService(
        documentsRoot: () async => freshRoot,
      ).restore(storage: storage);
      expect(restoreResult.ledgerCount, greaterThanOrEqualTo(1));
      final restoredDb = sqlite3.open(
        p.join(freshRoot.path, 'ledgers', ledgerFileName),
      );
      try {
        final rows = restoredDb.select(
          'select sellerMoney, memo from t_transaction order by memo',
        );
        expect(rows, hasLength(2));
        expect(
          rows.map((row) => row['memo']).toList(),
          containsAll(['备份前最近一笔', '更早一笔']),
        );
      } finally {
        restoredDb.dispose();
      }

      // 恢复后的配置里最近使用分类完整。
      final restoredConfig = jsonDecode(
        await File(
          p.join(
            freshRoot.path,
            'ledgers',
            'configs',
            p.basename(ledger.configurationPath!),
          ),
        ).readAsString(),
      ) as Map<String, Object?>;
      expect(restoredConfig['recentCategories'], recentCategories);
    } finally {
      holder.dispose();
      // 清理本测试产生的数据，不影响其它用例。
      await repository.deleteLedger(ledger.id);
      if (backupDir.existsSync()) {
        backupDir.deleteSync(recursive: true);
      }
      if (freshRoot.existsSync()) {
        freshRoot.deleteSync(recursive: true);
      }
    }
  });
}
