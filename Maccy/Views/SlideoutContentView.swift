import SwiftUI

struct SlideoutContentView: View {
  @Environment(AppState.self) var appState

  var body: some View {
    VStack(alignment: .leading) {
      ToolbarView()
        .layoutPriority(1)

      Group {
        if let item = appState.navigator.leadHistoryItem {
          PreviewItemView(item: item)
        } else if let pasteStack = appState.history.pasteStack,
          appState.navigator.pasteStackSelected {
          PasteStackPreviewView(pasteStack: pasteStack)
        } else {
          EmptyView()
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }
    .padding(.horizontal)
    .padding(.bottom)
    .padding(.top, Popup.verticalPadding)
  }

}
