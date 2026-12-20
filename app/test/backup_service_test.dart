import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/backup_service.dart';
import 'package:fuckssj/src/data/backup_storage.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory localRoot;
  late Directory backupDir;
  late BackupService service;
  late DirectoryBackupStorage storage;

  setUp(() async {
    localRoot = await Directory.systemTemp.createTemp('fuckssj_backup_local_');
    backupDir = await Directory.systemTemp.createTemp('fuckssj_backup_remote_');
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

  Future<void> writeLocal(String relative, String content) async {
    final file = File(p.join(localRoot.path, relative));
    file.parent.createSync(recursive: true);
    await file.writeAsString(content, flush: true);
  }

  Future<void> seedLocalData() async {
    await writeLocal(
      'ledgers/ledger_store.json',
      jsonEncode({
        'ledgers': [
          {
            'id': 'ledger_1',
            'name': '测试账本',
            'path': p.join(localRoot.path, 'ledgers', 'ledger_1.sqlite'),
            'sourceKind': 'blank',
            'createdAt': DateTime.utc(2026, 1, 1).toIso8601String(),
            'configurationPath': p.join(
              localRoot.path,
              'ledgers',
              'configs',
              'ledger_1.json',
            ),
            'note': '',
          },
        ],
        'lastLedgerId': 'ledger_1',
      }),
    );
    await writeLocal('ledgers/ledger_1.sqlite', 'sqlite-bytes-v1');
    await writeLocal('ledgers/configs/ledger_1.json', '{"categories":[]}');
    await writeLocal('ledgers/exchange_rates.json', '{"rates":{}}');
    await writeLocal('settings/app_settings.json', '{"themeMode":"system"}');
  }

  test('首次同步写入全部文件与清单', () async {
    await seedLocalData();
    final result = await service.sync(storage: storage);
    expect(result.synced, isTrue);
    expect(result.writtenFiles, 5);

    final names = await storage.listFileNames();
    expect(
      names,
      containsAll([
        backupManifestName,
        'ledger_store.json',
        'ledger_1.sqlite',
        'config_ledger_1.json',
        'exchange_rates.json',
        'app_settings.json',
      ]),
    );

    final manifest = await service.readManifest(storage);
    expect(manifest, isNotNull);
    expect(manifest!.files.length, 5);
    expect(
      utf8.decode((await storage.readFile('ledger_1.sqlite'))!),
      'sqlite-bytes-v1',
    );
  });

  test('内容未变化时跳过写入', () async {
    await seedLocalData();
    await service.sync(storage: storage);
    final again = await service.sync(storage: storage);
    expect(again.synced, isFalse);
    expect(again.writtenFiles, 0);
  });

  test('只写入变化的文件', () async {
    await seedLocalData();
    await service.sync(storage: storage);
    // 保证 mtime 前进。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await writeLocal('ledgers/ledger_1.sqlite', 'sqlite-bytes-v2');
    final result = await service.sync(storage: storage);
    expect(result.synced, isTrue);
    expect(result.writtenFiles, 1);
    expect(
      utf8.decode((await storage.readFile('ledger_1.sqlite'))!),
      'sqlite-bytes-v2',
    );
  });

  test('本地删除账本后清理旧备份文件', () async {
    await seedLocalData();
    await service.sync(storage: storage);
    await File(p.join(localRoot.path, 'ledgers', 'ledger_1.sqlite')).delete();
    await File(
      p.join(localRoot.path, 'ledgers', 'configs', 'ledger_1.json'),
    ).delete();
    final result = await service.sync(storage: storage);
    expect(result.synced, isTrue);
    expect(result.deletedFiles, 2);
    final names = await storage.listFileNames();
    expect(names, isNot(contains('ledger_1.sqlite')));
    expect(names, isNot(contains('config_ledger_1.json')));
  });

  test('同步不会动用户自己的文件', () async {
    await seedLocalData();
    await storage.writeFile('用户照片.jpg', Uint8List.fromList([1, 2, 3]));
    await service.sync(storage: storage);
    await File(p.join(localRoot.path, 'ledgers', 'ledger_1.sqlite')).delete();
    await service.sync(storage: storage);
    expect(await storage.readFile('用户照片.jpg'), isNotNull);
  });

  test('恢复到空的新容器并可被仓库识别', () async {
    await seedLocalData();
    await service.sync(storage: storage);

    // 模拟卸载重装：全新的数据目录。
    final freshRoot = await Directory.systemTemp.createTemp(
      'fuckssj_backup_fresh_',
    );
    addTearDown(() => freshRoot.delete(recursive: true));
    final freshService = BackupService(documentsRoot: () async => freshRoot);

    final result = await freshService.restore(storage: storage);
    expect(result.restoredFiles, 5);
    expect(result.ledgerCount, 1);

    expect(
      File(p.join(freshRoot.path, 'ledgers', 'ledger_1.sqlite')).existsSync(),
      isTrue,
    );
    expect(
      File(
        p.join(freshRoot.path, 'ledgers', 'configs', 'ledger_1.json'),
      ).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(freshRoot.path, 'settings', 'app_settings.json')).existsSync(),
      isTrue,
    );
    // 清单文件本身不恢复到数据目录。
    expect(
      File(p.join(freshRoot.path, 'ledgers', backupManifestName)).existsSync(),
      isFalse,
    );

    // 恢复后的 store 里的旧路径由 LedgerRepository 的重定位逻辑处理，
    // 这里验证文件名与目录布局一致。
    final storeJson =
        jsonDecode(
              await File(
                p.join(freshRoot.path, 'ledgers', 'ledger_store.json'),
              ).readAsString(),
            )
            as Map<String, Object?>;
    final ledgers = storeJson['ledgers'] as List;
    expect(ledgers, hasLength(1));
    expect(
      p.basename((ledgers.first as Map<String, Object?>)['path'] as String),
      'ledger_1.sqlite',
    );
  });

  test('没有备份清单时报错', () async {
    expect(
      () => service.restore(storage: storage),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('没有找到'),
        ),
      ),
    );
  });

  test('本地已有账本时拒绝恢复', () async {
    await seedLocalData();
    await service.sync(storage: storage);
    expect(
      () => service.restore(storage: storage),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('本地已有账本'),
        ),
      ),
    );
  });

  test('空数据目录同步为无操作', () async {
    final result = await service.sync(storage: storage);
    expect(result.synced, isFalse);
    expect(await storage.listFileNames(), isEmpty);
  });
}

