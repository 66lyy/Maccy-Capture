import Defaults
import KeyboardShortcuts
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
  #if DEBUG
  nonisolated static let isTesting = CommandLine.arguments.contains("enable-testing") || History.isRunningUnitTests
  #else
  nonisolated static let isTesting = false
  #endif
  var panel: FloatingPanel<ContentView>!
  private var statusItem: NSStatusItem?

  // Base accessibility label for the status item; kept separate from the optional
  // dynamic `title` (recent copy text) so VoiceOver always announces something
  // meaningful even when that preference is off or the app is disabled.
  private func updateStatusItemAccessibilityLabel() {
    var accessibilityLabel = NSLocalizedString("status_item_accessibility_label", comment: "")
    if isStatusItemDisabled {
      accessibilityLabel += " — \(NSLocalizedString("status_item_disabled_accessibility_suffix", comment: ""))"
    }
    panel.statusBarButton?.setAccessibilityLabel(accessibilityLabel)
  }

  private var isStatusItemDisabled: Bool {
    Clipboard.isIgnoring || Defaults[.enabledPasteboardTypes].isEmpty
  }

  private var statusItemVisibilityObserver: NSKeyValueObservation?
  private var statusItemScreenObserver: NSObjectProtocol?
  private var statusItemGeneration = 0
  private var rejectedDuplicateLaunch = false
  private var isRestarting = false

  func applicationWillFinishLaunching(_ notification: Notification) { // swiftlint:disable:this function_body_length
    if !Self.isTesting {
      InstallExceptionDiagnostics()
    }
    if AppIdentity.isCustomizedBuild,
       let iconURL = Bundle.main.url(forResource: "CaptureIcon", withExtension: "icns"),
       let icon = NSImage(contentsOf: iconURL) {
      NSApp.applicationIconImage = icon
      let iconName = NSImage.applicationIconName
      NSImage(named: iconName)?.setName(nil)
      icon.setName(iconName)
    }
    if !Self.isTesting, AppIdentity.isCustomizedBuild {
      AppIdentity.migratePreferences()
    }
    if !Self.isTesting, let identifier = Bundle.main.bundleIdentifier,
       NSWorkspace.shared.runningApplications.contains(where: {
         ($0.bundleIdentifier == identifier ||
          (AppIdentity.isCustomizedBuild && $0.bundleIdentifier == AppIdentity.originalIdentifier)) &&
         $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
       }) {
      rejectedDuplicateLaunch = true
      let alert = NSAlert()
      alert.messageText = NSLocalizedString("ScreenshotDuplicateTitle", tableName: "GeneralSettings", comment: "")
      alert.informativeText = NSLocalizedString("ScreenshotDuplicateHelp", tableName: "GeneralSettings", comment: "")
      alert.addButton(withTitle: NSLocalizedString("ScreenshotQuitCopy", tableName: "GeneralSettings", comment: ""))
      NSApp.activate(ignoringOtherApps: true)
      alert.runFocusedModal()
      NSApp.terminate(self)
      return
    }

    #if DEBUG
    if Self.isTesting {
      // Start from a clean slate for the isolated testing preferences.
      UserDefaults.standard.removePersistentDomain(forName: Defaults.Keys.testingSuiteName)
    }
    #endif

    // Bridge FloatingPanel via AppDelegate.
    AppState.shared.appDelegate = self

    Clipboard.shared.onNewCopy { History.shared.add($0) }
    if !Self.isTesting || Clipboard.testBoardName != nil {
      Clipboard.shared.start()
      Task {
        for await _ in Defaults.updates(.clipboardCheckInterval, initial: false) {
          Clipboard.shared.restart()
        }
      }
    }

    Task {
      for await enabled in Defaults.updates(.automaticPinStackingEnabled, initial: false) where !enabled {
        ScreenshotCapture.shared.restorePinnedStacks()
      }
    }
  }

  private func observeStatusItemPreferences() {
    Task {
      for await visible in Defaults.updates(.showInStatusBar) where Defaults[.showInStatusBar] == visible {
        if #available(macOS 27, *), !visible {
          removeStatusItem()
        } else if let statusItem {
          if statusItem.isVisible != visible { statusItem.isVisible = visible }
        } else {
          createStatusItem(visible: visible)
        }
      }
    }

    Task {
      for await value in Defaults.updates(.menuIcon, initial: false) {
        panel.statusBarButton?.image = value.image
      }
    }

    synchronizeMenuIconText()
    Task {
      for await showRecentCopy in Defaults.updates(.showRecentCopyInMenuBar, initial: false) {
        panel.statusBarButton?.title = showRecentCopy ? AppState.shared.menuIconText : ""
      }
    }

    Task {
      for await _ in Defaults.updates([.ignoreEvents, .ignoreOnlyNextEvent, .enabledPasteboardTypes], initial: false) {
        panel.statusBarButton?.appearsDisabled = isStatusItemDisabled
        updateStatusItemAccessibilityLabel()
      }
    }
  }

  private func createStatusItem(visible: Bool) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.behavior = .removalAllowed
    if item.isVisible != visible { item.isVisible = visible }
    statusItem = item
    statusItemGeneration += 1
    let generation = statusItemGeneration
    statusItemVisibilityObserver = item.observe(\.isVisible, options: .new) { [weak self] _, change in
      guard let isVisible = change.newValue else { return }
      MainActor.assumeIsolated {
        guard let self, self.statusItemGeneration == generation, Defaults[.showInStatusBar] != isVisible else { return }
        Defaults[.showInStatusBar] = isVisible
      }
    }
    if #available(macOS 27, *) {
      waitForStatusItemScreen(generation: generation)
    } else {
      configureStatusButton(for: item)
    }
  }

  private func removeStatusItem() {
    guard let statusItem else { return }
    if let statusItemScreenObserver {
      NotificationCenter.default.removeObserver(statusItemScreenObserver)
      self.statusItemScreenObserver = nil
    }
    statusItemVisibilityObserver?.invalidate()
    statusItemVisibilityObserver = nil
    panel.statusBarButton = nil
    self.statusItem = nil
    if statusItem.isVisible { NSStatusBar.system.removeStatusItem(statusItem) }
  }

  private func waitForStatusItemScreen(generation: Int) {
    statusItemScreenObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard let window = notification.object as? NSWindow else { return }
      MainActor.assumeIsolated {
        guard !(window is NSPanel), window.level == .statusBar, window.isVisible, window.screen != nil else { return }
        DispatchQueue.main.async { [weak self] in
          self?.finishStatusButtonSetup(generation: generation)
        }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      self?.finishStatusButtonSetup(generation: generation)
    }
  }

  private func finishStatusButtonSetup(generation: Int) {
    guard statusItemGeneration == generation, let statusItem, let statusItemScreenObserver else { return }
    NotificationCenter.default.removeObserver(statusItemScreenObserver)
    self.statusItemScreenObserver = nil
    configureStatusButton(for: statusItem)
  }

  private func configureStatusButton(for item: NSStatusItem) {
    guard let button = item.button else { return }
    panel.statusBarButton = button
    button.target = self
    button.action = #selector(performStatusItemClick)
    button.image = Defaults[.menuIcon].image
    button.imagePosition = .imageLeft
    button.title = Defaults[.showRecentCopyInMenuBar] ? AppState.shared.menuIconText : ""
    button.appearsDisabled = isStatusItemDisabled
    updateStatusItemAccessibilityLabel()
  }

  func applicationDidFinishLaunching(_ aNotification: Notification) {
    guard !rejectedDuplicateLaunch else { return }
    if !Self.isTesting { migrateUserDefaults() }
    disableUnusedGlobalHotkeys()

    if !Self.isTesting {
      Task.detached(priority: .utility) { PinnedScreenshotDragExport.removeExpired() }
      KeyboardShortcuts.onKeyUp(for: .screenshot) {
        ScreenshotCapture.shared.captureMainDisplay()
      }
      KeyboardShortcuts.onKeyUp(for: .screenshotSelection) {
        ScreenshotCapture.shared.captureSelection()
      }
      KeyboardShortcuts.onKeyUp(for: .pinScreenshot) {
        ScreenshotCapture.shared.captureSelection(pinToScreen: true)
      }
      KeyboardShortcuts.onKeyUp(for: .pinClipboardImage) {
        ScreenshotCapture.shared.pinClipboardImage()
      }
      KeyboardShortcuts.onKeyUp(for: .togglePinnedClickThrough) {
        ScreenshotCapture.shared.togglePinnedClickThrough()
      }
    }

    panel = FloatingPanel(
      contentRect: NSRect(origin: .zero, size: Defaults[.windowSize]),
      identifier: Bundle.main.bundleIdentifier ?? "org.p0deje.Maccy",
      onClose: { AppState.shared.popup.reset() }
    ) {
      ContentView()
    }
    observeStatusItemPreferences()
    if !Self.isTesting {
      SoftwareUpdater.shared.start()
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    guard let panel else { return false }
    panel.toggle(height: AppState.shared.popup.height)
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    guard !rejectedDuplicateLaunch else { return }
    SoftwareUpdater.shared.stop()
    ScreenshotCapture.shared.shutDown()
    if !isRestarting, Defaults[.clearOnQuit] {
      AppState.shared.history.clear()
    }
  }

  func prepareForUpdateRestart() {
    isRestarting = true
  }

  func restartCurrentApplication() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = AppIdentity.relaunchArguments(
      bundleURL: Bundle.main.bundleURL, processIdentifier: ProcessInfo.processInfo.processIdentifier
    )
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      isRestarting = true
      NSApp.terminate(self)
    } catch {
      let alert = NSAlert()
      alert.messageText = NSLocalizedString("ScreenshotRestartFailed", tableName: "GeneralSettings", comment: "")
      alert.informativeText = Bundle.main.bundleURL.path
      alert.runFocusedModal()
    }
  }

  private func ensureMigration(key: String, _ action: () -> Void) {
    if Defaults[.migrations][key] != true {
      action()
      Defaults[.migrations][key] = true
    }
  }

  @MainActor
  private func migrateUserDefaults() {
    ensureMigration(key: "2024-07-01-version-2") {
      // Start 2.x from scratch.
      Defaults.reset(.migrations)

      // Inverse hide* configuration keys.
      Defaults[.showFooter] = !UserDefaults.standard.bool(forKey: "hideFooter")
      Defaults[.showSearch] = !UserDefaults.standard.bool(forKey: "hideSearch")
      Defaults[.showTitle] = !UserDefaults.standard.bool(forKey: "hideTitle")
      UserDefaults.standard.removeObject(forKey: "hideFooter")
      UserDefaults.standard.removeObject(forKey: "hideSearch")
      UserDefaults.standard.removeObject(forKey: "hideTitle")
    }

    ensureMigration(key: "2025-07-04-add-jpeg-heic") {
      var types = Defaults[.enabledPasteboardTypes]
      if !types.isDisjoint(with: StorageType.images.types) {
        types.formUnion(StorageType.images.types)
      }
      Defaults[.enabledPasteboardTypes] = types
    }

    ensureMigration(key: "2026-08-12-cleanup-orphaned-history-item-contents") {
      _ = try? Storage.shared.cleanupOrphanedContents()
    }

    ensureMigration(key: "2026-08-31-sanitize-history-item-titles") {
      _ = try? Storage.shared.sanitizeTitles()
    }

    ensureMigration(key: "2026-09-15-remove-unpersistable-contents") {
      _ = try? Storage.shared.removeUnpersistableContents()
    }

    // The following defaults are not used in Maccy 2.x
    // and should be removed in 3.x.
    // - LaunchAtLogin__hasMigrated
    // - avoidTakingFocus
    // - saratovSeparator
    // - maxMenuItemLength
    // - maxMenuItems
  }

  @objc
  private func performStatusItemClick() {
    let modifierFlags = (NSApp.currentEvent?.modifierFlags ?? [])
      .union(NSEvent.modifierFlags)
      .intersection(.deviceIndependentFlagsMask)

    if modifierFlags.contains(.option) {
      Clipboard.setIgnoring(!Clipboard.isIgnoring, once: modifierFlags.contains(.shift))
      return
    }

    panel.toggle(height: AppState.shared.popup.height, at: .statusItem)
  }

  private func synchronizeMenuIconText() {
    _ = withObservationTracking {
      AppState.shared.menuIconText
    } onChange: {
      DispatchQueue.main.async {
        if Defaults[.showRecentCopyInMenuBar] {
          self.panel.statusBarButton?.title = AppState.shared.menuIconText
        }
        self.synchronizeMenuIconText()
      }
    }
  }

  private func disableUnusedGlobalHotkeys() {
    let names: [KeyboardShortcuts.Name] = [.delete, .pin, .togglePreview]
    KeyboardShortcuts.disable(names)

    NotificationCenter.default.addObserver(
      forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
      object: nil,
      queue: nil
    ) { notification in
      guard let name = notification.userInfo?["name"] as? KeyboardShortcuts.Name,
            names.contains(name) else { return }
      MainActor.assumeIsolated {
        KeyboardShortcuts.disable(name)
      }
    }
  }
}
