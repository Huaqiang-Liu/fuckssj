import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../importer/suishouji_backup_recovery.dart';
import 'ledger_configuration_store.dart';
import 'ledger_repository.dart';

part 'ledger_merge_engine.dart';

class LedgerMergeSource {
  const LedgerMergeSource({
    required this.id,
    required this.name,
    required this.databasePath,
    required this.configurationPath,
    required this.sourceKind,
    required this.stagingDirectory,
  });
  final String id;
  final String name;
  final String databasePath;
  final String configurationPath;
  final LedgerSourceKind sourceKind;
  final String stagingDirectory;
}

class LedgerMergeBounds {
  const LedgerMergeBounds(this.firstTransaction, this.lastTransaction);
  const LedgerMergeBounds.empty()
    : firstTransaction = null,
      lastTransaction = null;
  final DateTime? firstTransaction;
  final DateTime? lastTransaction;
  bool get isEmpty => firstTransaction == null || lastTransaction == null;
}

class LedgerMergeResult {
  const LedgerMergeResult({
    required this.targetSelectedCount,
    required this.sourceSelectedCount,
    required this.duplicateCount,
    required this.totalTransactionCount,
  });
  final int targetSelectedCount;
  final int sourceSelectedCount;
  final int duplicateCount;
  final int totalTransactionCount;
}

class LedgerMergeService {
  final LedgerConfigurationStore _configurationStore =
      LedgerConfigurationStore();

  Future<LedgerMergeSource> createBlankSource({required String name}) async {
    final staged = await _newStagingDirectory();
    final databasePath = p.join(staged.path, 'source.sqlite');
    sqlite3.open(databasePath).dispose();
    await LedgerRepository().migrateLedger(databasePath);
    return _finishSource(
      staged,
      name,
      databasePath,
      LedgerSourceKind.blank,
      false,
    );
  }

  /// 失败清理：Windows 下文件句柄可能短暂未释放，删除重试；
  /// 清理失败不应掩盖导入本身的异常。
  Future<void> _deleteStagedQuietly(Directory staged) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        if (!staged.existsSync()) {
          return;
        }
        await staged.delete(recursive: true);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  Future<LedgerMergeSource> importSqliteSource({
    required String sourcePath,
    String? name,
  }) async {
    final source = File(sourcePath);
    if (!source.existsSync()) throw ArgumentError('SQLite 文件不存在：$sourcePath');
    final staged = await _newStagingDirectory();
    final databasePath = p.join(staged.path, 'source.sqlite');
    try {
      await SuiShouJiBackupRecovery().copySqlite(source, File(databasePath));
      await LedgerRepository().migrateLedger(databasePath);
      return await _finishSource(
        staged,
        _sourceName(name, sourcePath),
        databasePath,
        LedgerSourceKind.sqlite,
        true,
      );
    } catch (_) {
      await _deleteStagedQuietly(staged);
      rethrow;
    }
  }

  Future<LedgerMergeSource> importKbfSource({
    required String sourcePath,
    String? name,
  }) async {
    final source = File(sourcePath);
    if (!source.existsSync()) throw ArgumentError('KBF 文件不存在：$sourcePath');
    final recovered = SuiShouJiBackupRecovery().recoverSqlite(
      await source.readAsBytes(),
    );
    final staged = await _newStagingDirectory();
    final databasePath = p.join(staged.path, 'source.sqlite');
    try {
      await File(databasePath).writeAsBytes(recovered, flush: true);
      await LedgerRepository().migrateLedger(databasePath);
      return await _finishSource(
        staged,
        _sourceName(name, sourcePath),
        databasePath,
        LedgerSourceKind.kbf,
        true,
      );
    } catch (_) {
      await _deleteStagedQuietly(staged);
      rethrow;
    }
  }

  Future<LedgerMergeSource> _finishSource(
    Directory staged,
    String name,
    String databasePath,
    LedgerSourceKind kind,
    bool preferDatabase,
  ) async {
    final id = p.basename(staged.path);
    try {
      final config = await _configurationStore.ensureConfiguration(
        ledgerId: id,
        databasePath: databasePath,
        preferDatabase: preferDatabase,
      );
      return LedgerMergeSource(
        id: id,
        name: name,
        databasePath: databasePath,
        configurationPath: config.path,
        sourceKind: kind,
        stagingDirectory: staged.path,
      );
    } catch (_) {
      await _deleteStagedQuietly(staged);
      rethrow;
    }
  }

  Future<Directory> _newStagingDirectory() async {
    final ledgers = await _ledgersDirectory();
    final directory = Directory(
      p.join(
        ledgers.path,
        'merge-sources',
        'merge_${DateTime.now().toUtc().microsecondsSinceEpoch}',
      ),
    );
    await directory.create(recursive: true);
    return directory;
  }

  Future<Directory> _ledgersDirectory() async {
    final root = await getApplicationDocumentsDirectory();
    return Directory(p.join(root.path, 'ledgers'));
  }

