import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/ledger_repository.dart';
import 'package:fuckssj/src/importer/suishouji_backup_recovery.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('imports a SuiShouJi SQLite file with a replaced header', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('ledger_import_');
    addTearDown(() => root.deleteSync(recursive: true));

    const channel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => root.path,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await tester.runAsync(() async {
      final source = File('${root.path}/ios-export.sqlite');
      final sourceDb = sqlite3.open(source.path);
      try {
        sourceDb
          ..execute(
            'create table source_marker (id integer primary key, value text not null)',
          )
          ..execute("insert into source_marker(value) values ('kept')");
      } finally {
        sourceDb.dispose();
      }

      final altered = Uint8List.fromList(source.readAsBytesSync())
        ..setRange(
          0,
          SuiShouJiBackupRecovery.obscuredSqliteHeader.length,
          SuiShouJiBackupRecovery.obscuredSqliteHeader,
        );
      source.writeAsBytesSync(altered, flush: true);

      final ledger = await LedgerRepository().importSqliteFile(
        name: 'iOS 随手记',
        sourcePath: source.path,
      );

      final importedDb = sqlite3.open(ledger.path);
      try {
        expect(
          importedDb.select('select value from source_marker').single['value'],
          'kept',
        );
        expect(
          importedDb
              .select(
                "select 1 from sqlite_master where type = 'table' and name = 'app_schema_migrations'",
              )
              .isNotEmpty,
          isTrue,
        );
      } finally {
        importedDb.dispose();
      }
    });
  });
}
