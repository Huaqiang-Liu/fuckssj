import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _aFileName = 'merge_review_A.sqlite';
const _bFileName = 'merge_review_B.sqlite';

Future<void> main(List<String> args) async {
  var outputDir = p.join(Directory.current.path, 'artifacts', 'merge-review');
  var force = false;
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (arg == '--force') {
      force = true;
    } else if (arg == '--output-dir' && index + 1 < args.length) {
      outputDir = args[++index];
    } else if (arg.startsWith('--output-dir=')) {
      outputDir = arg.substring('--output-dir='.length);
    } else {
      stderr.writeln('未知参数：$arg');
      stderr.writeln(
        '用法：dart run tool/create_merge_review_fixtures.dart '
        '[--output-dir 目录] [--force]',
      );
      exitCode = 64;
      return;
    }
  }

  final directory = Directory(p.absolute(outputDir));
  directory.createSync(recursive: true);
  final aPath = p.join(directory.path, _aFileName);
  final bPath = p.join(directory.path, _bFileName);
  final readmePath = p.join(directory.path, 'README.md');
  if (!force) {
    for (final path in [aPath, bPath, readmePath]) {
      if (File(path).existsSync()) {
        throw StateError('文件已存在：$path；确认覆盖这些合成样本时使用 --force');
      }
    }
  } else {
    for (final path in [aPath, bPath]) {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    }
  }

  _createLedger(aPath, _Side.a);
  _createLedger(bPath, _Side.b);
  File(readmePath).writeAsStringSync(_documentation, flush: true);
  _verify(aPath, bPath);

  stdout.writeln('合成审查账本已生成：');
  stdout.writeln('A：$aPath（8 笔）');
  stdout.writeln('B：$bPath（10 笔）');
  stdout.writeln('全量合并应为 16 笔；README 中的范围合并示例应为 12 笔。');
  stdout.writeln('说明：$readmePath');
}

enum _Side { a, b }

void _createLedger(String path, _Side side) {
  final db = sqlite3.open(path);
  try {
    _createSchema(db);
    db.execute('begin immediate');
    try {
      if (side == _Side.a) {
        _populateA(db);
      } else {
        _populateB(db);
      }
      db.execute('commit');
    } catch (_) {
      db.execute('rollback');
      rethrow;
    }
  } finally {
    db.dispose();
  }
}

void _createSchema(Database db) {
  db.execute('''
    create table t_transaction (
      transactionPOID long not null primary key,
      createdTime long not null,
      modifiedTime long not null,
      tradeTime long not null,
      memo varchar(100),
      type integer not null,
      creatorTradingEntityPOID long,
      modifierTradingEntityPOID long,
      buyerAccountPOID long,
      buyerCategoryPOID long default 0,
      buyerMoney decimal(12,2),
      sellerAccountPOID long,
      sellerCategoryPOID long default 0,
      sellerMoney decimal(12,2),
      lastUpdateTime long,
      photoName varchar(100),
      photoNeedUpload integer default 0,
      relation varchar(200) default '',
      relationUnitPOID long,
      ffrom varchar(250) default 'fixture',
      clientID long default 0,
      FSourceKey varchar(100),
      photos text
    )
  ''');
  db.execute('''
    create table t_category (
      categoryPOID long not null primary key,
      name varchar(100) not null,
      parentCategoryPOID long not null,
      path varchar(200),
      depth integer,
      lastUpdateTime long,
      userTradingEntityPOID long,
      usedCount integer default 0,
      type integer default 0,
      ordered integer default 0,
      clientID long default 0,
      iconName varchar(255),
      hidden integer default 0
    )
  ''');
  db.execute('''
    create table t_account_group (
      accountGroupPOID long not null primary key,
      name varchar(100) not null,
      parentAccountGroupPOID long not null,
      path varchar(200),
      depth integer,
      lastUpdateTime long,
      userTradingEntityPOID long,
      type integer default 1,
      ordered integer default 0
    )
  ''');
  db.execute('''
    create table t_account (
      accountPOID long not null primary key,
      name varchar(100) not null,
      tradingEntityPOID integer not null default -3,
      lastUpdateTime long,
      usedCount integer default 0,
      accountGroupPOID integer,
      balance decimal(12,2) default 0,
      currencyType varchar(50) default 'CNY',
      memo varchar(200),
      amountOfLiability decimal(12,2) default 0,
      amountOfCredit decimal(12,2) default 0,
      ordered integer default 0,
      hidden integer default 0,
      parent long default 0,
      clientID long default 0,
      uuid varchar(200),
      iconName varchar(255),
      countedOutAssets integer default 0
    )
  ''');
  db.execute('''
    create table t_currency (
      currencyPOID integer primary key,
      code varchar(50) not null unique,
      name varchar(50) not null,
      icon varchar(50) not null default 'currency_icon_default'
    )
  ''');
  db.execute('''
    create table app_transaction_extensions (
      transaction_id text primary key,
      currency_code text not null default 'CNY',
      encrypted_note integer not null default 0
    )
  ''');
  db.execute('pragma user_version = 1');
}

