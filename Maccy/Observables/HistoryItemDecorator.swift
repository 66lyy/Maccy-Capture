import AppKit.NSWorkspace
import Defaults
import Foundation
import ImageIO
import Observation
import Sauce
import UniformTypeIdentifiers

@Observable
class HistoryItemDecorator: Identifiable, Hashable, HasVisibility {
  private static let previewMaxParagraphSize = 10_000

  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  static var previewImageSize: NSSize { NSScreen.forPopup?.visibleFrame.size ?? NSSize(width: 2048, height: 1536) }
  static var thumbnailImageSize: NSSize { NSSize(width: 340, height: Defaults[.imageMaxHeight]) }

  let id = UUID()

  var title: String = ""
  var attributedTitle: AttributedString?

  var isVisible: Bool = true
  var selectionIndex: Int = -1
  var isSelected: Bool {
    return selectionIndex != -1
  }
  var shortcuts: [KeyShortcut] = []

  var application: String? {
    if item.universalClipboard {
      return "iCloud"
    }

    guard let bundle = item.application,
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    else {
      return nil
    }

    return url.deletingPathExtension().lastPathComponent
  }

  var hasImage: Bool { item.textRecognitionInput != nil }
  var hasFileURLs: Bool { !item.fileURLs.isEmpty }
  var hasPlainText: Bool { item.text != nil }
  var hasRichText: Bool { item.rtfData != nil || item.htmlData != nil }

  var previewImageGenerationTask: Task<NSImage?, Never>?
  var thumbnailImageGenerationTask: Task<NSImage?, Never>?
  var previewImage: NSImage?
  private(set) var imagePixelSize: NSSize?
  private(set) var imageSize: String?
  @ObservationIgnored private let imageCache: HistoryImageCache
  @ObservationIgnored private var imageGeneration = UUID()
  @ObservationIgnored private var thumbnailGeneration = UUID()
  @ObservationIgnored private var previewGeneration = UUID()
  @ObservationIgnored private var thumbnailBounds: NSSize?
  @ObservationIgnored private var thumbnailRequests: Set<UUID> = []
  private(set) var cachedPreviewText: SizedString?
  private(set) var textPreviewID = UUID()

  func invalidateTextPreview() {
    cachedPreviewText = nil
    textPreviewID = UUID()
  }

  var previewText: SizedString {
    if let cachedPreviewText { return cachedPreviewText }
    let generation = textPreviewID
    let text = withObservationTracking {
      SizedString(item.previewableText, maxParagraphBytes: Self.previewMaxParagraphSize)
    } onChange: { [weak self] in
      DispatchQueue.main.async { [weak self] in
        guard self?.textPreviewID == generation else { return }
        self?.invalidateTextPreview()
      }
    }
    cachedPreviewText = text
    return text
  }
  var thumbnailImage: NSImage?
  var applicationImage: ApplicationImage

  // 10k characters seems to be more than enough on large displays
  var text: String { previewText.string.shortened(to: 10_000) }

