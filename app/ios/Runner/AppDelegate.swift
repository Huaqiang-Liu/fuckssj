import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var backupChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerBackupAccessChannel(messenger: engineBridge.applicationRegistrar.messenger())
  }

  /// 同步备份：为“文件”App 中用户选择的文件夹创建/解析安全书签，
  /// 让 App 重启后仍能访问应用沙盒之外的备份目录。
  private func registerBackupAccessChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "fuckssj/backup_access",
      binaryMessenger: messenger
    )
    backupChannel = channel
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "createBookmark":
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else {
          result(FlutterError(code: "bad_args", message: "Missing path", details: nil))
          return
        }
        let url = URL(fileURLWithPath: path)
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
          if accessing {
            url.stopAccessingSecurityScopedResource()
          }
        }
        do {
          // iOS 上通过文档选择器授权的 URL 生成的书签默认即安全作用域书签；
          // .withSecurityScope 仅 macOS 可用。
          let data = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
          )
          result(FlutterStandardTypedData(bytes: data))
        } catch {
          result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
        }
      case "resolveBookmark":
        guard let args = call.arguments as? [String: Any],
              let base64 = args["data"] as? String,
              let data = Data(base64Encoded: base64) else {
          result(FlutterError(code: "bad_args", message: "Missing bookmark data", details: nil))
          return
        }
        do {
          var stale = false
          let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
          )
          _ = url.startAccessingSecurityScopedResource()
          result(["path": url.path, "stale": stale])
        } catch {
          result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
