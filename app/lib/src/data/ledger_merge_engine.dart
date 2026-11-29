part of 'ledger_merge_service.dart';

Future<_MergeDatabaseResult> _mergeDatabases({
  required String workingPath,
  required String sourcePath,
  required Map<String, Object?> targetConfig,
  required Map<String, Object?> sourceConfig,
  required DateTime? targetStart,
  required DateTime? targetEnd,
  required DateTime? sourceStart,
  required DateTime? sourceEnd,
}) async {
  final target = sqlite3.open(workingPath);
  final source = sqlite3.open(sourcePath);
  try {
    _ensureMergeSchema(target);
    _ensureMergeSchema(source);
    _addMissingTransactionColumns(target, source);
    final merger = _ConfigurationMerger(targetConfig, sourceConfig);
    final targetRows = _readTransactions(target);
    final sourceRows = _readTransactions(source);
    final selectedTarget = _filterRows(targetRows, targetStart, targetEnd);
    final selectedSource = _filterRows(sourceRows, sourceStart, sourceEnd);

    final accepted = <_MergeTransaction>[...selectedTarget];
    final acceptedIds = <int>{
      for (final row in selectedTarget)
        if (row.transactionId != null) row.transactionId!,
    };
    final acceptedKeys = <String>{
      for (final row in selectedTarget)
        if (row.sourceKey.isNotEmpty)
          '${row.sourceKey}\u0000${row.fingerprint}',
    };
    var duplicateCount = 0;
    for (final row in selectedSource) {
      final sameId =
          row.transactionId != null &&
          acceptedIds.contains(row.transactionId) &&
          accepted.any(
            (item) =>
                item.transactionId == row.transactionId &&
                item.fingerprint == row.fingerprint,
          );
      final sameSource =
          row.sourceKey.isNotEmpty &&
          acceptedKeys.contains('${row.sourceKey}\u0000${row.fingerprint}');
      if (sameId || sameSource) {
        duplicateCount++;
        continue;
      }
      accepted.add(row);
      if (row.transactionId != null) {
        acceptedIds.add(row.transactionId!);
      }
      if (row.sourceKey.isNotEmpty) {
        acceptedKeys.add('${row.sourceKey}\u0000${row.fingerprint}');
      }
    }

    for (final row in accepted) {
      if (row.categoryPath.isNotEmpty) {
        merger.ensureCategory(row.categoryPath, row.type);
      }
      for (final name in [row.buyerAccountName, row.sellerAccountName]) {
        if (name.isNotEmpty) {
          merger.ensureAccount(name);
        }
      }
      merger.ensureCurrency(row.currencyCode);
    }
    final configuration = merger.configuration;
    final categoryIds = _CategoryIdAllocator(configuration);
    final accountIds = _AccountIdAllocator(configuration);

    target.execute('begin immediate');
    try {
      for (final table in const [
        'app_attachment_metadata',
        'app_transaction_extensions',
        't_transaction',
        't_category',
        't_account',
        't_account_group',
        't_currency',
      ]) {
        target.execute('delete from $table');
      }
      _writeCategories(target, configuration, categoryIds);
      _writeAccounts(target, configuration, accountIds);
      _writeCurrencies(target, configuration);

      final usedIds = <int>{};
      var nextId = DateTime.now().toUtc().microsecondsSinceEpoch;
      final inserted = <_MergeTransaction, int>{};
      for (final row in accepted) {
        var id = row.transactionId;
        if (id == null || id <= 0 || usedIds.contains(id)) {
          while (usedIds.contains(nextId)) {
            nextId++;
          }
          id = nextId++;
        }
        usedIds.add(id);
        inserted[row] = id;
        final values = Map<String, Object?>.from(row.values);
        values['transactionPOID'] = id;
        for (final column in const [
          'buyerCategoryPOID',
          'sellerCategoryPOID',
        ]) {
          if (values[column] != null && values[column] != 0) {
            values[column] = categoryIds.idForPath(row.categoryPath, row.type);
          }
        }
        final accountNames = {
          'buyerAccountPOID': row.buyerAccountName,
          'sellerAccountPOID': row.sellerAccountName,
        };
        for (final entry in accountNames.entries) {
          if (values[entry.key] != null && values[entry.key] != 0) {
            values[entry.key] = accountIds.idForName(entry.value);
          }
        }
        _insertRow(target, 't_transaction', values);
      }
      _writeExtensions(target, accepted, inserted);
      _writeAttachments(target, accepted, inserted);
      target.execute('commit');
    } catch (_) {
      target.execute('rollback');
      rethrow;
    }
    final integrity = target.select('pragma integrity_check');
    if (integrity.single.columnAt(0) != 'ok') {
      throw StateError('合并后的 SQLite 完整性检查失败');
    }
    return _MergeDatabaseResult(
      configuration: configuration,
      result: LedgerMergeResult(
        targetSelectedCount: selectedTarget.length,
        sourceSelectedCount: selectedSource.length,
        duplicateCount: duplicateCount,
        totalTransactionCount: accepted.length,
      ),
    );
  } finally {
    source.dispose();
    target.dispose();
  }
}

