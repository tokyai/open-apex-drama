import CryptoKit
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // 亮度通道（issue #175）：播放页横屏左半屏竖滑。iOS 没有窗口级亮度，
  // UIScreen.brightness 是全局值，首次改动前记住原值供 reset 恢复。
  private var screenChannel: FlutterMethodChannel?
  private var originalBrightness: CGFloat?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerScreenChannel(engineBridge)

    // 爱思助手在构建后嵌入描述文件。只向 Flutter 返回摘要，避免读取或传出设备列表。
    let channel = FlutterMethodChannel(
      name: "apexduanju/install", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "profileDigest" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(Self.profileDigest())
    }
  }

  private static func profileDigest() -> String? {
    // 没有嵌入描述文件的包不使用私人更新目录。
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: url) else { return nil }
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private func registerScreenChannel(_ engineBridge: FlutterImplicitEngineBridge) {
    // iOS 侧 registrar(forPlugin:) 返回可选类型、messenger 是方法（与
    // macOS 的属性写法不同，2026-12-29 CI 实证）。
    guard let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "ApexScreenBrightness")
    else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "apexduanju/screen",
      binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "getBrightness":
        result(UIScreen.main.brightness)
      case "setBrightness":
        if let args = call.arguments as? [String: Any],
           let value = args["value"] as? NSNumber {
          if self.originalBrightness == nil {
            self.originalBrightness = UIScreen.main.brightness
          }
          UIScreen.main.brightness = CGFloat(
            min(1.0, max(0.0, value.doubleValue)))
        }
        result(nil)
      case "resetBrightness":
        if let original = self.originalBrightness {
          UIScreen.main.brightness = original
          self.originalBrightness = nil
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    screenChannel = channel
  }
}
