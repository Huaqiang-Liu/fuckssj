import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'app_settings_store.dart';

/// 备份目标文件夹的读写抽象。
///
/// Android 使用 SAF（Storage Access Framework）树授权，通过原生通道读写；
/// iOS 与测试环境使用真实目录路径（iOS 配合安全书签保持访问）。
abstract class BackupStorage {
  /// 展示给用户的位置描述。
  String get label;

  /// 当前是否可访问（授权是否仍有效）。
  Future<bool> isAvailable();

  Future<List<String>> listFileNames();

  Future<Uint8List?> readFile(String name);

  Future<void> writeFile(String name, Uint8List bytes);

  Future<void> deleteFile(String name);
}

/// 基于 dart:io 的目录存储，用于 iOS 与主机测试。
class DirectoryBackupStorage implements BackupStorage {
  DirectoryBackupStorage(this.directory, {String? label})
    : label = label ?? directory.path;

  final Directory directory;

  @override
  final String label;

  @override
  Future<bool> isAvailable() async => directory.existsSync();

  @override
  Future<List<String>> listFileNames() async {
    if (!directory.existsSync()) {
      return const [];
    }
    return [
      for (final entity in directory.listSync())
        if (entity is File) p.basename(entity.path),
    ];
  }

  @override
  Future<Uint8List?> readFile(String name) async {
    final file = File(p.join(directory.path, name));
    if (!file.existsSync()) {
      return null;
    }
    return file.readAsBytes();
  }

  @override
  Future<void> writeFile(String name, Uint8List bytes) async {
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    await File(p.join(directory.path, name)).writeAsBytes(bytes, flush: true);
  }

  @override
  Future<void> deleteFile(String name) async {
    final file = File(p.join(directory.path, name));
    if (file.existsSync()) {
      await file.delete();
    }
  }
}

/// Android SAF 树授权存储。treeUri 来自 FilePicker.getDirectoryPath。
class SafBackupStorage implements BackupStorage {
  SafBackupStorage(this.treeUri, this.label);

  static const MethodChannel channel = MethodChannel('fuckssj/saf_backup');

  final String treeUri;

  @override
  final String label;

  /// 启动系统目录选择器（ACTION_OPEN_DOCUMENT_TREE），原生侧立即持久化授权。
  /// 返回真正的树 URI 与展示名；取消返回 null。
  static Future<({String uri, String label})?> pickDirectory() async {
    final result = await channel.invokeMapMethod<String, Object?>(
      'pickDirectory',
    );
    final uri = result?['uri'] as String?;
    if (result == null || uri == null || uri.isEmpty) {
      return null;
    }
    return (uri: uri, label: (result['label'] as String?) ?? uri);
  }

  @override
  Future<bool> isAvailable() async {
    try {
      final ok = await channel.invokeMethod<bool>('hasPermission', {
        'uri': treeUri,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<String>> listFileNames() async {
    final names = await channel.invokeListMethod<String>('listFiles', {
      'uri': treeUri,
    });
    return names ?? const [];
  }

  @override
  Future<Uint8List?> readFile(String name) {
    return channel.invokeMethod<Uint8List>('readFile', {
      'uri': treeUri,
      'name': name,
    });
  }

  @override
  Future<void> writeFile(String name, Uint8List bytes) {
    return channel.invokeMethod<void>('writeFile', {
      'uri': treeUri,
      'name': name,
      'bytes': bytes,
    });
  }

  @override
  Future<void> deleteFile(String name) {
    return channel.invokeMethod<void>('deleteFile', {
      'uri': treeUri,
      'name': name,
    });
  }
}

/// iOS 安全书签：让 App 重启后仍能访问用户在“文件”里选择的文件夹。
class IosBackupAccess {
  static const MethodChannel channel = MethodChannel('fuckssj/backup_access');

  static Future<String> createBookmark(String path) async {
    final data = await channel.invokeMethod<Uint8List>('createBookmark', {
      'path': path,
    });
    if (data == null) {
      throw StateError('创建安全书签失败');
    }
    return base64Encode(data);
  }

  static Future<String> resolveBookmark(String bookmarkBase64) async {
    final result = await channel.invokeMapMethod<String, Object?>(
      'resolveBookmark',
      {'data': bookmarkBase64},
    );
    final path = result?['path'];
    if (path is! String || path.isEmpty) {
      throw StateError('解析安全书签失败');
    }
    return path;
  }
}

/// 根据设置打开当前配置的备份存储；未配置时返回 null。
Future<BackupStorage?> openConfiguredBackupStorage(AppSettings settings) async {
  final folder = settings.backupFolder;
  if (folder == null || folder.isEmpty) {
    return null;
  }
  final label = settings.backupFolderLabel ?? folder;
  if (Platform.isAndroid) {
    return SafBackupStorage(folder, label);
  }
  if (Platform.isIOS) {
    final bookmark = settings.backupBookmark;
    if (bookmark != null && bookmark.isNotEmpty) {
      try {
        final path = await IosBackupAccess.resolveBookmark(bookmark);
        return DirectoryBackupStorage(Directory(path), label: label);
      } on Exception {
        // 书签失效时退回原始路径，isAvailable 会给出不可访问提示。
        return DirectoryBackupStorage(Directory(folder), label: label);
      }
    }
  }
  return DirectoryBackupStorage(Directory(folder), label: label);
}


