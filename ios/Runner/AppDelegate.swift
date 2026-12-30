import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var screenLockChannel: FlutterMethodChannel?
  private var screenLockedSinceClear = false
  private var screenLockObserver: NSObjectProtocol?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FerroGramScreenLock") {
      let channel = FlutterMethodChannel(
        name: "com.ferrogram.ferrogram/screen_lock",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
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
      screenLockChannel = channel
    }

    if screenLockObserver == nil {
      screenLockObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        guard let self = self else { return }
        self.screenLockedSinceClear = true
        self.screenLockChannel?.invokeMethod("onScreenLocked", arguments: nil)
      }
    }
  }

  deinit {
    if let observer = screenLockObserver {
      NotificationCenter.default.removeObserver(observer)
    }
  }
}
