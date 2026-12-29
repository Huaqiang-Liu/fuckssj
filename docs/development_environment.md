# 开发环境记录

## 当前策略

本项目使用 Flutter 开发。Android 调试和自动测试统一使用电脑中的官方 Android Emulator，不依赖 Android Studio，也不使用日常真机。

公共工作流位于 `D:\softwares\android-emulator-workflow`，可供其它 Flutter 项目复用。开始开发前先阅读该目录的 `README.md` 和 `AGENTS.md`，其中包含设备安全约束、完整命令、产物结构和故障处理方法。

## 已验证环境

- Flutter `3.44.4`，Dart `3.12.2`，位于 `D:\environments\flutter`。
- JDK `21.0.1`，位于 `D:\environments\jdk-21.0.1`。
- Android SDK：`D:\environments\Android`；`ANDROID_HOME` 和 `ANDROID_SDK_ROOT` 均指向该目录。
- Android Emulator `37.3.10.0`，不通过 Android Studio 启动。
- 专用 AVD：`fuckssj_api35`，Android 15 / API 35 / x86_64 / Google APIs。
- AVD 数据：`D:\softwares\android-emulator-workflow\avds`；用户级 `ANDROID_AVD_HOME` 已指向这里。
- 默认模拟器序列号：`emulator-5554`。
- 2026-11-29 已验证 Debug App 启动、首页截图和 `integration_test` 真实模拟器测试。

Visual Studio 未安装只影响 Flutter Windows 桌面构建，不影响 Android。不要仅为消除这项 `flutter doctor` 提示安装 Visual Studio。

## 日常使用

启动模拟器并等待系统就绪：

```powershell
& 'D:\softwares\android-emulator-workflow\scripts\Start-Emulator.ps1'
```

运行 App：

```powershell
cd app
flutter run -d emulator-5554
```

运行完整检查并保存测试结果、logcat 和截图：

```powershell
& 'D:\softwares\android-emulator-workflow\scripts\Test-FlutterApp.ps1' -ProjectDir 'D:\softwares\fuckssj\app' -CaptureScreenshot
```

只截取当前画面：

```powershell
& 'D:\softwares\android-emulator-workflow\scripts\Capture-Screenshot.ps1' -OutputPath 'D:\softwares\fuckssj\artifacts\android\current.png'
```

所有 ADB/Flutter 设备命令都必须明确指定模拟器序列号。公共脚本会拒绝非 `emulator-*` 设备，不能因为发现真机就对其安装、清数据或截图。

## 测试结构

- `app/test/`：SQLite、KBF、业务逻辑和 Widget 测试。
- `app/integration_test/`：在真实 Android 模拟器内启动 App 的集成测试。
- `app/artifacts/android/`：每次自动检查的日志、JSON 结果和截图，已被 Git 忽略。

普通修改至少运行 `flutter test`；涉及 Android 启动、文件导入导出或完整用户链路时，还应运行公共 `Test-FlutterApp.ps1`。

当前测试基线为主机 82 项通过、模拟器集成测试通过，另有 1 项因缺少本地 KBF/SQLite 配对样本而跳过。`flutter analyze` 另有项目原先存在的 3 条 unused-element warning；构建时 `file_picker` 还会输出 Flutter 未来内置 Kotlin 兼容性的提示。这些不是模拟器安装失败，后续应作为独立代码清理任务处理。

## 发布签名

发布 APK 必须 v1+v2+v3 三重签名（Gradle signingConfig 显式开启三者）。minSdk>=24 时 AGP 默认只打 v2，部分 ROM 安装器按 v1 读证书会报「未包含任何证书」。验签用 `apksigner verify --verbose --min-sdk-version 21 <apk>` 强制校验 v1（默认 verify 在 minSdk>=24 时跳过 v1，显示 v1=false 不代表未签）。Release 说明附 SHA-256 供用户核对下载完整性。详见 android-emulator-workflow skill 的「发布签名与『未包含任何证书』排查」规则。

## 下载镜像与构建说明

当前 Pub/Flutter 下载镜像：

```powershell
PUB_HOSTED_URL=https://pub.flutter-io.cn
FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
```

Flutter Android 首次构建仍可能通过 Gradle 拉取 Maven 依赖。需要镜像时检查 `app/android/settings.gradle`；旧模板则检查 `app/android/build.gradle`。不要为了配置模拟器顺便升级 Flutter、Gradle 或 JDK，版本升级应作为独立任务验证。
