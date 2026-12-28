import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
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

    super.awakeFromNib()
  }
}