  var isPinned: Bool { item.pin != nil }
  var isUnpinned: Bool { item.pin == nil }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }

  private(set) var item: HistoryItem

  var multiSelectionIndex: Int? {
    guard selectionIndex >= 0, AppState.shared.navigator.isMultiSelectInProgress else {
      return nil
    }
    return selectionIndex
  }

  // Describe the complete item independently of its potentially truncated visual content.
  var accessibilityLabel: String {
    var parts: [String] = []
    if hasImage, let size = imagePixelSize {
      parts.append(
        String(
          format: NSLocalizedString("history_item_image_accessibility_label_no_app", comment: ""),
          Int(size.width),
          Int(size.height)
        )
      )
    } else if hasImage {
      parts.append(NSLocalizedString("history_item_image_accessibility_generic", comment: ""))
    } else {
      parts.append(title)
    }
    if let application = application {
      parts.append(application)
    }
    if isPinned {
      parts.append(NSLocalizedString("history_item_pinned_accessibility_value", comment: ""))
    }
    if let index = multiSelectionIndex {
      parts.append(
        String(
          format: NSLocalizedString("history_item_selected_accessibility_value", comment: ""),
          index + 1,
          AppState.shared.navigator.selection.count
        )
      )
    }
    return parts.joined(separator: ", ")
  }

  init(_ item: HistoryItem, shortcuts: [KeyShortcut] = [], imageCache: HistoryImageCache = .shared) {
    self.item = item
    self.imageCache = imageCache
    self.shortcuts = shortcuts
    self.title = item.title
    self.applicationImage = ApplicationImageCache.shared.getImage(item: item)

    synchronizeItemPin()
    synchronizeItemTitle()
  }

  isolated deinit {
    thumbnailImageGenerationTask?.cancel()
    previewImageGenerationTask?.cancel()
    imageCache.remove(ownerID: id)
  }

  @MainActor
  func ensureThumbnailImage() {
    let bounds = Self.thumbnailImageSize
    if let thumbnailBounds, thumbnailBounds != bounds {
      cancelThumbnailImage()
      imageCache.remove(self, kind: .thumbnail)
      thumbnailImage = nil
    }
    thumbnailBounds = bounds
    if thumbnailImage != nil { imageCache.touch(self, kind: .thumbnail); return }
    guard thumbnailImageGenerationTask == nil else { return }
    thumbnailImageGenerationTask = generateImage(kind: .thumbnail, bounds: bounds)
  }

  @MainActor
  func ensurePreviewImage() {
    if previewImage != nil { imageCache.touch(self, kind: .preview); return }
    guard previewImageGenerationTask == nil else { return }
    previewImageGenerationTask = generateImage(kind: .preview, bounds: Self.previewImageSize)
  }

  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    guard !Task.isCancelled else { return nil }
    if let image = previewImage {
      imageCache.touch(self, kind: .preview)
      return image
    }
    ensurePreviewImage()
    return await previewImageGenerationTask?.value
  }

  @MainActor
  func asyncGetThumbnailImage() async -> NSImage? {
    guard !Task.isCancelled else { return nil }
    ensureThumbnailImage()
    if let image = thumbnailImage { return image }
    let request = UUID()
    thumbnailRequests.insert(request)
    defer { thumbnailRequests.remove(request) }
    let generation = thumbnailGeneration
    let task = thumbnailImageGenerationTask
    let image = await withTaskCancellationHandler {
      await task?.value
    } onCancel: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.thumbnailRequests.remove(request)
        if self.thumbnailRequests.isEmpty, self.thumbnailGeneration == generation { self.cancelThumbnailImage() }
      }
    }
    return Task.isCancelled ? nil : image
  }

  @MainActor
  func cleanupImages() {
    imageGeneration = UUID()
    cancelThumbnailImage()
    cancelPreviewImage()
    imageCache.remove(self)
    thumbnailImage = nil
    previewImage = nil
  }

  func cancelThumbnailImage() {
    thumbnailGeneration = UUID()
    thumbnailImageGenerationTask?.cancel()
    thumbnailImageGenerationTask = nil
    thumbnailRequests.removeAll()
  }

  func cancelPreviewImage() {
    previewGeneration = UUID()
    previewImageGenerationTask?.cancel()
    previewImageGenerationTask = nil
  }

  private func generateImage(kind: HistoryImageCache.Kind, bounds: NSSize) -> Task<NSImage?, Never>? {
    guard let input = item.textRecognitionInput else { return nil }
    let generation = imageGeneration
    let thumbnailGeneration = self.thumbnailGeneration
    let previewGeneration = self.previewGeneration
    let pixelScale = NSScreen.forPopup?.backingScaleFactor ?? 1
    return Task { [weak self] in
      let worker = Task.detached(priority: .utility) {
        await HistoryImagePipeline.shared.decode(input, bounds: bounds, pixelScale: pixelScale)
      }
      let result = await withTaskCancellationHandler {
        await worker.value
      } onCancel: { worker.cancel() }
      guard let self, generation == imageGeneration,
            kind != .thumbnail || thumbnailGeneration == self.thumbnailGeneration,
            kind != .preview || previewGeneration == self.previewGeneration else { return nil }
      defer {
        switch kind {
        case .thumbnail: thumbnailImageGenerationTask = nil
        case .preview: previewImageGenerationTask = nil
        }
      }
      guard !Task.isCancelled, let result else { return nil }
      return install(result, kind: kind)
    }
  }

  private func install(_ result: HistoryImageDecoder.Result, kind: HistoryImageCache.Kind) -> NSImage? {
    imagePixelSize = result.pixelSize
    imageSize = ByteCountFormatter.string(fromByteCount: Int64(result.byteCount), countStyle: .file)
    let image: NSImage?
    if let animated = result.animatedData {
      image = NSImage(data: animated)
      image?.size = result.size
    } else {
      image = result.raster.map { NSImage(cgImage: $0, size: result.size) }
    }
    guard let image else { return nil }
    if imageCache.admit(self, kind: kind, cost: result.cost) {
      switch kind {
      case .thumbnail: thumbnailImage = image
      case .preview: previewImage = image
      }
    }
    return image
  }

  fileprivate func evictImage(_ kind: HistoryImageCache.Kind) {
    switch kind {
    case .thumbnail: thumbnailImage = nil
    case .preview: previewImage = nil
    }
  }

  @MainActor
  func sizeImages() {
    guard let input = item.textRecognitionInput else { return }
    thumbnailBounds = Self.thumbnailImageSize
    let pixelScale = NSScreen.forPopup?.backingScaleFactor ?? 1
    if let result = HistoryImageDecoder.decode(input, bounds: Self.previewImageSize, pixelScale: pixelScale) {
      _ = install(result, kind: .preview)
    }
    if let result = HistoryImageDecoder.decode(input, bounds: Self.thumbnailImageSize, pixelScale: pixelScale) {
      _ = install(result, kind: .thumbnail)
    }
  }

  func highlight(_ query: String, _ ranges: [Range<String.Index>]) {
    guard !query.isEmpty, !title.isEmpty else {
      attributedTitle = nil
      return
    }

    var attributedString = AttributedString(title.shortened(to: 500))
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch Defaults[.highlightMatch] {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          attributedString[lowerBound..<upperBound].font = .italic(.body)()
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        default:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }

    attributedTitle = attributedString
  }

  private func synchronizeItemPin() {
    _ = withObservationTracking {
      item.pin
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.item.modelContext != nil, !self.item.isDeleted else { return }
        if let pin = self.item.pin {
          self.shortcuts = KeyShortcut.create(character: pin)
        }
        // History assigns numeric shortcuts when unpinning. Preserve them when
        // this observation callback runs after the history has been updated.
        self.synchronizeItemPin()
      }
    }
  }

  private func synchronizeItemTitle() {
    _ = withObservationTracking {
      item.title
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.item.modelContext != nil, !self.item.isDeleted else { return }
        self.title = self.item.title
        self.synchronizeItemTitle()
      }
    }
  }

}

