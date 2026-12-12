import AppKit
import Testing
import Defaults
import ImageIO
import UniformTypeIdentifiers
@testable import Maccy

extension SharedStateTests {
  @MainActor
  final class HistoryItemDecoratorTests {
    nonisolated private static func isMainThread() -> Bool { Thread.isMainThread }

    let savedHighlightMatch = Defaults[.highlightMatch]
    let savedImageMaxHeight = Defaults[.imageMaxHeight]

    let firstCopiedAt = Date(timeIntervalSince1970: 1_594_384_294)
    var lastCopiedAt: Date { firstCopiedAt.addingTimeInterval(600) }

    init() {
      Defaults[.highlightMatch] = .bold
      Defaults[.imageMaxHeight] = 40
    }

    deinit {
      Defaults[.imageMaxHeight] = savedImageMaxHeight
      Defaults[.highlightMatch] = savedHighlightMatch
    }

    @Test("String")
    func string() {
      let title = "foo"
      let itemDecorator = historyItemDecorator(title)
      #expect(itemDecorator.title == title)
      #expect(itemDecorator.previewImage == nil)
      #expect(itemDecorator.thumbnailImage == nil)
    }

    @Test("RTF")
    func rtf() {
      let rtf = NSAttributedString(string: "foo").rtf(
        from: NSRange(0...2),
        documentAttributes: [:]
      )
      let itemDecorator = historyItemDecorator(rtf, .rtf)
      #expect(itemDecorator.cachedPreviewText == nil)
      #expect(itemDecorator.hasRichText)
      #expect(itemDecorator.previewText.string == "foo")
      #expect(itemDecorator.title == "foo")
      #expect(itemDecorator.previewImage == nil)
      #expect(itemDecorator.thumbnailImage == nil)
    }

    @Test("HTML")
    func html() {
      let html = "<a href='#'>foo</a>".data(using: .utf8)
      let itemDecorator = historyItemDecorator(html, .html)
      #expect(itemDecorator.cachedPreviewText == nil)
      #expect(itemDecorator.hasRichText)
      #expect(itemDecorator.previewText.string == "foo")
      #expect(itemDecorator.title == "foo")
      #expect(itemDecorator.previewImage == nil)
      #expect(itemDecorator.thumbnailImage == nil)
    }

    @Test("Preview text is lazy, cached and invalidated without eagerly rebuilding")
    func lazyPreviewText() async {
      let decorator = historyItemDecorator("first")
      #expect(decorator.cachedPreviewText == nil)
      #expect(decorator.previewText.string == "first")
      #expect(decorator.cachedPreviewText?.string == "first")
      #expect(decorator.previewText.string == "first")
      let generation = decorator.textPreviewID
      decorator.item.contents[0].value = Data("second".utf8)
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      #expect(decorator.cachedPreviewText == nil)
      #expect(decorator.textPreviewID != generation)
      #expect(decorator.previewText.string == "second")
    }

    @Test("Empty previews lazily follow fallback title changes")
    func lazyEmptyPreviewText() async {
      let decorator = historyItemDecorator(nil)
      #expect(decorator.cachedPreviewText == nil)
      #expect(decorator.previewText.string.isEmpty)
      decorator.item.title = "Recognized text"
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      #expect(decorator.cachedPreviewText == nil)
      #expect(decorator.previewText.string == "Recognized text")
    }

    @Test("Search reads titles without materializing preview text")
    func searchDoesNotBuildPreviewText() {
      let savedSearchMode = Defaults[.searchMode]
      defer { Defaults[.searchMode] = savedSearchMode }
      let decorator = historyItemDecorator("foo")
      decorator.item.contents[0].value = Data("unrelated preview".utf8)
      for mode in Search.Mode.allCases {
        Defaults[.searchMode] = mode
        #expect(Search().search(string: "foo", within: [decorator]).first?.object === decorator)
        #expect(decorator.cachedPreviewText == nil)
      }
    }

    @Test("Image")
    func image() throws {
      let image = try #require(NSImage(named: "StatusBarMenuImage"))
      let itemDecorator = historyItemDecorator(image)
      itemDecorator.sizeImages()
      #expect(itemDecorator.title == "")
      #expect(try #require(itemDecorator.previewImage).size == image.size)
      #expect(try #require(itemDecorator.thumbnailImage).size == image.size)
    }