void _populateA(Database db) {
  _category(db, 100, '餐饮', 0);
  _category(db, 101, '早餐', 0, parentId: 100);
  _category(db, 300, '交通', 0);
  _category(db, 301, '打车', 0, parentId: 300);
  _category(db, 400, '职业收入', 1);
  _category(db, 401, '工资', 1, parentId: 400);
  _group(db, 900, '现金');
  _group(db, 901, '虚拟账户');
  _group(db, 902, '金融账户');
  _account(db, 500, '现金', 900);
  _account(db, 501, '支付宝', 901);
  _account(db, 502, '银行卡', 902);
  _currency(db, 1, 'CNY', '人民币');
  _currency(db, 2, 'USD', '美元');

  final rows = [
    _tx(91000000000001, '2024-01-01 00:00', 10.01, 'A-01-月初'),
    _tx(
      91000000000002,
      '2024-01-15 12:00',
      35.50,
      'SHARED-ID-完全重复',
      sourceKey: 'DUP-ID-001',
    ),
    _tx(
      91000000000003,
      '2024-02-10 10:00',
      88.00,
      'A-03-ID冲突原记录',
      categoryId: 301,
      accountId: 501,
      sourceKey: 'CONFLICT-A-001',
    ),
    _tx(
      91000000000004,
      '2024-02-11 11:00',
      1000,
      'SHARED-KEY-完全重复',
      isIncome: true,
      categoryId: 401,
      accountId: 502,
      currency: 'USD',
      sourceKey: 'DUP-KEY-002',
    ),
    _tx(91000000000005, '2024-02-15 12:00', 23, 'A-05-普通支出'),
    _tx(91000000000006, '2024-02-20 08:00', 6.60, '无稳定键同内容-两笔都应保留'),
    _tx(
      91000000000007,
      '2024-03-01 23:59:59.999',
      77.70,
      'A-07-三月末',
      categoryId: 301,
      accountId: 501,
    ),
    _tx(91000000000008, '2024-04-01 09:00', 99.99, 'A-08-四月可排除'),
  ];
  for (final row in rows) {
    _transaction(db, row);
  }
}

void _populateB(Database db) {
  _category(db, 100, '居住', 0);
  _category(db, 101, '房租', 0, parentId: 100);
  _category(db, 200, '餐饮', 0);
  _category(db, 201, '早餐', 0, parentId: 200);
  _category(db, 300, '隐藏支出', 0, hidden: true);
  _category(db, 301, '隐藏子类', 0, parentId: 300, hidden: true);
  _category(db, 400, '职业收入', 1);
  _category(db, 401, '工资', 1, parentId: 400);
  _group(db, 900, '虚拟账户');
  _group(db, 901, '现金');
  _group(db, 902, '隐藏组');
  _group(db, 903, '金融账户');
  _account(db, 500, '微信', 900);
  _account(db, 501, '现金', 901);
  _account(db, 502, '隐藏账户', 902, hidden: true);
  _account(db, 503, '银行卡', 903);
  _currency(db, 1, 'CNY', '人民币');
  _currency(db, 3, 'EUR', '欧元');
  _currency(db, 4, 'JPY', '日元');

  final rows = [
    _tx(
      91000000000002,
      '2024-01-15 12:00',
      35.50,
      'SHARED-ID-完全重复',
      categoryId: 201,
      accountId: 501,
      sourceKey: 'DUP-ID-001',
    ),
    _tx(
      91000000000003,
      '2024-02-16 10:00',
      88.01,
      'B-02-ID冲突新记录',
      sourceKey: 'CONFLICT-B-001',
    ),
    _tx(
      92000000000004,
      '2024-02-11 11:00',
      1000,
      'SHARED-KEY-完全重复',
      isIncome: true,
      categoryId: 401,
      accountId: 503,
      currency: 'USD',
      sourceKey: 'DUP-KEY-002',
    ),
    _tx(92000000000010, '2024-01-10 00:00', 120, 'B-04-一月十日'),
    _tx(
      92000000000011,
      '2024-01-20 12:00',
      130,
      'B-05-ID重映射',
      counterAccountId: 501,
    ),
    _tx(
      92000000000012,
      '2024-02-05 12:00',
      14,
      'B-06-同名去重',
      categoryId: 201,
      accountId: 501,
    ),
    _tx(
      92000000000013,
      '2024-02-15 13:00',
      15,
      'B-07-隐藏引用',
      categoryId: 301,
      accountId: 502,
    ),
    _tx(
      92000000000014,
      '2024-03-15 23:59:59.999',
      16,
      'B-08-欧元',
      categoryId: 201,
      accountId: 503,
      currency: 'EUR',
    ),
    _tx(
      92000000000006,
      '2024-02-20 08:00',
      6.60,
      '无稳定键同内容-两笔都应保留',
      categoryId: 201,
      accountId: 501,
      withExtension: false,
    ),
    _tx(92000000000015, '2024-05-01 09:00', 170, 'B-10-五月可排除', currency: 'JPY'),
  ];
  for (final row in rows) {
    _transaction(db, row);
  }
}

