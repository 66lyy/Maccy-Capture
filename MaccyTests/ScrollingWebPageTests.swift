import AppKit
import Testing
import WebKit
@testable import Maccy

/// Runs the selection -> native WebKit scroll -> live snapshot -> stitch -> PNG path.
/// Only capture/input boundaries are scoped to this test window; no desktop pixels
/// or system-wide mouse events are used.
@MainActor
@Suite(.serialized)
struct ScrollingWebPageTests {
  private final class FixtureBundleLocator {}

  @Test("Live animated/hover HTML exports continuous rows and yields to native input",
        arguments: [false, true])
  func interactivePage(up: Bool) async throws {
    let viewport = CGSize(width: 640, height: 480)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: CGRect(origin: .zero, size: viewport), configuration: configuration)
    let host = NSWindow(contentRect: CGRect(x: 80, y: 120, width: viewport.width, height: viewport.height),
      styleMask: [.titled], backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.acceptsMouseMovedEvents = true
    host.contentView = web
    host.orderFrontRegardless()
    defer { host.close() }
    let fixture = try #require(Bundle(for: FixtureBundleLocator.self).url(
      forResource: "interactive-long-page", withExtension: "html", subdirectory: "Scrolling"))
    web.loadHTMLString(try String(contentsOf: fixture, encoding: .utf8), baseURL: nil)
    try await waitUntil { (try? await web.evaluateJavaScript("window.fixtureReady === true")) as? Bool == true }
    _ = try await web.evaluateJavaScript("""
      document.getElementById('composer').remove()
      document.getElementById('jump').remove()
      """)
    let initialOffset = 960
    _ = try await web.evaluateJavaScript("scrollTo(0, \(initialOffset))")
    try await Task.sleep(for: .milliseconds(150))
    let pulse = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('pulse')).backgroundColor") as? String
    try #require(pulse != nil)
    try await waitUntil {
      guard let color = (try? await web.evaluateJavaScript(
        "getComputedStyle(document.getElementById('pulse')).backgroundColor")) as? String else { return false }
      return color != pulse
    }
    let movesBefore = try await web.evaluateJavaScript("inputLog.moves") as? Int
    let display = ScreenshotSelectionController.Display(frame: CGRect(x: 0, y: 0, width: 900, height: 800),
      captureFrame: CGRect(x: 0, y: 0, width: 900, height: 800), scale: 1)
    let target = ScreenshotElementDetection.Window(pid: ProcessInfo.processInfo.processIdentifier,
      frame: display.captureFrame, id: CGWindowID(host.windowNumber))
    var observe: ((NSEvent) -> NSEvent?)?
    var pointer = NSPoint(x: 200, y: 200)
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { observe = $0; return NSObject() },
      addGlobal: { _ in nil }, remove: { _ in }, installClickStop: { _ in {} }, pointerLocation: { pointer })
    var steps = 0
    var captures = 0
    weak var activePanel: ScrollingScreenshotPanel?
    var hintsDuringAutomaticCaptures: [String] = []
    let controller = ScreenshotSelectionController(displays: { [display] }, presentWindow: { _, _ in },
      captureRegion: { _, _, _ in
        captures += 1
        if activePanel?.isAutoScrolling == true {
          hintsDuringAutomaticCaptures.append(activePanel?.displayedHintKey ?? "")
        }
        let image = try await snapshot(web, size: viewport)
        return image
      }, freezeDisplays: { _ in [] }, listWindows: { [target] }, makeScrollMonitor: { monitor },
      missingAutoScrollPermission: { nil }, requestAutoScrollPermission: { _ in }, scrollWindowAt: { _ in target },
      postScroll: { _, _, delta in
        guard let cg = ScrollingScreenshotAutoScroll.scrollEvent(at: CGPoint(x: 320, y: 240), delta: delta),
              let event = NSEvent(cgEvent: cg) else { return false }
        // Deliver the same tagged native wheel used by production to WebKit.
        _ = observe?(event)
        guard let receiver = web.hitTest(CGPoint(x: 320, y: 240)) else { return false }
        receiver.scrollWheel(with: event)
        steps += 1
        return true
      })
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitUntil { !controller.windows.isEmpty }
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: CGPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: CGPoint(x: 660, y: 500))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    activePanel = panel
    try await waitUntil { panel.image != nil }
    let normalAutoCaptureStart = hintsDuringAutomaticCaptures.count
    panel.onAutoScroll?(up ? .up : .down)
    try await waitUntil(timeout: .seconds(15)) { steps >= 8 || !panel.isAutoScrolling }
    try #require(steps >= 8 && panel.isAutoScrolling)
    #expect(try await web.evaluateJavaScript("inputLog.moves") as? Int == movesBefore)
    #expect(try await web.evaluateJavaScript("inputLog.wheels") as? Int == steps)
    // Let the last posted wheel settle and be captured before native input takes over.
    try await Task.sleep(for: .milliseconds(220))
    let user = try #require(NSEvent.mouseEvent(with: .mouseMoved,
      location: CGPoint(x: 200, y: viewport.height - 12), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    let handle = try #require(observe)
    let stepsBeforeJitter = steps
    for offset in [NSPoint(x: 1, y: 1), NSPoint(x: -2, y: -1), NSPoint(x: 3, y: 4)] {
      pointer = NSPoint(x: 200 + offset.x, y: 200 + offset.y)
      #expect(handle(user) === user)
      #expect(panel.isAutoScrolling)
    }
    try await waitUntil { steps >= stepsBeforeJitter + 2 || !panel.isAutoScrolling }
    try #require(steps >= stepsBeforeJitter + 2 && panel.isAutoScrolling)
    try await Task.sleep(for: .milliseconds(220))
    pointer.x += 12
    #expect(handle(user) === user)
    #expect(!panel.isAutoScrolling && panel.displayedHintKey == "ScreenshotLongAutoStopped")
    let normalAutoHints = hintsDuringAutomaticCaptures.dropFirst(normalAutoCaptureStart)
    #expect(!normalAutoHints.isEmpty)
    #expect(!normalAutoHints.contains("ScreenshotLongLostTrack"),
      "Normal scrolling showed a lost-track warning")
    let stepsBeforeGap = steps
    let capturesBeforeGap = captures
    try await waitUntil { captures >= capturesBeforeGap + 3 }
    let savedOffset = try #require(try await web.evaluateJavaScript("scrollY") as? Int)
    // Jump farther than a viewport in the live document, then retry twice at the
    // disconnected position. Neither retry may produce a new automatic step.
    _ = try await web.evaluateJavaScript("scrollTo(0, \(savedOffset + (up ? -960 : 960)))")
    try await waitUntil { panel.displayedHintKey == "ScreenshotLongLostTrack" }
    for _ in 0..<2 {
      panel.onAutoScroll?(up ? .up : .down)
      try #require(panel.isAutoScrolling)
      try await waitUntil { !panel.isAutoScrolling }
      #expect(steps == stepsBeforeGap)
      #expect(panel.displayedHintKey == "ScreenshotLongAutoUncertain")
      #expect(panel.hasGap && panel.canCopyConfirmedPortion)
      #expect(panel.contentView?.layer?.borderWidth == 0)
    }
    // Returning to an actually captured position restores the saved anchor.
    _ = try await web.evaluateJavaScript("scrollTo(0, \(initialOffset))")
    try await waitUntil { panel.displayedHintKey == "ScreenshotLongHint" }
    panel.onAutoScroll?(up ? .up : .down)
    try await waitUntil(timeout: .seconds(15)) { steps >= stepsBeforeGap + 12 || !panel.isAutoScrolling }
    try #require(steps >= stepsBeforeGap + 12 && panel.isAutoScrolling)
    pointer.x += 12
    #expect(handle(user) === user)
    #expect(!panel.isAutoScrolling)
    let stoppedSteps = steps
    // The system input boundary is isolated: deliver the page's hover event at
    // the DOM boundary after its corresponding NSEvent has yielded control.
    _ = try await web.evaluateJavaScript("""
      document.getElementById('hover').dispatchEvent(new MouseEvent('mouseenter'))
      """)
    try await waitUntil {
      (try? await web.evaluateJavaScript("""
        getComputedStyle(document.getElementById('hover')).backgroundColor === 'rgb(145, 81, 9)'
        """)) as? Bool == true
    }
    try await Task.sleep(for: .milliseconds(600))
    #expect(steps == stoppedSteps && captures > steps)
    #expect((try await web.evaluateJavaScript("inputLog.hovers") as? Int ?? 0) > 0)
    let finalOffset = try #require(try await web.evaluateJavaScript("scrollY") as? Int)
    try await waitUntil { !panel.hasGap }
    panel.onFinish?(false)
    try await waitUntil { !controller.isSelecting }
    let result = try #require(try await selection.value)
    let png = try #require(result.renderedData.flatMap(NSBitmapImageRep.init(data:)))
    let stitched = try #require(png.cgImage)
    try #require(stitched.height > Int(viewport.height) + 48)
    #expect(stitched.height == Int(viewport.height) + abs(finalOffset - initialOffset))
    // Independently render the whole saved span at once. The fixed animated toolbar
    // is allowed to differ; every body row must match, including the overlap seams.
    let firstOffset = up ? initialOffset - (stitched.height - Int(viewport.height)) : initialOffset
    let oracleSize = CGSize(width: viewport.width, height: CGFloat(stitched.height))
    host.setContentSize(oracleSize)
    web.frame.size = oracleSize
    _ = try await web.evaluateJavaScript("scrollTo(0, \(firstOffset))")
    try await Task.sleep(for: .milliseconds(150))
    let oracle = try await snapshot(web, size: oracleSize)
    let truth = try #require(oracle.cgImage(forProposedRect: nil, context: nil, hints: nil))
    try #require(stitched.width <= truth.width && stitched.height == truth.height)
    let body = CGRect(x: 0, y: 24, width: stitched.width, height: stitched.height - 24)
    let actual = try pixels(try #require(stitched.cropping(to: body)))
    let expected = try pixels(try #require(truth.cropping(to: body)))
    let stride = stitched.width * 4
    let mismatchedRows = (0..<(stitched.height - 24)).filter { row in
      let range = (row * stride)..<((row + 1) * stride)
      return actual[range] != expected[range]
    }
    if !mismatchedRows.isEmpty {
      for (name, image) in [("stitched", stitched), ("oracle", truth)] {
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: "/private/tmp/maccy-webpage-\(up)-\(name).png"))
      }
    }
    #expect(mismatchedRows.isEmpty, "Body row mismatches: \(mismatchedRows.prefix(20)); total \(mismatchedRows.count)")
  }

  @Test("Chat-like animated fixed controls do not flash a lost-track warning during automatic scrolling",
        arguments: [false, true])
  func chatLikePageScrollsWithoutTransientWarning(up: Bool) async throws {
    let viewport = CGSize(width: 640, height: 480)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: CGRect(origin: .zero, size: viewport), configuration: configuration)
    let host = NSWindow(contentRect: CGRect(x: 80, y: 120, width: viewport.width, height: viewport.height),
      styleMask: [.titled], backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = web
    host.orderFrontRegardless()
    defer { host.close() }
    let fixture = try #require(Bundle(for: FixtureBundleLocator.self).url(
      forResource: "interactive-long-page", withExtension: "html", subdirectory: "Scrolling"))
    web.loadHTMLString(try String(contentsOf: fixture, encoding: .utf8), baseURL: nil)
    try await waitUntil { (try? await web.evaluateJavaScript("window.fixtureReady === true")) as? Bool == true }
    _ = try await web.evaluateJavaScript("document.getElementById('positions').remove()")
    _ = try await web.evaluateJavaScript("scrollTo(0, 960)")
    try await Task.sleep(for: .milliseconds(120))

    let display = ScreenshotSelectionController.Display(frame: CGRect(x: 0, y: 0, width: 900, height: 800),
      captureFrame: CGRect(x: 0, y: 0, width: 900, height: 800), scale: 1)
    let target = ScreenshotElementDetection.Window(pid: ProcessInfo.processInfo.processIdentifier,
      frame: display.captureFrame, id: CGWindowID(host.windowNumber))
    var observe: ((NSEvent) -> NSEvent?)?
    var pointer = NSPoint(x: 200, y: 200)
    var activePanel: ScrollingScreenshotPanel?
    var hintsDuringAutomaticCaptures: [String] = []
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { observe = $0; return NSObject() },
      addGlobal: { _ in nil }, remove: { _ in }, installClickStop: { _ in {} }, pointerLocation: { pointer })
    var steps = 0
    let controller = ScreenshotSelectionController(displays: { [display] }, presentWindow: { _, _ in },
      captureRegion: { _, _, _ in
        if activePanel?.isAutoScrolling == true {
          hintsDuringAutomaticCaptures.append(activePanel?.displayedHintKey ?? "")
        }
        return try await snapshot(web, size: viewport)
      }, freezeDisplays: { _ in [] }, listWindows: { [target] }, makeScrollMonitor: { monitor },
      missingAutoScrollPermission: { nil }, requestAutoScrollPermission: { _ in }, scrollWindowAt: { _ in target },
      postScroll: { _, _, delta in
        guard let quartz = ScrollingScreenshotAutoScroll.scrollEvent(at: CGPoint(x: 320, y: 240), delta: delta),
              let event = NSEvent(cgEvent: quartz) else { return false }
        _ = observe?(event)
        guard let receiver = web.hitTest(CGPoint(x: 320, y: 240)) else { return false }
        receiver.scrollWheel(with: event)
        steps += 1
        return true
      })
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitUntil { !controller.windows.isEmpty }
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: CGPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: CGPoint(x: 660, y: 500))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    activePanel = panel
    try await waitUntil { panel.image != nil }
    panel.onAutoScroll?(up ? .up : .down)
    try await waitUntil(timeout: .seconds(15)) { steps >= 8 || !panel.isAutoScrolling }
    try #require(steps >= 8 && panel.isAutoScrolling)
    #expect(!hintsDuringAutomaticCaptures.isEmpty)
    #expect(hintsDuringAutomaticCaptures.allSatisfy { $0 == "ScreenshotLongAutoActive" })
    #expect(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive")

    let user = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 200, y: viewport.height - 12),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
      context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    let handle = try #require(observe)
    pointer.x += 12
    #expect(handle(user) === user)
    #expect(!panel.isAutoScrolling && panel.displayedHintKey == "ScreenshotLongAutoStopped")
    #expect(!panel.hasGap)
    controller.cancel()
    _ = try await selection.value
  }

  private func waitUntil(timeout: Duration = .seconds(5),
                         sourceLocation: SourceLocation = #_sourceLocation,
                         _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !(await condition()), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(await condition(), "Live page did not reach the required state before the deadline",
      sourceLocation: sourceLocation)
  }

  private func snapshot(_ web: WKWebView, size: CGSize) async throws -> NSImage {
    let config = WKSnapshotConfiguration()
    config.rect = CGRect(origin: .zero, size: size)
    config.afterScreenUpdates = false
    let image = try await web.takeSnapshot(configuration: config)
    let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    // Normalize backing scale so document offsets and pixel rows are comparable.
    let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
      bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    context.interpolationQuality = .none
    context.draw(cg, in: CGRect(origin: .zero, size: size))
    return NSImage(cgImage: try #require(context.makeImage()), size: size)
  }

  private func pixels(_ image: CGImage) throws -> Data {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: try #require(context.data), count: image.width * image.height * 4)
  }
}
