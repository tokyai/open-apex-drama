import Carbon
import Carbon.HIToolbox
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // openhongguo SDK 的 macOS 端：SDK 的 pubspec 没有 macos 平台，不会走
    // 插件注册，所以在这里手动注册 Runner 内实现的同名通道。
    OpenhongguoPlugin.register(with: flutterViewController.registrar(forPlugin: "OpenhongguoPlugin"))

    // macOS 原生标题栏图钉：置顶窗口避免遮挡停播，状态归原生所有。
    WindowPinManager.register(
      with: flutterViewController.registrar(forPlugin: "WindowPinManager"),
      window: self)

    // macOS 小窗播放：把 Flutter 视图搬进独立悬浮窗，与 Windows 的
    // MiniPlayerWindow 同构，通道 apexduanju/mini_player。
    let miniManager = MiniPlayerWindowManager.register(
      with: flutterViewController.registrar(forPlugin: "MiniPlayerWindowManager"),
      window: self,
      controller: flutterViewController)

    // 老板键（issue #159）：Carbon 全局热键 Ctrl+Alt+B，窗口隐藏后仍可
    // 再按恢复；hide/show 作用于当前可见窗口（小窗优先）。
    BossKeyManager.register(
      with: flutterViewController.registrar(forPlugin: "BossKeyManager"),
      window: self,
      miniManager: miniManager)

    super.awakeFromNib()
  }
}

/// macOS 原生标题栏图钉：置顶后窗口不被遮挡，AppKit 不会节流渲染，
/// 画面与声音持续播放。与 Windows 的 caption 图钉（caption_pin.cpp）对齐：
/// 状态归原生所有，Dart 只在退出播放页时经 `apexduanju/window_pin` 通道发
/// `unpin` 复位，避免窗口永久悬浮。
class WindowPinManager: NSObject {
  private weak var window: NSWindow?
  private var button: NSButton?
  private var pinned = false