    // We also need to add test for image with width bigger than max width.
    @Test("Image with height bigger than max height")
    func imageWithHeightBiggerThanMaxHeight() throws {
      let image = try #require(NSImage(named: "NSApplicationIcon"))
      let itemDecorator = historyItemDecorator(image)
      itemDecorator.sizeImages()
      #expect(try #require(itemDecorator.thumbnailImage).size == NSSize(width: 40, height: 40))
    }

    @Test("Static image previews downsample every supported format without retaining the original raster",
          arguments: [UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier])
    func boundedStaticPreviews(identifier: String) async throws {
      let data = try syntheticImage(width: 1200, height: 800, identifier: identifier)
      let result = await Task.detached {
        let decoded = HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                                bounds: NSSize(width: 120, height: 80), pixelScale: 2)
        return (decoded, Self.isMainThread())
      }.value
      #expect(!result.1)
      let decoded = try #require(result.0)
      let raster = try #require(decoded.raster)
      #expect(raster.width <= 240 && raster.height <= 160)
      #expect(decoded.animatedData == nil)
      #expect(decoded.pixelSize == NSSize(width: 1200, height: 800))
      #expect(decoded.cost == raster.bytesPerRow * raster.height)
      #expect(decoded.byteCount == data.count)
    }

    @Test("Clearing image tasks permits regeneration and rejects stale in-flight results")
    func regenerateImages() async throws {
      let data = try syntheticImage(width: 160, height: 80)
      let decorator = historyItemDecorator(data, .png)
      decorator.ensureThumbnailImage()
      decorator.ensurePreviewImage()
      let abandonedThumbnail = decorator.thumbnailImageGenerationTask
      let abandonedPreview = decorator.previewImageGenerationTask
      decorator.cleanupImages()
      #expect(decorator.thumbnailImageGenerationTask == nil)
      #expect(decorator.previewImageGenerationTask == nil)
      #expect(await abandonedThumbnail?.value == nil)
      #expect(await abandonedPreview?.value == nil)
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      #expect(await decorator.asyncGetPreviewImage() != nil)
      #expect(decorator.thumbnailImageGenerationTask == nil)
      #expect(decorator.previewImageGenerationTask == nil)
      #expect(decorator.imagePixelSize == NSSize(width: 160, height: 80))
      decorator.cleanupImages()
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      #expect(await decorator.asyncGetPreviewImage() != nil)
    }

    @Test("Thumbnail dimensions follow changed preferences without retaining completed tasks")
    func changedThumbnailSize() async throws {
      let decorator = historyItemDecorator(try syntheticImage(width: 160, height: 80), .png)
      let original = try #require(await decorator.asyncGetThumbnailImage())
      let preview = try #require(await decorator.asyncGetPreviewImage())
      #expect(original.size.height == 40)
      Defaults[.imageMaxHeight] = 20
      let resized = try #require(await decorator.asyncGetThumbnailImage())
      #expect(resized.size.height == 20)
      #expect(decorator.thumbnailImageGenerationTask == nil)
      #expect(decorator.previewImage === preview)
    }

    @Test("Cancelling the last thumbnail request cancels its decoder and permits regeneration")
    func cancelLastThumbnailRequest() async throws {
      let decorator = historyItemDecorator(try syntheticImage(width: 80, height: 40), .png)
      let (signals, continuation) = AsyncStream<Void>.makeStream()
      defer { continuation.finish(); decorator.cleanupImages() }
      let worker = Task<NSImage?, Never> { @MainActor in
        for await _ in signals { return NSImage(size: NSSize(width: 80, height: 40)) }
        return nil
      }
      decorator.thumbnailImageGenerationTask = worker
      var started = false
      let request = Task { @MainActor in
        started = true
        return await decorator.asyncGetThumbnailImage()
      }
      let startDeadline = ContinuousClock.now + .seconds(2)
      while !started && ContinuousClock.now < startDeadline { await Task.yield() }
      try #require(started)
      request.cancel()
      let cancelDeadline = ContinuousClock.now + .seconds(2)
      while !worker.isCancelled && ContinuousClock.now < cancelDeadline { await Task.yield() }
      #expect(worker.isCancelled)
      #expect(decorator.thumbnailImageGenerationTask == nil)
      continuation.finish()
      #expect(await request.value == nil)
      #expect(await decorator.asyncGetThumbnailImage() != nil)
    }

