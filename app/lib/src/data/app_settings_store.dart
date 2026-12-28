import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final appSettingsController = AppSettingsController(AppSettingsStore());

class AppSettingsController extends ChangeNotifier {
  AppSettingsController(this._store);

  final AppSettingsStore _store;
  AppSettings _settings = const AppSettings();
  bool _loaded = false;

  AppSettings get settings => _settings;
  bool get loaded => _loaded;

  Future<void> load() async {
    _settings = await _store.load();
    _loaded = true;
    notifyListeners();
  }

  Future<void> update(AppSettings settings) async {
    _settings = settings;
    notifyListeners();
    await _store.save(settings);
  }
}

class AppSettingsStore {
  Future<AppSettings> load() async {
    final file = await _settingsFile();
    if (!file.existsSync()) {
      return const AppSettings();
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, Object?>) {
        return AppSettings.fromJson(decoded);
      }
    } on FormatException {
      return const AppSettings();
    }
    return const AppSettings();
  }

  Future<void> save(AppSettings settings) async {
    final file = await _settingsFile();
    await file.writeAsString(jsonEncode(settings.toJson()), flush: true);
  }

  Future<File> _settingsFile() async {
    final root = await getApplicationDocumentsDirectory();
    final directory = Directory(p.join(root.path, 'settings'));
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    return File(p.join(directory.path, 'app_settings.json'));
  }
}

class AppSettings {
  static const int minRecentCategoryLimit = 6;
  static const int maxRecentCategoryLimit = 12;
  static const int defaultRecentCategoryLimit = 8;

  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.fontSizeBias = 0,
    this.recentCategoryLimit = defaultRecentCategoryLimit,
    this.backupFolder,
    this.backupFolderLabel,
    this.backupBookmark,
    this.backupPromptDismissed = false,
  });

  final ThemeMode themeMode;
  final int fontSizeBias;

  /// 记账后“最近使用”保留的分类数量（6–12）。
  final int recentCategoryLimit;

  /// 备份文件夹位置：Android 为 SAF tree URI，iOS 为目录路径。
  final String? backupFolder;

  /// 备份文件夹的展示名称。
  final String? backupFolderLabel;

  /// iOS 安全书签（base64），用于 App 重启后保持文件夹访问。
  final String? backupBookmark;

  /// 首次启动的“从备份恢复”提示是否已经展示过。
  final bool backupPromptDismissed;

  AppSettings copyWith({
    ThemeMode? themeMode,
    int? fontSizeBias,
    int? recentCategoryLimit,
    String? backupFolder,
    String? backupFolderLabel,
    String? backupBookmark,
    bool? backupPromptDismissed,
    bool clearBackup = false,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      fontSizeBias: fontSizeBias ?? this.fontSizeBias,
      recentCategoryLimit: recentCategoryLimit ?? this.recentCategoryLimit,
      backupFolder: clearBackup ? null : (backupFolder ?? this.backupFolder),
      backupFolderLabel: clearBackup
          ? null
          : (backupFolderLabel ?? this.backupFolderLabel),
      backupBookmark: clearBackup
          ? null
          : (backupBookmark ?? this.backupBookmark),
      backupPromptDismissed:
          backupPromptDismissed ?? this.backupPromptDismissed,
    );
  }

  double get textScaleFactor => switch (fontSizeBias) {
    0 => 1,
    1 => 1.05,
    2 => 1.10,
    _ => 1.15,
  };

  Map<String, Object?> toJson() => {
    'themeMode': themeMode.name,
    'fontSizeBias': fontSizeBias.clamp(0, 3).toInt(),
    'recentCategoryLimit': recentCategoryLimit
        .clamp(minRecentCategoryLimit, maxRecentCategoryLimit)
        .toInt(),
    'backupFolder': backupFolder,
    'backupFolderLabel': backupFolderLabel,
    'backupBookmark': backupBookmark,
    'backupPromptDismissed': backupPromptDismissed,
  };

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final themeName = json['themeMode'] as String?;
    final bias = json['fontSizeBias'];
    final limit = json['recentCategoryLimit'];
    return AppSettings(
      recentCategoryLimit: limit is int
          ? limit.clamp(minRecentCategoryLimit, maxRecentCategoryLimit).toInt()
          : defaultRecentCategoryLimit,
      themeMode: ThemeMode.values.firstWhere(
        (mode) => mode.name == themeName,
        orElse: () => ThemeMode.system,
      ),
      fontSizeBias: bias is int ? bias.clamp(0, 3).toInt() : 0,
      backupFolder: json['backupFolder'] as String?,
      backupFolderLabel: json['backupFolderLabel'] as String?,
      backupBookmark: json['backupBookmark'] as String?,
      backupPromptDismissed: json['backupPromptDismissed'] as bool? ?? false,
    );
  }
}