private actor HistoryImagePipeline {
  static let shared = HistoryImagePipeline()

  func decode(_ input: HistoryOCRCoordinator.Input, bounds: NSSize, pixelScale: CGFloat) -> HistoryImageDecoder.Result? {
    autoreleasepool {
      HistoryImageDecoder.decode(input, bounds: bounds, pixelScale: pixelScale)
    }
  }
}

@MainActor
@Observable
final class HistoryImageCache {
  enum Kind: Hashable { case thumbnail, preview }

  private struct Key: Hashable {
    let owner: UUID
    let kind: Kind
  }

  private struct Entry {
    weak var owner: HistoryItemDecorator?
    let cost: Int
    var access: UInt64
  }

  static let shared = HistoryImageCache(followsPreferences: true)
  static let limitOptions = [0, 16, 32, 64, 128, 256]
  private(set) var maximumCost: Int
  private(set) var totalCost = 0
  @ObservationIgnored private var entries: [Key: Entry] = [:]
  @ObservationIgnored private var clock: UInt64 = 0
  @ObservationIgnored private var preferencesTask: Task<Void, Never>?

  init(maximumCost: Int = 64 * 1_048_576, followsPreferences: Bool = false) {
    self.maximumCost = followsPreferences ? Self.byteLimit(Defaults[.historyImageCacheLimit]) : max(0, maximumCost)
    if followsPreferences {
      preferencesTask = Task { @MainActor [weak self] in
        for await limit in Defaults.updates(.historyImageCacheLimit) {
          guard !Task.isCancelled else { return }
          self?.setMaximumCost(Self.byteLimit(limit))
        }
      }
    }
  }

  isolated deinit {
    preferencesTask?.cancel()
  }

  static func byteLimit(_ mebibytes: Int) -> Int {
    min(256, max(0, mebibytes)) * 1_048_576
  }

  func setMaximumCost(_ cost: Int) {
    maximumCost = max(0, cost)
    trim(to: maximumCost)
  }

  func removeAll() {
    let removed = entries
    entries.removeAll()
    totalCost = 0
    for (key, entry) in removed {
      entry.owner?.evictImage(key.kind)
    }
  }

  func touch(_ owner: HistoryItemDecorator, kind: Kind) {
    clock &+= 1
    entries[Key(owner: owner.id, kind: kind)]?.access = clock
  }