  /// Run once at process startup, before any merge wizard can stage a source.
  Future<void> cleanupAbandonedSources() async {
    final ledgers = await _ledgersDirectory();
    final sources = Directory(p.join(ledgers.path, 'merge-sources'));
    final sourceName = RegExp(r'^merge_[0-9]+$');
    if (await sources.exists()) {
      await for (final entry in sources.list(followLinks: false)) {
        if (entry is Directory && sourceName.hasMatch(p.basename(entry.path))) {
          await entry.delete(recursive: true);
        }
      }
    }
    final configs = Directory(p.join(ledgers.path, 'configs'));
    final configName = RegExp(r'^merge_[0-9]+\.json$');
    if (await configs.exists()) {
      await for (final entry in configs.list(followLinks: false)) {
        if (entry is File && configName.hasMatch(p.basename(entry.path))) {
          await entry.delete();
        }
      }
    }
  }

  String _sourceName(String? name, String path) {
    final trimmed = name?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : p.basenameWithoutExtension(path);
  }

  Future<void> discardSource(LedgerMergeSource source) async {
    final directory = Directory(source.stagingDirectory);
    if (directory.existsSync()) await directory.delete(recursive: true);
    final config = File(source.configurationPath);
    if (config.existsSync()) await config.delete();
  }

  Future<LedgerMergeBounds> readBounds(String databasePath) async {
    final db = sqlite3.open(databasePath);
    try {
      if (!_tableExists(db, 't_transaction')) {
        return const LedgerMergeBounds.empty();
      }
      final rows = db.select(
        'select min(tradeTime) as first, max(tradeTime) as last from t_transaction where tradeTime is not null',
      );
      final first = rows.first['first'];
      final last = rows.first['last'];
      if (first is! int || last is! int) return const LedgerMergeBounds.empty();
      return LedgerMergeBounds(
        DateTime.fromMillisecondsSinceEpoch(first),
        DateTime.fromMillisecondsSinceEpoch(last),
      );
    } finally {
      db.dispose();
    }
  }

  Future<LedgerMergeResult> merge({
    required LedgerInfo target,
    required LedgerMergeSource source,
    DateTime? targetStart,
    DateTime? targetEnd,
    DateTime? sourceStart,
    DateTime? sourceEnd,
  }) async {
    final targetFile = File(target.path);
    if (!targetFile.existsSync() || !File(source.databasePath).existsSync()) {
      throw ArgumentError('合并所需的账本文件不存在');
    }
    if (p.equals(
      targetFile.absolute.path,
      File(source.databasePath).absolute.path,
    )) {
      throw ArgumentError('账本 A 和账本 B 不能是同一个文件');
    }
    _validateRange(targetStart, targetEnd, 'A');
    _validateRange(sourceStart, sourceEnd, 'B');
    final configFile = target.configurationPath == null
        ? await _configurationStore.ensureConfiguration(
            ledgerId: target.id,
            databasePath: target.path,
            preferDatabase: target.sourceKind != LedgerSourceKind.blank,
          )
        : File(target.configurationPath!);
    final targetConfig = _readJsonObject(configFile);
    final sourceConfig = _readJsonObject(File(source.configurationPath));
    final working = File('${target.path}.merge-${source.id}');
    final backup = File('${target.path}.merge-backup-${source.id}');
    if (working.existsSync()) await working.delete();
    if (backup.existsSync()) await backup.delete();
    await targetFile.copy(working.path);
    final originalConfiguration = await configFile.readAsString();
    try {
      await LedgerRepository().migrateLedger(working.path);
      final result = await _mergeDatabases(
        workingPath: working.path,
        sourcePath: source.databasePath,
        targetConfig: targetConfig,
        sourceConfig: sourceConfig,
        targetStart: targetStart,
        targetEnd: targetEnd,
        sourceStart: sourceStart,
        sourceEnd: sourceEnd,
      );
      await targetFile.copy(backup.path);
      try {
        await working.copy(target.path);
        await configFile.writeAsString(
          jsonEncode(result.configuration),
          flush: true,
        );
      } catch (_) {
        if (backup.existsSync()) await backup.copy(target.path);
        await configFile.writeAsString(originalConfiguration, flush: true);
        rethrow;
      }
      return result.result;
    } finally {
      if (working.existsSync()) await working.delete();
      if (backup.existsSync()) await backup.delete();
    }
  }

  void _validateRange(DateTime? start, DateTime? end, String label) {
    if ((start == null) != (end == null)) {
      throw ArgumentError('账本 $label 的开始和结束日期必须同时选择');
    }
    if (start != null && end != null) {
      final first = DateTime(start.year, start.month, start.day);
      final last = DateTime(end.year, end.month, end.day);
      if (first.isAfter(last)) throw ArgumentError('账本 $label 的开始日期不能晚于结束日期');
    }
  }

  Map<String, Object?> _readJsonObject(File file) {
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('账本配置必须是 JSON 对象');
    }
    return decoded;
  }
}