class _MergeDatabaseResult {
  const _MergeDatabaseResult({
    required this.configuration,
    required this.result,
  });

  final Map<String, Object?> configuration;
  final LedgerMergeResult result;
}

class _MergeTransaction {
  _MergeTransaction({
    required this.values,
    required this.transactionId,
    required this.type,
    required this.tradeTime,
    required this.categoryPath,
    required this.buyerAccountName,
    required this.sellerAccountName,
    required this.currencyCode,
    required this.sourceKey,
    required this.fingerprint,
    required this.extension,
    required this.attachments,
  });

  final Map<String, Object?> values;
  final int? transactionId;
  final int type;
  final int tradeTime;
  final String categoryPath;
  final String buyerAccountName;
  final String sellerAccountName;
  final String currencyCode;
  final String sourceKey;
  final String fingerprint;
  final Map<String, Object?>? extension;
  final List<Map<String, Object?>> attachments;
}

List<_MergeTransaction> _readTransactions(Database db) {
  final categories = _categoryRows(db);
  final accounts = {
    for (final row in db.select('select * from t_account'))
      row['accountPOID'] as int: _text(row['name'], '未命名账户'),
  };
  final extensions = {
    for (final row in db.select('select * from app_transaction_extensions'))
      row['transaction_id'].toString(): _rowMap(row),
  };
  final attachments = <String, List<Map<String, Object?>>>{};
  for (final row in db.select('select * from app_attachment_metadata')) {
    attachments
        .putIfAbsent(row['transaction_id'].toString(), () => [])
        .add(_rowMap(row));
  }
  return [
    for (final row in db.select('select * from t_transaction'))
      _transactionFromRow(row, categories, accounts, extensions, attachments),
  ];
}

_MergeTransaction _transactionFromRow(
  Row row,
  Map<int, _CategoryRow> categories,
  Map<int, String> accounts,
  Map<String, Map<String, Object?>> extensions,
  Map<String, List<Map<String, Object?>>> attachments,
) {
  final values = _rowMap(row);
  final id = row['transactionPOID'];
  final type = row['type'] is int ? row['type'] as int : 0;
  final categoryId = type == 1
      ? row['buyerCategoryPOID']
      : row['sellerCategoryPOID'];
  final category = categories[categoryId];
  final categoryPath = _nonzero(categoryId) == null
      ? ''
      : category?.path ?? '未分类';
  final buyerAccountId = _nonzero(row['buyerAccountPOID']);
  final sellerAccountId = _nonzero(row['sellerAccountPOID']);
  final buyerAccountName = buyerAccountId == null
      ? ''
      : accounts[buyerAccountId] ?? '未命名账户';
  final sellerAccountName = sellerAccountId == null
      ? ''
      : accounts[sellerAccountId] ?? '未命名账户';
  final key = _text(row['FSourceKey'], '');
  final currency = _text(extensions[id.toString()]?['currency_code'], 'CNY');
  final fingerprint = jsonEncode([
    type,
    row['tradeTime'],
    _text(row['memo'], ''),
    _amount(row['buyerMoney']),
    _amount(row['sellerMoney']),
    categoryPath.toLowerCase(),
    buyerAccountName.toLowerCase(),
    sellerAccountName.toLowerCase(),
    currency.toUpperCase(),
  ]);
  return _MergeTransaction(
    values: values,
    transactionId: id is int ? id : int.tryParse(id.toString()),
    type: type,
    tradeTime: row['tradeTime'] is int ? row['tradeTime'] as int : 0,
    categoryPath: categoryPath,
    buyerAccountName: buyerAccountName,
    sellerAccountName: sellerAccountName,
    currencyCode: currency,
    sourceKey: key,
    fingerprint: fingerprint,
    extension: extensions[id.toString()],
    attachments: attachments[id.toString()] ?? const [],
  );
}

