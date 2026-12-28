import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fuckssj/src/data/app_settings_store.dart';

void main() {
  test('默认记住最近 8 种分类', () {
    const settings = AppSettings();
    expect(settings.recentCategoryLimit, 8);
    expect(AppSettings.minRecentCategoryLimit, 6);
    expect(AppSettings.maxRecentCategoryLimit, 12);
  });

  test('toJson/fromJson 往返保留数量', () {
    const settings = AppSettings(recentCategoryLimit: 10);
    final restored = AppSettings.fromJson(settings.toJson());
    expect(restored.recentCategoryLimit, 10);
  });

  test('越界数量被收敛到 6–12', () {
    expect(
      AppSettings.fromJson({'recentCategoryLimit': 3}).recentCategoryLimit,
      6,
    );
    expect(
      AppSettings.fromJson({'recentCategoryLimit': 99}).recentCategoryLimit,
      12,
    );
    expect(
      const AppSettings(recentCategoryLimit: 1).toJson()['recentCategoryLimit'],
      6,
    );
  });

  test('缺失或非法字段回退默认 8', () {
    expect(AppSettings.fromJson({}).recentCategoryLimit, 8);
    expect(
      AppSettings.fromJson({'recentCategoryLimit': 'x'}).recentCategoryLimit,
      8,
    );
  });

  test('copyWith 只改数量', () {
    const settings = AppSettings(fontSizeBias: 2);
    final updated = settings.copyWith(recentCategoryLimit: 12);
    expect(updated.recentCategoryLimit, 12);
    expect(updated.fontSizeBias, 2);
    expect(settings.recentCategoryLimit, 8);
  });

  test('旧版设置文件没有该字段时按 8 处理', () {
    final legacy = AppSettings.fromJson({
      'themeMode': ThemeMode.dark.name,
      'fontSizeBias': 1,
    });
    expect(legacy.recentCategoryLimit, 8);
    expect(legacy.themeMode, ThemeMode.dark);
  });
}