  func admit(_ owner: HistoryItemDecorator, kind: Kind, cost: Int) -> Bool {
    let key = Key(owner: owner.id, kind: kind)
    for dead in entries.keys.filter({ entries[$0]?.owner == nil }) {
      totalCost -= entries.removeValue(forKey: dead)?.cost ?? 0
    }
    if let previous = entries.removeValue(forKey: key) {
      totalCost -= previous.cost
      owner.evictImage(kind)
    }
    guard cost > 0, cost <= maximumCost else { return false }
    trim(to: maximumCost - cost)
    clock &+= 1
    entries[key] = Entry(owner: owner, cost: cost, access: clock)
    totalCost += cost
    return true
  }

  func remove(_ owner: HistoryItemDecorator) {
    remove(ownerID: owner.id)
  }

  func remove(ownerID: UUID) {
    for kind in [Kind.thumbnail, .preview] {
      totalCost -= entries.removeValue(forKey: Key(owner: ownerID, kind: kind))?.cost ?? 0
    }
  }

  func remove(_ owner: HistoryItemDecorator, kind: Kind) {
    totalCost -= entries.removeValue(forKey: Key(owner: owner.id, kind: kind))?.cost ?? 0
  }

  private func trim(to cost: Int) {
    while totalCost > cost, let oldest = entries.min(by: { $0.value.access < $1.value.access }) {
      entries.removeValue(forKey: oldest.key)
      totalCost -= oldest.value.cost
      oldest.value.owner?.evictImage(oldest.key.kind)
    }
  }
}

nonisolated enum HistoryImageDecoder {
  private static let maximumRasterPixels = 4 * 1_048_576
  private static let maximumAnimationCost = 8 * 1_048_576
  private static let maximumAnimationFrames = 120

  struct Result: Sendable {
    let raster: CGImage?
    let animatedData: Data?
    let pixelSize: NSSize
    let size: NSSize
    let byteCount: Int
    let cost: Int
  }

  static func decode(_ input: HistoryOCRCoordinator.Input, bounds: NSSize, pixelScale: CGFloat) -> Result? {
    guard !Task.isCancelled, bounds.width > 0, bounds.height > 0,
          bounds.width.isFinite, bounds.height.isFinite, pixelScale.isFinite, pixelScale > 0,
          let data = input.data ?? input.fileURL?.localClipboardFileData(),
          !Task.isCancelled,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= Int.max / 4 / height else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let pixelSize = NSSize(width: swapsAxes ? height : width, height: swapsAxes ? width : height)
    let dpiWidth = (properties[kCGImagePropertyDPIWidth] as? CGFloat).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 72
    let dpiHeight = (properties[kCGImagePropertyDPIHeight] as? CGFloat).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? 72
    let logicalSize = NSSize(width: pixelSize.width * 72 / (swapsAxes ? dpiHeight : dpiWidth),
                             height: pixelSize.height * 72 / (swapsAxes ? dpiWidth : dpiHeight))
    guard logicalSize.width.isFinite, logicalSize.height.isFinite,
          logicalSize.width > 0, logicalSize.height > 0 else { return nil }
    let scale = min(1, bounds.width / logicalSize.width, bounds.height / logicalSize.height)
    let size = NSSize(width: logicalSize.width * scale, height: logicalSize.height * scale)
    if CGImageSourceGetType(source) == UTType.gif.identifier as CFString, CGImageSourceGetCount(source) > 1 {
      let frames = CGImageSourceGetCount(source)
      let rasterCost = width * height * 4
      let estimate = rasterCost.multipliedReportingOverflow(by: frames)
      let total = estimate.partialValue.addingReportingOverflow(data.count)
      if !estimate.overflow, !total.overflow, total.partialValue <= maximumAnimationCost,
         frames <= maximumAnimationFrames {
        return Result(raster: nil, animatedData: data, pixelSize: pixelSize, size: size, byteCount: data.count,
                      cost: total.partialValue)
      }
    }
    let desired = min(1, size.width * pixelScale / pixelSize.width, size.height * pixelScale / pixelSize.height)
    let budgetScale = sqrt(CGFloat(maximumRasterPixels) / (CGFloat(width) * CGFloat(height)))
    let decodeScale = min(desired, budgetScale)
    guard !Task.isCancelled,
          let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(floor(CGFloat(max(width, height)) * decodeScale)))
          ] as CFDictionary), !Task.isCancelled else { return nil }
    return Result(raster: raster, animatedData: nil, pixelSize: pixelSize, size: size, byteCount: data.count,
                  cost: raster.bytesPerRow * raster.height)
  }
}