_Tx _tx(
  int id,
  String localTime,
  double amount,
  String memo, {
  bool isIncome = false,
  int categoryId = 101,
  int accountId = 500,
  String currency = 'CNY',
  String? sourceKey,
  bool withExtension = true,
  int? counterAccountId,
}) {
  final normalized = localTime.replaceAll(' ', 'T');
  return _Tx(
    id: id,
    time: DateTime.parse(normalized),
    amount: amount.toStringAsFixed(2),
    memo: memo,
    isIncome: isIncome,
    categoryId: categoryId,
    accountId: accountId,
    currency: currency,
    sourceKey: sourceKey,
    withExtension: withExtension,
    counterAccountId: counterAccountId,
  );
}

void _category(
  Database db,
  int id,
  String name,
  int type, {
  int? parentId,
  bool hidden = false,
}) {
  db.execute(
    '''
    insert into t_category(
      categoryPOID, name, parentCategoryPOID, path, depth, lastUpdateTime,
      userTradingEntityPOID, type, ordered, hidden
    ) values (?, ?, ?, ?, ?, 0, -3, ?, ?, ?)
    ''',
    [
      id,
      name,
      parentId ?? -1,
      name,
      parentId == null ? 1 : 2,
      type,
      id,
      hidden ? 1 : 0,
    ],
  );
}

void _group(Database db, int id, String name) {
  db.execute(
    '''
    insert into t_account_group(
      accountGroupPOID, name, parentAccountGroupPOID, path, depth,
      lastUpdateTime, userTradingEntityPOID, ordered
    ) values (?, ?, -1, ?, 1, 0, -3, ?)
    ''',
    [id, name, name, id],
  );
}

void _account(
  Database db,
  int id,
  String name,
  int groupId, {
  bool hidden = false,
}) {
  db.execute(
    '''
    insert into t_account(
      accountPOID, name, accountGroupPOID, ordered, hidden, uuid
    ) values (?, ?, ?, ?, ?, ?)
    ''',
    [id, name, groupId, id, hidden ? 1 : 0, 'fixture-account-$id-$name'],
  );
}

void _currency(Database db, int id, String code, String name) {
  db.execute(
    'insert into t_currency(currencyPOID, code, name) values (?, ?, ?)',
    [id, code, name],
  );
}

