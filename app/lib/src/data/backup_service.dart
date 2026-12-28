import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'app_settings_store.dart';
import 'backup_storage.dart';

/// 由文件名与指纹生成整体指纹，用于判断内容是否变化。
String fingerprintOfFiles(Map<String, String> files) {
  final names = files.keys.toList()..sort();
  return names.map((name) => '$name@${files[name]}').join('|');
}

/// 备份清单文件名（写在备份文件夹内）。
const String backupManifestName = 'fuckssj_backup.json';

const String _backupFormat = 'fuckssj-backup';
const int _backupVersion = 1;

class BackupException implements Exception {
  const BackupException(this.message);
  final String message;

  @override
  String toString() => message;
}

class BackupManifest {
  const BackupManifest({
    required this.updatedAt,
    required this.files,
  });

  final DateTime updatedAt;

  /// name -> 指纹（大小:修改时间），用于增量同步。
  final Map<String, String> files;

  String get fingerprint => fingerprintOfFiles(files);

  Map<String, Object?> toJson() => {
    'format': _backupFormat,
    'version': _backupVersion,
    'updatedAt': updatedAt.toIso8601String(),
    'files': [
      for (final entry in files.entries)
        {'name': entry.key, 'fingerprint': entry.value},
    ],
  };

  static BackupManifest? fromJson(Object? json) {
    if (json is! Map<String, Object?> || json['format'] != _backupFormat) {
      return null;
    }
    final filesJson = json['files'];
    if (filesJson is! List) {
      return null;
    }
    final files = <String, String>{};
    for (final item in filesJson) {
      if (item is Map<String, Object?>) {
        final name = item['name'];
        final fingerprint = item['fingerprint'];
        if (name is String && fingerprint is String) {
          files[name] = fingerprint;
        }
      }
    }
    final updatedAt = DateTime.tryParse(json['updatedAt'] as String? ?? '');
    return BackupManifest(
      updatedAt: updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
      files: files,
    );
  }
}

class BackupSyncResult {
  const BackupSyncResult({
    required this.synced,
    this.writtenFiles = 0,
    this.deletedFiles = 0,
  });

  /// false 表示内容没有变化，跳过写入。
  final bool synced;
  final int writtenFiles;
  final int deletedFiles;
}

class BackupRestoreResult {
  const BackupRestoreResult({
    required this.restoredFiles,
    required this.ledgerCount,
  });

  final int restoredFiles;
  final int ledgerCount;
}

/// 负责本地数据与备份文件夹之间的镜像同步和恢复。
class BackupService {
  BackupService({Future<Directory> Function()? documentsRoot})
    : _documentsRoot = documentsRoot ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _documentsRoot;

  static const String _storeFileName = 'ledger_store.json';
  static const String _settingsFileName = 'app_settings.json';
  static const String _ratesFileName = 'exchange_rates.json';
  static const String _configPrefix = 'config_';

  /// 收集需要备份的本地文件：备份名 -> 本地文件。
  Future<Map<String, File>> collectLocalFiles() async {
    final root = await _documentsRoot();
    final files = <String, File>{};
    final ledgersDir = Directory(p.join(root.path, 'ledgers'));
    if (ledgersDir.existsSync()) {
      for (final entity in ledgersDir.listSync()) {
        if (entity is! File) {
          continue;
        }
        final name = p.basename(entity.path);
        if (name == _storeFileName ||
            name == _ratesFileName ||
            name.endsWith('.sqlite') ||
            name.endsWith('.sqlite-wal') ||
            name.endsWith('.sqlite-journal')) {
          files[name] = entity;
        }
      }
      final configsDir = Directory(p.join(ledgersDir.path, 'configs'));
      if (configsDir.existsSync()) {
        for (final entity in configsDir.listSync()) {
          if (entity is File && entity.path.endsWith('.json')) {
            files['$_configPrefix${p.basename(entity.path)}'] = entity;
          }
        }
      }
    }
    final settingsFile = File(
      p.join(root.path, 'settings', _settingsFileName),
    );
    if (settingsFile.existsSync()) {
      files[_settingsFileName] = settingsFile;
    }
    return files;
  }

