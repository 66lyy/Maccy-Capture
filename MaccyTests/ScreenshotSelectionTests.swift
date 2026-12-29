import AppKit
import ApplicationServices
import Defaults
import QuartzCore
import Testing
@testable import Maccy

@MainActor
@Suite(.serialized)
struct ScreenshotSelectionTests {
  @Test("Automatic steps wait for settled movement and report a lack of visual progress")
  func automaticScrollPacing() {
    let target = ScreenshotElementDetection.Window(pid: 1, frame: .zero, id: 12)
    var scroll = ScrollingScreenshotAutoScroll(.up, target: target)
    let start = ContinuousClock.now
    #expect(scroll.delta(for: 240) == 20)
    #expect(ScrollingScreenshotAutoScroll(.down, target: target).delta(for: 1800) == -24)
    #expect(ScrollingScreenshotAutoScroll(.down, target: target, speed: .fast).delta(for: 1800) == -24)
    #expect(ScrollingScreenshotAutoScroll(.up, target: target, speed: .fast).delta(for: 240) == 20)
    #expect(scroll.advance(after: .unchanged, now: start) == .step)
    #expect(scroll.advance(after: .unchanged, now: start + .milliseconds(200)) == .wait)
    #expect(scroll.advance(after: .upward, now: start + .milliseconds(250)) == .wait)
    #expect(scroll.advance(after: .appended, now: start + .milliseconds(300)) == .wait)
    #expect(scroll.advance(after: .unchanged, now: start + .milliseconds(499)) == .wait)
    #expect(scroll.advance(after: .unchanged, now: start + .milliseconds(500)) == .step)
    #expect(scroll.advance(after: .unchanged, now: start + .milliseconds(1499)) == .wait)
    #expect(scroll.advance(after: .unchanged, now: start + .milliseconds(1500)) == .noProgress)
    var stationary = ScrollingScreenshotAutoScroll(.down, target: target)
    #expect(stationary.advance(after: .appended, now: start) == .step)
    #expect(stationary.advance(after: .unchanged, now: start + .seconds(1)) == .wait)
    #expect(stationary.advance(after: .unchanged, now: start + .seconds(3)) == .noProgress)
    for result: ScrollingScreenshotStitcher.AppendResult in [.invalid, .capped] {
      #expect(scroll.advance(after: result, now: start + .seconds(2)) == .stop)
    }
  }

  @Test("Auto-scroll waits for a valid startup baseline and bounds mismatch recovery", arguments: [false, true])
  func automaticScrollRecovery(up: Bool) {
    let target = ScreenshotElementDetection.Window(pid: 1, frame: .zero, id: 12)
    var scroll = ScrollingScreenshotAutoScroll(up ? .up : .down, target: target)
    let start = ContinuousClock.now
    #expect(scroll.advance(after: .unmatched, isTracking: false, now: start) == .wait)
    #expect(scroll.advance(after: .unchanged, isTracking: false, now: start + .milliseconds(200)) == .wait)
    #expect(scroll.advance(after: .reanchored, now: start + .milliseconds(300)) == .step)
    #expect(scroll.advance(after: .unmatched, isTracking: false, now: start + .milliseconds(400)) == .wait)
    #expect(scroll.advance(after: .unchanged, isTracking: false, now: start + .milliseconds(1399)) == .wait)
    #expect(scroll.advance(after: .unchanged, isTracking: false, now: start + .milliseconds(1400)) == .stop)
    var recovered = ScrollingScreenshotAutoScroll(up ? .up : .down, target: target)
    #expect(recovered.advance(after: .unchanged, now: start) == .step)
    #expect(recovered.advance(after: .unmatched, isTracking: false, now: start + .milliseconds(100)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(200)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(300)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(500)) == .wait)
    #expect(recovered.advance(after: .reanchored, now: start + .milliseconds(700)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(900)) == .wait)
    #expect(recovered.advance(after: .reanchored, matchedShift: 4, now: start + .seconds(1)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(1200)) == .step)
    #expect(recovered.advance(after: .appended, now: start + .milliseconds(1400)) == .wait)
    #expect(recovered.advance(after: .unmatched, isTracking: false, now: start + .milliseconds(1500)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(1700)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(1879)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(1880)) == .step)
    #expect(recovered.advance(after: .unmatched, isTracking: false, now: start + .milliseconds(2000)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(2250)) == .wait)
    #expect(recovered.advance(after: .unchanged, now: start + .milliseconds(2880)) == .noProgress)
  }

  @Test("Scroll speed enforces a step interval even when frames settle immediately",
        arguments: ScrollingScreenshotAutoScroll.Speed.allCases)
  func automaticScrollSpeed(speed: ScrollingScreenshotAutoScroll.Speed) {
    let target = ScreenshotElementDetection.Window(pid: 1, frame: .zero, id: 12)
    var scroll = ScrollingScreenshotAutoScroll(.down, target: target, speed: speed)
    let start = ContinuousClock.now
    #expect(scroll.delta(for: 1800) == -24)
    for height: CGFloat in [3, 60, 240, 480, 1800] {
      let slow = ScrollingScreenshotAutoScroll(.down, target: target)
      #expect(scroll.delta(for: height) == slow.delta(for: height))
    }
    #expect(scroll.advance(after: .unchanged, now: start) == .step)
    #expect(scroll.advance(after: .appended, now: start + .milliseconds(10)) == .wait)
    #expect(scroll.advance(after: .unchanged, now: start + speed.interval - .milliseconds(1)) == .wait)
    #expect(scroll.advance(after: .unchanged, now: start + speed.interval) == .step)
  }

  @Test("Scroll targets must be visible external windows with the exact hit ID and an eligible level")
  func automaticScrollWindowInfo() {
    let bounds = NSRect(x: -800, y: -200, width: 800, height: 600)
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let fixturePID = ownPID == 42 ? pid_t(43) : pid_t(42)
    let info: [String: Any] = [
      kCGWindowNumber as String: CGWindowID(17), kCGWindowOwnerPID as String: fixturePID,
      kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1.0,
      kCGWindowBounds as String: bounds.dictionaryRepresentation, kCGWindowLayer as String: 0
    ]
    for layer in [0, 1, Int(CGWindowLevelForKey(.utilityWindow)), Int(CGWindowLevelForKey(.popUpMenuWindow))] {
      var candidate = info
      candidate[kCGWindowLayer as String] = layer
      let window = ScreenshotElementDetection.scrollWindow(from: candidate, matching: 17)
      #expect(window == ScreenshotElementDetection.Window(pid: fixturePID, frame: bounds, id: 17, layer: layer))
    }
    #expect(ScreenshotElementDetection.scrollWindow(from: info, matching: 18) == nil)
    let exclusions: [(CFString, Any?)] = [
      (kCGWindowIsOnscreen, false), (kCGWindowIsOnscreen, nil), (kCGWindowAlpha, 0.0),
      (kCGWindowOwnerPID, ownPID), (kCGWindowOwnerPID, pid_t(0)), (kCGWindowLayer, -1),
      (kCGWindowLayer, Int(CGWindowLevelForKey(.dockWindow))), (kCGWindowLayer, Int(CGWindowLevelForKey(.mainMenuWindow))),
      (kCGWindowBounds, NSRect.zero.dictionaryRepresentation)
    ]
    for (key, value) in exclusions {
      var candidate = info
      candidate[key as String] = value
      #expect(ScreenshotElementDetection.scrollWindow(from: candidate, matching: 17) == nil)
    }
  }

  enum ScrollTargetChange: CaseIterable {
    case missing, resized, replaced, newOwner, movedAway, covered, coveredAfterStep, eventFailure
  }