void _transaction(Database db, _Tx row) {
  final time = row.time.millisecondsSinceEpoch;
  db.execute(
    '''
    insert into t_transaction(
      transactionPOID, createdTime, modifiedTime, tradeTime, memo, type,
      creatorTradingEntityPOID, modifierTradingEntityPOID,
      buyerAccountPOID, buyerCategoryPOID, buyerMoney,
      sellerAccountPOID, sellerCategoryPOID, sellerMoney,
      lastUpdateTime, FSourceKey
    ) values (?, ?, ?, ?, ?, ?, -3, -3, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [
      row.id,
      time,
      time,
      time,
      row.memo,
      row.isIncome ? 1 : 0,
      row.isIncome ? row.accountId : row.counterAccountId,
      row.isIncome ? row.categoryId : null,
      row.isIncome ? row.amount : null,
      row.isIncome ? row.counterAccountId : row.accountId,
      row.isIncome ? null : row.categoryId,
      row.isIncome ? null : row.amount,
      time,
      row.sourceKey,
    ],
  );
  if (row.withExtension) {
    db.execute(
      '''
      insert into app_transaction_extensions(
        transaction_id, currency_code, encrypted_note
      ) values (?, ?, 0)
      ''',
      [row.id.toString(), row.currency],
    );
  }
}

void _verify(String aPath, String bPath) {
  final a = sqlite3.open(aPath);
  final b = sqlite3.open(bPath);
  try {
    final aCount = a
        .select('select count(*) as n from t_transaction')
        .single['n'];
    final bCount = b
        .select('select count(*) as n from t_transaction')
        .single['n'];
    if (aCount != 8 || bCount != 10) {
      throw StateError('样本笔数错误：A=$aCount，B=$bCount');
    }
    final aMissingExtension = a.select('''
      select count(*) as n from t_transaction t
      left join app_transaction_extensions e
        on e.transaction_id = cast(t.transactionPOID as text)
      where e.transaction_id is null
    ''').single['n'];
    final bMissingExtension = b.select('''
      select count(*) as n from t_transaction t
      left join app_transaction_extensions e
        on e.transaction_id = cast(t.transactionPOID as text)
      where e.transaction_id is null
    ''').single['n'];
    if (aMissingExtension != 0 || bMissingExtension != 1) {
      throw StateError('缺失币种扩展的样本数量不符合预期');
    }
    final dualAccount = b.select(
      'select buyerAccountPOID, sellerAccountPOID from t_transaction where transactionPOID = ?',
      [92000000000011],
    ).single;
    if (dualAccount['buyerAccountPOID'] != 501 ||
        dualAccount['sellerAccountPOID'] != 500) {
      throw StateError('B-05 双账户样本的买卖双方账户不符合预期');
    }
  } finally {
    a.dispose();
    b.dispose();
  }
}

class _Tx {
  const _Tx({
    required this.id,
    required this.time,
    required this.amount,
    required this.memo,
    required this.isIncome,
    required this.categoryId,
    required this.accountId,
    required this.currency,
    required this.sourceKey,
    required this.withExtension,
    this.counterAccountId,
  });

  final int id;
  final DateTime time;
  final String amount;
  final String memo;
  final bool isIncome;
  final int categoryId;
  final int accountId;
  final String currency;
  final String? sourceKey;
  final bool withExtension;
  final int? counterAccountId;
}

const _documentation = r'''
# 账本合并人工审查样本

这两个数据库只包含合成数据，不含任何真实账目。日期按生成电脑的本地时区写入；建议把模拟器时区设为“中国标准时间（Asia/Shanghai）”。

- `merge_review_A.sqlite`：8 笔，日期从 2024-01-01 到 2024-04-01。
- `merge_review_B.sqlite`：10 笔，日期从 2024-01-10 到 2024-05-01。
- 全量合并：应为 16 笔，即 8 + 10 - 2 个稳定来源重复项。
- 重复项的备注分别是 `SHARED-ID-完全重复` 和 `SHARED-KEY-完全重复`，各只能出现一次。
- `A-03-ID冲突原记录` 与 `B-02-ID冲突新记录` 原始主键相同但内容不同，两笔都必须保留。
- 两个 `无稳定键同内容-两笔都应保留` 内容相同但没有稳定来源键，可能是真实发生的两笔消费，必须都保留。

## 推荐审查范围

1. A 选择 2024-02-01 至 2024-03-31。
2. B 选择 2024-01-15 至 2024-04-30。
3. 合并后应为 12 笔：A 留下 5 笔，B 选中 8 笔，再去掉 1 个与 A 重复的来源键。
4. `SHARED-ID-完全重复` 应保留一份：A 中那份已被日期排除，所以由 B 补入。
5. `SHARED-KEY-完全重复` 应只保留一份。
6. 同 ID 冲突两笔、无稳定键同内容两笔，都应同时存在。
7. 被排除的备注为 `A-01-月初`、`A-08-四月可排除`、`B-04-一月十日`、`B-10-五月可排除`，以及 A 侧的 `SHARED-ID-完全重复`；最后一项在 B 侧仍有一份。

## 分类、账户与币种

- B 的分类 ID 100/101 是“居住/房租”，A 的相同 ID 是“餐饮/早餐”，不能错配。
- B 的账户 ID 500 是“微信”，A 的相同 ID 是“现金”，不能错配。
- `B-05-ID重映射` 同时引用两个账户：买方为现金（501），卖方为微信（500）。合并后两个引用都必须映射到正确名称；现有列表按支出规则显示卖方“微信”。
- B 另有不同 ID 的“餐饮/早餐”“现金”“银行卡”，合并配置应按名称路径去重。
- B 的“隐藏支出/隐藏子类”和“隐藏账户”虽被标记隐藏，仍被 `B-07-隐藏引用` 使用，合并后该流水仍须显示正确名称。
- 币种并集应至少包含 CNY、USD、EUR、JPY；B 有一笔没有扩展表记录，应回退为 CNY。

## 重新生成

在 Flutter 项目的 `app` 目录执行：

```powershell
dart run tool/create_merge_review_fixtures.dart --force
```

默认输出到 `app/artifacts/merge-review/`。该目录只用于本地审查，不应提交生成的数据库。
''';