List<_MergeTransaction> _filterRows(
  List<_MergeTransaction> rows,
  DateTime? start,
  DateTime? end,
) {
  if (start == null || end == null) {
    return rows;
  }
  final first = DateTime(
    start.year,
    start.month,
    start.day,
  ).millisecondsSinceEpoch;
  final last = DateTime(
    end.year,
    end.month,
    end.day + 1,
  ).millisecondsSinceEpoch;
  return rows
      .where((row) => row.tradeTime >= first && row.tradeTime < last)
      .toList();
}

class _CategoryRow {
  const _CategoryRow({required this.path, required this.type});

  final String path;
  final int type;
}

Map<int, _CategoryRow> _categoryRows(Database db) {
  final rows = {
    for (final row in db.select('select * from t_category'))
      row['categoryPOID'] as int: row,
  };
  String pathFor(int id, Set<int> visited) {
    if (!visited.add(id)) {
      return '未分类';
    }
    final row = rows[id];
    if (row == null) {
      return '未分类';
    }
    final name = _text(row['name'], '未命名分类');
    final parent = row['parentCategoryPOID'];
    if (parent is! int ||
        parent == -1 ||
        parent == 0 ||
        !rows.containsKey(parent)) {
      return name;
    }
    return '${pathFor(parent, visited)} / $name';
  }

  return {
    for (final entry in rows.entries)
      entry.key: _CategoryRow(
        path: pathFor(entry.key, <int>{}),
        type: entry.value['type'] is int ? entry.value['type'] as int : 0,
      ),
  };
}

class _ConfigurationMerger {
  _ConfigurationMerger(
    Map<String, Object?> target,
    Map<String, Object?> source,
  ) {
    configuration = _clone(target);
    final sourceClone = _clone(source);
    _mergeCategories(sourceClone);
    _mergeAccounts(sourceClone);
    _mergeCurrencies(sourceClone);
    configuration['schemaVersion'] =
        LedgerConfigurationStore.currentSchemaVersion;
    configuration['source'] = 'merged';
  }

  late final Map<String, Object?> configuration;
  final Set<String> _usedIds = <String>{};
  final Map<String, String> _categoryPaths = <String, String>{};
  final Map<String, String> _accountNames = <String, String>{};

  void _mergeCategories(Map<String, Object?> source) {
    final targetGroups = _list(configuration['categories']);
    for (final direction in const ['expense', 'income']) {
      final targetGroup = _directionGroup(targetGroups, direction);
      final targetItems = _list(targetGroup['items']);
      _indexCategoryItems(targetItems, direction, '');
      final sourceGroup = _directionGroup(
        _list(source['categories']),
        direction,
      );
      for (final item in _list(sourceGroup['items'])) {
        _mergeCategoryItem(item, targetItems, direction, '');
      }
      targetGroup['items'] = targetItems;
    }
    configuration['categories'] = targetGroups;
  }

  Map<String, Object?> _directionGroup(
    List<Map<String, Object?>> groups,
    String direction,
  ) {
    for (final group in groups) {
      if (group['direction'] == direction) {
        return group;
      }
    }
    final group = <String, Object?>{
      'direction': direction,
      'items': <Object?>[],
    };
    groups.add(group);
    return group;
  }

  void _indexCategoryItems(
    List<Map<String, Object?>> items,
    String direction,
    String parent,
  ) {
    for (final item in items) {
      final name = _text(item['name'], '未命名分类');
      final path = parent.isEmpty ? name : '$parent / $name';
      _categoryPaths[_categoryKey(direction, path)] = _text(item['id'], '');
      _usedIds.add(_text(item['id'], ''));
      _indexCategoryItems(_list(item['children']), direction, path);
    }
  }