  @Test("Auto-scroll follows the live hit through transparent overlays and never transfers to another target",
        arguments: ScrollTargetChange.allCases)
  func automaticScrollWindow(change: ScrollTargetChange) async throws {
    typealias Window = ScreenshotElementDetection.Window
    let display = ScreenshotSelectionController.Display(frame: NSRect(x: -800, y: 200, width: 800, height: 600),
      captureFrame: NSRect(x: -800, y: -200, width: 800, height: 600), scale: 2)
    let target = Window(pid: 42, frame: display.captureFrame, id: 17)
    let overlay = Window(pid: 43, frame: display.captureFrame, id: 18, layer: 3)
    let resized = Window(pid: 42, frame: display.captureFrame.insetBy(dx: 2, dy: 2), id: 17, layer: 1)
    var lookups = 0
    var posts = 0
    var armed = false
    weak var activePanel: ScrollingScreenshotPanel?
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { _ in nil }, addGlobal: { _ in nil },
      installClickStop: { _ in armed = true; return { armed = false } })
    let controller = ScreenshotSelectionController(displays: { [display] }, presentWindow: { _, _ in },
      captureRegion: { _, rectangle, _ in
        if change == .coveredAfterStep && posts > 0 { throw ScreenshotCaptureSession.Failure.captureFailed }
        return NSImage(size: rectangle.size, flipped: false) { bounds in
          NSColor.white.setFill(); bounds.fill(); return true
        }
      }, freezeDisplays: { _ in [] }, listWindows: { [overlay, target] }, makeScrollMonitor: { monitor },
      missingAutoScrollPermission: { nil }, scrollWindowAt: { screenPoint in
        #expect(screenPoint == NSPoint(x: -750, y: 250))
        #expect(activePanel?.ignoresMouseEvents == true)
        lookups += 1
        if change == .missing { return nil }
        if lookups == 1 { return target }
        switch change {
        case .resized, .eventFailure: return resized
        case .replaced: return Window(pid: target.pid, frame: target.frame, id: 19)
        case .newOwner: return Window(pid: 44, frame: target.frame, id: target.id)
        case .movedAway: return Window(pid: target.pid, frame: .zero, id: target.id)
        case .covered: return overlay
        case .coveredAfterStep: return posts == 0 ? resized : overlay
        case .missing: return nil
        }
      }, postScroll: { window, point, delta in
        #expect(window == resized && point == CGPoint(x: -750, y: 350) && delta == -5)
        posts += 1
        return change != .eventFailure
      })
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: NSPoint(x: 80, y: 80))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    activePanel = panel
    for _ in 0..<200 where panel.image == nil { try await Task.sleep(for: .milliseconds(10)) }
    try #require(panel.canBeginAutoScroll)
    panel.onAutoScroll?(.down)
    for _ in 0..<200 where panel.isAutoScrolling && (posts == 0 || change == .coveredAfterStep) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(lookups == (change == .missing ? 1 : change == .coveredAfterStep ? 3 : 2))
    #expect(posts == ([.resized, .eventFailure, .coveredAfterStep].contains(change) ? 1 : 0))
    if change == .coveredAfterStep {
      #expect(panel.hasGap)
      panel.onFinish?(false)
      #expect(!panel.isFinishing && controller.isSelecting)
    }
    switch change {
    case .resized:
      #expect(panel.isAutoScrolling && armed)
      panel.onStopAutoScroll?()
    case .missing: #expect(panel.displayedHintKey == "ScreenshotLongAutoTarget")
    case .eventFailure: #expect(panel.displayedHintKey == "ScreenshotLongAutoEventUnavailable")
    default: #expect(panel.displayedHintKey == "ScreenshotLongAutoTargetChanged")
    }
    #expect(!armed && !panel.isAutoScrolling && panel.canBeginAutoScroll)
    controller.cancel()
    _ = try await selection.value
  }

  @Test("Auto-scroll stop reasons are not overwritten by stale stitching warnings")
  func automaticScrollHintPriority() {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    for hint in ["ScreenshotLongAutoPermission", "ScreenshotLongAutoTarget", "ScreenshotLongAutoTargetChanged",
                 "ScreenshotLongAutoEventUnavailable", "ScreenshotLongAutoNoProgress"] {
      panel.setAutoScrolling(false, hintKey: hint)
      panel.updateHint(capped: false, warning: .lostTrack)
      #expect(panel.displayedHintKey == hint)
    }
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongLostTrack")
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    panel.updateHint(capped: false, warning: .normal, isTracking: true)
    #expect(panel.displayedHintKey == "ScreenshotLongHint")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongLostTrack")
    panel.updateHint(capped: false, warning: .normal)
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    panel.updateHint(capped: false, warning: .normal, isTracking: true)
    #expect(panel.displayedHintKey == "ScreenshotLongHint")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    panel.updateHint(capped: false, warning: .lostTrack)
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
  }

  @Test("Manual stops clear earlier automatic warnings without hiding new warnings or the capture limit",
        arguments: [ScrollingScreenshotHintState.Warning.tooFast, .lostTrack])
  func manualStopHintPriority(warning: ScrollingScreenshotHintState.Warning) {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    let warningKey = warning == .tooFast ? "ScreenshotLongSlowScroll" : "ScreenshotLongLostTrack"
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: false, warning: warning)
    #expect(panel.displayedHintKey == warningKey)
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
    #expect(panel.contentView?.layer?.borderWidth == 0)
    panel.updateHint(capped: false, warning: warning)
    #expect(panel.displayedHintKey == warningKey)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: true, warning: warning)
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    #expect(panel.displayedHintKey == "ScreenshotLongLimit")
  }

  @Test("A transient automatic mismatch blocks output while keeping the capture hint steady")
  func automaticScrollTransientGap() throws {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    let image = try colorPickerImage()
    let copy = try colorKey(.keyDown, "c", 8, .command)
    var copies = 0
    panel.onFinish = { _ in copies += 1 }
    panel.update(image, width: image.width, height: image.height, capped: false)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    panel.update(image, width: image.width, height: image.height, capped: false)
    #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive")
    #expect(panel.contentView?.layer?.borderWidth == 0)
    #expect(panel.performKeyEquivalent(with: copy))
    #expect(copies == 0)
    for frame in 1...20 {
      panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
      #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive", "frame \(frame)")
      #expect(panel.contentView?.layer?.borderWidth == 0, "frame \(frame)")
    }
    panel.updateHint(capped: false, warning: .normal, isTracking: true, appendResult: .reanchored)
    #expect(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive")
    #expect(panel.contentView?.layer?.borderWidth == 0)
    #expect(panel.performKeyEquivalent(with: copy))
    #expect(copies == 1)
  }

  @Test("A scrollbar endpoint preserves a real gap until the captured area is found again")
  func automaticScrollReachedEnd() throws {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    let image = try colorPickerImage()
    let copy = try colorKey(.keyDown, "c", 8, .command)
    let enter = try colorKey(.keyDown, "\r", 36)
    var copies = 0
    panel.onFinish = { _ in copies += 1 }
    panel.update(image, width: image.width, height: image.height, capped: false)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    #expect(panel.hasGap)
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoReachedEnd")
    #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoEdgeUncertain")
    #expect(panel.canCopyConfirmedPortion && panel.contentView?.layer?.borderWidth == 0)
    #expect(panel.performKeyEquivalent(with: copy))
    #expect(panel.performKeyEquivalent(with: enter))
    #expect(copies == 0)
    panel.updateHint(capped: false, warning: .normal, isTracking: true, appendResult: .reanchored)
    #expect(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongHint")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoReachedEnd")
    #expect(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoReachedEnd")
    #expect(panel.contentView?.layer?.borderWidth == 0)
    #expect(panel.performKeyEquivalent(with: copy))
    #expect(copies == 1)
  }

  @Test("Every continuously stitched automatic-scroll frame keeps the panel hint calm")
  func automaticScrollContinuousFramesStayCalm() throws {
    let width = 80, frameHeight = 160, pageHeight = 720, stride = width * 4
    let page = (0..<(width * pageHeight)).flatMap { index -> [UInt8] in
      let row = index / width, column = index % width
      return [UInt8((row * 37 + column * 19) % 251), UInt8((row * 71 + column * 13) % 251),
              UInt8((row * 29 + column * 47) % 251), 255]
    }
    func frame(_ offset: Int) -> [UInt8] {
      Array(page[(offset * stride)..<((offset + frameHeight) * stride)])
    }
    var stitcher = ScrollingScreenshotStitcher(width: width, height: frameHeight,
      maximumPixels: width * pageHeight)
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    let image = try colorPickerImage()
    panel.update(image, width: image.width, height: image.height, capped: false)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    let capturedInitialFrame = { stitcher.append(rgba: frame(0), awaitingScrollSettlement: true) }()
    try #require(capturedInitialFrame)
    for step in 1...14 {
      let offset = step * 8
      let capturedFrame = { stitcher.append(rgba: frame(offset), awaitingScrollSettlement: true) }()
      try #require(capturedFrame, "frame \(step)")
      #expect(stitcher.appendResult == .appended && stitcher.isTracking, "frame \(step)")
      panel.updateHint(capped: false, warning: .normal, isTracking: stitcher.isTracking,
                       appendResult: stitcher.appendResult)
      #expect(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive", "frame \(step)")
      #expect(panel.contentView?.layer?.borderWidth == 0, "frame \(step)")
      #expect(stitcher.height == frameHeight + offset, "frame \(step)")
    }
  }

  @Test("Unmatched frames stay calm until the controller pauses automatic capture")
  func automaticScrollPersistentGap() throws {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    let image = try colorPickerImage()
    panel.update(image, width: image.width, height: image.height, capped: false)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    for _ in 0..<25 {
      panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
      #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoActive")
      #expect(!panel.canCopyConfirmedPortion && panel.contentView?.layer?.borderWidth == 0)
    }
    #expect(panel.isAutoScrolling && panel.displayedHintKey == "ScreenshotLongAutoActive")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoUncertain")
    #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongAutoUncertain")
    #expect(panel.canCopyConfirmedPortion && panel.contentView?.layer?.borderWidth == 0)
  }

  @Test("Invalid frames and manual stops reveal a pending automatic gap immediately", arguments: [false, true])
  func automaticScrollGapInterruption(manual: Bool) {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    if manual {
      panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    } else {
      panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .invalid)
    }
    #expect(panel.hasGap && panel.displayedHintKey == "ScreenshotLongLostTrack")
  }

  @Test("An unresolved gap exposes only explicit partial copy and recovery restores normal output",
        arguments: ["ScreenshotLongAutoUncertain", "ScreenshotLongAutoEdgeUncertain", "ScreenshotLongLostTrack"])
  func copyConfirmedPortionAfterGap(hint: String) throws {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0,
      activityMonitor: ScrollingScreenshotActivityMonitor(pointerLocation: { .zero }))
    defer { panel.close() }
    let content = try #require(panel.contentView)
    func button(_ key: String) -> NSButton? {
      scrollingButton(key, in: panel)
    }
    let fullCopy = try #require(button("ScreenshotLongCopy"))
    var fullOutputs: [Bool] = []
    var partialCopies = 0
    panel.onFinish = { fullOutputs.append($0) }
    panel.onCopyConfirmedPortion = { partialCopies += 1 }
    let automatic = hint != "ScreenshotLongLostTrack"
    if automatic { panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive") }
    panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    #expect(!panel.canCopyConfirmedPortion)
    let image = try colorPickerImage()
    panel.update(image, width: image.width, height: image.height, capped: false)
    if automatic {
      #expect(!panel.canCopyConfirmedPortion && button("ScreenshotLongCopyConfirmedPortion") == nil)
      panel.setAutoScrolling(false, hintKey: hint)
      panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    }
    let partial = try #require(button("ScreenshotLongCopyConfirmedPortion"))
    let help = PinnedScreenshotWindow.localized("ScreenshotLongCopyConfirmedPortionHelp")
    #expect(panel.hasGap && panel.canCopyConfirmedPortion && panel.displayedHintKey == hint)
    #expect(content.layer?.borderWidth == (automatic ? 0 : 1))
    #expect(partial.isEnabled && partial.accessibilityLabel() == partial.title)
    #expect(partial.toolTip == help && partial.accessibilityHelp() == help)
    #expect(button("ScreenshotLongCopy") == nil && button("ScreenshotLongEdit")?.isEnabled == false)
    #expect(button("ScreenshotLongPin")?.isEnabled == false)
    let copyKey = try colorKey(.keyDown, "c", 8, .command)
    let enterKey = try colorKey(.keyDown, "\r", 36)
    let pinKey = try colorKey(.keyDown, "p", 35)
    for key in [copyKey, enterKey, pinKey] { #expect(panel.performKeyEquivalent(with: key)) }
    fullCopy.performClick(nil)
    #expect(fullOutputs.isEmpty && partialCopies == 0)
    partial.performClick(nil)
    #expect(fullOutputs.isEmpty && partialCopies == 1)

    panel.updateHint(capped: false, warning: .normal, isTracking: true, appendResult: .reanchored)
    #expect(!panel.hasGap && !panel.canCopyConfirmedPortion && panel.displayedHintKey == "ScreenshotLongHint")
    #expect(button("ScreenshotLongCopy") === fullCopy && fullCopy.isEnabled)
    #expect(button("ScreenshotLongCopyConfirmedPortion") == nil)
    partial.performClick(nil)
    #expect(panel.performKeyEquivalent(with: copyKey))
    #expect(fullOutputs == [false] && partialCopies == 1)

    panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .unmatched)
    panel.setFinishing(true)
    #expect(!panel.canCopyConfirmedPortion && !partial.isEnabled)
    partial.performClick(nil)
    #expect(fullOutputs == [false] && partialCopies == 1)
  }

  @Test("Automatic capture shows both speed and loss warnings until tracking is confirmed")
  func automaticWarningsStayVisible() {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0)
    defer { panel.close() }
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.updateHint(capped: false, warning: .tooFast, isTracking: true)
    #expect(panel.displayedHintKey == "ScreenshotLongSlowScroll")
    #expect(panel.contentView?.layer?.borderWidth == 1)
    panel.updateHint(capped: false, warning: .lostTrack)
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongLostTrack")
    for _ in 0..<3 { panel.updateHint(capped: false, warning: .normal) }
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    panel.updateHint(capped: false, warning: .normal, isTracking: true)
    #expect(panel.displayedHintKey == "ScreenshotLongHint")
    #expect(panel.contentView?.layer?.borderWidth == 0)
  }

  @Test("Native movement, drags and trackpad scrolling yield control; tagged automatic wheels do not",
        arguments: [NSEvent.EventType.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                    .otherMouseDragged, .scrollWheel])
  func automaticInputYields(type: NSEvent.EventType) throws {
    var observe: ((NSEvent) -> NSEvent?)?
    var pointer = NSPoint(x: -750, y: 550)
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { observe = $0; return NSObject() },
      addGlobal: { _ in nil }, remove: { _ in }, installClickStop: { _ in {} }, pointerLocation: { pointer })
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0, activityMonitor: monitor)
    defer { panel.close() }
    panel.orderFrontRegardless()
    var stops = 0
    panel.onStopAutoScroll = {
      stops += 1
      panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    }
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    let handle = try #require(observe)
    let automatic = try #require(ScrollingScreenshotAutoScroll.scrollEvent(at: CGPoint(x: 50, y: 50), delta: -24))
    let autoEvent = try #require(NSEvent(cgEvent: automatic))
    #expect(automatic.type == .scrollWheel)
    #expect(ScrollingScreenshotAutoScroll.isAutomaticEvent(autoEvent))
    #expect(handle(autoEvent) === autoEvent)
    #expect(panel.isAutoScrolling && stops == 0)
    if type == .mouseMoved { pointer.x += 20 }
    let user: NSEvent
    if type == .scrollWheel {
      let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
        wheelCount: 2, wheel1: -17, wheel2: 9, wheel3: 0))
      wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
      user = try #require(NSEvent(cgEvent: wheel))
    } else {
      user = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: 70, y: 60),
        modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0))
    }
    #expect(!ScrollingScreenshotAutoScroll.isAutomaticEvent(user))
    #expect(handle(user) === user)
    #expect(!panel.isAutoScrolling && stops == 1)
    #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
  }

  @Test("Quartz mouse events use a logical-point jitter tolerance at 1x and 2x backing scales",
        arguments: [CGFloat(1), CGFloat(2)])
  func automaticPointerTolerance(backingScale: CGFloat) throws {
    var observe: ((NSEvent) -> NSEvent?)?
    var pointer = NSPoint(x: -750, y: 550)
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { observe = $0; return NSObject() },
      addGlobal: { _ in nil }, remove: { _ in }, installClickStop: { _ in {} }, pointerLocation: { pointer })
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 0, activityMonitor: monitor)
    defer { panel.close() }
    panel.orderFrontRegardless()
    var stops = 0
    panel.onStopAutoScroll = {
      stops += 1
      panel.setAutoScrolling(false, hintKey: "ScreenshotLongAutoStopped")
    }
    let handle = try #require(observe)
    func quartzMove(at point: NSPoint) throws -> NSEvent {
      let quartz = try #require(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
        mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: .left))
      return try #require(NSEvent(cgEvent: quartz))
    }
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    let origin = pointer
    // Repeated oscillations stay near the starting point; travelled distance
    // must not accumulate into an accidental stop.
    for _ in 0..<10 {
      for offset in [NSPoint(x: 1, y: 1), NSPoint(x: -2, y: -1), NSPoint(x: 3, y: 4)] {
        pointer = NSPoint(x: origin.x + offset.x, y: origin.y + offset.y)
        let move = try quartzMove(at: pointer)
        #expect(handle(move) === move)
        #expect(panel.isAutoScrolling && stops == 0)
      }
    }
    // Quartz reports desktop coordinates in points. Convert physical pixels to
    // points so the test exercises the same threshold on Retina and 1x screens.
    for physicalPixels in 1...Int(6 * backingScale) {
      pointer = NSPoint(x: origin.x + CGFloat(physicalPixels) / backingScale, y: origin.y)
      let move = try quartzMove(at: pointer)
      #expect(handle(move) === move)
      #expect(panel.isAutoScrolling && stops == 0)
    }
    pointer.x += 1 / backingScale
    let stopMove = try quartzMove(at: pointer)
    #expect(handle(stopMove) === stopMove)
    #expect(!panel.isAutoScrolling && stops == 1)
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    let restartedOrigin = pointer
    pointer.x += 1 / backingScale
    let tinyMove = try quartzMove(at: pointer)
    #expect(handle(tinyMove) === tinyMove)
    #expect(panel.isAutoScrolling && stops == 1)
    pointer = NSPoint(x: restartedOrigin.x + 12 / backingScale,
      y: restartedOrigin.y + 10 / backingScale)
    let deliberateMove = try quartzMove(at: pointer)
    #expect(handle(deliberateMove) === deliberateMove)
    #expect(!panel.isAutoScrolling && stops == 2)
  }

  enum AutoScrollContent: CaseIterable, Sendable {
    case plain, hoverCard, settling, animatedPulse, speedSwitch, animation, transientCapture, missing, gap, immediateFinish
    case transientFinish, persistentFinish, movingFinish, delayedFinish, delayedFirstMotion
    case startsAtEdge, reachesEdge, stationaryWithoutPosition, oppositeEdge, disconnectedAtEdge, disconnectedWithoutPosition

    var expectedBoundaryHint: String? {
      switch self {
      case .startsAtEdge, .reachesEdge: "ScreenshotLongAutoReachedEnd"
      case .stationaryWithoutPosition, .oppositeEdge: "ScreenshotLongAutoNoProgress"
      case .disconnectedAtEdge: "ScreenshotLongAutoEdgeUncertain"
      case .disconnectedWithoutPosition: "ScreenshotLongAutoUncertain"
      default: nil
      }
    }

    var copiesConfirmedPortion: Bool { self == .disconnectedAtEdge || self == .disconnectedWithoutPosition }
  }

  enum ProbeInterruption: CaseIterable, Sendable { case stop, restart, replaceTarget, cancelSelection }

  @Test("An outstanding scroll position read cannot post to a stopped, restarted, replaced, or cancelled target",
        arguments: ProbeInterruption.allCases)
  func automaticScrollInterruptedPositionRead(_ interruption: ProbeInterruption) async throws {
    typealias Position = ScreenshotElementDetection.ScrollPosition
    let display = Self.displays[1]
    let target = ScreenshotElementDetection.Window(pid: 42, frame: display.captureFrame, id: 17)
    let image = try colorPickerImage()
    var current = target
    var pending: CheckedContinuation<Position?, Never>?
    var answered = false
    var queries = 0, captures = 0, steps = 0

    func waitFor(_ condition: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(3)
      while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      try #require(condition())
    }

    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { _ in nil }, addGlobal: { _ in nil },
      installClickStop: { _ in {} }, pointerLocation: { .zero })
    let controller = ScreenshotSelectionController(displays: { [display] }, presentWindow: { _, _ in },
      captureRegion: { _, _, _ in
        captures += 1
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
      },
      freezeDisplays: { _ in [] }, listWindows: { [target] }, makeScrollMonitor: { monitor },
      missingAutoScrollPermission: { nil }, scrollWindowAt: { _ in current }, scrollPositionAt: { _, window in
        #expect(window == target)
        queries += 1
        if queries == 1 {
          let position = await withCheckedContinuation { pending = $0 }
          answered = true
          return position
        }
        return Position(value: 0, minimum: 0, maximum: 1)
      }, postScroll: { _, _, _ in steps += 1; return true })
    defer { pending?.resume(returning: nil); controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: NSPoint(x: 80, y: 80))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    try await waitFor { panel.image != nil }
    panel.onAutoScroll?(.down)
    try await waitFor { pending != nil }
    let firstRead = try #require(pending)
    pending = nil
    let capturesAtRead = captures
    switch interruption {
    case .stop: panel.onStopAutoScroll?()
    case .restart:
      panel.onStopAutoScroll?()
      panel.onAutoScroll?(.up)
    case .replaceTarget: current.id = 19
    case .cancelSelection: controller.cancel()
    }
    firstRead.resume(returning: Position(value: 0.5, minimum: 0, maximum: 1))
    try await waitFor { answered && (interruption == .cancelSelection || (!panel.isAutoScrolling && captures > capturesAtRead)) }
    #expect(steps == 0 && queries == (interruption == .restart ? 2 : 1))
    switch interruption {
    case .stop: #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
    case .restart: #expect(panel.displayedHintKey == "ScreenshotLongAutoReachedEnd")
    case .replaceTarget: #expect(panel.displayedHintKey == "ScreenshotLongAutoTargetChanged")
    case .cancelSelection: #expect(!controller.isSelecting)
    }
    controller.cancel()
    let result = try await selection.value
    #expect(result == nil)
  }

  @MainActor
  private final class AnimationPhase {
    var firstFrameCaptures = 0
    var transitionCaptures = 0
    var advance = false
    var canStop = false
  }

  @Test("Auto-scroll stops safely and exports only continuous page rows",
        arguments: [false, true], AutoScrollContent.allCases)
  func automaticScrollStopAndExport(up: Bool, content: AutoScrollContent) async throws {
    let display = Self.displays[1]
    let target = ScreenshotElementDetection.Window(pid: 42, frame: display.captureFrame, id: 17)
    let width = 8, height = [.hoverCard, .settling, .animatedPulse, .speedSwitch, .animation].contains(content) ? 200 : 24
    let page = (0..<(width * (content == .speedSwitch ? 1536 : 512))).flatMap { index -> [UInt8] in
      let row = index / width, column = index % width
      return [UInt8((row * 37 + column * 19) % 239), UInt8((row * 71 + column * 13) % 239), UInt8(row % 256), 255]
    }
    let initialOffset = content == .speedSwitch ? 512 : 160
    var offset = initialOffset, steps = 0
    var lastPulse: ContinuousClock.Instant?
    var capturesDuringMotion = 0
    var local: ((NSEvent) -> NSEvent?)?
    var stopClick: (() -> Void)?
    let animation = AnimationPhase()
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { local = $0; return NSObject() },
      addGlobal: { _ in nil }, remove: { _ in }, installClickStop: { handler in
        guard animation.canStop else { return nil }
        stopClick = handler
        return { stopClick = nil }
      })
    var missing: AutoScrollPermission? = .accessibility
    var requests: [AutoScrollPermission] = []
    var hoverFrameCaptured = false
    weak var activePanel: ScrollingScreenshotPanel?
    var hintsDuringAutomaticCaptures: [String] = []
    var positionLookups: [Int] = []
    func frame(at offset: Int, phase: Int = 0) -> [UInt8] {
      var bytes = Array(page[(offset * width * 4)..<((offset + height) * width * 4)])
      if phase > 0 {
        for pixel in (32 * width)..<((height - 32) * width) {
          bytes[pixel * 4] = UInt8((pixel * 17 + phase * 67) % 251)
          bytes[pixel * 4 + 1] = UInt8((pixel * 23 + phase * 59) % 251)
          bytes[pixel * 4 + 2] = UInt8((pixel * 11 + phase * 53) % 251)
        }
      }
      return bytes
    }
    if height == 200 {
      var stitcher = ScrollingScreenshotStitcher(width: width, height: height, maximumPixels: width * 512)
      _ = stitcher.append(rgba: frame(at: initialOffset))
      _ = stitcher.append(rgba: frame(at: initialOffset, phase: 1))
      try #require(stitcher.appendResult == .unmatched && !stitcher.isLost)
      let moved = initialOffset + (up ? -4 : 4)
      if content == .animation {
        _ = stitcher.append(rgba: frame(at: initialOffset, phase: 1))
        try #require(stitcher.appendResult == .unchanged && !stitcher.isLost)
        _ = stitcher.append(rgba: frame(at: moved, phase: 2))
        try #require(stitcher.appendResult == .unmatched && stitcher.isLost)
      } else {
        _ = stitcher.append(rgba: frame(at: moved))
        try #require(stitcher.appendResult == .appended && !stitcher.isLost)
      }
    }
    let controller = ScreenshotSelectionController(displays: { [display] }, presentWindow: { _, _ in },
      captureRegion: { _, _, _ in
        if activePanel?.isAutoScrolling == true {
          hintsDuringAutomaticCaptures.append(activePanel?.displayedHintKey ?? "")
        }
        let pixels: [UInt8]
        switch (content, steps > 0) {
        case (.transientCapture, true) where steps == 1 && animation.transitionCaptures == 0:
          animation.transitionCaptures += 1
          throw ScreenshotCaptureSession.Failure.captureFailed
        case (.delayedFirstMotion, true) where lastPulse.map({ $0.duration(to: .now) < .milliseconds(1200) }) == true:
          pixels = frame(at: initialOffset)
        case (.transientFinish, true) where steps == 2 && animation.transitionCaptures == 0:
          animation.transitionCaptures += 1
          throw ScreenshotCaptureSession.Failure.captureFailed
        case (.persistentFinish, true) where steps == 2 && !animation.advance:
          pixels = frame(at: up ? 40 : 300)
        case (.movingFinish, true) where steps == 2 && !animation.advance:
          offset += up ? -1 : 1
          pixels = frame(at: offset)
        case (.delayedFinish, true) where steps == 2 && animation.transitionCaptures == 0:
          animation.transitionCaptures += 1
          try await Task.sleep(for: .milliseconds(2500))
          pixels = frame(at: offset)
        case (.missing, true) where steps == 3 && !animation.advance:
          throw ScreenshotCaptureSession.Failure.captureFailed
        case (.gap, true) where steps == 3 && !animation.advance:
          pixels = frame(at: up ? 40 : 300)
        case (_, true) where content.copiesConfirmedPortion && steps >= 2:
          pixels = frame(at: up ? 40 : 300)
        case (.animatedPulse, true) where lastPulse.map({ $0.duration(to: .now) < .milliseconds(150) }) == true:
          capturesDuringMotion += 1
          pixels = frame(at: offset, phase: capturesDuringMotion)
        case (.settling, true) where steps == 1 && animation.transitionCaptures < 2:
          animation.transitionCaptures += 1
          pixels = frame(at: offset, phase: animation.transitionCaptures)
        case (.hoverCard, true) where steps == 1 && !hoverFrameCaptured:
          hoverFrameCaptured = true
          pixels = frame(at: offset, phase: 1)
        case (.animation, true) where animation.advance:
          animation.transitionCaptures += 1
          pixels = frame(at: offset, phase: 2 + animation.transitionCaptures)
        case (.animation, true):
          animation.firstFrameCaptures += 1
          pixels = frame(at: initialOffset)
        default: pixels = frame(at: offset)
        }
        let bytes = Data(pixels)
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
      }, freezeDisplays: { _ in [] }, listWindows: { [target] }, makeScrollMonitor: { monitor },
      missingAutoScrollPermission: { missing }, requestAutoScrollPermission: { requests.append($0) },
      scrollWindowAt: { _ in target }, scrollPositionAt: { point, window in
        guard content.expectedBoundaryHint != nil else { return nil }
        #expect(point == CGPoint(x: -750, y: 550) && window == target)
        positionLookups.append(steps)
        let end: Double = up ? 0 : 1
        switch content {
        case .startsAtEdge: return .init(value: end, minimum: 0, maximum: 1)
        case .reachesEdge, .disconnectedAtEdge:
          return .init(value: steps < 2 ? 0.5 : end, minimum: 0, maximum: 1)
        case .oppositeEdge: return .init(value: 1 - end, minimum: 0, maximum: 1)
        default: return nil
        }
      },
      postScroll: { window, point, delta in
        #expect(window == target)
        #expect(point == CGPoint(x: -750, y: 550))
        #expect(delta == (up ? 5 : -5))
        steps += 1
        lastPulse = .now
        if content.expectedBoundaryHint == nil || (steps == 1 && content != .stationaryWithoutPosition) {
          offset += content == .speedSwitch ? -Int(delta) : up ? -4 : 4
        }
        return true
      })
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: NSPoint(x: 80, y: 80))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    activePanel = panel
    for _ in 0..<200 where panel.image == nil { try await Task.sleep(for: .milliseconds(10)) }
    try #require(panel.image != nil)
    panel.onAutoScroll?(up ? .up : .down)
    #expect(!panel.isAutoScrolling && window.ignoresMouseEvents && steps == 0)
    panel.onAutoScroll?(up ? .up : .down)
    #expect(requests == [.accessibility] && stopClick == nil)
    missing = .postEvents
    panel.onAutoScroll?(up ? .up : .down)
    #expect(requests == [.accessibility, .postEvents] && steps == 0)
    missing = nil
    panel.onAutoScroll?(up ? .up : .down)
    #expect(!panel.isAutoScrolling && steps == 0)
    animation.canStop = true
    panel.onAutoScroll?(up ? .up : .down)
    #expect(panel.isAutoScrolling && window.ignoresMouseEvents && panel.ignoresMouseEvents && steps == 0)
    if let expectedHint = content.expectedBoundaryHint {
      for _ in 0..<500 where panel.isAutoScrolling { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!panel.isAutoScrolling && panel.displayedHintKey == expectedHint)
      let expectedSteps = switch content {
      case .startsAtEdge: 0
      case .stationaryWithoutPosition: 1
      default: 2
      }
      #expect(steps == expectedSteps)
      #expect(positionLookups.first == 0 && positionLookups.last == steps)
      #expect(panel.hasGap == content.copiesConfirmedPortion && panel.canCopyConfirmedPortion == content.copiesConfirmedPortion)
      #expect(panel.contentView?.layer?.borderWidth == 0)
      #expect(!hintsDuringAutomaticCaptures.contains("ScreenshotLongLostTrack"))
      if content.copiesConfirmedPortion {
        panel.onEdit?()
        panel.onFinish?(true)
        let copy = try colorKey(.keyDown, "c", 8, .command)
        #expect(panel.performKeyEquivalent(with: copy))
        #expect(controller.isSelecting && !panel.isFinishing && panel.edit == nil)
      } else {
        panel.onCopyConfirmedPortion?()
        #expect(controller.isSelecting && !panel.isFinishing)
      }
    } else if content == .animation {
      for _ in 0..<200 where animation.firstFrameCaptures < 2 { try await Task.sleep(for: .milliseconds(10)) }
      try #require(animation.firstFrameCaptures >= 2 && steps == 1)
      #expect(panel.isAutoScrolling)
      animation.advance = true
      var hintsDuringRecovery: [String] = []
      for _ in 0..<300 where panel.isAutoScrolling {
        try await Task.sleep(for: .milliseconds(10))
        if panel.isAutoScrolling {
          hintsDuringRecovery.append(panel.displayedHintKey)
          #expect(panel.displayedHintKey == "ScreenshotLongAutoActive")
          #expect(panel.contentView?.layer?.borderWidth == 0)
        }
      }
      #expect(!hintsDuringRecovery.isEmpty)
      #expect(hintsDuringRecovery.allSatisfy { $0 == "ScreenshotLongAutoActive" })
      #expect(!panel.isAutoScrolling)
      #expect(panel.displayedHintKey == "ScreenshotLongAutoUncertain")
      #expect(panel.contentView?.layer?.borderWidth == 0)
      #expect(steps == 1)
      #expect(panel.canCopyConfirmedPortion)
    } else if content == .missing || content == .gap {
      for _ in 0..<500 where panel.isAutoScrolling { try await Task.sleep(for: .milliseconds(10)) }
      try #require(steps == 3 && !panel.isAutoScrolling && panel.hasGap)
      #expect(panel.displayedHintKey == (content == .missing ? "ScreenshotLongLostTrack" : "ScreenshotLongAutoUncertain"))
      panel.onEdit?()
      panel.onFinish?(up)
      try await Task.sleep(for: .milliseconds(100))
      #expect(controller.isSelecting && panel.edit == nil && steps == 3)
      offset = initialOffset + (up ? -8 : 8)
      animation.advance = true
      for _ in 0..<150 where panel.hasGap { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!panel.hasGap)
      panel.onAutoScroll?(up ? .up : .down)
      for _ in 0..<200 where steps < 4 { try await Task.sleep(for: .milliseconds(10)) }
      try #require(steps == 4)
      panel.onStopAutoScroll?()
    } else if content == .transientCapture {
      for _ in 0..<300 where steps < 3 && panel.isAutoScrolling { try await Task.sleep(for: .milliseconds(10)) }
      try #require(steps >= 3 && panel.isAutoScrolling)
      #expect(!panel.hasGap)
      #expect(panel.displayedHintKey == "ScreenshotLongAutoActive")
      #expect(!hintsDuringAutomaticCaptures.isEmpty)
      #expect(hintsDuringAutomaticCaptures.allSatisfy { $0 == "ScreenshotLongAutoActive" })
      let stop = try #require(stopClick)
      stop()
      #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
    } else if content == .delayedFirstMotion {
      for _ in 0..<200 where steps == 0 { try await Task.sleep(for: .milliseconds(10)) }
      try #require(steps == 1)
      panel.onStopAutoScroll?()
    } else {
      for _ in 0..<200 where steps < 2 { try await Task.sleep(for: .milliseconds(10)) }
      try #require(steps >= 2)
      let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      let handle = try #require(local)
      let stop = try #require(stopClick)
      stop()
      #expect(handle(click) === click)
      #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
    }
    if content == .speedSwitch {
      func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
      }
      let controls = descendants(try #require(panel.contentView)).compactMap { $0 as? NSSegmentedControl }
      let speedControl = try #require(controls.first { $0.segmentCount == 3 })
      for speed in [ScrollingScreenshotAutoScroll.Speed.standard, .fast, .slow] {
        let pausedSteps = steps
        try await Task.sleep(for: .milliseconds(250))
        #expect(steps == pausedSteps && speedControl.isEnabled)
        speedControl.selectedSegment = speed.rawValue
        #expect(panel.scrollSpeed == speed)
        panel.onAutoScroll?(up ? .up : .down)
        #expect(panel.isAutoScrolling && !speedControl.isEnabled)
        let expectedSteps = pausedSteps + 24
        for _ in 0..<1800 where steps < expectedSteps { try await Task.sleep(for: .milliseconds(10)) }
        try #require(steps >= expectedSteps && panel.isAutoScrolling)
        let stop = try #require(stopClick)
        stop()
        #expect(panel.displayedHintKey == "ScreenshotLongAutoStopped")
      }
    }
    #expect(stopClick == nil)
    if content == .animatedPulse { #expect(capturesDuringMotion == 0) }
    #expect(!panel.isAutoScrolling && window.ignoresMouseEvents && controller.isSelecting)
    let stopped = steps
    let retry = [.persistentFinish, .movingFinish, .delayedFinish].contains(content)
    if !retry && content != .immediateFinish && content != .transientFinish && content != .delayedFirstMotion {
      try await Task.sleep(for: .milliseconds(250))
    }
    #expect(steps == stopped)
    if content == .animation {
      #expect(panel.displayedHintKey == "ScreenshotLongAutoUncertain")
      panel.onFinish?(false)
      try #require(controller.isSelecting && panel.hasGap)
      animation.advance = false
      for _ in 0..<150 where panel.hasGap { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!panel.hasGap)
    }
    if content.copiesConfirmedPortion {
      let button = try #require(scrollingButton("ScreenshotLongCopyConfirmedPortion", in: panel))
      try #require(button.isEnabled)
      button.performClick(nil)
    } else {
      panel.onFinish?(false)
    }
    if retry {
      try #require(steps == 2 && panel.isFinishing)
      panel.onEdit?()
      for _ in 0..<350 where panel.isFinishing { try await Task.sleep(for: .milliseconds(10)) }
      try #require(controller.isSelecting && !panel.isFinishing && panel.edit == nil)
      if content == .persistentFinish {
        try #require(panel.hasGap && panel.displayedHintKey == "ScreenshotLongLostTrack")
        offset = initialOffset + (up ? -4 : 4)
      }
      animation.advance = true
      for _ in 0..<150 where panel.hasGap { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!panel.hasGap && panel.displayedHintKey == "ScreenshotLongFinishRetry")
      try await Task.sleep(for: .milliseconds(900))
      try #require(controller.isSelecting && steps == stopped)
      panel.onFinish?(false)
    }
    for _ in 0..<400 where controller.isSelecting { try await Task.sleep(for: .milliseconds(10)) }
    try #require(!controller.isSelecting)
    if content == .transientFinish || content == .delayedFinish { #expect(animation.transitionCaptures == 1) }
    let result = try await selection.value
    #expect(result?.pinToScreen == false)
    let data = try #require(result?.renderedData)
    let png = try #require(NSBitmapImageRep(data: data))
    let lastCapturedOffset = content == .animation ? initialOffset : offset
    let firstRow = min(initialOffset, lastCapturedOffset), lastRow = max(initialOffset, lastCapturedOffset) + height
    try #require(png.pixelsWide == width && png.pixelsHigh == lastRow - firstRow)
    let expected = Array(page[(firstRow * width * 4)..<(lastRow * width * 4)])
    var actual = [UInt8](repeating: 0, count: expected.count)
    let image = try #require(png.cgImage)
    try actual.withUnsafeMutableBytes { bytes in
      let context = try #require(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    #expect(actual == expected)
  }

  private func scrollingButton(_ key: String, in panel: ScrollingScreenshotPanel) -> NSButton? {
    let title = PinnedScreenshotWindow.localized(key)
    func find(in view: NSView) -> NSButton? {
      guard !view.isHidden else { return nil }
      if let button = view as? NSButton, button.target === panel, button.title == title { return button }
      return view.subviews.lazy.compactMap { find(in: $0) }.first
    }
    return panel.contentView.flatMap { find(in: $0) }
  }

  @Test("An automatic loss refresh retains the lost-track stop reason until tracking recovers")
  func automaticLossHint() {
    let panel = ScrollingScreenshotPanel(beside: .zero, bounds: NSRect(x: 0, y: 0, width: 1000, height: 800),
      level: 0)
    defer { panel.close() }
    panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
    panel.setAutoScrolling(false, hintKey: "ScreenshotLongLostTrack")
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    #expect(panel.contentView?.layer?.borderWidth == 1)
    panel.updateHint(capped: false, warning: .lostTrack)
    #expect(panel.displayedHintKey == "ScreenshotLongLostTrack")
    panel.updateHint(capped: false, warning: .normal, isTracking: true)
    #expect(panel.displayedHintKey == "ScreenshotLongHint")
    #expect(panel.contentView?.layer?.borderWidth == 0)
  }

  @Test("Long screenshot editor clamps extreme drags and keeps mosaic and crop ranges valid")
  func auditScrollingEditorDrags() throws {
    let context = try #require(CGContext(
      data: nil, width: 32, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(context.makeImage())
    let panel = ScrollingScreenshotPanel(
      beside: .zero, bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 10
    )
    defer { panel.close() }
    panel.showEditor(image, width: 32, height: 64, frame: NSRect(x: 20, y: 20, width: 330, height: 410))
    func scrollViews(_ view: NSView) -> [NSScrollView] {
      (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
    let content = try #require(panel.contentView)
    let editor = try #require(scrollViews(content).first?.documentView)
    func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(
        with: type, location: editor.convert(point, to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
    }
    editor.mouseDown(with: try event(.leftMouseDown, NSPoint(x: editor.bounds.midX, y: 42)))
    for point in [NSPoint(x: CGFloat.nan, y: 45), NSPoint(x: CGFloat.infinity, y: 45),
                  NSPoint(x: -100_000, y: 100_000)] {
      editor.mouseDragged(with: try event(.leftMouseDragged, point))
    }
    editor.mouseUp(with: try event(.leftMouseUp, .zero))
    let mosaic = try #require(panel.edit)
    #expect(!mosaic.cells.isEmpty)
    #expect(mosaic.cells.allSatisfy { $0.x >= 0 && $0.y >= 0 &&
      $0.x * mosaic.blockSize < mosaic.width && $0.y * mosaic.blockSize < mosaic.height })
    editor.mouseDown(with: try event(.leftMouseDown, NSPoint(x: editor.bounds.midX - 16, y: 10)))
    editor.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: editor.bounds.midX, y: CGFloat.nan)))
    editor.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: editor.bounds.midX, y: 26)))
    editor.mouseUp(with: try event(.leftMouseUp, .zero))
    let cropped = try #require(panel.edit)
    #expect(!cropped.rows.isEmpty && cropped.rows.lowerBound > 0 && cropped.rows.upperBound == 64)
  }

  @Test("Long capture backs off only after four unchanged frames and changed outcomes reset it")
  func scrollingCadence() {
    var cadence = ScrollingScreenshotCadence()
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(30)) == .milliseconds(20))
    for _ in 0..<3 {
      #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(30)) == .milliseconds(20))
      #expect(!cadence.isIdle)
    }
    for _ in 0..<8 {
      #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(30)) == .milliseconds(120))
      #expect(cadence.isIdle)
    }
    for result: ScrollingScreenshotStitcher.AppendResult in [.appended, .unmatched, .upward, .capped, .invalid] {
      #expect(cadence.delay(after: result, elapsed: .milliseconds(30)) == .milliseconds(20))
      #expect(!cadence.isIdle)
      for _ in 0..<4 { _ = cadence.delay(after: .unchanged, elapsed: .zero) }
    }
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(80)) == .milliseconds(17))
    #expect(cadence.delay(after: .unmatched, elapsed: .milliseconds(48)) == .milliseconds(17))
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(-10)) == .milliseconds(50))
  }

  @Test("Long capture panel prefers below, above, right, then left and stays on its visible screen")
  func scrollingPanelPlacement() {
    let bounds = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let size = NSSize(width: 300, height: 240)
    let cases: [(NSRect, NSRect)] = [
      (.init(x: 100, y: 400, width: 400, height: 200), .init(x: 150, y: 152, width: 300, height: 240)),
      (.init(x: 100, y: 20, width: 400, height: 200), .init(x: 150, y: 228, width: 300, height: 240)),
      (.init(x: 100, y: 560, width: 400, height: 220), .init(x: 150, y: 312, width: 300, height: 240)),
      (.init(x: 50, y: 0, width: 500, height: 800), .init(x: 558, y: 280, width: 300, height: 240)),
      (.init(x: 450, y: 0, width: 500, height: 800), .init(x: 142, y: 280, width: 300, height: 240)),
      (.init(x: 0, y: 240, width: 1000, height: 560), .init(x: 350, y: 0, width: 300, height: 240))
    ]
    for (selection, expected) in cases {
      let frame = ScrollingScreenshotPanel.placement(beside: selection, bounds: bounds, size: size)
      #expect(frame == expected)
      #expect(bounds.contains(frame))
      #expect(!frame.intersects(selection))
      let offset = NSPoint(x: -1200, y: 300)
      #expect(ScrollingScreenshotPanel.placement(
        beside: selection.offsetBy(dx: offset.x, dy: offset.y),
        bounds: bounds.offsetBy(dx: offset.x, dy: offset.y), size: size
      ) == expected.offsetBy(dx: offset.x, dy: offset.y))
    }
    let full = ScrollingScreenshotPanel.placement(beside: bounds, bounds: bounds, size: size)
    #expect(bounds.contains(full))
    #expect(full.intersects(bounds))
    let tiny = NSRect(x: 40, y: 30, width: 180, height: 120)
    #expect(ScrollingScreenshotPanel.placement(beside: tiny, bounds: tiny, size: size) == tiny)
    #expect(ScrollingScreenshotPanel.placement(beside: bounds, bounds: .zero, size: size) == .zero)
    #expect(ScrollingScreenshotPanel.placement(beside: bounds, bounds: bounds, size: .zero) == .zero)
  }

  @Test("Observed scrolling keeps a minimum wait, while quiet captures retain their idle backoff")
  func scrollingActivityCadence() {
    var cadence = ScrollingScreenshotCadence()
    for result: ScrollingScreenshotStitcher.AppendResult in [.appended, .unchanged, .unmatched, .reanchored] {
      #expect(cadence.delay(after: result, elapsed: .milliseconds(1), scrollIsActive: true) == .milliseconds(17))
    }
    for _ in 0..<4 { _ = cadence.delay(after: .unchanged, elapsed: .zero) }
    #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(20)) == .milliseconds(130))
  }

  @Test("Automatic scrolling polls settled frames less often without slowing manual activity")
  func automaticScrollingCaptureCadence() {
    var cadence = ScrollingScreenshotCadence()
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(10), automaticScroll: true) == .milliseconds(40))
    #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(10), automaticScroll: true) == .milliseconds(40))
    #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(10), automaticScroll: true) == .milliseconds(90))
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(10), automaticScroll: true) == .milliseconds(40))
    #expect(cadence.delay(after: .unchanged, elapsed: .milliseconds(10), scrollIsActive: true) == .milliseconds(17))
    #expect(cadence.delay(after: .appended, elapsed: .milliseconds(200), automaticScroll: true) == .milliseconds(17))
  }

  @Test("Region capture reuses its prepared configuration and invalidates changed inputs, failures and closure")
  func preparedRegionCaptureLifecycle() async throws {
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    var preparations = 0
    var captures = 0
    var shouldFail = false
    let session = ScreenshotCaptureSession.SelectionCapture { _ in
      preparations += 1
      return .init {
        captures += 1
        if shouldFail { throw ScreenshotCaptureSession.Failure.captureFailed }
        return image
      }
    }
    var display = Self.displays[0]
    let rectangle = display.captureFrame.insetBy(dx: 20, dy: 20)
    _ = try await session.capture(on: display, rectangle: rectangle, excluding: [1])
    _ = try await session.capture(on: display, rectangle: rectangle, excluding: [1])
    #expect(preparations == 1 && captures == 2)
    _ = try await session.capture(on: display, rectangle: rectangle, excluding: [1, 2])
    #expect(preparations == 2)
    display.displayID &+= 1
    _ = try await session.capture(on: display, rectangle: rectangle, excluding: [1, 2])
    #expect(preparations == 3)
    _ = try await session.capture(on: display, rectangle: rectangle.insetBy(dx: 1, dy: 1), excluding: [1, 2])
    #expect(preparations == 4)
    shouldFail = true
    await #expect(throws: ScreenshotCaptureSession.Failure.self) {
      try await session.capture(on: display, rectangle: rectangle.insetBy(dx: 1, dy: 1), excluding: [1, 2])
    }
    shouldFail = false
    _ = try await session.capture(on: display, rectangle: rectangle.insetBy(dx: 1, dy: 1), excluding: [1, 2])
    #expect(preparations == 5)
    session.reset()
    _ = try await session.capture(on: display, rectangle: rectangle.insetBy(dx: 1, dy: 1), excluding: [1, 2])
    #expect(preparations == 6)
  }

  @Test("Resetting region capture while preparing prevents stale configuration reuse")
  func regionCaptureResetDuringPreparation() async throws {
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let (events, continuation) = AsyncStream<Void>.makeStream()
    var resume: CheckedContinuation<Void, Never>?
    var captures = 0
    let session = ScreenshotCaptureSession.SelectionCapture { _ in
      await withCheckedContinuation { pending in
        resume = pending
        continuation.yield(())
      }
      return .init { captures += 1; return image }
    }
    let display = Self.displays[0]
    let task = Task { try await session.capture(on: display, rectangle: display.captureFrame, excluding: [1]) }
    var iterator = events.makeAsyncIterator()
    _ = await iterator.next()
    session.reset()
    resume?.resume()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(captures == 0)
  }

  @Test("Prepared region capture releases the cached resource when the session ends")
  func regionCaptureReleasesPreparedResource() async throws {
    final class Resource {}
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    weak var resource: Resource?
    let session = ScreenshotCaptureSession.SelectionCapture { _ in
      let retained = Resource()
      resource = retained
      return .init {
        withExtendedLifetime(retained) { image }
      }
    }
    let display = Self.displays[0]
    _ = try await session.capture(on: display, rectangle: display.captureFrame, excluding: [1])
    #expect(resource != nil)
    session.reset()
    #expect(resource == nil)
  }

  @Test("Scroll events waking the capture loop cannot skip its minimum frame interval")
  func scrollingActivityWakeKeepsFrameInterval() async throws {
    var captures: [ContinuousClock.Instant] = []
    let controller = ScreenshotSelectionController(displays: { [Self.displays[0]] },
      presentWindow: { _, _ in }, captureRegion: { _, rectangle, _ in
        captures.append(.now)
        return NSImage(size: rectangle.size, flipped: false) { bounds in
          NSColor.white.setFill(); bounds.fill(); return true
        }
      }, freezeDisplays: { _ in [] }, listWindows: { [] })
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: NSPoint(x: 80, y: 80))
    window.onLongScreenshot?()
    let panel = try #require(window.scrollingPanel)
    for _ in 0..<100 {
      if captures.count >= 4 { break }
      panel.onScrollActivity?()
      try await Task.sleep(for: .milliseconds(2))
    }
    controller.cancel()
    _ = try await task.value
    try #require(captures.count >= 4)
    for (previous, next) in zip(captures, captures.dropFirst()) {
      #expect(previous.duration(to: next) >= .milliseconds(17))
    }
  }

  @Test("Activity monitors only observe events, tolerate missing global monitoring and remove tokens once")
  func scrollingActivityMonitor() throws {
    var local: ((NSEvent) -> NSEvent?)?
    var global: ((NSEvent) -> Void)?
    var removed = 0
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { local = $0; return NSObject() },
      addGlobal: { global = $0; return NSObject() }, remove: { _ in removed += 1 })
    var observed = 0
    monitor.start { _ in observed += 1 }
    let cgEvent = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
      wheelCount: 2, wheel1: -40, wheel2: 17, wheel3: 0))
    let event = try #require(NSEvent(cgEvent: cgEvent))
    #expect(local?(event) === event)
    global?(event)
    #expect(observed == 2)
    #expect(cgEvent.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -40)
    #expect(cgEvent.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 17)
    monitor.stop()
    monitor.stop()
    #expect(removed == 2)
    let unavailable = ScrollingScreenshotActivityMonitor(addLocal: { _ in nil },
      addGlobal: { _ in nil }, remove: { _ in Issue.record("Removed a nonexistent monitor") })
    unavailable.start { _ in }
    unavailable.stop()
  }

  @Test("Long capture removes its activity monitors on copy, pin, Cancel, Escape and capture errors",
        arguments: ["copy", "pin", "cancel", "escape", "error"])
  func scrollingMonitorLifecycle(action: String) async throws {
    var installed = 0
    var removed = 0
    let monitor = ScrollingScreenshotActivityMonitor(addLocal: { _ in installed += 1; return NSObject() },
      addGlobal: { _ in installed += 1; return NSObject() }, remove: { _ in removed += 1 })
    let controller = ScreenshotSelectionController(displays: { [Self.displays[0]] },
      presentWindow: { _, _ in }, captureRegion: { _, rectangle, _ in
        if action == "error" { throw ScreenshotCaptureSession.Failure.captureFailed }
        return NSImage(size: rectangle.size, flipped: false) { bounds in
          NSColor.white.setFill(); bounds.fill(); return true
        }
      }, freezeDisplays: { _ in [] }, listWindows: { [] }, makeScrollMonitor: { monitor })
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 20))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.onLongScreenshot?()
    #expect(installed == 2)
    if action != "error" {
      for _ in 0..<100 {
        if window.scrollingPanel?.image != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      let panel = try #require(window.scrollingPanel)
      if action == "copy" || action == "pin" { panel.onFinish?(action == "pin") }
      else if action == "cancel" { panel.onCancel?() }
      else {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1B}",
          charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        panel.keyDown(with: event)
      }
    }
    if action == "error" {
      await #expect(throws: ScreenshotCaptureSession.Failure.captureFailed) { try await task.value }
    } else {
      _ = try await task.value
    }
    #expect(removed == 2)
    #expect(controller.windows.isEmpty)
    controller.cancel()
    #expect(removed == 2)
  }

  @Test("Panel non-control areas pass input through without event posting and buttons remain clickable")
  func scrollingPanelWheel() throws {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 10)
    defer { panel.close() }
    let content = try #require(panel.contentView)
    content.layoutSubtreeIfNeeded()
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap(descendants)
    }
    let views = descendants(content)
    let directions = try #require(views.compactMap { $0 as? NSSegmentedControl }.first)
    #expect(directions.segmentCount == 2 && !directions.isEnabled)
    let speed = try #require(views.compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 3 })
    #expect(speed.selectedSegment == 0 && panel.scrollSpeed == .slow)
    speed.selectedSegment = 2
    #expect(panel.scrollSpeed == .fast)
    let buttons = views.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor && $0.target === panel }
    #expect(buttons.count == 4)
    for control in [directions as NSControl, speed] + buttons {
      let frame = panel.convertToScreen(control.convert(control.bounds, to: nil))
      #expect(!frame.isEmpty && panel.frame.contains(frame))
      panel.updateMousePassthrough(at: NSPoint(x: frame.midX, y: frame.midY))
      #expect(!panel.ignoresMouseEvents)
    }
    let preview = try #require(views.compactMap { $0 as? NSImageView }.first { $0.imageScaling == .scaleProportionallyUpOrDown })
    #expect(preview.bounds.height >= 100)
    let frame = panel.convertToScreen(preview.convert(preview.bounds, to: nil))
    panel.updateMousePassthrough(at: NSPoint(x: frame.midX, y: frame.midY))
    #expect(panel.ignoresMouseEvents)
    #expect(ScrollingScreenshotPanel.ignoresMouse(at: .zero, controls: []))
    panel.close()
  }

  @Test("Long capture panel monitors follow visibility across direct ordering and close")
  func scrollingPanelMonitorLifecycle() {
    let panel = ScrollingScreenshotPanel(beside: .zero,
      bounds: NSRect(x: 0, y: 0, width: 1000, height: 800), level: 10)
    defer { panel.close() }
    #expect(!panel.isMonitoringScrollEvents)
    panel.orderFrontRegardless()
    #expect(panel.isMonitoringScrollEvents)
    panel.orderOut(nil)
    #expect(!panel.isMonitoringScrollEvents)
    panel.orderFrontRegardless()
    #expect(panel.isMonitoringScrollEvents)
    panel.order(.out, relativeTo: 0)
    #expect(!panel.isMonitoringScrollEvents)
    panel.orderFrontRegardless()
    #expect(panel.isMonitoringScrollEvents)
    panel.close()
    #expect(!panel.isMonitoringScrollEvents)
  }

  @Test("Overlay damage includes old and new borders, clips to bounds, and handles empty highlights")
  func overlayDirtyRect() {
    let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
    let old = NSRect(x: 20, y: 30, width: 60, height: 40)
    let new = NSRect(x: 100, y: 120, width: 80, height: 50)
    #expect(ScreenshotSelectionView.dirtyRect(from: old, to: new, in: bounds) ==
      NSRect(x: 12, y: 22, width: 176, height: 156))
    #expect(ScreenshotSelectionView.dirtyRect(from: old, to: nil, in: bounds) == old.insetBy(dx: -8, dy: -8))
    #expect(ScreenshotSelectionView.dirtyRect(from: nil, to: new, in: bounds) == new.insetBy(dx: -8, dy: -8))
    #expect(ScreenshotSelectionView.dirtyRect(from: nil, to: nil, in: bounds) == nil)
    #expect(ScreenshotSelectionView.dirtyRect(from: .zero, to: nil, in: bounds) == nil)
    #expect(ScreenshotSelectionView.dirtyRect(from: bounds, to: new, in: bounds) == bounds)
  }

  @Test("Hover failures back off exponentially to eight seconds", arguments: [false, true])
  func probeBackoffGrowth(timeout: Bool) {
    var backoff = ScreenshotProbeBackoff()
    var now: TimeInterval = 100
    for delay: TimeInterval in [0.5, 1, 2, 4, 8, 8, 8] {
      expectProbe(backoff.begin(pid: 1, now: now))
      if timeout { backoff.timeOut(pid: 1, now: now) }
      backoff.complete(pid: 1, outcome: .cannotComplete, now: now)
      expectProbe(!backoff.begin(pid: 1, now: now + delay - 0.001))
      now += delay
    }
    expectProbe(backoff.begin(pid: 1, now: now))
  }

  @Test("Successful hover probes reset the app's failure history")
  func probeBackoffReset() {
    var backoff = ScreenshotProbeBackoff()
    expectProbe(backoff.begin(pid: 1, now: 0))
    backoff.complete(pid: 1, outcome: .cannotComplete, now: 0)
    expectProbe(backoff.begin(pid: 1, now: 0.5))
    backoff.complete(pid: 1, outcome: .success, now: 0.5)
    expectProbe(backoff.begin(pid: 1, now: 0.5))
    backoff.complete(pid: 1, outcome: .cannotComplete, now: 0.5)
    expectProbe(!backoff.begin(pid: 1, now: 0.999))
    expectProbe(backoff.begin(pid: 1, now: 1))
  }

  @Test("Native calls keep their per-app slot after timeout and other apps are independent")
  func probeBackoffInFlight() {
    var backoff = ScreenshotProbeBackoff()
    expectProbe(backoff.begin(pid: 1, now: 0))
    expectProbe(!backoff.begin(pid: 1, now: 0))
    backoff.timeOut(pid: 1, now: 1)
    backoff.timeOut(pid: 1, now: 2)
    expectProbe(!backoff.begin(pid: 1, now: 100))
    expectProbe(backoff.begin(pid: 2, now: 100))
    backoff.complete(pid: 2, outcome: .success, now: 100)
    expectProbe(!backoff.complete(pid: 1, outcome: .success, now: 100))
    expectProbe(!backoff.begin(pid: 1, now: 100.499))
    expectProbe(backoff.begin(pid: 1, now: 100.5))
    backoff.complete(pid: 1, outcome: .cannotComplete, now: 100.5)
    expectProbe(!backoff.begin(pid: 1, now: 101.499))
    expectProbe(backoff.begin(pid: 2, now: 100.5))
    expectProbe(backoff.begin(pid: 1, now: 101.5))
  }

  @Test("Timed out native calls keep their slot across pointer moves and fall back to window bounds")
  func timedOutHoverProbe() async throws {
    #expect(ScreenshotElementDetection.applicationMessagingTimeout > 0)
    #expect(ScreenshotElementDetection.applicationMessagingTimeout <= 0.25)
    #expect(ScreenshotElementDetection.elementMessagingTimeout > 0)
    #expect(ScreenshotElementDetection.elementMessagingTimeout <= 0.25)
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    defer { view.finishInteraction() }
    let left = NSRect(x: 0, y: 0, width: 200, height: 300)
    let right = NSRect(x: 200, y: 0, width: 200, height: 300)
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    let otherChild = NSRect(x: 220, y: 30, width: 60, height: 30)
    let worker = SelectionProbeWorker()
    defer { worker.release.signal() }
    view.findElementWindow = { point in .init(pid: point.x < 200 ? 1 : 2, frame: point.x < 200 ? left : right) }
    view.findElements = { _, window in
      if window.pid == 1 {
        worker.run()
        return .init(rectangles: [child])
      }
      return .init(rectangles: [otherChild])
    }
    try hover(view, x: 50)
    try await Task.sleep(for: ScreenshotElementProbe.timeout + .milliseconds(100))
    #expect(view.snapRectangle(near: NSPoint(x: 50, y: 40)) == left)
    for x in stride(from: 60, through: 150, by: 10) {
      try hover(view, x: CGFloat(x))
      #expect(view.snapRectangle(near: NSPoint(x: x, y: 40)) == left)
    }
    #expect(worker.calls == 1)
    try hover(view, x: 250)
    for _ in 0..<100 {
      if view.snapRectangle(near: NSPoint(x: 250, y: 40)) == otherChild { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: NSPoint(x: 250, y: 40)) == otherChild)
    worker.release.signal()
    try await Task.sleep(for: .milliseconds(100))
    try hover(view, x: 60)
    #expect(view.snapRectangle(near: NSPoint(x: 60, y: 40)) == left)
    #expect(worker.calls == 1)
    try await Task.sleep(for: .milliseconds(550))
    try hover(view, x: 66)
    for _ in 0..<100 {
      if view.snapRectangle(near: NSPoint(x: 66, y: 40)) == child { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: NSPoint(x: 66, y: 40)) == child)
    #expect(worker.calls == 2)
  }

  @Test("Window snapshots load off-main once per selection, including empty and live overlays",
        arguments: [false, true], [false, true])
  func selectionWindowSnapshot(frozen: Bool, empty: Bool) async throws {
    let source = SelectionProbeWorker()
    defer { source.release.signal() }
    let nativeFrame = NSRect(x: 10, y: 20, width: 200, height: 100)
    let localFrame = NSRect(x: 10, y: 480, width: 200, height: 100)
    let snapshot: [ScreenshotElementDetection.Window] = empty ? [] : [.init(pid: 1, frame: nativeFrame)]
    let image = frozen ? try colorPickerImage() : nil
    let controller = controller(frozen: [image, nil], listWindows: {
      #expect(!Thread.isMainThread)
      source.run()
      return snapshot
    })
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    for _ in 0..<100 {
      if source.calls > 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(source.calls == 1)
    #expect(!controller.isSelecting)
    source.release.signal()
    try await waitForSelection(controller)
    let view = try #require(controller.windows.first?.selectionView)
    view.elementProbe = ScreenshotElementProbe()
    let probes = SelectionProbeWorker()
    probes.release.signal()
    view.findElements = { _, window in
      probes.run()
      return .init(rectangles: [window.frame], outcome: .cannotComplete)
    }
    view.moveHover(to: NSPoint(x: 50, y: 500))
    for _ in 0..<100 {
      if empty || view.snapRectangle(near: NSPoint(x: 50, y: 500)) != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    for x in stride(from: 60, through: 150, by: 5) {
      let point = NSPoint(x: x, y: 500)
      #expect(view.findElementWindow?(point)?.frame == (empty ? nil : localFrame))
      view.moveHover(to: point)
      #expect(view.snapRectangle(near: point) == (empty ? nil : localFrame))
    }
    #expect(source.calls == 1)
    #expect(probes.calls == (empty ? 0 : 1))
    controller.cancel()
    #expect(try await selection.value == nil)
    let nextSelection = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    #expect(source.calls == 2)
    controller.cancel()
    #expect(try await nextSelection.value == nil)
  }

  @Test("Late probe results cannot replace a newer hover generation", arguments: [false, true])
  func hoverProbeGeneration(returnToFirstApp: Bool) async throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    defer { view.finishInteraction() }
    let left = NSRect(x: 0, y: 0, width: 200, height: 300)
    let right = NSRect(x: 200, y: 0, width: 200, height: 300)
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    let otherChild = NSRect(x: 220, y: 30, width: 60, height: 30)
    let worker = SelectionProbeWorker()
    defer { worker.release.signal() }
    view.findElementWindow = { point in .init(pid: point.x < 200 ? 1 : 2, frame: point.x < 200 ? left : right) }
    view.findElements = { _, window in
      if window.pid == 1 {
        worker.run()
        return .init(rectangles: [child])
      }
      return .init(rectangles: [otherChild])
    }
    try hover(view, x: 50)
    try hover(view, x: 250)
    for _ in 0..<100 {
      if view.snapRectangle(near: NSPoint(x: 250, y: 40)) == otherChild { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: NSPoint(x: 250, y: 40)) == otherChild)
    if returnToFirstApp { try hover(view, x: 50) }
    worker.release.signal()
    try await Task.sleep(for: .milliseconds(100))
    let point = NSPoint(x: returnToFirstApp ? 50 : 250, y: 40)
    #expect(view.snapRectangle(near: point) == (returnToFirstApp ? left : otherChild))
    #expect(worker.calls == 1)
  }

  @Test("Selection constructs toolbar controls only for a valid selection and can close without them")
  func deferredSelectionToolbar() {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let window = ScreenshotSelectionWindow(frame: frame, visibleFrame: frame, scale: 1, pinImmediately: false)
    #expect(!window.isToolbarPrepared)
    #expect(window.toolButtons.isEmpty)
    window.showToolbar(beside: nil)
    #expect(!window.isToolbarPrepared)
    window.showToolbar(beside: NSRect(x: 20, y: 30, width: 200, height: 150))
    #expect(window.isToolbarPrepared)
    #expect(!window.toolButtons.isEmpty)
    let buttons = window.toolButtons
    window.showToolbar(beside: NSRect(x: 30, y: 40, width: 210, height: 160))
    #expect(window.toolButtons == buttons)
    window.close()
    let cancelled = ScreenshotSelectionWindow(frame: frame, visibleFrame: frame, scale: 1, pinImmediately: false)
    cancelled.close()
    #expect(!cancelled.isToolbarPrepared)
  }

  @Test("Long capture makes overlays live and click-through and cancel cleans up the panel")
  func scrollingSelectionLifecycle() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.beginLongScreenshot()
    let panel = try #require(window.scrollingPanel)
    #expect(controller.windows.allSatisfy { $0.ignoresMouseEvents && $0.selectionView.isScrolling })
    #expect(controller.windows.allSatisfy { $0.selectionView.frozen == nil && $0.annotationToolbar.isHidden })
    #expect(controller.windows.allSatisfy {
      $0.selectionView.onCapture == nil && $0.loadSelectionImage == nil && $0.onOutput == nil && $0.onLongScreenshot == nil
    })
    #expect(panel.level.rawValue > window.level.rawValue)
    controller.cancel()
    #expect(try await task.value == nil)
    #expect(window.scrollingPanel == nil)
    #expect(!panel.isVisible)
    #expect(controller.windows.isEmpty)
  }

  @Test("Long capture retries a missing first frame once and reports persistent failure", arguments: [false, true])
  func scrollingCaptureFailure(recovers: Bool) async throws {
    var attempts = 0
    let controller = ScreenshotSelectionController(
      displays: { Self.displays }, presentWindow: { _, _ in },
      captureRegion: { _, rectangle, _ in
        attempts += 1
        guard recovers, attempts > 1 else { throw ScreenshotCaptureSession.Failure.captureFailed }
        return NSImage(size: rectangle.size, flipped: false) { bounds in
          NSColor.white.setFill()
          bounds.fill()
          return true
        }
      },
      freezeDisplays: { _ in [] }, listWindows: { [] }
    )
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.beginLongScreenshot()
    if recovers {
      let panel = try #require(window.scrollingPanel)
      for _ in 0..<200 where panel.image == nil { try await Task.sleep(for: .milliseconds(10)) }
      try #require(panel.image != nil && !panel.hasGap && attempts >= 2)
      panel.onFinish?(false)
      #expect(try await task.value?.renderedData != nil)
    } else {
      await #expect(throws: ScreenshotCaptureSession.Failure.captureFailed) { try await task.value }
      #expect(attempts == 2)
    }
    #expect(window.scrollingPanel == nil)
    #expect(controller.windows.isEmpty)
  }

  @Test("Long capture releases frozen displays while selection is still active")
  func scrollingReleasesFrozenDisplays() async throws {
    weak var frozenImage: CGImage?
    func hasFrozenImage() -> Bool { frozenImage != nil }
    let controller = ScreenshotSelectionController(
      displays: { [Self.displays[0]] }, pointerLocation: { NSPoint(x: -1000, y: -1000) }, presentWindow: { _, _ in },
      captureRegion: { _, rectangle, _ in
        NSImage(size: rectangle.size, flipped: false) { bounds in
          NSColor.white.setFill()
          bounds.fill()
          return true
        }
      },
      freezeDisplays: { _ in
        autoreleasepool {
          let context = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          let image = context?.makeImage()
          frozenImage = image
          return [image]
        }
      }, listWindows: { [] }
    )
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    #expect(hasFrozenImage())
    let window = try #require(controller.windows.first)
    autoreleasepool {
      window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
      window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
      window.beginLongScreenshot()
    }
    try #require(window.selectionView.isScrolling && window.scrollingPanel != nil && window.selectionView.frozen == nil)
    for _ in 0..<2 {
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      autoreleasepool {
        window.displayIfNeeded()
        CATransaction.flush()
      }
    }
    #expect(controller.isSelecting)
    #expect(!hasFrozenImage())
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("Clearing the pixel loupe source releases the sampled parent image")
  func clearingLoupeReleasesSource() throws {
    let loupe = ScreenshotPixelLoupe()
    weak var sampledImage: CGImage?
    try autoreleasepool {
      let context = try #require(CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let image = try #require(context.makeImage())
      sampledImage = image
      loupe.source = image
      loupe.update(near: NSPoint(x: 30, y: 40), in: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
    #expect(sampledImage != nil && loupe.color != nil)
    autoreleasepool { loupe.source = nil }
    #expect(sampledImage == nil)
    #expect(loupe.color == nil)
  }

  @Test("Closing a long capture releases all overlays and its control panel")
  func scrollingWindowsReleased() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let selection = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    weak var overlay: ScreenshotSelectionWindow?
    weak var other: ScreenshotSelectionWindow?
    weak var controls: ScrollingScreenshotPanel?
    let check: @MainActor () throws -> Void = {
      let window = try #require(controller.windows.first)
      overlay = window
      try #require(controller.windows.count == 2)
      other = controller.windows.last
      window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
      window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
      window.beginLongScreenshot()
      controls = window.scrollingPanel
      try #require(controls?.isVisible == true)
      let deadline = ContinuousClock.now + .seconds(2)
      while controls?.image == nil && ContinuousClock.now < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      try #require(controls?.image != nil)
      controller.cancel()
    }
    try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, any Error>) in
      RunLoop.main.perform {
        MainActor.assumeIsolated {
          result.resume(with: Result { try autoreleasepool(invoking: check) })
        }
      }
    }
    #expect(try await selection.value == nil)
    for _ in 0..<100 where overlay != nil || other != nil || controls != nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(overlay == nil && other == nil && controls == nil)
  }

  @Test("Long capture outputs the full PNG from preview or editor", arguments: [false, true], [false, true])
  func scrollingOutput(pin: Bool, edit: Bool) async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.beginLongScreenshot()
    let panel = try #require(window.scrollingPanel)
    for _ in 0..<100 {
      if panel.image != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let preview = try #require(panel.image)
    #expect(preview.width <= 264 && preview.height <= 120)
    if edit {
      panel.onEdit?()
      for _ in 0..<200 where panel.edit == nil { try await Task.sleep(for: .milliseconds(10)) }
      try #require(panel.edit != nil && !panel.isFinishing)
      #expect(!panel.isMonitoringScrollEvents && !panel.canBeginAutoScroll)
    }
    panel.onFinish?(pin)
    for _ in 0..<300 where controller.isSelecting { try await Task.sleep(for: .milliseconds(10)) }
    try #require(!controller.isSelecting)
    let selection = try #require(try await task.value)
    let data = try #require(selection.renderedData)
    let image = try ScreenshotCaptureSession.ValidatedImage.validate(data).image
    let source = try #require(selection.image)
    #expect(source.width == image.width && source.height == image.height)
    if pin {
      #expect(selection.previewImage == nil)
    } else {
      let thumbnail = try #require(selection.previewImage)
      #expect(thumbnail.width <= 440 && thumbnail.height <= 300)
      let fullImage = NSImage(cgImage: source, size: .zero)
      let displayedImage = ScreenshotCapture.previewImage(for: fullImage, thumbnail: thumbnail)
      #expect(displayedImage !== fullImage)
      #expect(displayedImage.size.width <= CGFloat(thumbnail.width))
      #expect(displayedImage.size.height <= CGFloat(thumbnail.height))
    }
    #expect(image.width > preview.width && image.height > preview.height)
    #expect(selection.renderedScale == CGSize(width: 2, height: 2))
    #expect(selection.pinToScreen == pin)
    #expect(controller.windows.isEmpty && !panel.isVisible)
  }

  @Test("Finishing a long capture without an image closes every overlay")
  func scrollingEmptyOutput() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.beginLongScreenshot()
    let panel = try #require(window.scrollingPanel)
    panel.onFinish?(false)
    for _ in 0..<100 where controller.isSelecting {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!controller.isSelecting)
    #expect(try await task.value == nil)
    #expect(controller.windows.isEmpty && !panel.isVisible)
  }

  @Test("Cancelling during background output cannot complete a later selection")
  func scrollingOutputCancellation() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 220, y: 180))
    window.beginLongScreenshot()
    let panel = try #require(window.scrollingPanel)
    panel.onFinish?(false)
    controller.cancel()
    #expect(try await task.value == nil)
    let next = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.isSelecting)
    controller.cancel()
    #expect(try await next.value == nil)
  }

  @Test("The glass selection hint does not intercept selection gestures")
  func selectionGlassHitTesting() throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600), scale: 2, pinImmediately: false
    )
    view.layoutSubtreeIfNeeded()
    let hint = try #require(view.subviews.first { $0 is GlassSurfaceView && !$0.isHidden })
    #expect(!hint.frame.isEmpty)
    #expect(view.bounds.contains(hint.frame))
    #expect(hint.hitTest(NSPoint(x: hint.frame.midX, y: hint.frame.midY)) == nil)
    view.beginSelection(at: NSPoint(x: 20, y: 20))
    view.endSelection(at: NSPoint(x: 140, y: 150))
    view.layoutSubtreeIfNeeded()
    #expect(view.selectedRect?.size == NSSize(width: 120, height: 130))
    #expect(hint.frame.minY >= 150)
  }

  @Test("Reverse drags remain inside the display")
  func dragGeometry() {
    let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
    let rectangle = ScreenshotSelectionView.rectangle(
      from: NSPoint(x: 700, y: 500), to: NSPoint(x: -50, y: 700), bounds: bounds
    )
    #expect(rectangle == NSRect(x: 0, y: 500, width: 700, height: 100))
    #expect(bounds.contains(rectangle))
  }

  @Test("A drag ignores nonfinite AppKit pointer coordinates")
  func invalidSelectionDrag() throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    defer { view.finishInteraction() }
    func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
    }
    let invalid = NSPoint(x: CGFloat.nan, y: 120)
    var begins = 0
    var finished: NSRect?
    view.onBegin = { begins += 1 }
    view.onValidSelection = { finished = $0 }
    view.mouseDown(with: try event(.leftMouseDown, at: invalid))
    #expect(begins == 0)
    view.mouseDown(with: try event(.leftMouseDown, at: NSPoint(x: 50, y: 50)))
    view.mouseDragged(with: try event(.leftMouseDragged, at: NSPoint(x: 100, y: 100)))
    let selected = try #require(view.selectedRect)
    view.mouseMoved(with: try event(.mouseMoved, at: invalid))
    view.mouseDragged(with: try event(.leftMouseDragged, at: invalid))
    #expect(view.selectedRect == selected)
    view.mouseDragged(with: try event(.leftMouseDragged, at: NSPoint(x: 150, y: 125)))
    let expected = NSRect(x: 50, y: 50, width: 100, height: 75)
    #expect(view.selectedRect == expected)
    view.mouseUp(with: try event(.leftMouseUp, at: invalid))
    #expect(finished == expected)
  }

  @Test("AppKit coordinates map to capture coordinates on left and upper displays")
  func displayCoordinates() {
    let left = ScreenshotSelectionController.Display(
      frame: NSRect(x: -1200, y: -200, width: 1200, height: 800),
      captureFrame: NSRect(x: -1200, y: 300, width: 1200, height: 800), scale: 2
    )
    let above = ScreenshotSelectionController.Display(
      frame: NSRect(x: 0, y: 900, width: 1200, height: 800),
      captureFrame: NSRect(x: 0, y: -800, width: 1200, height: 800), scale: 1
    )
    let local = NSRect(x: 100, y: 200, width: 300, height: 250)
    #expect(ScreenshotSelectionController.captureRectangle(local, display: left) ==
      NSRect(x: -1100, y: 650, width: 300, height: 250))
    #expect(ScreenshotSelectionController.captureRectangle(local, display: above) ==
      NSRect(x: 100, y: -450, width: 300, height: 250))
    let capture = ScreenshotSelectionController.captureRectangle(
      NSRect(x: 10.2, y: 30.3, width: 100.4, height: 80.5), display: above
    )
    let screen = ScreenshotSelectionController.screenRectangle(capture, display: above)
    #expect(screen == NSRect(x: 10, y: 930, width: 101, height: 81))
    #expect(ScreenshotSelectionController.captureRectangle(
      screen.offsetBy(dx: -above.frame.minX, dy: -above.frame.minY), display: above
    ) == capture)
    #expect(ScreenshotCaptureSession.sourceRectangle(
      capture, displayFrame: above.captureFrame
    ) == NSRect(x: 10, y: 689, width: 101, height: 81))
  }

  @Test("Adjacent selections share raster edges in a scaled display mode, including a frozen crop")
  func scaledDisplayPixels() throws {
    let frame = CGRect(x: -1200, y: 300, width: 3, height: 4)
    let display = ScreenshotSelectionController.Display(
      frame: frame, captureFrame: frame, scale: 2, modePixelSize: CGSize(width: 8, height: 10)
    )
    let left = CGRect(x: frame.minX, y: frame.minY, width: 1, height: 4)
    let right = CGRect(x: frame.minX + 1, y: frame.minY, width: 2, height: 4)
    let leftPixels = display.pixelBounds(for: left)
    let rightPixels = display.pixelBounds(for: right)
    #expect(leftPixels == CGRect(x: 0, y: 0, width: 3, height: 10))
    #expect(rightPixels == CGRect(x: 3, y: 0, width: 5, height: 10))
    #expect(leftPixels.union(rightPixels).size == display.pixelSize)

    let frozen = try colorPickerImage()
    let crop = try #require(ScreenshotSelectionController.crop(frozen, to: right, display: display))
    #expect(crop.width == 1 && crop.height == 2)
    #expect(ScreenshotPixelLoupe.sample(crop, at: .zero)?.hex == "#04A0FF")
  }

  @Test("Copy and dedicated pinning close every overlay without capturing for edit",
        arguments: [false, true])
  func releaseActions(pinToScreen: Bool) async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: pinToScreen) }
    try await waitForSelection(controller)
    let windows = controller.windows
    #expect(windows.count == 2)
    for window in windows {
      #expect(window.level.rawValue == Int(CGWindowLevelForKey(.overlayWindow)))
      #expect(window.level.rawValue > NSWindow.Level.popUpMenu.rawValue)
      #expect(window.level.rawValue < NSWindow.Level.screenSaver.rawValue)
      #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]))
      #expect(window.styleMask.contains(.nonactivatingPanel))
      #expect(!window.isOpaque)
      #expect(window.canBecomeKey)
      #expect(!window.isReleasedWhenClosed)
    }
    let view = try #require(windows.first?.selectionView)
    view.beginSelection(at: NSPoint(x: 10, y: 20))
    view.endSelection(at: NSPoint(x: 110, y: 80))
    if !pinToScreen {
      #expect(controller.isSelecting)
      view.captureSelection(pinToScreen: false)
    }
    let result = try #require(try await task.value)
    #expect(result.pinToScreen == pinToScreen)
    #expect(result.renderedData == nil)
    #expect(result.captureRect == NSRect(x: 10, y: 520, width: 100, height: 60))
    #expect(result.anchor == NSPoint(x: 60, y: 50))
    #expect(result.screenRect == NSRect(x: 10, y: 20, width: 100, height: 60))
    #expect(!controller.isSelecting)
    #expect(controller.windows.isEmpty)
    #expect(windows.allSatisfy { !$0.isVisible && $0.onCancel == nil })
    controller.cancel()
    view.captureSelection(pinToScreen: true)
  }

  @Test("The pointer's display gets keyboard focus last, with a fallback outside any display",
        arguments: [false, true])
  func keyboardWindow(pointerOnSecondaryDisplay: Bool) async throws {
    var presentation: [(window: ScreenshotSelectionWindow, wantsKeyboard: Bool)] = []
    let pointer = pointerOnSecondaryDisplay ? NSPoint(x: -100, y: 100) : NSPoint(x: 800, y: 600)
    let controller = controller(pointer: pointer, presentWindow: { window, wantsKeyboard in
      presentation.append((window, wantsKeyboard))
    })
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let keyboardIndex = pointerOnSecondaryDisplay ? 1 : 0
    #expect(presentation.map(\.wantsKeyboard) == [false, true])
    #expect(presentation.first?.window === controller.windows[1 - keyboardIndex])
    #expect(presentation.last?.window === controller.windows[keyboardIndex])
    #expect(presentation.allSatisfy { $0.window.animationBehavior == .none })
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("The dedicated capture-and-pin action finishes as soon as the mouse is released")
  func pinOnRelease() async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: true) }
    try await waitForSelection(controller)
    let view = try #require(controller.windows.first?.selectionView)
    view.beginSelection(at: NSPoint(x: 20, y: 30))
    view.endSelection(at: NSPoint(x: 220, y: 180))
    let result = try #require(try await task.value)
    #expect(result.pinToScreen)
    #expect(result.captureRect == NSRect(x: 20, y: 420, width: 200, height: 150))
    #expect(controller.windows.isEmpty)
  }

  @Test("One click on a drawing tool starts editing in the same selection window")
  func editInSelection() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let windows = controller.windows
    let window = try #require(windows.first)
    let view = window.selectionView
    view.beginSelection(at: NSPoint(x: 20, y: 30))
    view.endSelection(at: NSPoint(x: 220, y: 180))
    #expect(controller.isSelecting)
    #expect(!window.annotationToolbar.isHidden && window.canvas == nil)
    let toolbarFrame = window.annotationToolbar.frame
    window.swatches[3].performClick(nil)
    #expect(window.canvas == nil)
    window.toolButtons[1].performClick(nil)
    for _ in 0..<100 {
      if window.canvas != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let canvas = try #require(window.canvas)
    #expect(window.canvas.superview === view)
    #expect(controller.windows.first === window)
    #expect(window.annotationToolbar.frame == toolbarFrame)
    #expect(canvas.frame == view.selectedRect)
    #expect(canvas.tool == .rectangle && canvas.color == .systemGreen)
    canvas.beginMark(at: NSPoint(x: 20, y: 30))
    canvas.endMark(at: NSPoint(x: 100, y: 100))
    #expect(canvas.document.canUndo)
    window.copyButton.performClick(nil)
    let result = try #require(try await task.value)
    #expect(result.renderedData != nil)
    #expect(!result.pinToScreen)
    #expect(controller.windows.isEmpty)
    #expect(windows.allSatisfy { !$0.isVisible && $0.loadSelectionImage == nil })
  }

  @Test("OCR opens readable results on the same panel without confirming annotation first")
  func recognizeInSelection() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    window.selectionView.beginSelection(at: NSPoint(x: 20, y: 30))
    window.selectionView.endSelection(at: NSPoint(x: 370, y: 160))
    #expect(window.canvas == nil)
    window.recognitionButton.performClick(nil)
    for _ in 0..<200 {
      if window.recognitionResults != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let results = try #require(window.recognitionResults)
    #expect(results.superview === window.selectionView)
    #expect(results.textView.string.contains("SAMPLE 42"))
    #expect(results.copyButton.isEnabled)
    #expect(controller.isSelecting)
    window.cancelOperation(nil)
    #expect(window.recognitionResults == nil)
    #expect(controller.isSelecting)
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("Dragging reports the pointer's pixel position from the display's top-left corner")
  func pointerPixelPosition() {
    let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
    #expect(ScreenshotSelectionView.pixelPositionText(of: NSPoint(x: 120.6, y: 450), in: bounds, scale: 2) == "X 241  Y 300")
    #expect(ScreenshotSelectionView.pixelPositionText(of: NSPoint(x: -40, y: 700), in: bounds, scale: 1) == "X 0  Y 0")
    #expect(ScreenshotSelectionView.pixelPositionText(of: NSPoint(x: 900, y: -5), in: bounds, scale: 1) == "X 800  Y 600")
  }

  @Test("An existing selection can move, resize and nudge without capturing")
  func adjustSelection() {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    var captures = 0
    view.onCapture = { _, _ in captures += 1 }
    view.beginSelection(at: NSPoint(x: 20, y: 30))
    view.endSelection(at: NSPoint(x: 120, y: 130))
    view.beginSelection(at: NSPoint(x: 50, y: 60))
    view.endSelection(at: NSPoint(x: 110, y: 100))
    #expect(view.selectedRect == NSRect(x: 80, y: 70, width: 100, height: 100))
    view.nudge(dx: -1, dy: 10)
    #expect(view.selectedRect == NSRect(x: 79, y: 80, width: 100, height: 100))
    view.beginSelection(at: NSPoint(x: 179, y: 180))
    view.endSelection(at: NSPoint(x: 200, y: 220))
    #expect(view.selectedRect == NSRect(x: 79, y: 80, width: 121, height: 140))
    view.nudge(dx: -500, dy: 500)
    #expect(view.selectedRect == NSRect(x: 0, y: 160, width: 121, height: 140))
    #expect(captures == 0)
  }

  @Test("An existing selection resizes from each edge without changing the other dimension")
  func resizeSelectionEdges() {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    view.beginSelection(at: NSPoint(x: 20, y: 30))
    view.endSelection(at: NSPoint(x: 120, y: 130))

    view.beginSelection(at: NSPoint(x: 70, y: 130))
    view.endSelection(at: NSPoint(x: 70, y: 170))
    #expect(view.selectedRect == NSRect(x: 20, y: 30, width: 100, height: 140))

    view.beginSelection(at: NSPoint(x: 120, y: 100))
    view.endSelection(at: NSPoint(x: 160, y: 100))
    #expect(view.selectedRect == NSRect(x: 20, y: 30, width: 140, height: 140))

    view.beginSelection(at: NSPoint(x: 90, y: 30))
    view.endSelection(at: NSPoint(x: 90, y: 10))
    #expect(view.selectedRect == NSRect(x: 20, y: 10, width: 140, height: 160))

    view.beginSelection(at: NSPoint(x: 20, y: 90))
    view.endSelection(at: NSPoint(x: 5, y: 90))
    #expect(view.selectedRect == NSRect(x: 5, y: 10, width: 155, height: 160))
  }

  @Test("Edge resizing respects the selection bounds and minimum size")
  func resizeSelectionEdgeLimits() {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 100, height: 80), scale: 2, pinImmediately: false
    )
    view.beginSelection(at: NSPoint(x: 20, y: 20))
    view.endSelection(at: NSPoint(x: 80, y: 60))

    view.beginSelection(at: NSPoint(x: 50, y: 60))
    view.endSelection(at: NSPoint(x: 50, y: 100))
    #expect(view.selectedRect == NSRect(x: 20, y: 20, width: 60, height: 60))

    view.beginSelection(at: NSPoint(x: 50, y: 20))
    view.endSelection(at: NSPoint(x: 50, y: 77))
    #expect(view.selectedRect?.height == 3)
  }

  @Test("Pointer nudges use whole screen points and stay on the display")
  func nudgePointer() throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    var steps: [NSPoint] = []
    view.movePointer = { steps.append($0) }
    let hover = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: NSPoint(x: 2.4, y: 298.6), modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: hover)
    view.nudge(dx: -1, dy: 1)
    view.nudge(dx: -10, dy: 10)
    #expect(steps == [NSPoint(x: 1, y: 300), NSPoint(x: 0, y: 300)])
    #expect(view.selectedRect == nil)
  }

  @Test("The loupe samples frozen pixels in top-left order and formats their sRGB components")
  func loupeSample() throws {
    let image = try colorPickerImage()
    let bounds = NSRect(x: 10, y: 20, width: 1, height: 1)
    let topRight = ScreenshotPixelLoupe.pixel(at: NSPoint(x: 10.9, y: 20.9), in: bounds, image: image)
    let bottomLeft = ScreenshotPixelLoupe.pixel(at: NSPoint(x: 10.1, y: 20.1), in: bounds, image: image)
    #expect(topRight == CGPoint(x: 1, y: 0))
    #expect(bottomLeft == CGPoint(x: 0, y: 1))
    let color = try #require(ScreenshotPixelLoupe.sample(image, at: topRight))
    #expect(color.hex == "#04A0FF")
    #expect(color.rgb == "rgb(4, 160, 255)")
    #expect(ScreenshotPixelLoupe.sample(image, at: bottomLeft)?.hex == "#00FF00")
  }

  @Test("Arrow keys move the hovered sample one frozen pixel and stop at the display edge")
  func nudgeLoupe() throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 1, height: 1), scale: 2, pinImmediately: false
    )
    view.setFrozenImage(try colorPickerImage())
    view.moveHover(to: NSPoint(x: 0.1, y: 0.1))
    var steps: [NSPoint] = []
    view.movePointer = { steps.append($0) }
    for (code, character) in [(124, "\u{F703}"), (126, "\u{F700}"), (124, "\u{F703}"), (126, "\u{F700}")] {
      let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
        windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: UInt16(code)
      ))
      view.keyDown(with: event)
    }
    #expect(steps == [
      NSPoint(x: 0.75, y: 0.25), NSPoint(x: 0.75, y: 0.75),
      NSPoint(x: 0.75, y: 0.75), NSPoint(x: 0.75, y: 0.75)
    ])
    let labels = view.subviews.compactMap { $0 as? GlassSurfaceView }
    try #require(!labels.isEmpty)
    #expect(labels.allSatisfy { $0.isHidden })
    view.setFrameSize(NSSize(width: 500, height: 300))
    view.layoutSubtreeIfNeeded()
    #expect(labels.contains { !$0.isHidden && view.bounds.contains($0.frame) })
  }

  @Test("Tapping C copies the remembered format, Shift-C copies RGB, and Command-C remains a capture shortcut",
        arguments: [false, true])
  func copyLoupeColor(rgb: Bool) throws {
    let saved = Defaults[.screenshotColorFormat]
    defer { Defaults[.screenshotColorFormat] = saved }
    Defaults[.screenshotColorFormat] = "hex"
    let view = try colorPickerView()
    defer { view.finishInteraction() }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    #expect(try !view.handleColorShortcut(colorKey(.keyDown, "c", 8, .command), to: pasteboard))
    #expect(try view.handleColorShortcut(colorKey(.keyDown, "c", 8, rgb ? .shift : []), to: pasteboard))
    #expect(view.isPickingColor)
    #expect(pasteboard.string(forType: .string) == nil)
    #expect(try view.handleColorShortcut(colorKey(.keyUp, "c", 8, rgb ? .shift : []), to: pasteboard))
    #expect(pasteboard.string(forType: .string) == (rgb ? "rgb(4, 160, 255)" : "#04A0FF"))
    #expect(!view.isPickingColor)
    #expect(Defaults[.screenshotColorFormat] == "hex")
  }

  @Test("Holding C cycles formats with Space, Tab, Shift-Tab and digits, and releasing C copies the shown one")
  func cycleLoupeColorFormat() throws {
    let saved = Defaults[.screenshotColorFormat]
    defer { Defaults[.screenshotColorFormat] = saved }
    Defaults[.screenshotColorFormat] = "hex"
    let view = try colorPickerView()
    defer { view.finishInteraction() }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    view.keyDown(with: try colorKey(.keyDown, "c", 8))
    view.keyDown(with: try colorKey(.keyDown, "c", 8, repeating: true))
    view.keyDown(with: try colorKey(.keyDown, " ", 49))
    view.keyDown(with: try colorKey(.keyDown, "c", 8, repeating: true))
    view.keyDown(with: try colorKey(.keyDown, "\t", 48))
    view.keyDown(with: try colorKey(.keyDown, "\t", 48))
    view.keyDown(with: try colorKey(.keyDown, "\t", 48, .shift))
    view.keyDown(with: try colorKey(.keyDown, "\r", 36))
    #expect(view.isPickingColor)
    #expect(view.selectedRect == nil)
    #expect(try !view.handleColorShortcut(colorKey(.keyUp, " ", 49), to: pasteboard))
    #expect(try view.handleColorShortcut(colorKey(.keyUp, "c", 8), to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "hsl(203, 100%, 51%)")
    #expect(Defaults[.screenshotColorFormat] == "hsl")

    let next = try colorPickerView()
    defer { next.finishInteraction() }
    #expect(try next.handleColorShortcut(colorKey(.keyDown, "c", 8), to: pasteboard))
    #expect(try next.handleColorShortcut(colorKey(.keyDown, "4", 21), to: pasteboard))
    #expect(try next.handleColorShortcut(colorKey(.keyUp, "c", 8), to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "Color(red: 0.016, green: 0.627, blue: 1.000)")
    #expect(Defaults[.screenshotColorFormat] == "swiftUI")
  }

  @Test("Space wraps from the last format to the first and Shift-Tab wraps back")
  func colorFormatWraps() throws {
    #expect(try ScreenshotSelectionView.colorFormat(after: .nsColor, for: colorKey(.keyDown, " ", 49)) == .hex)
    #expect(try ScreenshotSelectionView.colorFormat(after: .hex, for: colorKey(.keyDown, "\t", 48, .shift)) == .nsColor)
    #expect(try ScreenshotSelectionView.colorFormat(after: .hex, for: colorKey(.keyDown, "5", 23)) == .nsColor)
    #expect(try ScreenshotSelectionView.colorFormat(after: .hex, for: colorKey(.keyDown, "6", 22)) == nil)
    #expect(try ScreenshotSelectionView.colorFormat(after: .hex, for: colorKey(.keyDown, "\t", 48, .option)) == nil)
  }

  @Test("The color picker ignores invalid numeric key input and still copies the selected format",
        arguments: [String(Int.min), "-1", "0", "6", "01", "+1", "12"])
  func colorPickerIgnoresInvalidNumericKey(_ key: String) throws {
    let view = try colorPickerView()
    defer { view.finishInteraction() }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    #expect(try view.handleColorShortcut(colorKey(.keyDown, "c", 8, .shift), to: pasteboard))
    #expect(try view.handleColorShortcut(colorKey(.keyDown, key, 23), to: pasteboard))
    #expect(try view.handleColorShortcut(colorKey(.keyUp, "c", 8, .shift), to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "rgb(4, 160, 255)")
  }

  @Test("Each color format produces text that pastes into CSS or Swift")
  func colorFormats() {
    let color = ScreenshotPixelLoupe.Color(red: 4, green: 160, blue: 255)
    #expect(color.string(in: .hex) == "#04A0FF")
    #expect(color.string(in: .rgb) == "rgb(4, 160, 255)")
    #expect(color.string(in: .hsl) == "hsl(203, 100%, 51%)")
    #expect(color.string(in: .swiftUI) == "Color(red: 0.016, green: 0.627, blue: 1.000)")
    #expect(color.string(in: .nsColor) == "NSColor(srgbRed: 0.016, green: 0.627, blue: 1.000, alpha: 1)")
    #expect(ScreenshotPixelLoupe.Color(red: 0, green: 0, blue: 0).hsl == "hsl(0, 0%, 0%)")
    #expect(ScreenshotPixelLoupe.Color(red: 255, green: 255, blue: 255).hsl == "hsl(0, 0%, 100%)")
    #expect(ScreenshotPixelLoupe.Color(red: 128, green: 128, blue: 128).hsl == "hsl(0, 0%, 50%)")
    #expect(ScreenshotPixelLoupe.Color(red: 255, green: 0, blue: 128).hsl == "hsl(330, 100%, 50%)")
    #expect(ScreenshotPixelLoupe.Color(red: 255, green: 0, blue: 1).hsl == "hsl(0, 100%, 50%)")
    #expect(ScreenshotPixelLoupe.Color(red: 0, green: 255, blue: 0).hsl == "hsl(120, 100%, 50%)")
    #expect(ScreenshotPixelLoupe.Color(red: 10, green: 20, blue: 30).hsl == "hsl(210, 50%, 8%)")
  }

  private func colorPickerView() throws -> ScreenshotSelectionView {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 100, height: 100), scale: 1, pinImmediately: false
    )
    view.setFrozenImage(try colorPickerImage())
    view.moveHover(to: NSPoint(x: 75, y: 75))
    return view
  }

  private func colorKey(
    _ type: NSEvent.EventType, _ key: String, _ code: UInt16,
    _ modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false
  ) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
      windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
      isARepeat: repeating, keyCode: code
    ))
  }

  private func colorPickerImage() throws -> CGImage {
    let rows: [UInt8] = [
      255, 0, 0, 255, 4, 160, 255, 255,
      0, 255, 0, 255, 255, 255, 255, 255
    ]
    let data = try #require(CGDataProvider(data: Data(rows) as CFData))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    return try #require(CGImage(
      width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
  }

  @Test("Element bounds clip to the current display and keep the child-to-parent order")
  func snapCandidates() {
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    let parent = NSRect(x: -10, y: -15, width: 180, height: 160)
    let bounds = NSRect(x: 0, y: 0, width: 160, height: 120)
    let other = NSRect(x: 110, y: 70, width: 100, height: 80)
    #expect(ScreenshotSelectionView.snapCandidates(
      [child, child, other, parent, bounds], containing: NSPoint(x: 50, y: 40), bounds: bounds
    ) == [child, bounds])
  }

  @Test("Option-Tab and Option-Shift-Tab select parent and child without using the live desktop",
        arguments: [false, true])
  func elementNavigation(useParent: Bool) async throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    let parent = NSRect(x: 10, y: 15, width: 180, height: 160)
    let point = NSPoint(x: 50, y: 40)
    view.findElementWindow = { _ in .init(pid: 1, frame: parent) }
    view.findElements = { _, _ in .init(rectangles: [child, parent]) }
    defer { view.finishInteraction() }
    let hover = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: hover)
    for _ in 0..<100 {
      if view.snapRectangle(near: point) != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: point) == child)
    let tab = try #require(NSEvent.keyEvent(
      with: .keyDown, location: point, modifierFlags: .option, timestamp: 0, windowNumber: 0,
      context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
    ))
    view.keyDown(with: tab)
    #expect(view.snapRectangle(near: point) == parent)
    let movedPoint = NSPoint(x: 54, y: 40)
    let moved = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: movedPoint, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: moved)
    for _ in 0..<100 {
      if view.snapRectangle(near: movedPoint) != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: movedPoint) == child)
    view.keyDown(with: tab)
    if !useParent {
      let back = try #require(NSEvent.keyEvent(
        with: .keyDown, location: movedPoint, modifierFlags: [.option, .shift], timestamp: 0, windowNumber: 0,
        context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
      ))
      view.keyDown(with: back)
    }
    let click = try #require(NSEvent.mouseEvent(
      with: .leftMouseDown, location: movedPoint, modifierFlags: .option,
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    view.mouseDown(with: click)
    #expect(view.selectedRect == (useParent ? parent : child))
  }

  @Test("Unmodified hover detects elements; a click selects them and a drag stays free-form",
        arguments: [false, true], [false, true])
  func automaticElementSelection(drag: Bool, pinImmediately: Bool) async throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: pinImmediately
    )
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    let parent = NSRect(x: 10, y: 15, width: 180, height: 160)
    let point = NSPoint(x: 50, y: 40)
    view.findElementWindow = { _ in .init(pid: 1, frame: parent) }
    view.findElements = { _, _ in .init(rectangles: [child, parent]) }
    defer { view.finishInteraction() }
    var captures: [NSRect] = []
    var begins = 0
    view.onCapture = { rectangle, pin in
      #expect(pin)
      captures.append(rectangle)
    }
    view.onBegin = { begins += 1 }
    let hover = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: hover)
    for _ in 0..<100 {
      if view.snapRectangle(near: point) != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: point) == child)
    #expect(view.selectedRect == nil)
    let down = try #require(NSEvent.mouseEvent(
      with: .leftMouseDown, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    view.mouseDown(with: down)
    #expect(view.selectedRect == nil)
    #expect(view.snapRectangle(near: point) == nil)
    let end = NSPoint(x: point.x + (drag ? 3 : 1), y: point.y + (drag ? 3 : 1))
    let dragged = try #require(NSEvent.mouseEvent(
      with: .leftMouseDragged, location: end, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    view.mouseDragged(with: dragged)
    let up = try #require(NSEvent.mouseEvent(
      with: .leftMouseUp, location: end, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
    ))
    view.mouseUp(with: up)
    let expected = drag ? NSRect(x: 50, y: 40, width: 3, height: 3) : child
    #expect(view.selectedRect == expected)
    #expect(begins == 1)
    #expect(captures == (pinImmediately ? [expected] : []))
    #expect(view.snapRectangle(near: end) == nil)
  }

  @Test("Finishing during a hover probe leaves the view free to probe again after native completion")
  func probeAfterCancelledProbe() async throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: false
    )
    let child = NSRect(x: 20, y: 30, width: 60, height: 30)
    view.findElementWindow = { _ in .init(pid: 1, frame: child) }
    view.findElements = { _, _ in .init(rectangles: [child]) }
    let first = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: NSPoint(x: 50, y: 40), modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: first)
    view.finishInteraction()
    try await Task.sleep(for: .milliseconds(100))
    view.findElementWindow = { _ in .init(pid: 1, frame: child) }
    view.findElements = { _, _ in .init(rectangles: [child]) }
    defer { view.finishInteraction() }
    let point = NSPoint(x: 56, y: 40)
    let second = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: second)
    for _ in 0..<100 {
      if view.snapRectangle(near: point) != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.snapRectangle(near: point) == child)
  }

  @Test("Hovering without accessible elements leaves a plain click empty")
  func automaticElementSelectionWithoutCandidates() async throws {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), scale: 2, pinImmediately: true
    )
    view.findElementWindow = { _ in .init(pid: 1, frame: NSRect(x: 0, y: 0, width: 400, height: 300)) }
    view.findElements = { _, _ in .init(rectangles: []) }
    defer { view.finishInteraction() }
    var captures = 0
    view.onCapture = { _, _ in captures += 1 }
    let point = NSPoint(x: 50, y: 40)
    let hover = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: hover)
    try await Task.sleep(for: .milliseconds(100))
    #expect(view.snapRectangle(near: point) == nil)
    view.beginSelection(at: point)
    view.endSelection(at: point)
    #expect(view.selectedRect == nil)
    #expect(captures == 0)
  }

  @Test("Clicking without a usable selection does not capture an empty image")
  func emptySelection() async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: true) }
    try await waitForSelection(controller)
    let view = try #require(controller.windows.first?.selectionView)
    view.beginSelection(at: NSPoint(x: 20, y: 30))
    view.endSelection(at: NSPoint(x: 21, y: 31))
    #expect(view.selectedRect == nil)
    #expect(controller.isSelecting)
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("Starting a selection on another monitor clears the earlier rectangle")
  func switchMonitor() async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let first = controller.windows[0].selectionView
    let second = controller.windows[1].selectionView
    first.beginSelection(at: NSPoint(x: 10, y: 10))
    first.updateSelection(to: NSPoint(x: 200, y: 100))
    #expect(first.selectedRect != nil)
    second.beginSelection(at: NSPoint(x: 20, y: 20))
    #expect(first.selectedRect == nil)
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("Escape and Command-W close every selection window", arguments: [false, true])
  func keyboardCancellation(commandW: Bool) async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: commandW ? .command : [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: commandW ? "w" : "\u{1B}", charactersIgnoringModifiers: commandW ? "w" : "\u{1B}",
      isARepeat: false, keyCode: commandW ? 13 : 53
    ))
    if commandW {
      #expect(window.performKeyEquivalent(with: event))
    } else {
      window.keyDown(with: event)
    }
    #expect(try await task.value == nil)
    #expect(controller.windows.isEmpty)
  }

  @Test("The Escape fallback cancels selection when the event is not routed to a capture window")
  func fallbackEscapeCancellation() async throws {
    let controller = controller()
    defer { controller.cancel() }
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
    ))
    #expect(!controller.handleFallbackEscape(event, target: window))
    #expect(controller.isSelecting)
    try #require(controller.handleFallbackEscape(event, target: nil))
    #expect(try await task.value == nil)
    #expect(controller.windows.isEmpty)
    #expect(!controller.handleFallbackEscape(event, target: nil))
  }

  @Test("Enter copies and P pins the selected rectangle", arguments: [false, true])
  func keyboardActions(pinToScreen: Bool) async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    let window = try #require(controller.windows.first)
    let view = window.selectionView
    view.beginSelection(at: NSPoint(x: 10, y: 20))
    view.updateSelection(to: NSPoint(x: 110, y: 80))
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: pinToScreen ? "p" : "\r", charactersIgnoringModifiers: pinToScreen ? "p" : "\r",
      isARepeat: false, keyCode: pinToScreen ? 35 : 36
    ))
    view.keyDown(with: event)
    let result = try #require(try await task.value)
    #expect(result.pinToScreen == pinToScreen)
    #expect(controller.windows.isEmpty)
  }

  @Test("Repeated shortcuts cannot stack selection windows")
  func repeatedSelection() async throws {
    let controller = controller()
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    await #expect(throws: ScreenshotCaptureSession.Failure.alreadyCapturing) {
      try await controller.select(pinImmediately: false)
    }
    #expect(controller.windows.count == 2)
    controller.cancel()
    #expect(try await task.value == nil)
  }

  @Test("Cancelling during freeze never presents stale windows or clears a later selection")
  func cancelDuringFreeze() async throws {
    let (waiting, signal) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
    var freezes = 0
    var presentations = 0
    let controller = ScreenshotSelectionController(
      displays: { [Self.displays[0]] }, presentWindow: { _, _ in presentations += 1 },
      freezeDisplays: { _ in
        freezes += 1
        if freezes == 1 { await withCheckedContinuation { _ = signal.yield($0) } }
        return []
      }, listWindows: { [] }
    )
    defer { controller.cancel() }
    let first = Task { try await controller.select(pinImmediately: false, timeout: .seconds(2)) }
    var iterator = waiting.makeAsyncIterator()
    let resume = try #require(await iterator.next())
    controller.cancel()
    let next = Task { try await controller.select(pinImmediately: false, timeout: .seconds(2)) }
    do {
      defer { resume.resume() }
      try await waitForSelection(controller)
    }
    #expect(try await first.value == nil)
    #expect(controller.isSelecting && presentations == 1)
    controller.cancel()
    #expect(try await next.value == nil)
  }

  @Test("Timeout and task cancellation release all selection windows", arguments: [false, true])
  func cancellationCleanup(cancelTask: Bool) async throws {
    let controller = controller()
    let task = Task {
      try await controller.select(pinImmediately: false, timeout: cancelTask ? .seconds(30) : .milliseconds(50))
    }
    try await waitForSelection(controller)
    if cancelTask { task.cancel() }
    #expect(try await task.value == nil)
    #expect(!controller.isSelecting)
    #expect(controller.windows.isEmpty)
  }

  @Test("Element detection over a frozen screen uses the windows listed when it was frozen")
  func frozenWindowList() {
    let frame = NSRect(x: 100, y: 100, width: 300, height: 200)
    let windows = [ScreenshotElementDetection.Window(pid: -1, frame: frame)]
    #expect(ScreenshotElementDetection.rectangles(at: NSPoint(x: 150, y: 150), in: windows) == [frame])
    #expect(ScreenshotElementDetection.rectangles(at: NSPoint(x: 50, y: 50), in: windows).isEmpty)
    #expect(ScreenshotElementDetection.rectangles(at: NSPoint(x: 150, y: 150), in: []).isEmpty)
  }

  @Test("Window hover snaps immediately and Shift selection tracks IDs and clips the on-screen union")
  func windowCascadeSelection() {
    let view = ScreenshotSelectionView(
      frame: NSRect(x: 0, y: 0, width: 300, height: 200), scale: 1, pinImmediately: false
    )
    let main = ScreenshotElementDetection.Window(pid: 10, frame: CGRect(x: 10, y: 30, width: 210, height: 160), id: 1)
    let menu = ScreenshotElementDetection.Window(pid: 10, frame: CGRect(x: 160, y: 150, width: 160, height: 80), id: 2)
    view.findElementWindow = { point in [menu, main].first { $0.frame.contains(point) } }
    let mainPoint = NSPoint(x: 40, y: 100)
    #expect(view.snapRectangle(near: mainPoint) == main.frame)
    view.beginSelection(at: mainPoint)
    view.endSelection(at: mainPoint)
    #expect(view.selectedWindows == [main])
    view.toggleWindow(menu)
    #expect(view.selectedWindows == [main, menu])
    #expect(view.selectedRect == CGRect(x: 10, y: 30, width: 290, height: 170))
    view.toggleWindow(main)
    #expect(view.selectedRect == CGRect(x: 160, y: 150, width: 140, height: 50))
    view.toggleWindow(menu)
    #expect(view.selectedRect == nil)
  }

  @Test("The screen is frozen when selection starts: the overlay shows it and copy and edit cut from it")
  func frozenScreen() async throws {
    let context = try #require(CGContext(
      data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(NSColor.blue.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
    let frozen = try #require(context.makeImage())
    for edit in [false, true] {
      let controller = controller(frozen: [frozen, nil])
      defer { controller.cancel() }
      let task = Task { try await controller.select(pinImmediately: false) }
      try await waitForSelection(controller)
      let window = try #require(controller.windows.first)
      #expect(window.selectionView.frozen?.size == NSSize(width: 800, height: 600))
      #expect(controller.windows.last?.selectionView.frozen == nil)
      let view = window.selectionView
      view.beginSelection(at: NSPoint(x: 10, y: 20))
      view.endSelection(at: NSPoint(x: 110, y: 80))
      if edit {
        let (image, frame) = try #require(try await window.loadSelectionImage?())
        #expect(frame == NSRect(x: 10, y: 20, width: 100, height: 60))
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(cgImage.width == 200 && cgImage.height == 120)
        controller.cancel()
        #expect(try await task.value == nil)
      } else {
        view.captureSelection(pinToScreen: false)
        let result = try #require(try await task.value)
        #expect(result.renderedData == nil)
        #expect(result.image?.width == 200 && result.image?.height == 120)
      }
    }
  }

  @Test("Dock, menu bar and Space changes keep selecting; a real display change cancels without capturing")
  func displayOrSpaceChange() async throws {
    var displays = Self.displays
    let controller = controller(displays: { displays })
    let task = Task { try await controller.select(pinImmediately: false) }
    try await waitForSelection(controller)
    displays[0].visibleFrame = NSRect(x: 0, y: 70, width: 800, height: 505)
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    #expect(controller.isSelecting)
    #expect(controller.windows.count == 2)
    displays[1] = .init(
      frame: NSRect(x: -800, y: 0, width: 800, height: 600),
      captureFrame: NSRect(x: -800, y: 0, width: 800, height: 600), scale: 2
    )
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    #expect(try await task.value == nil)
    #expect(controller.windows.isEmpty)
  }

  private static let displays: [ScreenshotSelectionController.Display] = [
    .init(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600),
      captureFrame: NSRect(x: 0, y: 0, width: 800, height: 600), scale: 2
    ),
    .init(
      frame: NSRect(x: -800, y: 0, width: 800, height: 600),
      captureFrame: NSRect(x: -800, y: 0, width: 800, height: 600), scale: 1
    )
  ]

  private func controller(
    pointer: NSPoint = .zero,
    displays: @escaping @MainActor () -> [ScreenshotSelectionController.Display] = { Self.displays },
    frozen: [CGImage?] = [],
    listWindows: @escaping @Sendable () -> [ScreenshotElementDetection.Window] = { [] },
    presentWindow: @escaping @MainActor (ScreenshotSelectionWindow, Bool) -> Void = { _, _ in }
  ) -> ScreenshotSelectionController {
    ScreenshotSelectionController(
      displays: displays, pointerLocation: { pointer }, presentWindow: presentWindow,
      captureRegion: { display, rectangle, _ in
      #expect(display.frame.size == NSSize(width: 800, height: 600))
      return NSImage(size: rectangle.size, flipped: false) { bounds in
        NSColor.white.setFill()
        bounds.fill()
        ("SAMPLE 42" as NSString).draw(at: NSPoint(x: 15, y: 20), withAttributes: [
          .font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black
        ])
        return true
      }
    }, freezeDisplays: { _ in frozen }, listWindows: listWindows)
  }

  private func waitForSelection(_ controller: ScreenshotSelectionController) async throws {
    for _ in 0..<100 {
      if controller.isSelecting { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Selection did not start")
    throw CancellationError()
  }

  private func hover(_ view: ScreenshotSelectionView, x: CGFloat) throws {
    let event = try #require(NSEvent.mouseEvent(
      with: .mouseMoved, location: NSPoint(x: x, y: 40), modifierFlags: [],
      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
    ))
    view.mouseMoved(with: event)
  }

  private func expectProbe(_ condition: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(condition, sourceLocation: sourceLocation)
  }
}

