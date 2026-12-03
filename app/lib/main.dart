import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

import 'src/app/fuckssj_app.dart';
import 'src/data/ledger_merge_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
  try {
    await LedgerMergeService().cleanupAbandonedSources();
  } on Exception catch (error) {
    debugPrint('Could not clean up temporary merge sources: $error');
  }
  runApp(const ProviderScope(child: FuckssjApp()));
}