  Future<Map<String, String>> _fingerprints(Map<String, File> files) async {
    final result = <String, String>{};
    for (final entry in files.entries) {
      final bytes = await entry.value.readAsBytes();
      result[entry.key] = _contentFingerprint(bytes);
    }
    return result;
  }

  /// 内容指纹（长度 + 双哈希）。不依赖 mtime：
  /// Windows 等平台的修改时间精度不足，同一秒内的改写会漏判。
  static String _contentFingerprint(Uint8List bytes) {
    var fnv = 0x811c9dc5;
    var djb = 5381;
    for (final byte in bytes) {
      fnv = ((fnv ^ byte) * 0x01000193) & 0xFFFFFFFF;
      djb = ((djb * 33) + byte) & 0xFFFFFFFF;
    }
    return '${bytes.length}:$fnv:$djb';
  }

  Future<BackupManifest?> readManifest(BackupStorage storage) async {
    final bytes = await storage.readFile(backupManifestName);
    if (bytes == null) {
      return null;
    }
    try {
      return BackupManifest.fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      return null;
    }
  }

  /// 把 WAL 日志里的最新流水合并进主数据库文件，确保备份包含
  /// 最近记账条目；单个账本失败不影响其它文件备份。
  Future<void> _checkpointLedgers(Directory ledgersDir) async {
    if (!ledgersDir.existsSync()) {
      return;
    }
    for (final entity in ledgersDir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.sqlite')) {
        continue;
      }
      try {
        final db = sqlite3.open(entity.path);
        try {
          db.execute('pragma wal_checkpoint(TRUNCATE)');
        } finally {
          db.dispose();
        }
      } catch (_) {
        // 打不开（损坏或被占用）时仍按原样备份数据库与日志文件。
      }
    }
  }

  /// 镜像同步：只写变化的文件，删除本地已不存在的旧备份文件。
  Future<BackupSyncResult> sync({
    required BackupStorage storage,
    bool force = false,
  }) async {
    final root = await _documentsRoot();
    await _checkpointLedgers(Directory(p.join(root.path, 'ledgers')));
    final files = await collectLocalFiles();
    if (files.isEmpty) {
      return const BackupSyncResult(synced: false);
    }
    final fingerprints = await _fingerprints(files);
    final previous = await readManifest(storage);
    if (!force &&
        previous != null &&
        previous.fingerprint == fingerprintOfFiles(fingerprints)) {
      return const BackupSyncResult(synced: false);
    }

    final existingNames = (await storage.listFileNames()).toSet();
    var written = 0;
    for (final entry in files.entries) {
      final unchanged =
          previous != null &&
          previous.files[entry.key] == fingerprints[entry.key] &&
          existingNames.contains(entry.key);
      if (!force && unchanged) {
        continue;
      }
      await storage.writeFile(entry.key, await entry.value.readAsBytes());
      written++;
    }

    var deleted = 0;
    if (previous != null) {
      for (final name in previous.files.keys) {
        if (!files.containsKey(name) && isBackupOwnedFileName(name)) {
          await storage.deleteFile(name);
          deleted++;
        }
      }
    }

    final manifest = BackupManifest(
      updatedAt: DateTime.now(),
      files: fingerprints,
    );
    await storage.writeFile(
      backupManifestName,
      Uint8List.fromList(utf8.encode(jsonEncode(manifest.toJson()))),
    );
    return BackupSyncResult(
      synced: true,
      writtenFiles: written,
      deletedFiles: deleted,
    );
  }

  /// 从备份文件夹恢复。仅当本地没有任何账本时允许，避免覆盖现有数据。
  Future<BackupRestoreResult> restore({required BackupStorage storage}) async {
    final manifest = await readManifest(storage);
    if (manifest == null) {
      throw const BackupException('所选文件夹中没有找到本应用的备份文件');
    }
    final root = await _documentsRoot();
    final storeFile = File(p.join(root.path, 'ledgers', _storeFileName));
    if (storeFile.existsSync()) {
      try {
        final json = jsonDecode(await storeFile.readAsString());
        final ledgers = json is Map<String, Object?> ? json['ledgers'] : null;
        if (ledgers is List && ledgers.isNotEmpty) {
          throw const BackupException(
            '本地已有账本，为避免覆盖，请先导出或删除现有账本后再恢复',
          );
        }
      } on FormatException {
        // 清单损坏时视为无账本，允许恢复。
      }
    }

    var restored = 0;
    for (final name in manifest.files.keys) {
      final target = _localPathForBackupName(root, name);
      if (target == null) {
        continue;
      }
      final bytes = await storage.readFile(name);
      if (bytes == null) {
        continue;
      }
      final file = File(target);
      file.parent.createSync(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      restored++;
    }

    var ledgerCount = 0;
    if (storeFile.existsSync()) {
      try {
        final json = jsonDecode(await storeFile.readAsString());
        final ledgers = json is Map<String, Object?> ? json['ledgers'] : null;
        if (ledgers is List) {
          ledgerCount = ledgers.length;
        }
      } on FormatException {
        ledgerCount = 0;
      }
    }
    return BackupRestoreResult(restoredFiles: restored, ledgerCount: ledgerCount);
  }

  /// 备份文件名是否是本项目管理的文件（删除旧备份时的安全边界）。
  static bool isBackupOwnedFileName(String name) {
    return name == _storeFileName ||
        name == _settingsFileName ||
        name == _ratesFileName ||
        name.endsWith('.sqlite') ||
        name.endsWith('.sqlite-wal') ||
        name.endsWith('.sqlite-journal') ||
        (name.startsWith(_configPrefix) && name.endsWith('.json'));
  }

  static String? _localPathForBackupName(Directory root, String name) {
    if (name == backupManifestName || !isBackupOwnedFileName(name)) {
      return null;
    }
    if (name == _settingsFileName) {
      return p.join(root.path, 'settings', name);
    }
    if (name.startsWith(_configPrefix)) {
      return p.join(
        root.path,
        'ledgers',
        'configs',
        name.substring(_configPrefix.length),
      );
    }
    return p.join(root.path, 'ledgers', name);
  }
}