  void _mergeCategoryItem(
    Map<String, Object?> item,
    List<Map<String, Object?>> targetItems,
    String direction,
    String parent,
  ) {
    final name = _text(item['name'], '未命名分类');
    final path = parent.isEmpty ? name : '$parent / $name';
    var target = _findByName(targetItems, name);
    if (target == null) {
      target = <String, Object?>{
        'id': _uniqueId(_text(item['id'], 'merge_category')),
        'name': name,
        'children': <Object?>[],
      };
      targetItems.add(target);
    }
    _categoryPaths[_categoryKey(direction, path)] = _text(target['id'], '');
    final children = _list(target['children']);
    target['children'] = children;
    _indexCategoryItems(children, direction, path);
    for (final child in _list(item['children'])) {
      _mergeCategoryItem(child, children, direction, path);
    }
  }

  void ensureCategory(String path, int type) {
    final direction = type == 1 ? 'income' : 'expense';
    if (_categoryPaths.containsKey(_categoryKey(direction, path))) {
      return;
    }
    final groups = _list(configuration['categories']);
    final group = _directionGroup(groups, direction);
    final items = _list(group['items']);
    var parent = '';
    var current = items;
    for (final part in path.split(' / ')) {
      final nextPath = parent.isEmpty ? part : '$parent / $part';
      var item = _findByName(current, part);
      if (item == null) {
        item = <String, Object?>{
          'id': _uniqueId('merge_category_$direction$nextPath'),
          'name': part,
          'children': <Object?>[],
        };
        current.add(item);
      }
      _categoryPaths[_categoryKey(direction, nextPath)] = _text(item['id'], '');
      current = _list(item['children']);
      item['children'] = current;
      parent = nextPath;
    }
    group['items'] = items;
    configuration['categories'] = groups;
  }

  void _mergeAccounts(Map<String, Object?> source) {
    final targetGroups = _list(configuration['accounts']);
    _indexAccounts(targetGroups);
    for (final sourceGroup in _list(source['accounts'])) {
      final groupName = _text(sourceGroup['name'], '未分组账户');
      for (final account in _flattenLeaves(sourceGroup['children'])) {
        final name = _text(account['name'], '未命名账户');
        if (_accountNames.containsKey(name.toLowerCase())) {
          continue;
        }
        var targetGroup = _findByName(targetGroups, groupName);
        if (targetGroup == null) {
          targetGroup = <String, Object?>{
            'id': _uniqueId(_text(sourceGroup['id'], 'merge_group')),
            'name': groupName,
            'children': <Object?>[],
          };
          targetGroups.add(targetGroup);
        }
        final id = _uniqueId(_text(account['id'], 'merge_account'));
        final children = _list(targetGroup['children']);
        children.add(<String, Object?>{'id': id, 'name': name});
        targetGroup['children'] = children;
        _accountNames[name.toLowerCase()] = id;
      }
    }
    configuration['accounts'] = targetGroups;
  }

  void _indexAccounts(List<Map<String, Object?>> groups) {
    for (final group in groups) {
      _usedIds.add(_text(group['id'], ''));
      for (final account in _flattenLeaves(group['children'])) {
        final id = _text(account['id'], '');
        _usedIds.add(id);
        _accountNames[_text(account['name'], '未命名账户').toLowerCase()] = id;
      }
    }
  }

  void ensureAccount(String name) {
    if (_accountNames.containsKey(name.toLowerCase())) {
      return;
    }
    final groups = _list(configuration['accounts']);
    var group = _findByName(groups, '未分组账户');
    if (group == null) {
      group = <String, Object?>{
        'id': _uniqueId('merge_group_ungrouped'),
        'name': '未分组账户',
        'children': <Object?>[],
      };
      groups.add(group);
    }
    final id = _uniqueId('merge_account_$name');
    final children = _list(group['children']);
    children.add(<String, Object?>{'id': id, 'name': name});
    group['children'] = children;
    _accountNames[name.toLowerCase()] = id;
    configuration['accounts'] = groups;
  }

  void _mergeCurrencies(Map<String, Object?> source) {
    final target = _list(configuration['currencies']);
    final byCode = <String, Map<String, Object?>>{
      for (final currency in target)
        _text(currency['code'], '').toUpperCase(): currency,
    };
    for (final currency in _list(source['currencies'])) {
      final code = _text(currency['code'], '').toUpperCase();
      if (code.isEmpty) {
        continue;
      }
      final existing = byCode[code];
      if (existing == null) {
        final copy = _clone(currency);
        copy['code'] = code;
        target.add(copy);
        byCode[code] = copy;
      } else {
        existing['enabled'] =
            existing['enabled'] == true || currency['enabled'] == true;
      }
    }
    configuration['currencies'] = target;
  }

