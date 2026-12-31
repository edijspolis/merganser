import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.setContentSize(NSSize(width: 1280, height: 800))
    // Below this size the screens stop fitting.
    self.contentMinSize = NSSize(width: 900, height: 600)
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    let drops = DropsView(frame: flutterViewController.view.bounds)
    drops.channel = FlutterMethodChannel(
      name: "merganser/drops", binaryMessenger: flutterViewController.engine.binaryMessenger)
    drops.autoresizingMask = [.width, .height]
    drops.registerForDraggedTypes([.fileURL])
    flutterViewController.view.addSubview(drops)

    super.awakeFromNib()
  }

  /// The red button ends the app, as this is its only window. Otherwise the window would be gone by the time the app
  /// asks about something that would be lost, and stay away after a no.
  @objc func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(nil)
    return false
  }
}

/// Tells the app what is dragged over its window and dropped on it. It shows nothing, and leaves clicks to the view
/// below.
class DropsView: NSView {
  var channel: FlutterMethodChannel?

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    channel?.invokeMethod("over", arguments: true)
    return .copy
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    channel?.invokeMethod("over", arguments: false)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let urls =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    channel?.invokeMethod("over", arguments: false)
    channel?.invokeMethod("drop", arguments: urls.map { $0.path })
    return true
  }
}
