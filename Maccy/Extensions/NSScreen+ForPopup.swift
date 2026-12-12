import AppKit.NSScreen
import Defaults

extension NSScreen {
  static var forPopup: NSScreen? {
    let desiredScreen = Defaults[.popupScreen]
    let screens = NSScreen.screens
    guard desiredScreen > 0, desiredScreen <= screens.count else { return NSScreen.main }
    return screens[desiredScreen - 1]
  }
}