  void ensureCurrency(String code) {
    final normalized = code.trim().toUpperCase();
    final currencies = _list(configuration['currencies']);
    if (currencies.any(
      (item) => _text(item['code'], '').toUpperCase() == normalized,
    )) {
      return;
    }
    currencies.add(<String, Object?>{
      'code': normalized,
      'name': normalized,
      'isBase': normalized == 'CNY',
      'enabled': true,
    });
    configuration['currencies'] = currencies;
  }

  String _uniqueId(String preferred) {
    final base = preferred.isEmpty ? 'merge' : preferred;
    var candidate = base;
    var suffix = 1;
    while (_usedIds.contains(candidate)) {
      candidate = '${base}_merge_${suffix++}';
    }
    _usedIds.add(candidate);
    return candidate;
  }
}

String _categoryKey(String direction, String path) =>
    '$direction\u0000${path.toLowerCase()}';

class _CategoryIdAllocator {
  _CategoryIdAllocator(Map<String, Object?> configuration) {
    for (final group in _list(configuration['categories'])) {
      final type = group['direction'] == 'income' ? 1 : 0;
      _index(_list(group['items']), type, '', null);
    }
  }

  final Map<String, int> _paths = <String, int>{};
  final Map<String, int> _parents = <String, int>{};
  final Set<int> _used = <int>{};

  void _index(
    List<Map<String, Object?>> items,
    int type,
    String parent,
    int? parentId,
  ) {
    for (final item in items) {
      final name = _text(item['name'], '未命名分类');
      final path = parent.isEmpty ? name : '$parent / $name';
      final key = '$type\u0000${path.toLowerCase()}';
      final id = _id(_text(item['id'], key), 1000000000);
      _paths[key] = id;
      _parents[key] = parentId ?? -1;
      _index(_list(item['children']), type, path, id);
    }
  }

  int idForPath(String path, int type) {
    final key = '$type\u0000${path.toLowerCase()}';
    final id = _paths[key];
    if (id == null) {
      throw StateError('分类 ID 映射缺失：$key；可用键：${_paths.keys.join(' | ')}');
    }
    return id;
  }

  int parentForPath(String path, int type) =>
      _parents['$type\u0000${path.toLowerCase()}'] ?? -1;

  int _id(String value, int base) {
    var id = value.startsWith('ssj_') ? int.tryParse(value.substring(4)) : null;
    id ??= _stableId(value, base);
    while (_used.contains(id)) {
      id = id! - 1;
    }
    _used.add(id!);
    return id;
  }
}

class _AccountIdAllocator {
  _AccountIdAllocator(Map<String, Object?> configuration) {
    for (final group in _list(configuration['accounts'])) {
      final groupId = _id(_text(group['id'], 'merge_group'), 3000000000);
      _groups[_text(group['name'], '未分组账户')] = groupId;
      for (final account in _flattenLeaves(group['children'])) {
        final name = _text(account['name'], '未命名账户');
        _accounts[name.toLowerCase()] = _id(
          _text(account['id'], name),
          2000000000,
        );
        _accountGroups[name.toLowerCase()] = groupId;
      }
    }
  }

  final Map<String, int> _accounts = <String, int>{};
  final Map<String, int> _groups = <String, int>{};
  final Map<String, int> _accountGroups = <String, int>{};
  final Set<int> _used = <int>{};

  int idForName(String name) => _accounts[name.toLowerCase()]!;
  int groupForName(String name) => _accountGroups[name.toLowerCase()]!;
  int groupId(String name) => _groups[name]!;

  int _id(String value, int base) {
    final prefix = base == 3000000000 ? 'ssj_group_' : 'ssj_account_';
    var id = value.startsWith(prefix)
        ? int.tryParse(value.substring(prefix.length))
        : null;
    id ??= _stableId(value, base);
    while (_used.contains(id)) {
      id = id! - 1;
    }
    _used.add(id!);
    return id;
  }
}

