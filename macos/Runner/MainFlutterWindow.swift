import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var screenLockChannel: FlutterMethodChannel?
  private var screenLockedSinceClear = false
  private var screenLockObserver: NSObjectProtocol?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let iconChannel = FlutterMethodChannel(
      name: "com.ferrogram.ferrogram/app_icon",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    iconChannel.setMethodCallHandler { call, result in
      if call.method == "setWindowIcon",
         let args = call.arguments as? [String: Any],
         let path = args["path"] as? String,
         let image = NSImage(contentsOfFile: path) {
        NSApp.applicationIconImage = image
        result(nil)
      } else if call.method == "setWindowIcon" {
        result(FlutterError(code: "INVALID_ICON_PATH", message: "Icon file not found.", details: nil))
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let lockChannel = FlutterMethodChannel(
      name: "com.ferrogram.ferrogram/screen_lock",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    lockChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "consumeScreenLocked":
        let locked = self.screenLockedSinceClear
        self.screenLockedSinceClear = false
        result(locked)
      case "clearPending":
        self.screenLockedSinceClear = false
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    screenLockChannel = lockChannel

    screenLockObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsLocked"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.screenLockedSinceClear = true
      self.screenLockChannel?.invokeMethod("onScreenLocked", arguments: nil)
    }

    super.awakeFromNib()
  }

  deinit {
    if let observer = screenLockObserver {
      DistributedNotificationCenter.default().removeObserver(observer)
    }
  }
}