nonisolated private final class SelectionProbeWorker: @unchecked Sendable {
  let release = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var count = 0

  var calls: Int { lock.withLock { count } }

  func run() {
    let first = lock.withLock {
      count += 1
      return count == 1
    }
    if first { release.wait() }
  }
}

extension ScreenshotSelectionTests {
  @Test("Only an exact endpoint of a finite numeric scrollbar range is at the scroll boundary")
  func accessibilityScrollRange() throws {
    typealias Position = ScreenshotElementDetection.ScrollPosition
    let first = try #require(Position(value: -2, minimum: -2, maximum: 8))
    let last = try #require(Position(value: 8, minimum: -2, maximum: 8))
    let interior = try #require(Position(value: 8.0.nextDown, minimum: -2, maximum: 8))
    #expect(first.isAtTop && !first.isAtBottom)
    #expect(last.isAtBottom && !last.isAtTop)
    #expect(!interior.isAtBottom && !interior.isAtTop)
    #expect(Position(attributes: [NSNumber(value: -2), NSNumber(value: -2), NSNumber(value: 8)]) == first)
    #expect(Position(attributes: [NSNumber(value: true), NSNumber(value: 0), NSNumber(value: 1)]) == nil)
    #expect(Position(attributes: ["0" as NSString, NSNumber(value: 0), NSNumber(value: 1)]) == nil)
    #expect(Position(attributes: []) == nil)
    let invalid: [(Double, Double, Double)] = [(.nan, 0, 1), (0, -.infinity, 1), (0, 0, .infinity),
      (0, 0, 0), (0, 1, 0), (-1, 0, 1), (2, 0, 1)]
    for (value, minimum, maximum) in invalid {
      #expect(Position(value: value, minimum: minimum, maximum: maximum) == nil)
    }
  }

