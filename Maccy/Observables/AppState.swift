import AppKit
import Defaults
import Foundation
import SwiftUI

@Observable
class AppState: Sendable {
  static let shared = AppState(history: History.shared, footer: Footer())

  let multiSelectionEnabled = false

  var appDelegate: AppDelegate?
  var popup: Popup
  var history: History
  var footer: Footer
  var navigator: NavigationManager
  var preview: SlideoutController

  var isEditingItem: Bool = false
  var isSavingHistoryImage = false
  var suppressPopupAutoClose: Bool {
    return navigator.isDragAndDropInProgress || isEditingItem || isSavingHistoryImage
      || ScreenshotCapture.shared.isCapturing
  }

  var searchVisible: Bool {
    if !Defaults[.showSearch] { return false }
    switch Defaults[.searchVisibility] {
    case .always: return true
    case .duringSearch: return !history.searchQuery.isEmpty
    }
  }

  var menuIconText: String {
    var title = history.firstUnpinnedItem?.text.shortened(to: 100)
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    title.unicodeScalars.removeAll(where: CharacterSet.newlines.contains)
    return title.shortened(to: 20)
  }

  private let about = About()
  private var settingsWindowController: PreferencesWindowController?
  @ObservationIgnored private var preferencesPrewarmTask: Task<Void, Never>?

  init(history: History, footer: Footer) {
    self.history = history
    self.footer = footer
    popup = Popup()
    navigator = NavigationManager(history: history, footer: footer)
    preview = SlideoutController(
      onContentResize: { contentWidth in
        Defaults[.windowSize].width = contentWidth
      },
      onSlideoutResize: { previewWidth in
        Defaults[.previewWidth] = previewWidth
      })
    preview.contentWidth = Defaults[.windowSize].width
    preview.slideoutWidth = Defaults[.previewWidth]
  }

  isolated deinit {
    preferencesPrewarmTask?.cancel()
  }

  @MainActor
  func select(flags modifierFlags: NSEvent.ModifierFlags) {
    if !navigator.selection.isEmpty {
      if navigator.isMultiSelectInProgress {
        navigator.isManualMultiSelect = false
        history.startPasteStack(selection: &navigator.selection, flags: modifierFlags)
      } else {
        history.select(navigator.selection.first, flags: modifierFlags)
      }
    } else if let item = footer.selectedItem {
      // TODO: Use item.suppressConfirmation, but it's not updated!
      if item.confirmation != nil, Defaults[.suppressClearAlert] == false {
        item.showConfirmation = true
      } else {
        item.action()
      }
    } else {
      Clipboard.shared.copyInMaccy(history.searchQuery)
      history.searchQuery = ""
    }
  }

  @MainActor
  func togglePin() {
    withTransaction(Transaction()) {
      navigator.selection.forEach { _, item in
        history.togglePin(item)
      }
    }
  }

  @MainActor
  func removePasteStack() {
    history.interruptPasteStack()
    navigator.highlightFirst()
  }

  @MainActor
  func deleteSelection() {
    guard let leadItem = navigator.leadHistoryItem else { return }
    let nextUnselectedItem = history.nearestVisible(to: leadItem) { !$0.isSelected }

    withTransaction(Transaction()) {
      do {
        try history.deletePersisted(navigator.selection.items)
        navigator.select(item: nextUnselectedItem)
      } catch {
        history.reportDeleteFailure()
      }
    }
  }

  func openAbout() {
    about.openAbout(nil)
  }

  @MainActor
  func schedulePreferencesPrewarming() {
    guard settingsWindowController == nil, preferencesPrewarmTask == nil else { return }
    preferencesPrewarmTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(1))
        while ScreenshotCapture.shared.isCapturing || self?.appDelegate?.panel?.isPresented == true
          || NSEvent.pressedMouseButtons != 0 {
          try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        guard let self else { return }
        if self.settingsWindowController == nil {
          self.settingsWindowController = PreferencesWindowController()
          self.settingsWindowController?.startPrewarming()
        }
        self.preferencesPrewarmTask = nil
      } catch {}
    }
  }

  @MainActor
  func openPreferences() {
    preferencesPrewarmTask?.cancel()
    preferencesPrewarmTask = nil
    if settingsWindowController == nil {
      settingsWindowController = PreferencesWindowController()
    }
    settingsWindowController?.show()
  }

  func quit() {
    NSApp.terminate(self)
  }
}
