import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_merge_service.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/importer/ledger_snapshot.dart';
import 'package:fuckssj/src/importer/suishouji_backup_recovery.dart';
import 'package:fuckssj/src/importer/suishouji_importer.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_merge_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathProviderChannel,
          (_) async => tempDir.path,
        );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('restores a SuiShouJi SQLite header on the staged copy', () async {
    final source = File(p.join(tempDir.path, 'suishouji.sqlite'));
    final db = sqlite3.open(source.path);
    try {
      db.execute("create table source_marker as select 'kept' as value");
    } finally {
      db.dispose();
    }
    final obscuredHeader = SuiShouJiBackupRecovery.obscuredSqliteHeader;
    final original = source.readAsBytesSync()
      ..setRange(0, obscuredHeader.length, obscuredHeader);
    source.writeAsBytesSync(original, flush: true);

    final service = LedgerMergeService();
    final staged = await service.importSqliteSource(sourcePath: source.path);
    final restored = sqlite3.open(staged.databasePath);
    try {
      expect(
        restored.select('select value from source_marker').single['value'],
        'kept',
      );
    } finally {
      restored.dispose();
    }
    expect(await source.readAsBytes(), original);
  });

  test('cleans only temporary merge inputs and their configurations', () async {
    final service = LedgerMergeService();
    final ledger = await LedgerRepository().createEmptyLedger(name: '现有账本');
    final source = await service.createBlankSource(name: '临时账本');
    final configDirectory = p.dirname(source.configurationPath);
    final orphan = await File(
      p.join(configDirectory, 'merge_123.json'),
    ).writeAsString('{}');
    final saved = (await LedgerRepository().loadStoreState()).ledgers.single;
    final savedConfig = File(saved.configurationPath!);

    await service.cleanupAbandonedSources();
    await service.cleanupAbandonedSources();

    expect(File(source.databasePath).existsSync(), isFalse);
    expect(File(source.configurationPath).existsSync(), isFalse);
    expect(orphan.existsSync(), isFalse);
    expect(ledger.existsSync(), isTrue);
    expect(savedConfig.existsSync(), isTrue);
  });

  test('merges unions, remaps collisions and is idempotent', () async {
    final fixture = await _MergeFixture.create(tempDir);
    final originalSource = await File(
      fixture.source.databasePath,
    ).readAsBytes();
    final result = await LedgerMergeService().merge(
      target: fixture.targetLedger,
      source: fixture.source,
    );
    expect(result.targetSelectedCount, 4);
    expect(result.sourceSelectedCount, 7);
    expect(result.duplicateCount, 2);
    expect(result.totalTransactionCount, 9);
    expect(
      await File(fixture.source.databasePath).readAsBytes(),
      originalSource,
    );

    final snapshot = await SuiShouJiImporter().query(
      fixture.target.path,
      TransactionQuery(limit: 100),
    );
    final notes = snapshot.transactions.map((row) => row.note).toSet();
    expect(
      notes,
      containsAll(<String>[
        'A-起点',
        'A-中点',
        'A-收入',
        'A-终点',
        'B-同ID不同内容',
        'B-同名分类账户',
        'B-收入新账户',
        'B-隐藏分类',
      ]),
    );
    expect(snapshot.transactions, hasLength(9));
    expect(
      snapshot.transactions.where((row) => row.note == 'A-起点'),
      hasLength(2),
    );
    final conflict = snapshot.transactions.singleWhere(
      (row) => row.note == 'B-同ID不同内容',
    );
    expect(conflict.id, isNot('1'));
    expect(conflict.categoryPath, '交通 / 打车');
    expect(conflict.accountName, '现金');
    expect(conflict.currencyCode, 'USD');
    final shared = snapshot.transactions.singleWhere(
      (row) => row.note == 'B-同名分类账户',
    );
    expect(shared.categoryId, 11);
    expect(shared.accountId, 100);

    final config =
        jsonDecode(await File(fixture.target.configurationPath!).readAsString())
            as Map<String, Object?>;
    expect(
      _categoryNames(config, 'expense'),
      containsAll(<String>['餐饮', '午餐', 'A独有', '交通', '打车', 'B独有', '隐藏分类']),
    );
    expect(
      _categoryNames(config, 'expense').where((name) => name == '午餐'),
      hasLength(1),
    );
    expect(_accountNames(config), containsAll(<String>['现金', '支付宝', '银行卡']));
    expect(_accountNames(config).where((name) => name == '现金'), hasLength(1));
    final currencies = _maps(config['currencies']);
    expect(
      currencies.map((item) => item['code']),
      containsAll(<String>['CNY', 'USD', 'EUR']),
    );
    expect(
      currencies.singleWhere((item) => item['code'] == 'USD')['enabled'],
      isTrue,
    );
    final db = sqlite3.open(fixture.target.path);
    try {
      expect(db.select('pragma integrity_check').single.columnAt(0), 'ok');
      expect(
        db
            .select(
              "select count(*) as count from t_transaction where customTag = 'keep-me'",
            )
            .single['count'],
        1,
      );
    } finally {
      db.dispose();
    }
    final second = await LedgerMergeService().merge(
      target: fixture.targetLedger,
      source: fixture.source,
    );
    expect(second.totalTransactionCount, 9);
    expect(second.duplicateCount, 7);
  });

  test('uses independent inclusive local-day ranges', () async {
    final fixture = await _MergeFixture.create(tempDir);
    final result = await LedgerMergeService().merge(
      target: fixture.targetLedger,
      source: fixture.source,
      targetStart: DateTime(2024, 1, 15),
      targetEnd: DateTime(2024, 2, 1),
      sourceStart: DateTime(2024, 1, 20),
      sourceEnd: DateTime(2024, 4, 1),
    );
    expect(result.targetSelectedCount, 2);
    expect(result.sourceSelectedCount, 3);
    expect(result.totalTransactionCount, 5);
    final snapshot = await SuiShouJiImporter().query(
      fixture.target.path,
      TransactionQuery(limit: 100),
    );
    expect(
      snapshot.transactions.map((row) => row.note).toSet(),
      containsAll(<String>['A-中点', 'A-收入', 'B-同ID不同内容', 'B-同名分类账户', 'B-收入新账户']),
    );
    expect(
      snapshot.transactions.map((row) => row.note),
      isNot(contains('A-起点')),
    );
    expect(
      snapshot.transactions.map((row) => row.note),
      isNot(contains('B-隐藏分类')),
    );
  });

  test('preserves distinct buyer and seller accounts in duplicates', () async {
    final fixture = await _MergeFixture.create(tempDir);
    for (final database in [
      (path: fixture.target.path, buyer: 100, seller: 100, category: 11),
      (
        path: fixture.source.databasePath,
        buyer: 200,
        seller: 300,
        category: 21,
      ),
    ]) {
      final db = sqlite3.open(database.path);
      try {
        _dualAccountTx(
          db,
          buyer: database.buyer,
          seller: database.seller,
          category: database.category,
        );
      } finally {
        db.dispose();
      }
    }

    final result = await LedgerMergeService().merge(
      target: fixture.targetLedger,
      source: fixture.source,
    );

    expect(result.targetSelectedCount, 5);
    expect(result.sourceSelectedCount, 8);
    expect(result.duplicateCount, 2);
    expect(result.totalTransactionCount, 11);
    final db = sqlite3.open(fixture.target.path);
    try {
      final rows = db.select('''
        select t.transactionPOID, t.memo, t.FSourceKey,
          buyer.name as buyer_name, seller.name as seller_name
        from t_transaction t
        join t_account buyer on buyer.accountPOID = t.buyerAccountPOID
        join t_account seller on seller.accountPOID = t.sellerAccountPOID
        where t.FSourceKey = 'dual-account-key'
        order by seller.name
      ''');
      expect(rows, hasLength(2));
      expect(
        rows
            .map(
              (row) => (buyer: row['buyer_name'], seller: row['seller_name']),
            )
            .toList(),
        unorderedEquals([
          (buyer: '现金', seller: '银行卡'),
          (buyer: '现金', seller: '现金'),
        ]),
      );
    } finally {
      db.dispose();
    }
  });

  test('empty source and invalid ranges are safe', () async {
    final fixture = await _MergeFixture.create(tempDir);
    final sourceDb = sqlite3.open(fixture.source.databasePath);
    sourceDb.execute('delete from t_transaction');
    sourceDb.execute('delete from app_transaction_extensions');
    sourceDb.dispose();
    expect(
      (await LedgerMergeService().readBounds(
        fixture.source.databasePath,
      )).isEmpty,
      isTrue,
    );
    final result = await LedgerMergeService().merge(
      target: fixture.targetLedger,
      source: fixture.source,
    );
    expect(result.totalTransactionCount, 4);
    final config =
        jsonDecode(await File(fixture.target.configurationPath!).readAsString())
            as Map<String, Object?>;
    expect(_categoryNames(config, 'expense'), contains('B独有'));
    expect(_accountNames(config), contains('银行卡'));
    final before = await File(fixture.target.path).readAsBytes();
    final beforeConfig = await File(
      fixture.target.configurationPath!,
    ).readAsString();
    await expectLater(
      LedgerMergeService().merge(
        target: fixture.targetLedger,
        source: fixture.source,
        targetStart: DateTime(2024, 2, 1),
        targetEnd: DateTime(2024, 1, 1),
      ),
      throwsArgumentError,
    );
    expect(await File(fixture.target.path).readAsBytes(), before);
    expect(
      await File(fixture.target.configurationPath!).readAsString(),
      beforeConfig,
    );
    await expectLater(
      LedgerMergeService().merge(
        target: fixture.targetLedger,
        source: fixture.source,
        targetStart: DateTime(2024),
      ),
      throwsArgumentError,
    );
  });

  test(
    'failed SQLite migration removes the temporary source directory',
    () async {
      final invalid = File(p.join(tempDir.path, 'invalid.sqlite'));
      await invalid.writeAsString('this is not a SQLite database');
      final stagingRoot = Directory(
        p.join(tempDir.path, 'ledgers', 'merge-sources'),
      );

      await expectLater(
        LedgerMergeService().importSqliteSource(sourcePath: invalid.path),
        throwsA(isA<SqliteException>()),
      );

      expect(stagingRoot.existsSync(), isTrue);
      expect(stagingRoot.listSync(), isEmpty);
    },
  );
}

