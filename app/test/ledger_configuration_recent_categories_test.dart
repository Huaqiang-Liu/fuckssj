import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_configuration_store.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late LedgerConfigurationStore store;

  const recentCategories = {
    'expense': [
      {'id': 'ssj_1', 'label': '餐饮', 'value': '餐饮', 'sqliteId': 1},
      {'id': 'ssj_2', 'label': '交通', 'value': '交通', 'sqliteId': 2},
    ],
    'income': [
      {'id': 'ssj_3', 'label': '工资', 'value': '工资', 'sqliteId': 3},
    ],
  };

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fuckssj_recent_cfg_');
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
    store = LedgerConfigurationStore();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<File> writeConfig(String ledgerId, Map<String, Object?> json) async {
    final file = await store.configurationFile(ledgerId);
    file.parent.createSync(recursive: true);
    await file.writeAsString(jsonEncode(json), flush: true);
    return file;
  }

  Map<String, Object?> readConfig(File file) =>
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

  test('旧版配置从模板重建时保留最近使用分类', () async {
    final file = await writeConfig('ledger_blank', {
      'schemaVersion': 1,
      'categories': <Object?>[],
      'recentCategories': recentCategories,
    });
    await store.ensureConfiguration(
      ledgerId: 'ledger_blank',
      databasePath: p.join(tempDir.path, 'missing.sqlite'),
      preferDatabase: false,
    );
    final config = readConfig(file);
    expect(config['schemaVersion'], LedgerConfigurationStore.currentSchemaVersion);
    expect(config['recentCategories'], recentCategories);
  });

  test('旧版配置从数据库重建时保留最近使用分类', () async {
    final dbPath = p.join(tempDir.path, 'ledger_sqlite.sqlite');
    sqlite3.open(dbPath).dispose();
    final file = await writeConfig('ledger_sqlite', {
      'schemaVersion': 1,
      'categories': <Object?>[],
      'recentCategories': recentCategories,
    });
    await store.ensureConfiguration(
      ledgerId: 'ledger_sqlite',
      databasePath: dbPath,
      preferDatabase: true,
    );
    final config = readConfig(file);
    expect(config['recentCategories'], recentCategories);
  });

  test('缺少 schemaVersion 的旧配置也保留最近使用分类', () async {
    final file = await writeConfig('ledger_legacy', {
      'categories': <Object?>[],
      'recentCategories': recentCategories,
    });
    await store.ensureConfiguration(
      ledgerId: 'ledger_legacy',
      databasePath: p.join(tempDir.path, 'missing.sqlite'),
      preferDatabase: false,
    );
    expect(readConfig(file)['recentCategories'], recentCategories);
  });

  test('当前版本配置规范化不丢最近使用分类', () async {
    final file = await writeConfig('ledger_current', {
      'schemaVersion': LedgerConfigurationStore.currentSchemaVersion,
      'categories': <Object?>[],
      'accounts': <Object?>[],
      'currencies': <Object?>[],
      'recentCategories': recentCategories,
    });
    await store.ensureConfiguration(
      ledgerId: 'ledger_current',
      databasePath: p.join(tempDir.path, 'missing.sqlite'),
      preferDatabase: false,
    );
    expect(readConfig(file)['recentCategories'], recentCategories);
  });
}
