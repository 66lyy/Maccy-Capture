import AppKit

extension NSApplication {
  var alertWindow: NSWindow? { windows.first { $0.className == "_NSAlertPanel" } }
  var characterPickerWindow: NSWindow? { windows.first { $0.className == "NSPanelViewBridge" } }
}

extension NSAlert {
  @discardableResult
  func runFocusedModal() -> NSApplication.ModalResponse {
    if #available(macOS 27, *), window.canBecomeKey {
      layout()
      window.makeKeyAndOrderFront(nil)
    }
    return runModal()
  }
}
