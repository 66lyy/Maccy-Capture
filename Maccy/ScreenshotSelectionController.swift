import AppKit
import ApplicationServices
import CoreGraphics
import Defaults
import OSLog

enum AutoScrollPermission: Hashable {
  case accessibility, postEvents

  static func missing() -> Self? {
    guard !AppDelegate.isTesting, AXIsProcessTrusted() else { return .accessibility }
    return CGPreflightPostEventAccess() ? nil : .postEvents
  }

  func request() {
    guard !AppDelegate.isTesting else { return }
    switch self {
    case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    case .postEvents: _ = CGRequestPostEventAccess()
    }
  }
}

nonisolated struct ScrollingScreenshotAutoScroll {
  static let settlingDelay: Duration = .milliseconds(180)
  static let eventTag: Int64 = 0x4D_43_53_43_52_4C

  @MainActor
  static func window(at screenPoint: NSPoint) -> ScreenshotElementDetection.Window? {
    func hitWindowID() -> CGWindowID? {
      var hit = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
      while hit > 0, let overlay = NSApp.window(withWindowNumber: hit), overlay.ignoresMouseEvents,
            overlay is ScreenshotSelectionWindow || overlay is ScrollingScreenshotPanel {
        let below = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: hit)
        guard below != hit else { return nil }
        hit = below
      }
      return hit > 0 ? CGWindowID(exactly: hit) : nil
    }
    guard let id = hitWindowID(), let window = ScreenshotElementDetection.scrollWindow(withID: id),
          hitWindowID() == id else { return nil }
    return window
  }

  static func scrollEvent(at point: CGPoint, delta: Int32) -> CGEvent? {
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
      wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return nil }
    event.flags = []
    event.location = point
    event.setIntegerValueField(.eventSourceUserData, value: eventTag)
    return event
  }

  static func isAutomaticEvent(_ event: NSEvent) -> Bool {
    event.cgEvent?.getIntegerValueField(.eventSourceUserData) == eventTag
  }
  enum Direction { case up, down }
  enum Action: Equatable { case wait, step, stop, noProgress }
  enum Speed: Int, CaseIterable {
    case slow, standard, fast

    var interval: Duration {
      switch self {
      case .slow: .milliseconds(500)
      case .standard: .milliseconds(350)
      case .fast: .milliseconds(250)
      }
    }
  }

  let id = UUID()
  let direction: Direction
  let target: ScreenshotElementDetection.Window
  let speed: Speed
  private var lastStep: ContinuousClock.Instant?
  private var lastMotion: ContinuousClock.Instant?
  private var hasMoved = false
  private var recoveryStarted: ContinuousClock.Instant?
  var noMotionTimeout: Duration { hasMoved ? .seconds(1) : .seconds(3) }

  init(_ direction: Direction, target: ScreenshotElementDetection.Window, speed: Speed = .slow) {
    self.direction = direction
    self.target = target
    self.speed = speed
  }

  func delta(for height: CGFloat) -> Int32 {
    let points = Int32(max(1, min(24, (height / 12).rounded(.down))))
    return direction == .up ? points : -points
  }

  mutating func advance(after result: ScrollingScreenshotStitcher.AppendResult,
                        isTracking: Bool = true, matchedShift: Int? = nil, now: ContinuousClock.Instant) -> Action {
    guard result != .invalid, result != .capped else { return .stop }
    if !isTracking || result == .unmatched {
      let started = recoveryStarted ?? now
      recoveryStarted = started
      return started.duration(to: now) >= ScrollingScreenshotStitcher.recoveryTimeout ? .stop : .wait
    }
    let resumingMotion = recoveryStarted != nil && lastMotion != nil
    recoveryStarted = nil
    if let lastStep {
      if resumingMotion || result == .appended || result == .upward || (result == .reanchored && (matchedShift ?? 0) > 0) {
        lastMotion = now
        hasMoved = true
      }
      guard let lastMotion else {
        guard lastStep.duration(to: now) >= noMotionTimeout else { return .wait }
        return .noProgress
      }
      guard lastMotion.duration(to: now) >= Self.settlingDelay,
            lastStep.duration(to: now) >= speed.interval else { return .wait }
    }
    lastStep = now
    lastMotion = nil
    return .step
  }
}