/// 全局同步调度：记账后防抖触发 + 周期校验 + 退后台立即同步。
final BackupCoordinator backupCoordinator = BackupCoordinator._();

class BackupCoordinator extends ChangeNotifier {
  BackupCoordinator._() {
    appSettingsController.addListener(_onSettingsChanged);
  }

  final BackupService _service = BackupService();

  bool _started = false;
  bool _syncing = false;
  bool _dirty = false;
  Timer? _debounce;
  Timer? _periodic;

  DateTime? lastSyncAt;
  String? lastError;

  bool get syncing => _syncing;

  @override
  void dispose() {
    _debounce?.cancel();
    _periodic?.cancel();
    appSettingsController.removeListener(_onSettingsChanged);
    super.dispose();
  }

  bool get configured =>
      (appSettingsController.settings.backupFolder ?? '').isNotEmpty;

  /// App 启动后调用一次，开启周期校验。
  void start() {
    if (_started) {
      return;
    }
    _started = true;
    _periodic = Timer.periodic(const Duration(seconds: 30), (_) {
      scheduleCheck();
    });
    scheduleCheck(delay: const Duration(seconds: 5));
  }

  void _onSettingsChanged() {
    if (configured) {
      scheduleCheck(delay: const Duration(seconds: 1));
    }
  }

  /// 数据可能变化后调用；防抖合并短时间内的多次触发。
  void scheduleCheck({Duration delay = const Duration(seconds: 3)}) {
    if (!configured) {
      return;
    }
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(delay, () {
      unawaited(syncNow());
    });
  }

  /// 立即同步（手动按钮、退后台时使用）。
  Future<void> syncNow({bool force = false}) async {
    if (!configured || _syncing) {
      return;
    }
    if (!_dirty && !force) {
      return;
    }
    _dirty = false;
    _syncing = true;
    lastError = null;
    notifyListeners();
    try {
      final storage = await openConfiguredBackupStorage(
        appSettingsController.settings,
      );
      if (storage == null || !await storage.isAvailable()) {
        lastError = '备份文件夹不可访问，请在“同步备份”中重新选择文件夹';
      } else {
        final result = await _service.sync(storage: storage, force: force);
        if (result.synced) {
          lastSyncAt = DateTime.now();
        }
      }
    } catch (error) {
      lastError = '同步失败：$error';
    } finally {
      _syncing = false;
      notifyListeners();
    }
    if (_dirty) {
      scheduleCheck(delay: const Duration(seconds: 2));
    }
  }
}


