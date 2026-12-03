import Defaults
import SwiftUI

private struct PasteStackId: Hashable {
  var pasteStackId: UUID
  var itemId: UUID

  static func == (lhs: PasteStackId, rhs: PasteStackId) -> Bool {
    return lhs.pasteStackId == rhs.pasteStackId && lhs.itemId == rhs.itemId
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(pasteStackId)
    hasher.combine(itemId)
  }
}

struct PasteStackItemView: View {
  private struct ThumbnailRequest: Hashable {
    let itemID: UUID
    let showsImage: Bool
    let height: Double
  }

  var stack: PasteStack
  var item: HistoryItemDecorator
  var index: Int?
  var isSelected: Bool

  @Default(.showHexColorSwatch) private var showHexColorSwatch
  @Default(.imageMaxHeight) private var imageMaxHeight
  @State private var displayedThumbnail: NSImage?

  private var colorSwatchImage: NSImage? {
    guard showHexColorSwatch else { return nil }
    return ColorImage.from(item.title)
  }

  var body: some View {
    ListItemView(
      id: PasteStackId(pasteStackId: stack.id, itemId: item.id),
      selectionId: stack.id,
      appIcon: item.applicationImage,
      image: displayedThumbnail,
      accessoryImage: displayedThumbnail != nil ? nil : colorSwatchImage,
      attributedTitle: item.attributedTitle,
      shortcuts: [],
      isSelected: isSelected,
      selectionIndex: index,
      selectionAppearance: .none,
      accessibilityLabel: item.title
    ) {
      Text(verbatim: item.title)
    }
    .task(id: ThumbnailRequest(itemID: item.id, showsImage: index != nil, height: Double(imageMaxHeight))) {
      displayedThumbnail = nil
      guard index != nil else { return }
      let image = await item.asyncGetThumbnailImage()
      guard !Task.isCancelled else { return }
      displayedThumbnail = image
    }
    .onDisappear { displayedThumbnail = nil }
  }
}