    @Test("Cancelling one thumbnail consumer preserves another consumer's decoder")
    func cancelSharedThumbnailRequest() async throws {
      let decorator = historyItemDecorator(try syntheticImage(width: 80, height: 40), .png)
      let (signals, continuation) = AsyncStream<Void>.makeStream()
      defer { continuation.finish(); decorator.cleanupImages() }
      let worker = Task<NSImage?, Never> { @MainActor in
        for await _ in signals { return NSImage(size: NSSize(width: 80, height: 40)) }
        return nil
      }
      decorator.thumbnailImageGenerationTask = worker
      var started = 0
      let first = Task { @MainActor in
        started += 1
        return await decorator.asyncGetThumbnailImage()
      }
      let second = Task { @MainActor in
        started += 1
        return await decorator.asyncGetThumbnailImage()
      }
      let deadline = ContinuousClock.now + .seconds(2)
      while started < 2 && ContinuousClock.now < deadline { await Task.yield() }
      try #require(started == 2)
      first.cancel()
      try await Task.sleep(for: .milliseconds(50))
      #expect(!worker.isCancelled)
      #expect(decorator.thumbnailImageGenerationTask != nil)
      continuation.yield(())
      #expect(await first.value == nil)
      #expect(await second.value != nil)
    }

    @Test("Image cache evicts least recent owners while keeping visible image references usable")
    func boundedImageCache() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 80 * 40 * 4 + 4096)
      let first = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      let second = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      let visible = try #require(await first.asyncGetThumbnailImage())
      #expect(first.thumbnailImage != nil)
      #expect(await second.asyncGetThumbnailImage() != nil)
      #expect(first.thumbnailImage == nil)
      #expect(second.thumbnailImage != nil)
      #expect(visible.size == NSSize(width: 80, height: 40))
      #expect(cache.totalCost <= cache.maximumCost)
      #expect(await first.asyncGetThumbnailImage() != nil)
      #expect(second.thumbnailImage == nil)
      first.cleanupImages()
      second.cleanupImages()
      #expect(cache.totalCost == 0)
    }

    @Test("The image cache does not retain history owners")
    func imageCacheDoesNotRetainOwner() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 32_768)
      weak var released: HistoryItemDecorator?
      var decorator: HistoryItemDecorator? = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      released = decorator
      #expect(await decorator?.asyncGetThumbnailImage() != nil)
      decorator = nil
      #expect(released == nil)
      #expect(cache.totalCost == 0)
      let replacement = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      #expect(await replacement.asyncGetThumbnailImage() != nil)
      #expect(cache.totalCost <= cache.maximumCost)
    }

    @Test("Rejecting an oversized replacement also releases the previous cached image")
    func rejectImageCacheReplacement() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 32_768)
      let decorator = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      #expect(!cache.admit(decorator, kind: .thumbnail, cost: Int.max))
      #expect(decorator.thumbnailImage == nil)
      #expect(cache.totalCost == 0)
    }

    @Test("Lowering the cache budget immediately evicts least recently used images")
    func reducingImageCacheBudget() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 1_048_576)
      let first = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      let second = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      let visible = try #require(await first.asyncGetThumbnailImage())
      let singleImageCost = cache.totalCost
      #expect(await second.asyncGetThumbnailImage() != nil)
      #expect(cache.totalCost == singleImageCost * 2)
      #expect(await first.asyncGetThumbnailImage() === visible)
      cache.setMaximumCost(singleImageCost)
      #expect(first.thumbnailImage === visible)
      #expect(second.thumbnailImage == nil)
      #expect(cache.totalCost == singleImageCost)
      cache.setMaximumCost(0)
      #expect(first.thumbnailImage == nil)
      #expect(cache.totalCost == 0)
      #expect(visible.size == NSSize(width: 80, height: 40))
      #expect(first.item.imageData == data)
      #expect(second.item.imageData == data)
      cache.setMaximumCost(singleImageCost)
      #expect(await second.asyncGetThumbnailImage() != nil)
      #expect(second.thumbnailImage != nil)
    }

    @Test("Clearing image cache releases both kinds without changing the limit or original data")
    func clearImageCache() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 1_048_576)
      let decorator = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      #expect(await decorator.asyncGetPreviewImage() != nil)
      #expect(cache.totalCost > 0)
      cache.removeAll()
      #expect(cache.totalCost == 0)
      #expect(cache.maximumCost == 1_048_576)
      #expect(decorator.thumbnailImage == nil)
      #expect(decorator.previewImage == nil)
      #expect(decorator.item.imageData == data)
      cache.removeAll()
      decorator.cleanupImages()
      #expect(cache.totalCost == 0)
      #expect(await decorator.asyncGetPreviewImage() != nil)
    }

    @Test("Image cache preferences apply at startup and while running")
    func liveImageCachePreference() async throws {
      try #require(AppDelegate.isTesting)
      let saved = Defaults[.historyImageCacheLimit]
      defer { Defaults[.historyImageCacheLimit] = saved }
      Defaults[.historyImageCacheLimit] = 16
      let cache = HistoryImageCache(followsPreferences: true)
      #expect(cache.maximumCost == 16 * 1_048_576)
      let data = try syntheticImage(width: 80, height: 40)
      let decorator = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      for limit in [0, 128, 32] {
        Defaults[.historyImageCacheLimit] = limit
        let deadline = ContinuousClock.now + .seconds(2)
        while cache.maximumCost != limit * 1_048_576 && ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(10))
        }
        #expect(cache.maximumCost == limit * 1_048_576)
        #expect(cache.totalCost == 0)
        #expect(decorator.thumbnailImage == nil)
      }
      #expect(await decorator.asyncGetThumbnailImage() != nil)
      #expect(decorator.thumbnailImage != nil)
    }

    @Test("The preferences observer does not retain its cache")
    func imageCacheObserverLifetime() async {
      weak var released: HistoryImageCache?
      var cache: HistoryImageCache? = HistoryImageCache(followsPreferences: true)
      released = cache
      await Task.yield()
      cache = nil
      #expect(released == nil)
    }

    @Test("Corrupted cache preferences cannot overflow the byte budget", arguments: [
      (Int.min, 0), (-1, 0), (0, 0), (64, 64 * 1_048_576), (Int.max, 256 * 1_048_576)
    ])
    func imageCacheLimitBounds(input: Int, expected: Int) {
      #expect(HistoryImageCache.byteLimit(input) == expected)
    }

    @Test("Oversized preview targets are capped by the raster pixel budget")
    func previewPixelBudget() async throws {
      let data = try syntheticImage(width: 2400, height: 2400)
      let decoded = await Task.detached {
        HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                   bounds: NSSize(width: 10_000, height: 10_000), pixelScale: 2)
      }.value
      let raster = try #require(decoded?.raster)
      #expect(raster.width * raster.height <= 4 * 1_048_576)
    }

    @Test("Very long images preserve their aspect ratio when downsampled")
    func longImageAspectRatio() async throws {
      let data = try syntheticImage(width: 400, height: 20_000)
      let decoded = await Task.detached {
        HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                   bounds: NSSize(width: 1200, height: 800), pixelScale: 2)
      }.value
      let result = try #require(decoded)
      let raster = try #require(result.raster)
      #expect(result.pixelSize == NSSize(width: 400, height: 20_000))
      #expect(result.size == NSSize(width: 16, height: 800))
      #expect(raster.width == 32)
      #expect(raster.height == 1600)
    }

    @Test("Cancellation prevents queued image decoding")
    func cancelledImageDecode() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let worker = Task.detached { () -> HistoryImageDecoder.Result? in
        do { try await Task.sleep(for: .seconds(60)) } catch {}
        return HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                          bounds: NSSize(width: 80, height: 40), pixelScale: 1)
      }
      worker.cancel()
      #expect(await worker.value == nil)
    }

    @Test("A zero cache budget does not prevent the selected image from being delivered")
    func uncachedImageDelivery() async throws {
      let data = try syntheticImage(width: 80, height: 40)
      let cache = HistoryImageCache(maximumCost: 0)
      let decorator = HistoryItemDecorator(historyItemDecorator(data, .png).item, imageCache: cache)
      #expect(await decorator.asyncGetPreviewImage() != nil)
      #expect(decorator.previewImage == nil)
      #expect(decorator.previewImageGenerationTask == nil)
      #expect(cache.totalCost == 0)
    }

    @Test("Checking cross-device image capability does not read the image file")
    func lazyFileImagePresence() {
      let url = URL(fileURLWithPath: "/nonexistent-maccy-synthetic-image.jpeg")
      let item = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.fileURL.rawValue, value: url.dataRepresentation),
        HistoryItemContent(type: NSPasteboard.PasteboardType.universalClipboard.rawValue, value: Data())
      ])
      let decorator = HistoryItemDecorator(item)
      #expect(decorator.hasImage)
      #expect(decorator.imagePixelSize == nil)
      #expect(decorator.imageSize == nil)
      #expect(!decorator.accessibilityLabel.isEmpty)
    }

    @Test("Animated GIF inputs keep their animation representation")
    func animatedGIF() throws {
      let data = try syntheticGIF(width: 16, height: 16, frames: 2)
      let result = try #require(HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                                         bounds: NSSize(width: 8, height: 8), pixelScale: 1))
      #expect(result.animatedData == data)
      #expect(result.raster == nil)
      #expect(result.size == NSSize(width: 8, height: 8))
      #expect(result.cost >= 16 * 16 * 4 * 2)
    }

    @Test("Large GIFs use a bounded first-frame preview without altering the original data",
          arguments: [(width: 1024, height: 1024, frames: 3), (width: 8, height: 8, frames: 121)])
    func boundedGIF(width: Int, height: Int, frames: Int) async throws {
      let data = try syntheticGIF(width: width, height: height, frames: frames)
      let result = await Task.detached {
        HistoryImageDecoder.decode(.init(data: data, fileURL: nil),
                                   bounds: NSSize(width: 64, height: 64), pixelScale: 2)
      }.value
      let decoded = try #require(result)
      let raster = try #require(decoded.raster)
      #expect(decoded.animatedData == nil)
      #expect(raster.width <= 128 && raster.height <= 128)
      #expect(decoded.byteCount == data.count)
      #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithData(data as CFData, nil))) == frames)
    }

    private func syntheticGIF(width: Int, height: Int, frames: Int) throws -> Data {
      let png = try syntheticImage(width: width, height: height)
      let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      let data = NSMutableData()
      let destination = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
      for _ in 0..<frames { CGImageDestinationAddImage(destination, image, nil) }
      #expect(CGImageDestinationFinalize(destination))
      return data as Data
    }

    private func syntheticImage(width: Int, height: Int, identifier: String = UTType.png.identifier) throws -> Data {
      let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
      context.setFillColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let image = try #require(context.makeImage())
      let data = NSMutableData()
      let destination = try #require(CGImageDestinationCreateWithData(data, identifier as CFString, 1, nil))
      CGImageDestinationAddImage(destination, image, nil)
      #expect(CGImageDestinationFinalize(destination))
      return data as Data
    }

    @Test("Rich text capability uses data presence", arguments: [NSPasteboard.PasteboardType.rtf, .html])
    func richTextPresence(type: NSPasteboard.PasteboardType) {
      let decorator = historyItemDecorator("foo")
      #expect(!decorator.hasRichText)
      let content = HistoryItemContent(type: type.rawValue)
      decorator.item.contents.append(content)
      #expect(!decorator.hasRichText)
      content.value = Data([0xFF])
      #expect(decorator.hasRichText)
      content.value = Data()
      #expect(decorator.hasRichText)
    }

    @Test("File", arguments: ["/tmp/foo.bar", "/tmp/产品培训/产品培训.txt"])
    func file(path: String) {
      let url = URL(fileURLWithPath: path)
      let itemDecorator = historyItemDecorator(url)
      #expect(itemDecorator.title == "file://\(path)")
      #expect(itemDecorator.previewImage == nil)
      #expect(itemDecorator.thumbnailImage == nil)
    }

    @Test("Item without data")
    func itemWithoutData() {
      let itemDecorator = historyItemDecorator(nil)
      #expect(itemDecorator.title == "")
      #expect(itemDecorator.previewImage == nil)
      #expect(itemDecorator.thumbnailImage == nil)
    }

    @Test("Unpinned by default")
    func unpinnedByDefault() {
      let itemDecorator = historyItemDecorator("foo")
      #expect(itemDecorator.item.pin == nil)
      #expect(!itemDecorator.isPinned)
    }

    @Test("Deallocates when no longer referenced")
    func deallocatesWhenNoLongerReferenced() {
      weak var weakDecorator: HistoryItemDecorator?

      autoreleasepool {
        let itemDecorator = historyItemDecorator("foo")
        weakDecorator = itemDecorator
        #expect(weakDecorator != nil)
      }

      #expect(weakDecorator == nil)
    }

    @Test("Highlight")
    func highlight() throws {
      let itemDecorator = historyItemDecorator("foo bar baz")
      itemDecorator.highlight("random", [
        range(from: 1, to: 2, in: itemDecorator),
        range(from: 8, to: 10, in: itemDecorator)
      ])
      var expectedTitle = AttributedString("foo bar baz")
      expectedTitle[try #require(expectedTitle.range(of: "oo"))].font = .bold(.body)()
      expectedTitle[try #require(expectedTitle.range(of: "baz"))].font = .bold(.body)()
      #expect(itemDecorator.attributedTitle == expectedTitle)
      itemDecorator.highlight("", [])
      #expect(itemDecorator.attributedTitle == nil)
    }

    private func historyItemDecorator(
      _ value: String?,
      application: String? = "com.apple.finder"
    ) -> HistoryItemDecorator {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value?.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()
      item.application = application
      item.firstCopiedAt = firstCopiedAt
      item.lastCopiedAt = lastCopiedAt

      return HistoryItemDecorator(item)
    }

    private func historyItemDecorator(
      _ value: Data?,
      _ type: NSPasteboard.PasteboardType
    ) -> HistoryItemDecorator {
      let contents = [
        HistoryItemContent(
          type: type.rawValue,
          value: value
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()
      item.application = "com.apple.finder"
      item.firstCopiedAt = firstCopiedAt
      item.lastCopiedAt = lastCopiedAt
      item.numberOfCopies = 2

      return HistoryItemDecorator(item)
    }

    private func historyItemDecorator(_ value: NSImage) -> HistoryItemDecorator {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.tiff.rawValue,
          value: value.tiffRepresentation
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()
      item.application = "com.apple.finder"
      item.firstCopiedAt = firstCopiedAt
      item.lastCopiedAt = lastCopiedAt
      item.numberOfCopies = 2

      return HistoryItemDecorator(item)
    }

    private func historyItemDecorator(_ value: URL) -> HistoryItemDecorator {
      let contents = [
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.fileURL.rawValue,
          value: value.dataRepresentation
        ),
        HistoryItemContent(
          type: NSPasteboard.PasteboardType.string.rawValue,
          value: value.lastPathComponent.data(using: .utf8)
        )
      ]
      let item = HistoryItem()
      Storage.shared.context.insert(item)
      item.contents = contents
      item.title = item.generateTitle()
      item.application = "com.apple.finder"
      item.firstCopiedAt = firstCopiedAt
      item.lastCopiedAt = lastCopiedAt
      item.numberOfCopies = 2

      return HistoryItemDecorator(item)
    }

    // swiftlint:disable:next identifier_name
    private func range(from: Int, to: Int, in item: HistoryItemDecorator) -> Range<String.Index> {
      let startIndex = item.title.startIndex
      let lowerBound = item.title.index(startIndex, offsetBy: from)
      let upperBound = item.title.index(startIndex, offsetBy: to + 1)

      return lowerBound..<upperBound
    }
  }
}