void _writeCategories(
  Database db,
  Map<String, Object?> configuration,
  _CategoryIdAllocator ids,
) {
  for (final group in _list(configuration['categories'])) {
    final type = group['direction'] == 'income' ? 1 : 0;
    var order = 0;
    void write(List<Map<String, Object?>> items, String parent, int depth) {
      for (final item in items) {
        final name = _text(item['name'], '未命名分类');
        final path = parent.isEmpty ? name : '$parent / $name';
        _insertRow(db, 't_category', <String, Object?>{
          'categoryPOID': ids.idForPath(path, type),
          'name': name,
          'parentCategoryPOID': ids.parentForPath(path, type),
          'path': path,
          'depth': depth,
          'type': type,
          'ordered': order++,
          'hidden': 0,
        });
        write(_list(item['children']), path, depth + 1);
      }
    }

    write(_list(group['items']), '', 1);
  }
}

void _writeAccounts(
  Database db,
  Map<String, Object?> configuration,
  _AccountIdAllocator ids,
) {
  var groupOrder = 0;
  for (final group in _list(configuration['accounts'])) {
    final groupName = _text(group['name'], '未分组账户');
    _insertRow(db, 't_account_group', <String, Object?>{
      'accountGroupPOID': ids.groupId(groupName),
      'name': groupName,
      'parentAccountGroupPOID': -1,
      'path': groupName,
      'depth': 1,
      'ordered': groupOrder++,
    });
    var order = 0;
    for (final account in _flattenLeaves(group['children'])) {
      final name = _text(account['name'], '未命名账户');
      _insertRow(db, 't_account', <String, Object?>{
        'accountPOID': ids.idForName(name),
        'name': name,
        'accountGroupPOID': ids.groupForName(name),
        'ordered': order++,
        'hidden': 0,
      });
    }
  }
}

void _writeCurrencies(Database db, Map<String, Object?> configuration) {
  for (final currency in _list(configuration['currencies'])) {
    final code = _text(currency['code'], '').toUpperCase();
    if (code.isEmpty) {
      continue;
    }
    _insertRow(db, 't_currency', <String, Object?>{
      'code': code,
      'name': _text(currency['name'], code),
    });
  }
}

void _writeExtensions(
  Database db,
  List<_MergeTransaction> rows,
  Map<_MergeTransaction, int> ids,
) {
  for (final row in rows) {
    final values = <String, Object?>{
      ...?row.extension,
      'transaction_id': ids[row].toString(),
      'currency_code': row.currencyCode,
      'encrypted_note': row.extension?['encrypted_note'] ?? 0,
    };
    _insertRow(db, 'app_transaction_extensions', values);
  }
}

void _writeAttachments(
  Database db,
  List<_MergeTransaction> rows,
  Map<_MergeTransaction, int> ids,
) {
  final usedIds = <String>{};
  for (final row in rows) {
    for (final attachment in row.attachments) {
      final values = Map<String, Object?>.from(attachment);
      values['transaction_id'] = ids[row].toString();
      var id = _text(values['id'], 'attachment_${usedIds.length + 1}');
      while (usedIds.contains(id)) {
        id = '${id}_merged';
      }
      usedIds.add(id);
      values['id'] = id;
      _insertRow(db, 'app_attachment_metadata', values);
    }
  }
}

void _ensureMergeSchema(Database db) {
  db.execute('''
    create table if not exists t_category (
      categoryPOID integer primary key, name text not null,
      parentCategoryPOID integer, path text, depth integer,
      type integer default 0, ordered integer default 0, hidden integer default 0
    )
  ''');
  db.execute('''
    create table if not exists t_account (
      accountPOID integer primary key, name text not null,
      accountGroupPOID integer, ordered integer default 0, hidden integer default 0
    )
  ''');
  db.execute('''
    create table if not exists t_account_group (
      accountGroupPOID integer primary key, name text not null,
      parentAccountGroupPOID integer, path text, depth integer, ordered integer default 0
    )
  ''');
  db.execute('''
    create table if not exists t_currency (
      currencyPOID integer primary key autoincrement,
      code text not null, name text not null
    )
  ''');
  db.execute('''
    create table if not exists t_transaction (
      transactionPOID integer primary key, createdTime integer not null,
      modifiedTime integer not null, tradeTime integer not null,
      memo text, type integer not null, buyerAccountPOID integer,
      buyerCategoryPOID integer, buyerMoney text, sellerAccountPOID integer,
      sellerCategoryPOID integer, sellerMoney text, FSourceKey text
    )
  ''');
  db.execute('''
    create table if not exists app_transaction_extensions (
      transaction_id text primary key, currency_code text not null default 'CNY',
      encrypted_note integer not null default 0
    )
  ''');
  db.execute('''
    create table if not exists app_attachment_metadata (
      id text primary key, transaction_id text, file_path text not null,
      mime_type text, created_at text not null
    )
  ''');
}