List<String> _categoryNames(Map<String, Object?> config, String direction) {
  final group = _maps(
    config['categories'],
  ).singleWhere((item) => item['direction'] == direction);
  final names = <String>[];
  void visit(List<Map<String, Object?>> items) {
    for (final item in items) {
      names.add(item['name'].toString());
      visit(_maps(item['children']));
    }
  }

  visit(_maps(group['items']));
  return names;
}

List<String> _accountNames(Map<String, Object?> config) => [
  for (final group in _maps(config['accounts']))
    for (final account in _maps(group['children'])) account['name'].toString(),
];

List<Map<String, Object?>> _maps(Object? value) => [
  for (final item in value as List? ?? const [])
    if (item is Map<String, Object?>) item,
];

class _MergeFixture {
  _MergeFixture(this.targetLedger, this.source);
  final LedgerInfo targetLedger;
  final LedgerMergeSource source;
  LedgerInfo get target => targetLedger;
  static Future<_MergeFixture> create(Directory directory) async {
    final targetPath = '${directory.path}${Platform.pathSeparator}a.sqlite';
    final sourcePath = '${directory.path}${Platform.pathSeparator}b.sqlite';
    final targetConfig = File(
      '${directory.path}${Platform.pathSeparator}a.json',
    );
    final sourceConfig = File(
      '${directory.path}${Platform.pathSeparator}b.json',
    );
    await _createDatabase(targetPath, false);
    await _createDatabase(sourcePath, true);
    await targetConfig.writeAsString(jsonEncode(_targetConfiguration()));
    await sourceConfig.writeAsString(jsonEncode(_sourceConfiguration()));
    final target = LedgerInfo(
      id: 'a',
      name: '账本 A',
      path: targetPath,
      sourceKind: LedgerSourceKind.sqlite,
      createdAt: DateTime.utc(2024),
      configurationPath: targetConfig.path,
      note: '',
    );
    final source = LedgerMergeSource(
      id: 'b',
      name: '账本 B',
      databasePath: sourcePath,
      configurationPath: sourceConfig.path,
      sourceKind: LedgerSourceKind.sqlite,
      stagingDirectory: directory.path,
    );
    return _MergeFixture(target, source);
  }
}