  static func register(with registrar: FlutterPluginRegistrar, window: NSWindow) {
    let manager = WindowPinManager()
    manager.window = window
    let channel = FlutterMethodChannel(
      name: "apexduanju/window_pin",
      binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "unpin":
        manager.setPinned(false)
        result(nil)
      case "isPinned":
        result(manager.pinned)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    manager.installAccessory()
    // 原生全屏是独立 Space，退出后 floating level 可能丢失，补回来。
    NotificationCenter.default.addObserver(
      manager,
      selector: #selector(handleExitFullScreen),
      name: NSWindow.didExitFullScreenNotification,
      object: window)
  }

  private func installAccessory() {
    guard let window = window, let icon = Self.icon(pinned: false) else { return }
    let button = NSButton(image: icon, target: self, action: #selector(toggle))
    button.isBordered = false
    icon.size = NSSize(width: 16, height: 16)
    let accessory = NSTitlebarAccessoryViewController()
    accessory.view = button
    // 放在标题栏右端，与 Windows caption 图钉位置对应。
    accessory.layoutAttribute = .trailing
    window.addTitlebarAccessoryViewController(accessory)
    self.button = button
    applyState()
  }

  @objc private func toggle() {
    setPinned(!pinned)
  }

  private func setPinned(_ value: Bool) {
    guard pinned != value else { return }
    pinned = value
    window?.level = value ? NSWindow.Level.floating : .normal
    applyState()
  }

  private func applyState() {
    guard let button = button else { return }
    button.image = Self.icon(pinned: pinned)
    button.toolTip = pinned ? "取消置顶" : "窗口置顶"
  }

  private static func icon(pinned: Bool) -> NSImage? {
    NSImage(
      systemSymbolName: pinned ? "pin.fill" : "pin",
      accessibilityDescription: pinned ? "取消置顶" : "窗口置顶")
  }

  @objc private func handleExitFullScreen(_ notification: Notification) {
    if pinned { window?.level = NSWindow.Level.floating }
  }
}

/// 老板键（issue #159）：与 Windows 的 RegisterHotKey 对齐的 macOS 实现。
/// Carbon 的 RegisterEventHotKey 是系统级全局热键，窗口隐藏 / 本应用不
/// 在前台时按下也能回调到这里，再经通道通知 Dart 做暂停/续播切换。
/// hide/show 作用于当前可见窗口：小窗存在时是小窗，否则主窗口——
/// 只藏主窗口时小窗会留在桌面上，老板键就漏了。
class BossKeyManager: NSObject {
  private weak var window: NSWindow?
  private weak var miniManager: MiniPlayerWindowManager?
  private var channel: FlutterMethodChannel?
  private var hotKeyRef: EventHotKeyRef?

  // Carbon 事件回调是 C 函数指针，没有捕获上下文，只能经 refcon 找回
  // manager 实例；manager 由静态强引用保活（与 WindowPinManager 由
  // register 闭包保活同理——这里的闭包不经手事件分发）。
  private static var activeManager: BossKeyManager?
  private static var handlerInstalled = false

  // EventHandlerUPP 是 HIToolbox 暴露给 Swift 的 C 回调类型；新版 SDK 不再
  // 导出 EventHandlerProc 这个名字（v1.11.0 预发布 macOS 构建实测报错）。
  private static let hotKeyHandler: EventHandlerUPP = { _, event, userData in
    guard let userData = userData,
          let event = event,
          GetEventKind(event) == kEventHotKeyPressed
    else { return noErr }
    let manager = Unmanaged<BossKeyManager>.fromOpaque(userData).takeUnretainedValue()
    manager.channel?.invokeMethod("bossKeyPressed", arguments: nil)
    return noErr
  }

  static func register(
    with registrar: FlutterPluginRegistrar,
    window: NSWindow,
    miniManager: MiniPlayerWindowManager
  ) {
    let manager = BossKeyManager()
    manager.window = window
    manager.miniManager = miniManager
    let channel = FlutterMethodChannel(
      name: "apexduanju/boss_key",
      binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "register":
        // Dart 下发 {keyId, control, alt, shift, meta}（设置里可自定义的
        // 组合，见 boss_key_prefs.dart）；无参数回落默认 Ctrl+Alt+B。
        let args = call.arguments as? [String: Any] ?? [:]
        let keyId = (args["keyId"] as? NSNumber)?.int64Value ?? 0x62
        var modifiers: UInt32 = 0
        if (args["control"] as? NSNumber)?.boolValue == true {
          modifiers |= UInt32(controlKey)
        }
        if (args["alt"] as? NSNumber)?.boolValue == true {
          modifiers |= UInt32(optionKey)
        }
        if (args["shift"] as? NSNumber)?.boolValue == true {
          modifiers |= UInt32(shiftKey)
        }
        if (args["meta"] as? NSNumber)?.boolValue == true {
          modifiers |= UInt32(cmdKey)
        }
        if args.isEmpty { modifiers = UInt32(controlKey | optionKey) }
        result(manager.registerHotKey(keyId: keyId, modifiers: modifiers))
      case "unregister":
        manager.unregisterHotKey()
        result(nil)
      case "hide":
        manager.setVisible(false)
        result(nil)
      case "show":
        manager.setVisible(true)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    manager.channel = channel
    activeManager = manager
  }

  private func visibleWindow() -> NSWindow? {
    miniManager?.currentMiniWindow ?? window
  }

  private func setVisible(_ visible: Bool) {
    guard let target = visibleWindow() else { return }
    if visible {
      target.orderFront(nil)
      window?.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      target.orderOut(nil)
    }
  }

  /// Flutter 逻辑键 keyId（字母=小写 ASCII、数字=ASCII、F1–F12=
  /// 0x100000801..80C，见 boss_key_prefs.dart）→ macOS 虚拟键码。
  private func virtualKeyCode(forKeyId keyId: Int64) -> UInt32? {
    switch keyId {
    case 0x61: return 0 // a
    case 0x73: return 1 // s
    case 0x64: return 2 // d
    case 0x66: return 3 // f
    case 0x68: return 4 // h
    case 0x67: return 5 // g
    case 0x7A: return 6 // z
    case 0x78: return 7 // x
    case 0x63: return 8 // c
    case 0x76: return 9 // v
    case 0x62: return 11 // b
    case 0x71: return 12 // q
    case 0x77: return 13 // w
    case 0x65: return 14 // e
    case 0x72: return 15 // r
    case 0x79: return 16 // y
    case 0x74: return 17 // t
    case 0x31: return 18 // 1
    case 0x32: return 19 // 2
    case 0x33: return 20 // 3
    case 0x34: return 21 // 4
    case 0x36: return 22 // 6
    case 0x35: return 23 // 5
    case 0x39: return 25 // 9
    case 0x37: return 26 // 7
    case 0x38: return 28 // 8
    case 0x30: return 29 // 0
    case 0x6F: return 31 // o
    case 0x75: return 32 // u
    case 0x69: return 34 // i
    case 0x70: return 35 // p
    case 0x6C: return 37 // l
    case 0x6A: return 38 // j
    case 0x6B: return 40 // k
    case 0x6E: return 45 // n
    case 0x6D: return 46 // m
    case 0x100000801: return 122 // F1
    case 0x100000802: return 120 // F2
    case 0x100000803: return 99 // F3
    case 0x100000804: return 118 // F4
    case 0x100000805: return 96 // F5
    case 0x100000806: return 97 // F6
    case 0x100000807: return 98 // F7
    case 0x100000808: return 100 // F8
    case 0x100000809: return 101 // F9
    case 0x10000080A: return 109 // F10
    case 0x10000080B: return 103 // F11
    case 0x10000080C: return 111 // F12
    default: return nil
    }
  }

  private func registerHotKey(keyId: Int64, modifiers: UInt32) -> Bool {
    guard let keyCode = virtualKeyCode(forKeyId: keyId) else { return false }
    // 换组合时先注销旧的（重复注册同组合也无妨，避免 UnknownErr）。
    unregisterHotKey()
    if !Self.handlerInstalled {
      var eventType = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let status = InstallEventHandler(
        GetApplicationEventTarget(), Self.hotKeyHandler, 1, &eventType,
        Unmanaged.passUnretained(self).toOpaque(), nil)
      if status != noErr { return false }
      Self.handlerInstalled = true
    }
    // 'APEX' 签名 + id 1。
    let hotKeyId = EventHotKeyID(signature: OSType(0x4150_4558), id: 1)
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      keyCode, modifiers, hotKeyId,
      GetApplicationEventTarget(), UInt32(0), &ref)
    guard status == noErr, let ref = ref else { return false }
    hotKeyRef = ref
    return true
  }

  private func unregisterHotKey() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
  }
}
