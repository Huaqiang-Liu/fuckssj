import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/app_snack_bar.dart';
import '../../data/app_settings_store.dart';
import '../../data/backup_service.dart';
import '../../data/backup_storage.dart';
import '../../data/ledger_repository.dart';

/// 用户选定的备份文件夹信息。
class BackupFolderChoice {
  const BackupFolderChoice({
    required this.folder,
    required this.label,
    this.bookmark,
  });

  final String folder;
  final String label;
  final String? bookmark;
}

/// 选择备份文件夹并完成平台授权。取消或授权失败返回 null。
Future<BackupFolderChoice?> pickBackupFolderChoice(BuildContext context) async {
  if (Platform.isAndroid) {
    // 自带 SAF 选择器：返回真正的树 URI，并已在原生侧持久化授权。
    try {
      final picked = await SafBackupStorage.pickDirectory();
      if (picked == null) {
        return null;
      }
      return BackupFolderChoice(folder: picked.uri, label: picked.label);
    } on Exception catch (error) {
      if (context.mounted) {
        showAppSnackBar(context, '选择文件夹失败：$error');
      }
      return null;
    }
  }
  final path = await FilePicker.platform.getDirectoryPath(
    dialogTitle: '选择备份文件夹',
  );
  if (path == null || path.isEmpty) {
    return null;
  }
  String? bookmark;
  if (Platform.isIOS) {
    try {
      bookmark = await IosBackupAccess.createBookmark(path);
    } on Exception {
      // 书签创建失败时退化为本次运行内可访问。
      bookmark = null;
    }
  }
  return BackupFolderChoice(folder: path, label: path, bookmark: bookmark);
}

/// 选择备份文件夹并执行恢复；成功后把该文件夹设为当前同步备份文件夹。
/// 返回 null 表示取消或失败（失败时已提示）。
Future<BackupRestoreResult?> pickFolderAndRestore(BuildContext context) async {
  final choice = await pickBackupFolderChoice(context);
  if (choice == null) {
    return null;
  }
  final BackupStorage storage = Platform.isAndroid
      ? SafBackupStorage(choice.folder, choice.label)
      : DirectoryBackupStorage(Directory(choice.folder), label: choice.label);
  try {
    final result = await BackupService().restore(storage: storage);
    // 恢复可能覆盖了本地设置文件，先重载再写入当前备份文件夹。
    await appSettingsController.load();
    await appSettingsController.update(
      appSettingsController.settings.copyWith(
        backupFolder: choice.folder,
        backupFolderLabel: choice.label,
        backupBookmark: choice.bookmark,
        backupPromptDismissed: true,
      ),
    );
    backupCoordinator.scheduleCheck(delay: const Duration(seconds: 1));
    return result;
  } on Exception catch (error) {
    if (context.mounted) {
      showAppSnackBar(context, '恢复失败：$error');
    }
    return null;
  }
}

class BackupSettingsPage extends StatefulWidget {
  const BackupSettingsPage({super.key});

  @override
  State<BackupSettingsPage> createState() => _BackupSettingsPageState();
}

class _BackupSettingsPageState extends State<BackupSettingsPage> {
  int? _ledgerCount;
  bool _busy = false;
  DateTime? _backupUpdatedAt;

  @override
  void initState() {
    super.initState();
    backupCoordinator.addListener(_onCoordinatorChanged);
    _loadStatus();
  }

  @override
  void dispose() {
    backupCoordinator.removeListener(_onCoordinatorChanged);
    super.dispose();
  }