Map<String, Object?> _targetConfiguration() => {
  'schemaVersion': 2,
  'recentCategories': {
    'expense': ['ssj_11'],
  },
  'categories': [
    {
      'direction': 'expense',
      'items': [
        {
          'id': 'ssj_10',
          'name': '餐饮',
          'children': [
            {'id': 'ssj_11', 'name': '午餐', 'children': <Object?>[]},
          ],
        },
        {'id': 'ssj_12', 'name': 'A独有', 'children': <Object?>[]},
      ],
    },
    {
      'direction': 'income',
      'items': [
        {'id': 'ssj_30', 'name': '工资', 'children': <Object?>[]},
      ],
    },
  ],
  'accounts': [
    {
      'id': 'ssj_group_1',
      'name': '现金账户',
      'children': [
        {'id': 'ssj_account_100', 'name': '现金'},
      ],
    },
  ],
  'currencies': [
    {'code': 'CNY', 'name': '人民币', 'isBase': true, 'enabled': true},
    {'code': 'USD', 'name': '美元', 'isBase': false, 'enabled': false},
  ],
};

Map<String, Object?> _sourceConfiguration() => {
  'schemaVersion': 2,
  'categories': [
    {
      'direction': 'expense',
      'items': [
        {
          'id': 'ssj_10',
          'name': '交通',
          'children': [
            {'id': 'ssj_11', 'name': '打车', 'children': <Object?>[]},
          ],
        },
        {
          'id': 'ssj_20',
          'name': '餐饮',
          'children': [
            {'id': 'ssj_21', 'name': '午餐', 'children': <Object?>[]},
          ],
        },
        {'id': 'ssj_40', 'name': 'B独有', 'children': <Object?>[]},
      ],
    },
    {
      'direction': 'income',
      'items': [
        {'id': 'ssj_60', 'name': '奖金', 'children': <Object?>[]},
      ],
    },
  ],
  'accounts': [
    {
      'id': 'ssj_group_1',
      'name': '虚拟账户',
      'children': [
        {'id': 'ssj_account_100', 'name': '支付宝'},
        {'id': 'ssj_account_200', 'name': '现金'},
      ],
    },
    {
      'id': 'ssj_group_2',
      'name': '银行卡组',
      'children': [
        {'id': 'ssj_account_300', 'name': '银行卡'},
      ],
    },
  ],
  'currencies': [
    {'code': 'CNY', 'name': '人民币', 'isBase': true, 'enabled': true},
    {'code': 'USD', 'name': '美元', 'isBase': false, 'enabled': true},
    {'code': 'EUR', 'name': '欧元', 'isBase': false, 'enabled': true},
  ],
};

