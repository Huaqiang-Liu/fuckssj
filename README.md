# fuckssj

随手记曾经是界面美观、功能完备的记账软件，而现在是一个臃肿、卡顿、内购、关闭5秒开屏广告的按钮每次位置都不一样的记账软件。更令人难以接受的是，它把用户自己的账本数据锁在会员付费墙后。正常导出账本到结构化文件应当是基础能力，而不是拿来迫使用户开会员的筹码。用户理应有完全的权力，取得自己的记账数据，并选用其它记账软件。

fuckssj 是一个本地优先的记账 App，用来继续使用已有的随手记本地备份数据，并在一个轻量、直接、可控的应用里管理账本。

## 当前能力

- 多账本管理：创建空白账本、导入账本、打开已有账本、重命名、备注、导出和删除。
- 账本合并：将临时导入的账本 B 按独立日期范围合并到现有账本 A，同时合并流水、账户、收支分类和币种。
- 随手记备份导入：支持从随手记本地备份导出的 `.kbf` 文件创建账本。
- SQLite 导入：支持导入 `.sqlite`、`.sqlite3`、`.db`、`.db3` 文件；会自动修复随手记 iOS 导出文件中已替换的 SQLite 文件头，并在校验通过后导入。
- 首页看板：显示今天、本周、本月、本年收入和支出；外币流水会按本地汇率缓存折算为人民币后汇总。
- 流水查询：按日期、账户、币种、分类、收入/支出、金额范围和备注关键词筛选。
- 查询汇总：查询结果页提供可展开的汇总表，列出所有非零汇总项；汇总内容较长时可在面板内滚动查看。
- 查询分页：查询结果按页显示，每页 30 条流水；底部提供首页、上一页、页码输入、下一页、尾页。
- 流水编辑：新建、编辑、删除收入和支出记录。
- 分类管理：每个账本维护自己的收入/支出分类，支持一级分类和二级分类。
- 账户管理：每个账本维护自己的账户组和账户，按两级结构显示和选择。
- 外币管理：每个账本维护自己的常用币种列表，显示本地缓存汇率。
- 主题与字号：支持浅色、深色、跟随系统，并提供字号加大选项。

## 安装

### Android

项目不计划发布到 Google Play 或其它应用商店。正式 APK 通过 GitHub Releases 分发。

1. 打开本仓库的 GitHub Releases 页面。
2. 下载最新版本的 Android APK 文件。
3. 在 Android 手机上打开 APK 文件并安装。
4. 如果系统提示禁止安装未知来源应用，需要先为当前文件管理器或浏览器允许“安装未知应用”。

升级安装时，Android 会校验应用签名。使用同一签名发布的新版本可以覆盖安装，并保留已有 App 数据。

### iOS

iOS 版本通过 [GitHub Releases](https://github.com/Huaqiang-Liu/fuckssj/releases/latest) 提供用于自签侧载的 `.ipa` 文件，不通过 App Store 或 TestFlight 分发。IPA 为真机 Release 构建，未附带分发签名，需要使用自己的 Apple ID 或开发者证书签名后安装。

1. 在最新 Release 中下载 `fuckssj-v1.0.1+4-unsigned.ipa`，后续版本选择对应版本的 IPA 文件。
2. 在电脑上安装 [Sideloadly](https://sideloadly.io/) 或按 [AltStore Classic 官方教程](https://faq.altstore.io/) 配置侧载工具。这些工具提供 macOS 和 Windows 安装方式，无需自行安装 Flutter 或编译源码。
3. 将 iPhone 或 iPad 连接到电脑并信任电脑，在侧载工具中选择设备、导入 IPA，再按工具提示使用自己的 Apple ID 完成签名和安装。已有开发者证书的用户也可以使用支持该证书的工具重签 IPA。
4. 如系统提示，按工具教程在设备设置中信任开发者并启用开发者模式，然后打开 App。

免费 Apple ID 的签名通常需要每 7 天刷新，具体限制以 Apple 和侧载工具的当前说明为准。请在签名过期前刷新；升级时尽量沿用相同的签名账号和应用标识，覆盖安装前先导出账本备份，避免卸载或更换应用标识造成数据丢失。

需要从源码调试时，在 macOS 上安装 Xcode 和 Flutter，然后运行：

```sh
cd app
flutter pub get
open -a Simulator
flutter run
```

在项目根目录执行 `./scripts/build_ios_ipa.sh` 可构建用于自签的真机 Release IPA，输出位于 `app/build/ios/ipa/`。

如需用 Xcode 打开工程，执行 `open ios/Runner.xcworkspace`。连接真机运行时，按 Xcode 的 Signing & Capabilities 提示配置 Team 和 Bundle ID。

iOS 对文件访问采用系统文件选择器和 App 沙盒机制：导入账本后，App 会把文件复制到自己的管理目录；导出账本时，需要选择系统允许写入的位置。

## 数据与隐私

- 账本文件保存在本机，App 不提供云同步。
- 一个账本对应一个由 App 管理的 SQLite 文件。
- 从外部导入账本时，App 会复制文件到自己的管理目录；导入完成后不依赖原始文件路径。
- 导出账本会得到明文 SQLite 文件，请自行妥善保存。
- 当前版本不包含密码、生物识别、数据库加密或远程备份能力。
- 删除账本会删除 App 管理目录中的账本文件、配置文件和索引记录，请在删除前确认已经备份。
- 删除分类或账户时，如果该分类或账户下已经有流水，相关流水也会一起删除，App 会在删除前提示确认。

## 从随手记迁移

推荐直接在 App 首页使用“从随手记本地备份导出的 KBF 文件创建”。

随手记本地备份通常可以通过以下流程生成：

1. 在随手记 App 中进入账本主页右下角设置。
2. 进入高级功能、备份与同步、本地备份与恢复。
3. 执行立即手动备份，得到 `.kbf` 文件。
4. 在 fuckssj 中选择该 `.kbf` 文件导入。

`.kbf` 文件本质上是压缩包，里面包含账本数据库。fuckssj 会在 App 内完成解包、恢复、校验和导入流程。

### 从 iOS 解压出的 SQLite 文件导入

随手记 iOS 导出的压缩包可以直接解压；其中的 SQLite 文件可能使用随手记的替换文件头。选择“从 SQLite 创建”并导入该文件即可，fuckssj 会识别该文件头、恢复标准 SQLite 文件头并执行完整性校验。原始文件不会被修改。

## 使用文档

- [App 使用流程](docs/app_ui_flow.md)
- [平台与数据说明](docs/platform_data.md)
- [开发环境与 Android 模拟器工作流](docs/development_environment.md)
- [账本合并规则与审查样本](docs/ledger_merge.md)

## 开发

Android 开发使用独立于 Android Studio 的官方模拟器。公共安装、启动、测试、截图和日志脚本位于 `D:\softwares\android-emulator-workflow`，详细命令见开发环境文档。

```powershell
cd app
flutter test
flutter test integration_test -d emulator-5554
```

## License

本项目使用 MIT License，详见 [LICENSE](LICENSE)。
