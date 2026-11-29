# 项目协作说明

## Flutter 与 Android

- Flutter 项目根目录是 `app/`。
- Android 开发默认只使用本机模拟器，不连接、安装、清理或操作用户的日常真机。
- 开始 Android 工作前，先阅读 `D:\softwares\android-emulator-workflow\AGENTS.md` 和同目录的 `README.md`；公共脚本、当前 SDK/AVD 路径及故障处理以这两份文件为准。
- 使用公共脚本启动模拟器、运行测试和采集反馈，不要求 Android Studio。
- 修改逻辑时补充 `app/test/`；修改真实启动或用户链路时补充 `app/integration_test/`。
- 测试生成的截图、日志和结果放在 `artifacts/android/`，不要提交这些产物。
