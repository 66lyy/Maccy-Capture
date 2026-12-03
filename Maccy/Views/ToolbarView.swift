import Defaults
import KeyboardShortcuts
import SwiftUI

private struct KeyboardShortcutHelpModifier: ViewModifier {
  // A nil name produces help text without a keyboard shortcut substitution.
  let name: KeyboardShortcuts.Name?
  let key: String
  let tableName: String
  let comment: String = ""
  let replacementKey: String

  // Use the same localized description for visual help and the accessibility label.
  private var resolvedText: Text? {
    let localized = NSLocalizedString(key, tableName: tableName, comment: comment)
    guard let name else {
      return Text(localized)
    }
    guard let shortcut = KeyboardShortcuts.Shortcut(name: name) else {
      return nil
    }
    return Text(localized.replacingOccurrences(of: "{\(replacementKey)}", with: shortcut.description))
  }

  func body(content: Content) -> some View {
    if let resolvedText {
      content
        .help(resolvedText)
        .accessibilityLabel(resolvedText)
    } else {
      content
    }
  }
}

struct ToolbarButton<Label: View>: View {
  let action: @MainActor () -> Void
  let label: () -> Label

  var body: some View {
    Group {
      if #available(macOS 26.0, *) {
        Button(action: action) {
          label()
            .frame(width: 16, height: 16)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
      } else {
        Button(action: action) {
          label()
        }
        .buttonStyle(.plain)
        .frame(height: 23)
      }
    }
    .excludeFromWindowMovableByBackground()
  }

  func shortcutKeyHelp(
    name: KeyboardShortcuts.Name? = nil,
    key: String,
    tableName: String,
    replacementKey: String = ""
  ) -> some View {
    self.modifier(
      KeyboardShortcutHelpModifier(
        name: name,
        key: key,
        tableName: tableName,
        replacementKey: replacementKey
      )
    )
  }

}

struct ToolbarView: View {
  @State private var appState = AppState.shared
  @State private var editingItem: HistoryItemDecorator?

  @Namespace var unionNamespace

  enum Section: Hashable {
    case itemOptions
  }

  private var shouldUnpin: Bool {
    return appState.navigator.selection.items.allSatisfy { $0.isPinned }
  }

  private var pinActionDisabled: Bool {
    return appState.navigator.selection.items.contains { $0.isPinned }
      && appState.navigator.selection.items.contains { !$0.isPinned }
  }

  private var selectedImageItem: HistoryItemDecorator? {
    guard appState.navigator.selection.count == 1,
          let item = appState.navigator.selection.first,
          item.hasImage else {
      return nil
    }

    return item
  }

  private var selectedImageText: String? {
    guard let item = selectedImageItem else {
      return nil
    }

    let text = item.item.recognizedText ?? item.title
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }

  private var editItemEnabled: Bool {
    guard appState.navigator.selection.count == 1 else { return false }
    guard let item = appState.navigator.selection.first else { return false }
    return item.hasPlainText || item.hasRichText || item.hasImage
  }

  private var editableItem: HistoryItemDecorator? {
    guard editItemEnabled else { return nil }
    return appState.navigator.selection.first
  }