Future<void> _createDatabase(String path, bool isSource) async {
  final db = sqlite3.open(path);
  db.execute(
    'create table t_category (categoryPOID integer primary key, name text not null, parentCategoryPOID integer not null, path text, depth integer, type integer, ordered integer, hidden integer)',
  );
  db.execute(
    'create table t_account (accountPOID integer primary key, name text not null, accountGroupPOID integer, ordered integer, hidden integer)',
  );
  db.execute(
    'create table t_account_group (accountGroupPOID integer primary key, name text not null, parentAccountGroupPOID integer, path text, depth integer, ordered integer)',
  );
  db.execute(
    'create table t_currency (currencyPOID integer primary key, code text not null, name text not null)',
  );
  db.execute(
    'create table t_transaction (transactionPOID integer primary key, createdTime integer not null, modifiedTime integer not null, tradeTime integer not null, memo text, type integer not null, buyerAccountPOID integer, buyerCategoryPOID integer, buyerMoney text, sellerAccountPOID integer, sellerCategoryPOID integer, sellerMoney text, FSourceKey text${isSource ? ', customTag text' : ''})',
  );
  db.dispose();
  await LedgerRepository().migrateLedger(path);
  final write = sqlite3.open(path);
  try {
    if (!isSource) {
      _category(write, 10, '餐饮', -1, 0);
      _category(write, 11, '午餐', 10, 0);
      _category(write, 12, 'A独有', -1, 0);
      _category(write, 30, '工资', -1, 1);
      _group(write, 1, '现金账户');
      _account(write, 100, '现金', 1);
      _currency(write, 'CNY', '人民币');
      _currency(write, 'USD', '美元');
      _tx(
        write,
        id: 1,
        day: DateTime(2024),
        note: 'A-起点',
        amount: '10',
        category: 11,
        account: 100,
      );
      _tx(
        write,
        id: 2,
        day: DateTime(2024, 1, 15),
        note: 'A-中点',
        amount: '20',
        category: 11,
        account: 100,
        currency: 'USD',
        sourceKey: 'shared-key',
      );
      _tx(
        write,
        id: 3,
        day: DateTime(2024, 2, 1),
        note: 'A-收入',
        amount: '100',
        category: 30,
        account: 100,
        type: 1,
      );
      _tx(
        write,
        id: 4,
        day: DateTime(2024, 3, 1),
        note: 'A-终点',
        amount: '30',
        category: 12,
        account: 100,
      );
    } else {
      _category(write, 10, '交通', -1, 0);
      _category(write, 11, '打车', 10, 0);
      _category(write, 20, '餐饮', -1, 0);
      _category(write, 21, '午餐', 20, 0);
      _category(write, 40, 'B独有', -1, 0);
      _category(write, 50, '隐藏分类', -1, 0, hidden: 1);
      _category(write, 60, '奖金', -1, 1);
      _group(write, 1, '虚拟账户');
      _group(write, 2, '银行卡组');
      _account(write, 100, '支付宝', 1);
      _account(write, 200, '现金', 1);
      _account(write, 300, '银行卡', 2);
      _currency(write, 'CNY', '人民币');
      _currency(write, 'USD', '美元');
      _currency(write, 'EUR', '欧元');
      _tx(
        write,
        id: 2,
        day: DateTime(2024, 1, 15),
        note: 'A-中点',
        amount: '20',
        category: 21,
        account: 200,
        currency: 'USD',
        sourceKey: 'shared-key',
      );
      _tx(
        write,
        id: 5,
        day: DateTime(2024, 1, 15),
        note: 'A-中点',
        amount: '20',
        category: 21,
        account: 200,
        currency: 'USD',
        sourceKey: 'shared-key',
      );
      _tx(
        write,
        id: 1,
        day: DateTime(2024, 1, 20),
        note: 'B-同ID不同内容',
        amount: '99',
        category: 11,
        account: 200,
        currency: 'USD',
        sourceKey: 'conflict-key',
        customTag: 'keep-me',
      );
      _tx(
        write,
        id: 6,
        day: DateTime(2024, 2, 15),
        note: 'B-同名分类账户',
        amount: '45',
        category: 21,
        account: 200,
        currency: 'USD',
      );
      _tx(
        write,
        id: 7,
        day: DateTime(2024, 4, 1),
        note: 'B-收入新账户',
        amount: '200',
        category: 60,
        account: 100,
        type: 1,
        currency: 'EUR',
      );
      _tx(
        write,
        id: 8,
        day: DateTime(2024, 5, 1),
        note: 'B-隐藏分类',
        amount: '8',
        category: 50,
        account: 300,
      );
      _tx(
        write,
        id: 9,
        day: DateTime(2024),
        note: 'A-起点',
        amount: '10',
        category: 21,
        account: 200,
      );
    }
  } finally {
    write.dispose();
  }
}