  @Test("Scrollbar evidence must reach the same window through unambiguous scroll areas")
  func accessibilityScrollAreas() {
    let roles = [0: kAXCellRole, 1: kAXScrollAreaRole, 2: kAXGroupRole, 3: kAXScrollAreaRole, 4: kAXWindowRole]
    func find(_ parents: [Int: Int], _ bars: [Int: Int], unreadable: Int? = nil) -> (bar: Int, window: Int)? {
      ScreenshotElementDetection.scrollBarAndWindow(from: 0, role: { roles[$0] }, parent: { parents[$0] },
        verticalBar: { id in
          if id == unreadable { return .unreadable }
          return bars[id].map { .value($0) } ?? .absent
        }, equals: { $0 == $1 })
    }
    let single = find([0: 1, 1: 2, 2: 4], [1: 7])
    #expect(single?.bar == 7 && single?.window == 4)
    let nested = [0: 1, 1: 2, 2: 3, 3: 4]
    #expect(find(nested, [1: 7, 3: 7])?.bar == 7)
    #expect(find(nested, [1: 7, 3: 8]) == nil)
    #expect(find(nested, [3: 8]) == nil)
    #expect(find([0: 2, 2: 4], [:]) == nil)
    #expect(find([0: 2, 2: 4], [2: 7])?.bar == 7)
    #expect(find(nested, [1: 7, 2: 8, 3: 7]) == nil)
    #expect(find(nested, [1: 7, 3: 7], unreadable: 2) == nil)
    #expect(find([0: 1, 1: 2, 2: 1], [1: 7]) == nil)
    #expect(find([0: 1, 1: 5, 5: 4], [1: 7]) == nil)
  }

  @Test("A scrollbar can report an endpoint only for the visible, uniquely matched target window")
  func accessibilityScrollWindowIdentity() {
    typealias Window = ScreenshotElementDetection.Window
    let frame = CGRect(x: -600, y: 80, width: 250, height: 180)
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let target = Window(pid: 20, frame: frame, id: 31)
    let duplicate = Window(pid: target.pid, frame: frame, id: 32)
    let foreign = Window(pid: 21, frame: frame, id: 33)
    let overlapping = Window(pid: target.pid, frame: frame.offsetBy(dx: 10, dy: 0), id: 34)
    func matches(_ windows: [Window], axFrame: CGRect? = nil, at point: CGPoint? = nil) -> Bool {
      ScreenshotElementDetection.matchesScrollWindow(target, at: point ?? center, axFrame: axFrame ?? frame, among: windows)
    }
    #expect(matches([target, foreign]))
    #expect(!matches([target, duplicate]))
    #expect(!matches([foreign, target]))
    #expect(!matches([overlapping, target]))
    #expect(!matches([duplicate]))
    #expect(!matches([target], axFrame: frame.offsetBy(dx: 10, dy: 0)))
    #expect(!matches([target], at: .zero))
  }
}
