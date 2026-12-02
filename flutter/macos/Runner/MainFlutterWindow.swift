import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()

    contentMinSize = NSSize(width: 360, height: 560)
    let savedFrameName = NSWindow.FrameAutosaveName("OleniyMainWindow")
    if !setFrameUsingName(savedFrameName) {
      // Start like the mobile app, while fitting smaller Mac displays.
      let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame ?? windowFrame
      let availableContent = contentRect(forFrameRect: visibleFrame)
      setContentSize(NSSize(
        width: min(480, availableContent.width),
        height: min(820, availableContent.height)
      ))
      center()
    }
    // Let Cocoa keep a restored window reachable after display changes.
    setFrame(constrainFrameRect(frame, to: screen), display: true)
    setFrameAutosaveName(savedFrameName)
  }
}
