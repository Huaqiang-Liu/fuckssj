import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/backup_service.dart';
import 'package:fuckssj/src/data/backup_storage.dart';
import 'package:fuckssj/src/data/ledger_transaction_repository.dart';
import 'package:fuckssj/src/importer/ledger_snapshot.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory localRoot;
  late Directory backupDir;
  late BackupService service;
  late DirectoryBackupStorage storage;

  setUp(() async {
    localRoot = await Directory.systemTemp.createTemp('fuckssj_recent_local_');
    backupDir = await Directory.systemTemp.createTemp('fuckssj_recent_remote_');
    service = BackupService(documentsRoot: () async => localRoot);
    storage = DirectoryBackupStorage(backupDir);
  });

  tearDown(() async {
    if (localRoot.existsSync()) {
      await localRoot.delete(recursive: true);
    }
    if (backupDir.existsSync()) {
      await backupDir.delete(recursive: true);
    }
  });

  Future<void> saveEntry(String dbPath, String amount, String note) async {
    await LedgerTransactionRepository().save(
      databasePath: dbPath,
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

  Future<void> seedStore(String ledgerFileName) async {
    final storeFile = File(p.join(localRoot.path, 'ledgers', 'ledger_store.json'));
    storeFile.parent.createSync(recursive: true);
    await storeFile.writeAsString(
      jsonEncode({
        'ledgers': [
          {
            'id': 'ledger_wal',
            'name': 'WAL 账本',
            'path': p.join(localRoot.path, 'ledgers', ledgerFileName),
            'sourceKind': 'blank',
            'createdAt': DateTime.utc(2026, 1, 1).toIso8601String(),
            'configurationPath': null,
            'note': '',
          },
        ],
        'lastLedgerId': 'ledger_wal',
      }),
      flush: true,
    );
  }

  test('WAL 模式下最近流水在同步前并入主数据库文件', () async {
    final dbPath = p.join(localRoot.path, 'ledgers', 'ledger_wal.sqlite');
    File(dbPath).parent.createSync(recursive: true);
    // 保持一个连接打开，模拟 WAL 尚未回收的真实运行状态。
    final holder = sqlite3.open(dbPath);
    holder.execute('pragma journal_mode=WAL');
    // 写入一次让 WAL 模式持久化到数据库头，对其它连接生效。
    holder.execute('create table if not exists t_probe(x)');
    try {
      await saveEntry(dbPath, '23.5', '最近一笔');
      expect(File('$dbPath-wal').existsSync(), isTrue);
      await seedStore('ledger_wal.sqlite');

      final result = await service.sync(storage: storage);
      expect(result.synced, isTrue);

      // 只取备份里的主数据库文件（不带 WAL），也必须包含最近条目。
      final mainBytes = await storage.readFile('ledger_wal.sqlite');
      expect(mainBytes, isNotNull);
      final copyPath = p.join(backupDir.path, 'verify_main.sqlite');
      File(copyPath).writeAsBytesSync(mainBytes!);
      final copyDb = sqlite3.open(copyPath);
      try {
        final rows = copyDb.select(
          'select sellerMoney, memo from t_transaction',
        );
        expect(rows, hasLength(1));
        expect(rows.first['sellerMoney'], '23.5');
        expect(rows.first['memo'], '最近一笔');
      } finally {
        copyDb.dispose();
      }
    } finally {
      holder.dispose();
    }
  });

  test('WAL 账本同步后恢复到新容器，最近流水完整', () async {
    final dbPath = p.join(localRoot.path, 'ledgers', 'ledger_wal.sqlite');
    File(dbPath).parent.createSync(recursive: true);
    final holder = sqlite3.open(dbPath);
    holder.execute('pragma journal_mode=WAL');
    // 写入一次让 WAL 模式持久化到数据库头，对其它连接生效。
    holder.execute('create table if not exists t_probe(x)');
    try {
      await saveEntry(dbPath, '23.5', '第一笔');
      await saveEntry(dbPath, '8', '第二笔');
      await seedStore('ledger_wal.sqlite');
      await service.sync(storage: storage);
    } finally {
      holder.dispose();
    }

    final freshRoot = await Directory.systemTemp.createTemp(
      'fuckssj_recent_fresh_',
    );
    addTearDown(() => freshRoot.delete(recursive: true));
    final freshService = BackupService(documentsRoot: () async => freshRoot);
    final result = await freshService.restore(storage: storage);
    expect(result.ledgerCount, 1);

    final restoredDb = sqlite3.open(
      p.join(freshRoot.path, 'ledgers', 'ledger_wal.sqlite'),
    );
    try {
      final rows = restoredDb.select(
        'select sellerMoney, memo from t_transaction order by memo',
      );
      expect(rows, hasLength(2));
      expect(
        rows.map((row) => row['sellerMoney']).toList(),
        containsAll(['23.5', '8']),
      );
    } finally {
      restoredDb.dispose();
    }
  });

  test('最近使用分类随配置同步并完整恢复', () async {
    final recentCategories = {
      'expense': [
        {'id': 'ssj_1', 'label': '餐饮', 'value': '餐饮', 'sqliteId': 1},
      ],
      'income': [
        {'id': 'ssj_3', 'label': '工资', 'value': '工资', 'sqliteId': 3},
      ],
    };
    final configFile = File(
      p.join(localRoot.path, 'ledgers', 'configs', 'ledger_wal.json'),
    );
    configFile.parent.createSync(recursive: true);
    await configFile.writeAsString(
      jsonEncode({
        'schemaVersion': 2,
        'categories': <Object?>[],
        'recentCategories': recentCategories,
      }),
      flush: true,
    );
    final dbPath = p.join(localRoot.path, 'ledgers', 'ledger_wal.sqlite');
    File(dbPath).parent.createSync(recursive: true);
    sqlite3.open(dbPath).dispose();
    await seedStore('ledger_wal.sqlite');

    await service.sync(storage: storage);
    expect(await storage.listFileNames(), contains('config_ledger_wal.json'));

    final freshRoot = await Directory.systemTemp.createTemp(
      'fuckssj_recent_cfg_fresh_',
    );
    addTearDown(() => freshRoot.delete(recursive: true));
    final freshService = BackupService(documentsRoot: () async => freshRoot);
    await freshService.restore(storage: storage);

    final restoredConfig = jsonDecode(
      await File(
        p.join(freshRoot.path, 'ledgers', 'configs', 'ledger_wal.json'),
      ).readAsString(),
    ) as Map<String, Object?>;
    expect(restoredConfig['recentCategories'], recentCategories);
  });

  test('WAL 日志文件随账本一起备份与恢复', () async {
    final dbPath = p.join(localRoot.path, 'ledgers', 'ledger_wal.sqlite');
    File(dbPath).parent.createSync(recursive: true);
    final holder = sqlite3.open(dbPath);
    holder.execute('pragma journal_mode=WAL');
    holder.execute('create table if not exists t_probe(x)');
    try {
      await saveEntry(dbPath, '9.9', '日志中的最近一笔');
      await seedStore('ledger_wal.sqlite');
      expect(File('$dbPath-wal').existsSync(), isTrue);

      await service.sync(storage: storage);
      expect(await storage.listFileNames(), contains('ledger_wal.sqlite-wal'));
    } finally {
      holder.dispose();
    }

    final freshRoot = await Directory.systemTemp.createTemp(
      'fuckssj_recent_fresh2_',
    );
    addTearDown(() => freshRoot.delete(recursive: true));
    final freshService = BackupService(documentsRoot: () async => freshRoot);
    await freshService.restore(storage: storage);
    expect(
      File(p.join(freshRoot.path, 'ledgers', 'ledger_wal.sqlite-wal')).existsSync(),
      isTrue,
    );
    final restoredDb = sqlite3.open(
      p.join(freshRoot.path, 'ledgers', 'ledger_wal.sqlite'),
    );
    try {
      final rows = restoredDb.select('select sellerMoney from t_transaction');
      expect(rows, hasLength(1));
      expect(rows.first['sellerMoney'], '9.9');
    } finally {
      restoredDb.dispose();
    }
  });
}