@MainActor
final class ScreenshotSelectionController {
  private static let autoScrollLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? AppIdentity.originalIdentifier, category: "LongScreenshot"
  )

  private enum AutoScrollStopReason: String {
    case manual, uncertain, edgeUncertain, noProgress, reachedEnd, permission, target, targetChanged, eventUnavailable, clickUnavailable, invalid, capped

    var hintKey: String {
      switch self {
      case .manual: "ScreenshotLongAutoStopped"
      case .invalid: "ScreenshotLongLostTrack"
      case .uncertain: "ScreenshotLongAutoUncertain"
      case .edgeUncertain: "ScreenshotLongAutoEdgeUncertain"
      case .noProgress: "ScreenshotLongAutoNoProgress"
      case .reachedEnd: "ScreenshotLongAutoReachedEnd"
      case .permission: "ScreenshotLongAutoPermission"
      case .target: "ScreenshotLongAutoTarget"
      case .targetChanged: "ScreenshotLongAutoTargetChanged"
      case .eventUnavailable: "ScreenshotLongAutoEventUnavailable"
      case .clickUnavailable: "ScreenshotLongAutoClickUnavailable"
      case .capped: "ScreenshotLongLimit"
      }
    }
  }

  private enum ScrollingOutput {
    static let timeout: Duration = .seconds(2)
    case edit, finish(pin: Bool), copyConfirmedPortion
  }

  struct Display: Sendable {
    let frame: NSRect
    let captureFrame: NSRect
    let scale: CGFloat
    var displayID: CGDirectDisplayID = 0
    var visibleFrame: NSRect?
    var colorSpace: CGColorSpace?
    var modePixelSize: CGSize?

    var pixelSize: CGSize {
      modePixelSize ?? CGSize(
        width: (captureFrame.width * scale).rounded(), height: (captureFrame.height * scale).rounded()
      )
    }

    func pixelBounds(for rectangle: NSRect, in rasterSize: CGSize? = nil) -> CGRect {
      let source = rectangle.intersection(captureFrame).offsetBy(dx: -captureFrame.minX, dy: -captureFrame.minY)
      return Self.pixelBounds(for: source, canvasSize: captureFrame.size, rasterSize: rasterSize ?? pixelSize)
    }

    nonisolated static func pixelBounds(for rectangle: CGRect, canvasSize: CGSize, rasterSize: CGSize) -> CGRect {
      guard !rectangle.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else { return .zero }
      let scaleX = rasterSize.width / canvasSize.width
      let scaleY = rasterSize.height / canvasSize.height
      let x = (rectangle.minX * scaleX).rounded(), y = (rectangle.minY * scaleY).rounded()
      return CGRect(
        x: x, y: y, width: (rectangle.maxX * scaleX).rounded() - x,
        height: (rectangle.maxY * scaleY).rounded() - y
      )
    }

    func hasSameLayout(as other: Display) -> Bool {
      displayID == other.displayID && frame == other.frame && captureFrame == other.captureFrame
        && scale == other.scale && pixelSize == other.pixelSize
    }

    static func sameLayout(_ lhs: [Display], _ rhs: [Display]) -> Bool {
      lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.hasSameLayout(as: $1) }
    }

    static func current() -> [Display] {
      NSScreen.screens.compactMap { screen in
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
          return nil
        }
        let id = number.uint32Value
        let captureFrame = CGDisplayBounds(id)
        let pixelSize = CGDisplayCopyDisplayMode(id).flatMap { mode -> CGSize? in
          guard mode.pixelWidth > 0, mode.pixelHeight > 0 else { return nil }
          let transposed = (mode.pixelWidth > mode.pixelHeight) != (captureFrame.width > captureFrame.height)
          return CGSize(
            width: transposed ? mode.pixelHeight : mode.pixelWidth,
            height: transposed ? mode.pixelWidth : mode.pixelHeight
          )
        }
        return Display(
          frame: screen.frame, captureFrame: captureFrame, scale: screen.backingScaleFactor,
          displayID: id, visibleFrame: screen.visibleFrame, colorSpace: screen.colorSpace?.cgColorSpace,
          modePixelSize: pixelSize
        )
      }
    }
  }

  struct Selection: Equatable {
    let captureRect: NSRect
    let anchor: NSPoint
    let pinToScreen: Bool
    var renderedData: Data?
    var image: CGImage?
    var previewImage: CGImage?
    var renderedScale: CGSize?

    var screenRect: NSRect {
      NSRect(
        x: anchor.x - captureRect.width / 2, y: anchor.y - captureRect.height / 2,
        width: captureRect.width, height: captureRect.height
      )
    }
  }

  private final class FrozenSelectionImages {
    var displays: [CGImage?]
    var snapshots: [CGWindowID: ScreenshotCaptureSession.WindowLayer]

    init(displays: [CGImage?], snapshots: [CGWindowID: ScreenshotCaptureSession.WindowLayer]) {
      self.displays = displays
      self.snapshots = snapshots
    }

    func reset() {
      displays.removeAll()
      snapshots.removeAll()
    }

    func image(at index: Int) -> CGImage? {
      index < displays.count ? displays[index] : nil
    }
  }

  private(set) var windows: [ScreenshotSelectionWindow] = []
  var isSelecting: Bool { continuation != nil }

  private let displays: @MainActor () -> [Display]
  private let pointerLocation: @MainActor () -> NSPoint
  private let presentWindow: @MainActor (ScreenshotSelectionWindow, Bool) -> Void
  private let captureRegion: @MainActor (Display, NSRect, Set<CGWindowID>) async throws -> NSImage
  private let regionCaptureSession: ScreenshotCaptureSession.SelectionCapture
  private let freezeDisplays: @MainActor ([Display]) async -> [CGImage?]
  private let listWindows: @Sendable () -> [ScreenshotElementDetection.Window]
  private var selectionID: UUID?
  private var continuation: CheckedContinuation<Selection?, any Error>?
  private var timeoutTask: Task<Void, Never>?
  private var screenObserver: NSObjectProtocol?
  private var localEscapeMonitor: Any?
  private var globalEscapeMonitor: Any?
  private var windowCaptureTask: Task<Void, Never>?
  private var scrollingTask: Task<Void, Never>?
  private var scrollingDelayTask: Task<Void, Error>?
  private var scrollingLastActivity: ContinuousClock.Instant?
  private let makeScrollMonitor: @MainActor () -> ScrollingScreenshotActivityMonitor
  private let missingAutoScrollPermission: () -> AutoScrollPermission?
  private let requestAutoScrollPermission: (AutoScrollPermission) -> Void
  private let scrollWindowAt: @MainActor (NSPoint) -> ScreenshotElementDetection.Window?
  private let scrollPositionAt: @MainActor (CGPoint, ScreenshotElementDetection.Window) async -> ScreenshotElementDetection.ScrollPosition?
  private let postScroll: (ScreenshotElementDetection.Window, CGPoint, Int32) -> Bool

  init(
    displays: @escaping @MainActor () -> [Display] = { Display.current() },
    pointerLocation: @escaping @MainActor () -> NSPoint = { NSEvent.mouseLocation },
    presentWindow: @escaping @MainActor (ScreenshotSelectionWindow, Bool) -> Void = { window, wantsKeyboard in
      window.orderFrontRegardless()
      if wantsKeyboard { window.makeKey() }
    },
    captureRegion: (@MainActor (Display, NSRect, Set<CGWindowID>) async throws -> NSImage)? = nil,
    freezeDisplays: @escaping @MainActor ([Display]) async -> [CGImage?] = {
      await ScreenshotCaptureSession.captureDisplays($0)
    },
    listWindows: @escaping @Sendable () -> [ScreenshotElementDetection.Window] = {
      ScreenshotElementDetection.windows()
    },
    makeScrollMonitor: @escaping @MainActor () -> ScrollingScreenshotActivityMonitor = { .init() },
    missingAutoScrollPermission: @escaping () -> AutoScrollPermission? = { AutoScrollPermission.missing() },
    requestAutoScrollPermission: @escaping (AutoScrollPermission) -> Void = { $0.request() },
    scrollWindowAt: @escaping @MainActor (NSPoint) -> ScreenshotElementDetection.Window? = ScrollingScreenshotAutoScroll.window,
    scrollPositionAt: @escaping @MainActor (CGPoint, ScreenshotElementDetection.Window) async -> ScreenshotElementDetection.ScrollPosition? = {
      await ScreenshotElementDetection.verticalScrollPosition(at: $0, in: $1)
    },
    postScroll: @escaping (ScreenshotElementDetection.Window, CGPoint, Int32) -> Bool = { _, point, delta in
      guard !AppDelegate.isTesting, let event = ScrollingScreenshotAutoScroll.scrollEvent(at: point, delta: delta)
      else { return false }
      event.post(tap: .cghidEventTap)
      return true
    }
  ) {
    self.displays = displays
    self.pointerLocation = pointerLocation
    self.presentWindow = presentWindow
    let regionCaptureSession = ScreenshotCaptureSession.SelectionCapture()
    self.regionCaptureSession = regionCaptureSession
    self.captureRegion = captureRegion ?? {
      try await regionCaptureSession.capture(on: $0, rectangle: $1, excluding: $2)
    }
    self.freezeDisplays = freezeDisplays
    self.listWindows = listWindows
    self.makeScrollMonitor = makeScrollMonitor
    self.missingAutoScrollPermission = missingAutoScrollPermission
    self.requestAutoScrollPermission = requestAutoScrollPermission
    self.scrollWindowAt = scrollWindowAt
    self.scrollPositionAt = scrollPositionAt
    self.postScroll = postScroll
  }

  func select(pinImmediately: Bool, timeout: Duration = .seconds(120)) async throws -> Selection? {
    guard selectionID == nil else { throw ScreenshotCaptureSession.Failure.alreadyCapturing }
    regionCaptureSession.reset()
    try Task.checkCancellation()
    let availableDisplays = displays()
    guard !availableDisplays.isEmpty else { throw ScreenshotCaptureSession.Failure.captureFailed }
    let identifier = UUID()
    selectionID = identifier
    defer { if selectionID == identifier { selectionID = nil } }
    guard let preparedWindows = try await prepareSelectionWindows(
      on: availableDisplays, pinImmediately: pinImmediately, identifier: identifier
    ), selectionID == identifier else { return nil }
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        windows = preparedWindows
        monitorEscape()
        screenObserver = NotificationCenter.default.addObserver(
          forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, !Display.sameLayout(availableDisplays, self.displays()) else { return }
            self.cancel()
          }
        }
        timeoutTask = Task { [weak self] in
          do {
            try await Task.sleep(for: timeout)
            if self?.selectionID == identifier { self?.cancel() }
          } catch {
            return
          }
        }
        let pointer = pointerLocation()
        if let keyWindow = windows.first(where: { $0.frame.contains(pointer) }) ?? windows.first {
          for window in windows where window !== keyWindow { presentWindow(window, false) }
          presentWindow(keyWindow, true)
          if keyWindow.frame.contains(pointer) {
            keyWindow.selectionView.moveHover(to: NSPoint(
              x: pointer.x - keyWindow.frame.minX, y: pointer.y - keyWindow.frame.minY
            ))
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        if self?.selectionID == identifier { self?.cancel() }
      }
    }
  }

  private func prepareSelectionWindows(on availableDisplays: [Display], pinImmediately: Bool, identifier: UUID) async throws
    -> [ScreenshotSelectionWindow]? {
    let frozenWindows = await Task.detached(priority: .userInitiated) { [listWindows] in
      listWindows()
    }.value
    try Task.checkCancellation()
    guard selectionID == identifier else { return nil }
    let removeWindowShadow = Defaults[.screenshotRemoveWindowShadow]
    async let frozenDisplays = freezeDisplays(availableDisplays)
    async let popupSnapshots = ScreenshotCaptureSession.snapshotPopups(
      frozenWindows, on: availableDisplays, removeShadow: removeWindowShadow
    )
    let (frozen, snapshots) = await (frozenDisplays, popupSnapshots)
    try Task.checkCancellation()
    guard selectionID == identifier, Display.sameLayout(availableDisplays, displays()) else { return nil }
    let images = FrozenSelectionImages(displays: frozen, snapshots: snapshots)
    return availableDisplays.enumerated().map { index, display in
      makeWindow(
        display: display, imageIndex: index, images: images, frozenWindows: frozenWindows,
        pinImmediately: pinImmediately, removeWindowShadow: removeWindowShadow
      )
    }
  }

  func cancel() {
    selectionID = nil
    finish(nil)
  }

  private func monitorEscape() {
    localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      self?.handleFallbackEscape(event, target: event.window ?? NSApp?.keyWindow) == true ? nil : event
    }
    if !AppDelegate.isTesting, AXIsProcessTrusted() {
      globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        _ = self?.handleFallbackEscape(event, target: nil)
      }
    }
  }

  func handleFallbackEscape(_ event: NSEvent, target: NSWindow?) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
    guard isSelecting, event.keyCode == 53, modifiers.isEmpty else { return false }
    if let target, windows.contains(where: { $0 === target || $0.scrollingPanel === target }) {
      return false
    }
    cancel()
    return true
  }

  static func captureRectangle(_ localRect: NSRect, display: Display) -> NSRect {
    NSRect(
      x: display.captureFrame.minX + localRect.minX,
      y: display.captureFrame.minY + display.frame.height - localRect.maxY,
      width: localRect.width,
      height: localRect.height
    ).integral
  }

  nonisolated static func screenRectangle(_ captureRect: NSRect, display: Display) -> NSRect {
    NSRect(
      x: display.frame.minX + captureRect.minX - display.captureFrame.minX,
      y: display.frame.maxY - (captureRect.maxY - display.captureFrame.minY),
      width: captureRect.width, height: captureRect.height
    )
  }

  static func crop(_ frozen: CGImage, to captureRect: NSRect, display: Display) -> CGImage? {
    let pixels = display.pixelBounds(for: captureRect, in: CGSize(width: frozen.width, height: frozen.height))
    guard !pixels.isEmpty else { return nil }
    return frozen.cropping(to: pixels)
  }

  private func configureAutoScroll(_ panel: ScrollingScreenshotPanel, captureRect: CGRect, display: Display,
                                   didStart: @escaping () -> Void, didStep: @escaping (Duration) -> Void)
    -> @MainActor (ScrollingScreenshotProcessor.Update) async -> Void {
    let point = CGPoint(x: captureRect.midX, y: captureRect.midY)
    let screenRect = Self.screenRectangle(captureRect, display: display)
    let screenPoint = NSPoint(x: screenRect.midX, y: screenRect.midY)
    var automatic: ScrollingScreenshotAutoScroll?
    var postedSteps = 0
    var requested: Set<AutoScrollPermission> = []
    let stop: (AutoScrollStopReason) -> Void = { [weak panel] reason in
      automatic = nil
      Self.autoScrollLogger.notice("Auto-scroll stopped: reason=\(reason.rawValue, privacy: .public)")
      panel?.setAutoScrolling(false, hintKey: reason.hintKey)
    }
    panel.onStopAutoScroll = { stop(.manual) }
    panel.onAutoScroll = { [weak self, weak panel] direction in
      guard let self, let panel, isSelecting, panel.canBeginAutoScroll else { return }
      if let missing = missingAutoScrollPermission() {
        stop(.permission)
        if requested.insert(missing).inserted { requestAutoScrollPermission(missing) }
        guard missingAutoScrollPermission() == nil, isSelecting, panel.canBeginAutoScroll else { return }
      }
      guard panel.armStopClick() else {
        stop(.clickUnavailable)
        return
      }
      panel.setAutoScrolling(true, hintKey: "ScreenshotLongAutoActive")
      guard let target = scrollWindowAt(screenPoint), target.frame.contains(point) else {
        stop(.target)
        return
      }
      automatic = ScrollingScreenshotAutoScroll(direction, target: target, speed: panel.scrollSpeed)
      postedSteps = 0
      didStart()
      scrollingDelayTask?.cancel()
    }
    return { [weak self] update in
      guard let self, isSelecting, !Task.isCancelled, automatic != nil else { return }
      if update.capReached || update.appendResult == .capped { stop(.capped); return }
      guard let action = automatic?.advance(after: update.appendResult, isTracking: update.isTracking,
        matchedShift: update.matchedShift, now: .now), action != .wait, let run = automatic else { return }
      var position: ScreenshotElementDetection.ScrollPosition?
      if (postedSteps == 0 || action != .step) && update.appendResult != .invalid {
        position = await scrollPositionAt(point, run.target)
        // A manual stop or restart can occur during the AX read.
        guard !Task.isCancelled, isSelecting, automatic?.id == run.id else { return }
      }
      guard let current = scrollWindowAt(screenPoint), current.id == run.target.id,
            current.pid == run.target.pid, current.frame.contains(point) else { stop(.targetChanged); return }
      let atEdge = current.frame == run.target.frame && (run.direction == .up ? position?.isAtTop : position?.isAtBottom) == true
      if atEdge && update.isTracking { stop(.reachedEnd); return }
      if action == .step {
        guard missingAutoScrollPermission() == nil else { stop(.permission); return }
        guard postScroll(current, point, run.delta(for: captureRect.height)) else {
          stop(.eventUnavailable)
          return
        }
        postedSteps += 1
        didStep(run.noMotionTimeout)
      } else if action == .noProgress {
        stop(.noProgress)
      } else if action == .stop {
        let speed = run.speed.rawValue
        Self.autoScrollLogger.notice("""
          Auto-scroll match status: speed=\(speed, privacy: .public), steps=\(postedSteps, privacy: .public), \
          result=\(String(describing: update.appendResult), privacy: .public), \
          tracking=\(update.isTracking, privacy: .public), shift=\(update.matchedShift ?? 0, privacy: .public), \
          limit=\(update.maximumMatchableShift, privacy: .public)
          """)
        if update.appendResult == .invalid { stop(.invalid) }
        else { stop(atEdge ? .edgeUncertain : .uncertain) }
      }
    }
  }

  private func waitForScrollingCapture(after delay: Duration) async throws {
    let earliestNextCapture = ContinuousClock.now + ScrollingScreenshotCadence.minimumDelay
    let sleeper = Task { try await Task.sleep(for: delay) }
    scrollingDelayTask = sleeper
    do {
      try await sleeper.value
    } catch {
      try await ContinuousClock().sleep(until: earliestNextCapture)
    }
    scrollingDelayTask = nil
  }

  private func makeWindow(
    display: Display, imageIndex: Int, images: FrozenSelectionImages,
    frozenWindows: [ScreenshotElementDetection.Window], pinImmediately: Bool, removeWindowShadow: Bool
  ) -> ScreenshotSelectionWindow {
    let window = ScreenshotSelectionWindow(
      frame: display.frame, visibleFrame: display.visibleFrame ?? display.frame,
      scale: display.scale, pinImmediately: pinImmediately, frozen: images.image(at: imageIndex), pixelSize: display.pixelSize
    )
    window.onCancel = { [weak self, weak window] in self?.finish(nil, closingWindow: window) }
    window.selectionView.movePointer = { point in
      guard !AppDelegate.isTesting else { return }
      CGWarpMouseCursorPosition(CGPoint(
        x: display.captureFrame.minX + point.x, y: display.captureFrame.maxY - point.y
      ))
    }
    window.selectionView.elementProbe = .shared
    window.selectionView.findElementWindow = { point in
      let global = NSPoint(x: display.captureFrame.minX + point.x, y: display.captureFrame.maxY - point.y)
      guard let target = frozenWindows.first(where: {
        $0.frame.contains(global)
      }) else { return nil }
      let local = Self.screenRectangle(target.frame, display: display)
        .offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
      return ScreenshotElementDetection.Window(pid: target.pid, frame: local, id: target.id, layer: target.layer)
    }
    window.selectionView.findElements = { point, target in
      let global = NSPoint(x: display.captureFrame.minX + point.x, y: display.captureFrame.maxY - point.y)
      let native = ScreenshotElementDetection.Window(pid: target.pid, frame: NSRect(
        x: display.captureFrame.minX + target.frame.minX,
        y: display.captureFrame.maxY - target.frame.maxY,
        width: target.frame.width, height: target.frame.height
      ))
      let result = ScreenshotElementDetection.probe(at: global, in: native)
      return ScreenshotElementDetection.Result(rectangles: result.rectangles.map {
        Self.screenRectangle($0, display: display).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
      }, outcome: result.outcome)
    }
    window.selectionView.onBegin = { [weak self, weak window] in
      guard let self, let window else { return }
      for other in windows where other !== window {
        other.selectionView.clearSelection()
      }
    }
    window.selectionView.canAdjustSelection = { [weak self] in
      guard let self, windowCaptureTask == nil else { return false }
      return windows.allSatisfy { $0.canvas == nil && !$0.isPreparingImage && !$0.selectionView.isScrolling }
    }
    window.selectionView.canPickColor = { [weak self, weak window] in
      self?.windows.allSatisfy {
        $0.canvas == nil && !$0.isPreparingImage && !$0.selectionView.isScrolling &&
          ($0 === window || !$0.selectionView.hasSelectionInteraction)
      } ?? false
    }
    func selection(_ rectangle: NSRect, pinToScreen: Bool, data: Data? = nil) -> Selection {
      let captureRect = Self.captureRectangle(rectangle, display: display)
      let screenRect = Self.screenRectangle(captureRect, display: display)
      return Selection(
        captureRect: captureRect,
        anchor: NSPoint(x: screenRect.midX, y: screenRect.midY),
        pinToScreen: pinToScreen, renderedData: data,
        image: data == nil ? images.image(at: imageIndex).flatMap { Self.crop($0, to: captureRect, display: display) } : nil
      )
    }
    var renderedWindowFrame: NSRect?
    func captureWindows(_ targets: [ScreenshotElementDetection.Window]) async throws -> (CGImage, NSRect) {
      let ids = Set(targets.map(\.id))
      let native = frozenWindows.filter { ids.contains($0.id) }
      let result = try await ScreenshotCaptureSession.captureWindows(
        native, on: display, snapshots: images.snapshots, removeShadow: removeWindowShadow
      )
      return (result.image, Self.screenRectangle(result.frame, display: display))
    }
    window.selectionView.onCapture = { [weak self, weak window] rectangle, pinToScreen in
      guard let self, let window else { return }
      let targets = window.selectionView.selectedWindows
      guard !targets.isEmpty else {
        finish(selection(rectangle, pinToScreen: pinToScreen))
        return
      }
      guard windowCaptureTask == nil else { return }
      windowCaptureTask = Task {
        do {
          let (image, frame) = try await captureWindows(targets)
          try Task.checkCancellation()
          finish(Selection(
            captureRect: frame, anchor: NSPoint(x: frame.midX, y: frame.midY), pinToScreen: pinToScreen, image: image
          ))
        } catch {
          if !Task.isCancelled { finish(nil, failure: error) }
        }
      }
    }
    window.onLongScreenshot = { [weak self, weak window] in
      guard let self, let window, let rectangle = window.selectionView.selectedRect,
            scrollingTask == nil, windowCaptureTask == nil, window.selectionView.selectedWindows.count <= 1 else {
        return
      }
      timeoutTask?.cancel()
      timeoutTask = nil
      images.reset()
      for overlay in windows {
        overlay.ignoresMouseEvents = true
        overlay.selectionView.setFrozenImage(nil)
        overlay.selectionView.isScrolling = true
        overlay.selectionView.onCapture = nil
        overlay.loadSelectionImage = nil
        overlay.onOutput = nil
        overlay.onLongScreenshot = nil
        overlay.annotationToolbar.isHidden = true
      }
      let screenRect = rectangle.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
      let panel = ScrollingScreenshotPanel(
        beside: screenRect, bounds: display.visibleFrame ?? display.frame, level: window.level.rawValue + 1,
        activityMonitor: makeScrollMonitor()
      )
      window.scrollingPanel = panel
      let processor = ScrollingScreenshotProcessor()
      let captureRect = Self.captureRectangle(rectangle, display: display)
      var needsAutoScrollBaseline = false
      var autoScrollGeneration = UUID()
      var autoScrollReadyAt = ContinuousClock.now
      var captureFailureBeganAt: ContinuousClock.Instant?
      var settleUntil: ContinuousClock.Instant?
      var pendingOutput: (request: ScrollingOutput, started: ContinuousClock.Instant)?
      var captureComplete = false
      let advanceAutoScroll = configureAutoScroll(panel, captureRect: captureRect, display: display) {
        autoScrollGeneration = UUID()
        autoScrollReadyAt = .now + .milliseconds(150)
        needsAutoScrollBaseline = true
        captureFailureBeganAt = nil
      } didStep: { noMotionTimeout in
        let now = ContinuousClock.now
        settleUntil = now + noMotionTimeout
        autoScrollReadyAt = now + ScrollingScreenshotAutoScroll.settlingDelay
      }
      panel.onCancel = { [weak self] in self?.cancel() }
      panel.onScrollActivity = { [weak self] in
        guard let self else { return }
        scrollingLastActivity = .now
        scrollingDelayTask?.cancel()
      }
      let deliver: (ScrollingOutput) -> Void = { [weak self, weak window, weak panel] request in
        guard let self, isSelecting, let panel, panel.onFinish != nil else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        captureComplete = true
        pendingOutput = nil
        panel.stopMonitoring()
        scrollingTask?.cancel()
        scrollingDelayTask?.cancel()
        let pin: Bool
        let scope: ScrollingScreenshotProcessor.ExportScope
        switch request {
        case .edit:
          scrollingTask = Task { [weak self, weak panel] in
            guard let update = try? await processor.editingPreview(), update.isTracking, let preview = update.thumbnail else {
              if !Task.isCancelled { self?.finish(nil, failure: ScreenshotCaptureSession.Failure.captureFailed) }
              return
            }
            guard !Task.isCancelled, let self, isSelecting, let panel else { return }
            let frame = ScrollingScreenshotPanel.placement(beside: screenRect,
              bounds: display.visibleFrame ?? display.frame, size: NSSize(width: 360, height: 440))
            panel.showEditor(preview, width: update.width, height: update.height, frame: frame)
          }
          return
        case .finish(let pinToScreen):
          pin = pinToScreen
          scope = .continuous
        case .copyConfirmedPortion:
          pin = false
          scope = .confirmedPortion
        }
        panel.onFinish = nil
        let edit = panel.edit
        scrollingTask = Task { [weak self, weak window] in
          let output = try? await processor.export(includePreview: !pin, edit: edit, scope: scope)
          guard let self, let window, windows.contains(where: { $0 === window }) else { return }
          guard !Task.isCancelled else { return }
          guard let output else {
            finish(nil, failure: ScreenshotCaptureSession.Failure.captureFailed)
            return
          }
          var result = Selection(captureRect: captureRect, anchor: NSPoint(x: screenRect.midX, y: screenRect.midY),
                                 pinToScreen: pin, renderedData: output.data)
          result.image = output.image
          result.previewImage = output.preview
          let pixels = display.pixelBounds(for: captureRect)
          result.renderedScale = CGSize(
            width: pixels.width / captureRect.width, height: pixels.height / captureRect.height
          )
          finish(result)
        }
      }
      let requestOutput: (ScrollingOutput) -> Void = { [weak self, weak panel] request in
        guard let self, isSelecting, let panel, panel.onFinish != nil, !panel.isFinishing else { return }
        guard panel.image != nil else { cancel(); return }
        if panel.isAutoScrolling { panel.onStopAutoScroll?() }
        guard !panel.hasGap else { return }
        panel.setFinishing(true)
        if captureComplete { deliver(request); return }
        pendingOutput = (request, .now)
        timeoutTask = Task { [weak panel] in
          try? await Task.sleep(for: ScrollingOutput.timeout)
          guard !Task.isCancelled, pendingOutput != nil else { return }
          pendingOutput = nil
          panel?.setFinishing(false)
        }
        scrollingDelayTask?.cancel()
      }
      panel.onEdit = { requestOutput(.edit) }
      panel.onFinish = { requestOutput(.finish(pin: $0)) }
      panel.onCopyConfirmedPortion = { [weak panel] in
        guard let panel, panel.canCopyConfirmedPortion else { return }
        panel.setFinishing(true)
        deliver(.copyConfirmedPortion)
      }
      panel.orderFrontRegardless()
      panel.makeKey()
      scrollingTask = Task { [weak self, weak panel] in
        var lastThumbnailUpdate: ContinuousClock.Instant?
        var retriedInitialFrame = false
        var cadence = ScrollingScreenshotCadence()
        while !Task.isCancelled {
          guard let self, let panel, isSelecting else { return }
          let ids = Set((windows.map(\.windowNumber) + [panel.windowNumber]).compactMap { CGWindowID(exactly: $0) })
          do {
            let started = ContinuousClock.now
            let captureGeneration = autoScrollGeneration
            let startsAutoScroll = needsAutoScrollBaseline && panel.isAutoScrolling
            if panel.isAutoScrolling || settleUntil != nil { try await ContinuousClock().sleep(until: autoScrollReadyAt) }
            guard captureGeneration == autoScrollGeneration else { continue }
            let captureStarted = ContinuousClock.now
            let frame: NSImage?
            let captureFailed: Bool
            do {
              frame = try await captureRegion(display, captureRect, ids)
              captureFailed = false
            } catch {
              frame = nil
              captureFailed = true
            }
            guard !Task.isCancelled, isSelecting else { return }
            guard captureGeneration == autoScrollGeneration else { continue }
            let cgImage = frame?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let now = ContinuousClock.now
            if (captureFailed || cgImage == nil), panel.isAutoScrolling {
              // Keep the last trusted stitch anchor when a capture fails briefly.
              let startedAt = captureFailureBeganAt ?? now
              captureFailureBeganAt = startedAt
              if startedAt.duration(to: now) >= ScrollingScreenshotStitcher.recoveryTimeout {
                panel.updateHint(capped: false, warning: .lostTrack, isTracking: false, appendResult: .invalid)
                await advanceAutoScroll(ScrollingScreenshotProcessor.Update(
                  thumbnail: nil, width: 0, height: 0, capReached: false, showSlowScrollHint: false,
                  warning: .lostTrack, appendResult: .invalid, isTracking: false, matchedShift: nil,
                  maximumMatchableShift: 0
                ))
                captureFailureBeganAt = nil
              }
              let elapsed = started.duration(to: now)
              let retryDelay = max(ScrollingScreenshotCadence.minimumDelay, .milliseconds(50) - max(.zero, elapsed))
              try await waitForScrollingCapture(after: retryDelay)
              continue
            }
            if cgImage != nil { captureFailureBeganAt = nil }
            let refreshDue = lastThumbnailUpdate.map { $0.duration(to: now) >= .milliseconds(500) } ?? true
            let automatic = panel.isAutoScrolling || settleUntil != nil
            let update = try await processor.append(
              cgImage, refreshPreview: refreshDue, maximumPixels: ScreenshotImageLimits.maximumPixels,
              startsAutoScroll: startsAutoScroll && panel.isAutoScrolling, automaticScroll: automatic
            )
            guard !Task.isCancelled, isSelecting else { return }
            guard captureGeneration == autoScrollGeneration else { continue }
            if startsAutoScroll || !panel.isAutoScrolling { needsAutoScrollBaseline = false }
            if let image = update.thumbnail {
              panel.update(image, width: update.width, height: update.height, capped: update.capReached)
              lastThumbnailUpdate = now
            }
            if update.isTracking, settleUntil != nil || pendingOutput != nil {
              let stationaryAt = now + ScrollingScreenshotAutoScroll.settlingDelay
              if update.matchedShift != nil {
                settleUntil = stationaryAt
              } else if panel.hasGap {
                settleUntil = max(settleUntil ?? stationaryAt, stationaryAt)
              } else if let deadline = settleUntil, captureStarted >= deadline {
                settleUntil = nil
              }
            }
            panel.updateHint(capped: update.capReached, warning: update.warning, isTracking: update.isTracking,
                             appendResult: update.appendResult)
            if !needsAutoScrollBaseline {
              await advanceAutoScroll(update)
              guard !Task.isCancelled, isSelecting else { return }
              guard captureGeneration == autoScrollGeneration else { continue }
            }
            if let output = pendingOutput {
              let elapsed = output.started.duration(to: .now)
              let limit = update.isTracking ? ScrollingOutput.timeout : ScrollingScreenshotStitcher.recoveryTimeout
              if elapsed >= limit {
                timeoutTask?.cancel()
                timeoutTask = nil
                pendingOutput = nil
                panel.setFinishing(false)
              } else if update.isTracking, update.capReached || (settleUntil == nil && captureStarted >= output.started) {
                deliver(output.request)
                return
              }
            }
            if update.capReached { captureComplete = true; return }
            let active = scrollingLastActivity.map { $0.duration(to: .now) < .milliseconds(200) } ?? false
            let delay = cadence.delay(after: update.appendResult, elapsed: started.duration(to: .now),
              scrollIsActive: active, automaticScroll: panel.isAutoScrolling)
            try await waitForScrollingCapture(after: delay)
          } catch ScrollingScreenshotProcessor.Failure.invalidFrame where !retriedInitialFrame {
            retriedInitialFrame = true
            try? await Task.sleep(for: .milliseconds(100))
          } catch {
            if !Task.isCancelled { finish(nil, failure: ScreenshotCaptureSession.Failure.captureFailed) }
            return
          }
        }
      }
    }
    window.loadSelectionImage = { [weak self, weak window] in
      guard let self, let window, let rectangle = window.selectionView.selectedRect else { throw CancellationError() }
      let targets = window.selectionView.selectedWindows
      if !targets.isEmpty {
        let (image, frame) = try await captureWindows(targets)
        renderedWindowFrame = frame
        return (NSImage(cgImage: image, size: frame.size),
                frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY))
      }
      let captureRect = Self.captureRectangle(rectangle, display: display)
      let globalFrame = Self.screenRectangle(captureRect, display: display)
      let localFrame = globalFrame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
      if let frozen = images.image(at: imageIndex) {
        guard let image = Self.crop(frozen, to: captureRect, display: display) else {
          throw ScreenshotCaptureSession.Failure.captureFailed
        }
        return (NSImage(cgImage: image, size: captureRect.size), localFrame)
      }
      let overlayIDs = Set(windows.filter {
        $0.isVisible && $0.frame.intersects(window.frame)
      }.compactMap { CGWindowID(exactly: $0.windowNumber) })
      let image = try await captureRegion(display, captureRect, overlayIDs)
      return (image, localFrame)
    }
    window.onCanvasReady = { [weak self, weak window] in
      guard let self, let window else { return }
      timeoutTask?.cancel()
      timeoutTask = nil
      window.longScreenshotButton?.isHidden = true
      for other in windows where other !== window { other.orderOut(nil) }
      window.invalidateCursorRects(for: window.selectionView)
    }
    window.onOutput = { [weak self, weak window] data, _, action in
      guard let self, let data, let rectangle = window?.selectionView.selectedRect else { throw CancellationError() }
      if let frame = renderedWindowFrame, window?.selectionView.selectedWindows.isEmpty == false {
        finish(Selection(
          captureRect: frame, anchor: NSPoint(x: frame.midX, y: frame.midY),
          pinToScreen: action == .pin, renderedData: data
        ))
      } else {
        finish(selection(rectangle, pinToScreen: action == .pin, data: data))
      }
    }
    return window
  }

  private func finish(_ selection: Selection?, closingWindow: ScreenshotSelectionWindow? = nil, failure: Error? = nil) {
    guard let continuation else { return }
    selectionID = nil
    regionCaptureSession.reset()
    self.continuation = nil
    windowCaptureTask?.cancel()
    windowCaptureTask = nil
    scrollingTask?.cancel()
    scrollingDelayTask?.cancel()
    scrollingDelayTask = nil
    scrollingLastActivity = nil
    scrollingTask = nil
    timeoutTask?.cancel()
    timeoutTask = nil
    if let localEscapeMonitor { NSEvent.removeMonitor(localEscapeMonitor) }
    if let globalEscapeMonitor { NSEvent.removeMonitor(globalEscapeMonitor) }
    localEscapeMonitor = nil
    globalEscapeMonitor = nil
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
      self.screenObserver = nil
    }
    for window in windows {
      window.scrollingPanel?.onFinish = nil
      window.scrollingPanel?.onCancel = nil
      window.scrollingPanel?.orderOut(nil)
      window.scrollingPanel?.close()
      window.scrollingPanel = nil
      window.onLongScreenshot = nil
      window.onCancel = nil
      window.selectionView.finishInteraction()
      if window !== closingWindow {
        window.orderOut(nil)
        window.close()
      }
    }
    windows.removeAll()
    if let failure {
      continuation.resume(throwing: failure)
    } else {
      continuation.resume(returning: selection)
    }
  }
}