void _category(
  Database db,
  int id,
  String name,
  int parent,
  int type, {
  int hidden = 0,
}) {
  db.execute('insert into t_category values (?, ?, ?, ?, ?, ?, ?, ?)', [
    id,
    name,
    parent,
    name,
    parent <= 0 ? 1 : 2,
    type,
    id,
    hidden,
  ]);
}

void _group(Database db, int id, String name) {
  db.execute('insert into t_account_group values (?, ?, -1, ?, 1, ?)', [
    id,
    name,
    name,
    id,
  ]);
}

void _account(Database db, int id, String name, int group) {
  db.execute('insert into t_account values (?, ?, ?, ?, 0)', [
    id,
    name,
    group,
    id,
  ]);
}

void _currency(Database db, String code, String name) {
  db.execute('insert into t_currency values (?, ?, ?)', [
    code.hashCode,
    code,
    name,
  ]);
}

void _tx(
  Database db, {
  required int id,
  required DateTime day,
  required String note,
  required String amount,
  required int category,
  required int account,
  int type = 0,
  String currency = 'CNY',
  String? sourceKey,
  String? customTag,
}) {
  final time = day.millisecondsSinceEpoch;
  final columns = [
    'transactionPOID',
    'createdTime',
    'modifiedTime',
    'tradeTime',
    'memo',
    'type',
    'buyerAccountPOID',
    'buyerCategoryPOID',
    'buyerMoney',
    'sellerAccountPOID',
    'sellerCategoryPOID',
    'sellerMoney',
    'FSourceKey',
  ];
  final values = <Object?>[
    id,
    time,
    time,
    time,
    note,
    type,
    type == 1 ? account : 0,
    type == 1 ? category : 0,
    type == 1 ? amount : null,
    type == 1 ? 0 : account,
    type == 1 ? 0 : category,
    type == 1 ? null : amount,
    sourceKey,
  ];
  if (customTag != null) {
    columns.add('customTag');
    values.add(customTag);
  }
  db.execute(
    'insert into t_transaction (${columns.join(',')}) values (${List.filled(columns.length, '?').join(',')})',
    values,
  );
  db.execute('insert into app_transaction_extensions values (?, ?, 0)', [
    id.toString(),
    currency,
  ]);
}

void _dualAccountTx(
  Database db, {
  required int buyer,
  required int seller,
  required int category,
}) {
  final time = DateTime(2024, 6, 1).millisecondsSinceEpoch;
  db.execute(
    '''
    insert into t_transaction (
      transactionPOID, createdTime, modifiedTime, tradeTime, memo, type,
      buyerAccountPOID, buyerCategoryPOID, buyerMoney,
      sellerAccountPOID, sellerCategoryPOID, sellerMoney, FSourceKey
    ) values (10, ?, ?, ?, '双账户流水', 0, ?, 0, null, ?, ?, '12', 'dual-account-key')
    ''',
    [time, time, time, buyer, seller, category],
  );
  db.execute('insert into app_transaction_extensions values (?, ?, 0)', [
    '10',
    'CNY',
  ]);
}