void _addMissingTransactionColumns(Database target, Database source) {
  final targetColumns = _columns(target, 't_transaction');
  for (final column in _columns(source, 't_transaction')) {
    final name = _text(column['name'], '');
    if (name.isEmpty || targetColumns.any((item) => item['name'] == name)) {
      continue;
    }
    final type = _text(column['type'], 'text');
    target.execute(
      'alter table t_transaction add column ${_quoted(name)} $type',
    );
  }
}

void _insertRow(Database db, String table, Map<String, Object?> values) {
  final columns = <String>[];
  final parameters = <Object?>[];
  for (final column in _columns(db, table)) {
    final name = _text(column['name'], '');
    if (name.isEmpty) {
      continue;
    }
    if (values.containsKey(name)) {
      columns.add(name);
      parameters.add(values[name]);
    } else if (column['notnull'] == 1 &&
        column['dflt_value'] == null &&
        column['pk'] != 1) {
      columns.add(name);
      parameters.add(_defaultForColumn(name, column['type']));
    }
  }
  db.execute(
    'insert into $table '
    '(${columns.map(_quoted).join(', ')}) '
    'values (${List.filled(columns.length, '?').join(', ')})',
    parameters,
  );
}

List<Map<String, Object?>> _columns(Database db, String table) => [
  for (final row in db.select('pragma table_info(${_quoted(table)})'))
    _rowMap(row),
];

Map<String, Object?> _rowMap(Row row) => {
  for (final key in row.keys) key: row[key],
};

List<Map<String, Object?>> _list(Object? value) {
  if (value is! List) {
    return <Map<String, Object?>>[];
  }
  return [
    for (final item in value)
      if (item is Map<String, Object?>) item,
  ];
}

List<Map<String, Object?>> _flattenLeaves(Object? value) {
  final result = <Map<String, Object?>>[];
  for (final item in _list(value)) {
    final children = _flattenLeaves(item['children']);
    if (children.isEmpty) {
      if (!_text(item['id'], '').startsWith('ssj_group_')) {
        result.add(item);
      }
    } else {
      result.addAll(children);
    }
  }
  return result;
}

Map<String, Object?>? _findByName(
  List<Map<String, Object?>> items,
  String name,
) {
  for (final item in items) {
    if (_text(item['name'], '').toLowerCase() == name.toLowerCase()) {
      return item;
    }
  }
  return null;
}

Map<String, Object?> _clone(Map<String, Object?> value) =>
    (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

bool _tableExists(Database db, String table) => db.select(
  "select 1 from sqlite_master where type = 'table' and name = ?",
  [table],
).isNotEmpty;

int? _nonzero(Object? value) {
  if (value is! int || value == 0) {
    return null;
  }
  return value;
}

String _amount(Object? value) {
  if (value == null) {
    return '';
  }
  if (value is num) {
    return value.toDouble().toStringAsFixed(6);
  }
  final parsed = double.tryParse(value.toString());
  return parsed?.toStringAsFixed(6) ?? value.toString().trim();
}

int _stableId(String value, int base) {
  var hash = 0;
  for (final unit in value.codeUnits) {
    hash = (hash * 31 + unit) & 0x3fffffff;
  }
  return -(base + hash);
}

Object _defaultForColumn(String name, Object? type) {
  final lowerName = name.toLowerCase();
  if (lowerName.contains('time') || lowerName.endsWith('at')) {
    return 0;
  }
  final lowerType = type?.toString().toLowerCase() ?? '';
  if (lowerType.contains('int') ||
      lowerType.contains('real') ||
      lowerType.contains('numeric')) {
    return 0;
  }
  return '';
}

String _text(Object? value, String fallback) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? fallback : text;
}

String _quote(String value) => value.replaceAll('"', '""');

String _quoted(String value) => '\u0022${_quote(value)}\u0022';