  var body: some View {
    GlassGroup {
      ViewThatFits(in: .horizontal) {
        toolbarRow(compact: false)
        toolbarRow(compact: true)

        VStack(alignment: .leading, spacing: 8) {
          screenshotMenu(compact: true)
          ViewThatFits(in: .horizontal) {
            actionRow
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
              itemActions
            }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .fixedSize(horizontal: false, vertical: true)
    .sheet(item: $editingItem, onDismiss: {
      finishEditingPinnedItem()
    }) { item in
      ItemEditorView(for: item)
    }
  }

  private func toolbarRow(compact: Bool) -> some View {
    HStack(spacing: 8) {
      screenshotMenu(compact: compact)
      Spacer(minLength: 0)
      actionRow
    }
  }

  private var actionRow: some View {
    HStack(spacing: 8) {
      itemActions
    }
    .fixedSize()
  }

  private func screenshotMenu(compact: Bool) -> some View {
    Menu {
      Button {
        ScreenshotCapture.shared.captureSelection()
      } label: {
        Label {
          Text("ScreenshotSelection", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "crop")
        }
      }
      Button {
        ScreenshotCapture.shared.captureMainDisplay()
      } label: {
        Label {
          Text("Screenshot", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "display")
        }
      }
      Button {
        ScreenshotCapture.shared.captureSelection(pinToScreen: true)
      } label: {
        Label {
          Text("PinScreenshot", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "pin")
        }
      }
      Divider()
      Button {
        ScreenshotCapture.shared.pinClipboardImage()
      } label: {
        Label {
          Text("PinClipboardImage", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "photo.on.rectangle")
        }
      }
      Button {
        ScreenshotCapture.shared.turnOffPinnedClickThrough()
      } label: {
        Label {
          Text("PinnedClickThroughOff", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "cursorarrow.rays")
        }
      }
      .disabled(ScreenshotCapture.shared.pinnedImages.clickThroughCount == 0)
    } label: {
      if compact {
        Image(systemName: "viewfinder")
          .accessibilityLabel(Text("ScreenshotMenu", tableName: "GeneralSettings"))
      } else {
        Label {
          Text("ScreenshotMenu", tableName: "GeneralSettings")
        } icon: {
          Image(systemName: "viewfinder")
        }
      }
    }
    .screenshotMenuStyle()
    .fixedSize()
    .help(Text("ScreenshotSelectionHint", tableName: "GeneralSettings"))
    .excludeFromWindowMovableByBackground()
  }

  @ViewBuilder
  private var itemActions: some View {
    if !appState.navigator.selection.isEmpty {
      if selectedImageItem != nil {
        ToolbarButton {
          guard let selectedImageText else { return }
          Clipboard.shared.copyRecognizedText(selectedImageText)
        } label: {
          Image(systemName: "text.viewfinder")
        }
        .shortcutKeyHelp(key: "CopyExtractedText", tableName: "PreviewItemView")
        .disabled(selectedImageText == nil)
      }

      ToolbarButton {
        withAnimation {
          appState.togglePin()
        }
      } label: {
        if (appState.navigator.selection.items.allSatisfy { $0.isPinned }) {
          Image(systemName: "pin.slash.fill")
        } else {
          Image(systemName: "pin")
        }
      }
      .shortcutKeyHelp(
        name: .pin,
        key: shouldUnpin ? "UnpinKey" : "PinKey",
        tableName: "PreviewItemView",
        replacementKey: "pinKey"
      )
      .disabled(pinActionDisabled)

      ToolbarButton {
        appState.isEditingItem = true
        editingItem = editableItem
      } label: {
        Image(systemName: "pencil.and.list.clipboard")
      }
      .shortcutKeyHelp(key: "EditItem", tableName: "PreviewItemView")
      .disabled(!editItemEnabled)
      .accessibilityIdentifier("edit-item")

      ToolbarButton {
        appState.deleteSelection()
      } label: {
        Image(systemName: "trash")
      }
      .shortcutKeyHelp(
        name: .delete,
        key: "DeleteKey",
        tableName: "PreviewItemView",
        replacementKey: "deleteKey"
      )
      .accessibilityIdentifier("delete-item")
    }

    if appState.navigator.pasteStackSelected {
      ToolbarButton {
        appState.removePasteStack()
      } label: {
        Image(systemName: "stop")
      }
      .accessibilityLabel(Text("toolbar_remove_paste_stack_action"))
    }
  }

  private func finishEditingPinnedItem() {
    editingItem = nil
    appState.isEditingItem = false
  }
}

private extension View {
  @ViewBuilder
  func screenshotMenuStyle() -> some View {
    if #available(macOS 26.0, *) {
      menuStyle(.button).buttonStyle(.glass)
    } else {
      menuStyle(.borderlessButton)
    }
  }
}