  void _onCoordinatorChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadStatus() async {
    final storeState = await LedgerRepository().loadStoreState();
    DateTime? backupUpdatedAt;
    try {
      final storage = await openConfiguredBackupStorage(
        appSettingsController.settings,
      );
      if (storage != null && await storage.isAvailable()) {
        final manifest = await BackupService().readManifest(storage);
        backupUpdatedAt = manifest?.updatedAt;
      }
    } on Exception {
      backupUpdatedAt = null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _ledgerCount = storeState.ledgers.length;
      _backupUpdatedAt = backupUpdatedAt;
    });
  }

  Future<void> _pickFolder() async {
    setState(() {
      _busy = true;
    });
    try {
      final choice = await pickBackupFolderChoice(context);
      if (choice == null || !mounted) {
        return;
      }
      await appSettingsController.update(
        appSettingsController.settings.copyWith(
          backupFolder: choice.folder,
          backupFolderLabel: choice.label,
          backupBookmark: choice.bookmark,
        ),
      );
      await backupCoordinator.syncNow(force: true);
      if (!mounted) {
        return;
      }
      final error = backupCoordinator.lastError;
      showAppSnackBar(
        context,
        error == null ? '备份文件夹已设置，首次同步完成' : '文件夹已设置，但同步失败：$error',
      );
      await _loadStatus();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _syncNow() async {
    await backupCoordinator.syncNow(force: true);
    if (!mounted) {
      return;
    }
    final error = backupCoordinator.lastError;
    showAppSnackBar(context, error == null ? '同步完成' : '同步失败：$error');
    await _loadStatus();
  }

  Future<void> _disableBackup() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('停用同步备份？'),
        content: const Text('已备份的文件会保留在原文件夹中，仅停止后续自动同步。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('停用'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await appSettingsController.update(
      appSettingsController.settings.copyWith(clearBackup: true),
    );
    if (mounted) {
      showAppSnackBar(context, '已停用同步备份');
      setState(() {});
    }
  }

  Future<void> _restore() async {
    setState(() {
      _busy = true;
    });
    try {
      final result = await pickFolderAndRestore(context);
      if (result == null || !mounted) {
        return;
      }
      showAppSnackBar(
        context,
        '恢复完成：共 ${result.ledgerCount} 个账本、${result.restoredFiles} 个文件',
      );
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  String _formatTime(DateTime? time) {
    if (time == null) {
      return '—';
    }
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final settings = appSettingsController.settings;
    final configured = (settings.backupFolder ?? '').isNotEmpty;
    final lastSync = backupCoordinator.lastSyncAt ?? _backupUpdatedAt;
    final ledgerCount = _ledgerCount;
    final platformHint = Platform.isAndroid
        ? 'Android：建议选择内部存储 Documents 或 Download 下自建的文件夹。'
              '卸载重装后系统会收回文件夹授权，首次打开时按提示重新选择同一个文件夹即可自动恢复；'
              '覆盖安装更新则无需任何操作。'
        : Platform.isIOS
        ? 'iOS：请选择“文件”App 中应用之外的文件夹（如“我的 iPhone”下自建文件夹）。'
              '卸载重装后需要重新选择一次同一个文件夹来恢复。'
        : '请选择应用数据目录之外的文件夹。';

    return Scaffold(
      appBar: AppBar(title: const Text('同步备份')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              '选择一个应用文件夹之外的目录，账本数据库（含全部流水明细）、'
              '分类配置（含最近使用分类）和设置会在记账后自动同步进去，'
              '删除应用或换机后可凭该文件夹恢复。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      configured ? '当前备份文件夹' : '未设置备份文件夹',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (configured) ...[
                      const SizedBox(height: 8),
                      Text(
                        settings.backupFolderLabel ?? settings.backupFolder!,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '最近备份：${_formatTime(lastSync)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    if (backupCoordinator.syncing) ...[
                      const SizedBox(height: 8),
                      const LinearProgressIndicator(),
                    ],
                    if (backupCoordinator.lastError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        backupCoordinator.lastError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                FilledButton.icon(
                  key: const ValueKey('backup-pick-folder'),
                  onPressed: _busy ? null : _pickFolder,
                  icon: const Icon(Icons.folder_open),
                  label: Text(configured ? '更换备份文件夹' : '选择备份文件夹'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('backup-sync-now'),
                  onPressed: _busy || !configured || backupCoordinator.syncing
                      ? null
                      : _syncNow,
                  icon: const Icon(Icons.sync),
                  label: const Text('立即同步'),
                ),
                if (configured)
                  TextButton(
                    onPressed: _busy ? null : _disableBackup,
                    child: const Text('停用同步备份'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(platformHint, style: Theme.of(context).textTheme.bodySmall),
            const Divider(height: 32),
            Text('从备份恢复', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              ledgerCount == null
                  ? '正在检查本地账本…'
                  : ledgerCount == 0
                  ? '本地当前没有账本，可以选择之前的备份文件夹恢复全部数据。'
                  : '本地已有 $ledgerCount 个账本。为避免覆盖现有数据，恢复仅在本地没有任何账本时可用；'
                        '如需恢复，请先导出并删除现有账本。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('backup-restore'),
              onPressed: _busy || ledgerCount != 0 ? null : _restore,
              icon: const Icon(Icons.settings_backup_restore),
              label: const Text('选择备份文件夹并恢复'),
            ),
          ],
        ),
      ),
    );
  }
}

