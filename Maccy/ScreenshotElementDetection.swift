import ApplicationServices
import Foundation

enum ScreenshotElementDetection {
  nonisolated static let applicationMessagingTimeout: Float = 0.06
  nonisolated static let elementMessagingTimeout: Float = 0.04
  nonisolated struct Window: Sendable, Equatable {
    let pid: pid_t
    let frame: NSRect
    var id: CGWindowID = kCGNullWindowID
    var layer = 0
  }

  nonisolated struct ScrollPosition: Sendable, Equatable {
    let value: Double
    let minimum: Double
    let maximum: Double

    init?(value: Double, minimum: Double, maximum: Double) {
      guard value.isFinite, minimum.isFinite, maximum.isFinite, minimum < maximum,
            (minimum...maximum).contains(value) else { return nil }
      self.value = value
      self.minimum = minimum
      self.maximum = maximum
    }

    init?(attributes: [AnyObject]) {
      guard attributes.count == 3, attributes.allSatisfy({ CFGetTypeID($0) == CFNumberGetTypeID() }),
            let numbers = attributes as? [NSNumber] else { return nil }
      self.init(value: numbers[0].doubleValue, minimum: numbers[1].doubleValue, maximum: numbers[2].doubleValue)
    }

    var isAtTop: Bool { value == minimum }
    var isAtBottom: Bool { value == maximum }
  }

  nonisolated struct Result: Sendable {
    enum Outcome: Sendable { case success, cannotComplete, unavailable }
    let rectangles: [NSRect]
    var outcome: Outcome = .success
  }

  nonisolated static func windows() -> [Window] {
    guard !AppDelegate.isTesting else { return [] }
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return [] }
    let windowLevels = Set([CGWindowLevelKey.normalWindow, .floatingWindow, .modalPanelWindow, .popUpMenuWindow]
      .map { Int(CGWindowLevelForKey($0)) })
    return windows.compactMap { info in
      guard let window = visibleWindow(info), windowLevels.contains(window.layer) else { return nil }
      return window
    }
  }

  nonisolated static func scrollWindow(withID id: CGWindowID) -> Window? {
    guard !AppDelegate.isTesting, id != kCGNullWindowID,
          let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow, .excludeDesktopElements], id)
            as? [[String: Any]], let info = windows.first else { return nil }
    return scrollWindow(from: info, matching: id)
  }

  nonisolated static func scrollWindow(from info: [String: Any], matching id: CGWindowID) -> Window? {
    guard info[kCGWindowIsOnscreen as String] as? Bool == true,
          let window = visibleWindow(info), window.id == id, window.layer >= 0,
          window.layer < Int(CGWindowLevelForKey(.dockWindow)) || window.layer == Int(CGWindowLevelForKey(.popUpMenuWindow))
    else { return nil }
    return window
  }

  nonisolated static func verticalScrollPosition(at point: CGPoint, in window: Window) async -> ScrollPosition? {
    guard !AppDelegate.isTesting, window.id != kCGNullWindowID, window.frame.contains(point),
          !Task.isCancelled else { return nil }
    let deadline = ContinuousClock.now + .milliseconds(250)
    let (positions, continuation) = AsyncStream<ScrollPosition>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let worker = Task.detached(priority: .userInitiated) {
      if let position = VerticalScrollProbe(point: point, target: window, deadline: deadline).read() {
        continuation.yield(position)
      }
      continuation.finish()
    }
    let timer = Task {
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      continuation.finish()
    }
    defer { worker.cancel(); timer.cancel() }
    var iterator = positions.makeAsyncIterator()
    return await iterator.next()
  }

  nonisolated enum ScrollBarAttribute<Element> {
    case absent, unreadable, value(Element)
  }

  // Multiple independently scrollable ancestors make the receiver of a wheel event ambiguous.
  nonisolated static func scrollBarAndWindow<Element>(from hit: Element, role: (Element) -> String?,
    parent: (Element) -> Element?, verticalBar: (Element) -> ScrollBarAttribute<Element>, equals: (Element, Element) -> Bool)
    -> (bar: Element, window: Element)? {
    var current = hit
    var bar: Element?
    for _ in 0..<24 {
      guard let role = role(current) else { return nil }
      if role == kAXWindowRole { return bar.map { ($0, current) } }
      switch verticalBar(current) {
      case .value(let candidate):
        if let bar, !equals(bar, candidate) { return nil }
        bar = candidate
      case .absent:
        if role == kAXScrollAreaRole { return nil }
      case .unreadable:
        return nil
      }
      guard let next = parent(current), !equals(next, current) else { return nil }
      current = next
    }
    return nil
  }

  // AX exposes window geometry. The WindowServer ID is usable only when that geometry identifies
  // a single visible window of the owner and the same window is foremost under the selection.
  nonisolated static func matchesScrollWindow(_ target: Window, at point: CGPoint, axFrame: CGRect,
                                              among windows: [Window]) -> Bool {
    guard target.id != kCGNullWindowID, axFrame.contains(point), target.frame.contains(point) else { return false }
    func sameFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
      abs(lhs.minX - rhs.minX) <= 0.5 && abs(lhs.minY - rhs.minY) <= 0.5 &&
        abs(lhs.maxX - rhs.maxX) <= 0.5 && abs(lhs.maxY - rhs.maxY) <= 0.5
    }
    guard let front = windows.first(where: { $0.frame.contains(point) }), front.id == target.id, front.pid == target.pid,
          sameFrame(target.frame, axFrame) else {
      return false
    }
    let matches = windows.filter { $0.pid == target.pid && sameFrame($0.frame, axFrame) }
    return matches.count == 1 && matches[0].id == target.id
  }

  nonisolated private struct VerticalScrollProbe {
    let point: CGPoint
    let target: Window
    let deadline: ContinuousClock.Instant

    private func prepare(_ element: AXUIElement) -> Bool {
      let remaining = ContinuousClock.now.duration(to: deadline)
      guard !Task.isCancelled, remaining > .zero else { return false }
      let seconds = Float(remaining.components.seconds) + Float(remaining.components.attoseconds) / 1e18
      let timeout = min(seconds, ScreenshotElementDetection.elementMessagingTimeout)
      guard AXUIElementSetMessagingTimeout(element, timeout) == .success else { return false }
      var pid: pid_t = 0
      return AXUIElementGetPid(element, &pid) == .success && pid == target.pid
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
      guard prepare(element) else { return nil }
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
      return value
    }

    private func element(_ name: String, of owner: AXUIElement) -> AXUIElement? {
      guard let value = attribute(name, of: owner), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
      return (value as! AXUIElement)
    }

    private func verticalBar(of owner: AXUIElement) -> ScrollBarAttribute<AXUIElement> {
      guard prepare(owner) else { return .unreadable }
      var value: CFTypeRef?
      switch AXUIElementCopyAttributeValue(owner, kAXVerticalScrollBarAttribute as CFString, &value) {
      case .success:
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unreadable }
        return .value(value as! AXUIElement)
      case .attributeUnsupported, .noValue: return .absent
      default: return .unreadable
      }
    }

    private func matchesTarget(_ window: AXUIElement) -> Bool {
      var cannotComplete = false
      guard prepare(window), let position: CGPoint = ScreenshotElementDetection.value(kAXPositionAttribute,
        element: window, type: .cgPoint, zero: .zero, cannotComplete: &cannotComplete), prepare(window),
        let size: CGSize = ScreenshotElementDetection.value(kAXSizeAttribute, element: window, type: .cgSize,
          zero: .zero, cannotComplete: &cannotComplete) else { return false }
      let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
      guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
      return ScreenshotElementDetection.matchesScrollWindow(target, at: point, axFrame: CGRect(origin: position, size: size),
        among: info.compactMap(ScreenshotElementDetection.visibleWindow))
    }

    func read() -> ScrollPosition? {
      guard AXIsProcessTrusted(), target.pid > 0 else { return nil }
      let application = AXUIElementCreateApplication(target.pid)
      var hit: AXUIElement?
      guard prepare(application),
            AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success,
            let hit else { return nil }
      let controls = ScreenshotElementDetection.scrollBarAndWindow(from: hit,
        role: { attribute(kAXRoleAttribute, of: $0) as? String }, parent: { element(kAXParentAttribute, of: $0) },
        verticalBar: verticalBar(of:), equals: { CFEqual($0, $1) })
      guard let (bar, window) = controls, attribute(kAXRoleAttribute, of: bar) as? String == kAXScrollBarRole,
            attribute(kAXOrientationAttribute, of: bar) as? String == kAXVerticalOrientationValue,
            let barWindow = element(kAXWindowAttribute, of: bar), CFEqual(barWindow, window),
            matchesTarget(window), prepare(bar) else { return nil }
      // Read the value only from the verified scrollbar. The hit element can be a text field or cell.
      let attributes = [kAXValueAttribute, kAXMinValueAttribute, kAXMaxValueAttribute] as CFArray
      var values: CFArray?
      guard AXUIElementCopyMultipleAttributeValues(bar, attributes, [], &values) == .success,
            !Task.isCancelled, ContinuousClock.now < deadline, let values = values as? [AnyObject] else { return nil }
      return ScrollPosition(attributes: values)
    }
  }

  nonisolated private static func visibleWindow(_ info: [String: Any]) -> Window? {
    guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
          let id = info[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
          let layer = info[kCGWindowLayer as String] as? Int,
          let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
          let bounds = info[kCGWindowBounds as String] as? [String: Any],
          let rectangle = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          rectangle.width >= 3, rectangle.height >= 3
    else { return nil }
    return Window(pid: pid, frame: rectangle, id: id, layer: layer)
  }

  nonisolated static func rectangles(at point: NSPoint, in windows: [Window]? = nil) -> [NSRect] {
    guard let window = (windows ?? self.windows()).first(where: { $0.frame.contains(point) }) else { return [] }
    return probe(at: point, in: window).rectangles
  }

  nonisolated static func probe(at point: NSPoint, in window: Window) -> Result {
    let rectangle = window.frame
    guard !AppDelegate.isTesting, AXIsProcessTrusted() else { return Result(rectangles: [rectangle], outcome: .unavailable) }
    let application = AXUIElementCreateApplication(window.pid)
    let timeoutError = AXUIElementSetMessagingTimeout(application, applicationMessagingTimeout)
    guard timeoutError == .success else {
      return Result(rectangles: [rectangle], outcome: timeoutError == .cannotComplete ? .cannotComplete : .unavailable)
    }
    var hit: AXUIElement?
    let hitError = AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit)
    guard hitError == .success else {
      return Result(rectangles: [rectangle], outcome: hitError == .cannotComplete ? .cannotComplete : .unavailable)
    }
    var rectangles: [NSRect] = []
    var cannotComplete = false
    for _ in 0..<6 {
      guard let element = hit else { break }
      let error = AXUIElementSetMessagingTimeout(element, elementMessagingTimeout)
      if error == .cannotComplete { cannotComplete = true }
      guard error == .success else { break }
      if let position: CGPoint = value(kAXPositionAttribute, element: element, type: .cgPoint, zero: .zero,
                                       cannotComplete: &cannotComplete),
         let size: CGSize = value(kAXSizeAttribute, element: element, type: .cgSize, zero: .zero,
                                  cannotComplete: &cannotComplete) {
        let frame = NSRect(origin: position, size: size).intersection(rectangle)
        if frame.contains(point) { rectangles.append(frame) }
      }
      if cannotComplete { break }
      var parent: CFTypeRef?
      let parentError = AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent)
      if parentError == .cannotComplete { cannotComplete = true }
      guard parentError == .success,
            let parent, CFGetTypeID(parent) == AXUIElementGetTypeID(), !CFEqual(parent, element) else { break }
      hit = (parent as! AXUIElement)
    }
    return Result(rectangles: cannotComplete ? [rectangle] : rectangles + [rectangle],
                  outcome: cannotComplete ? .cannotComplete : .success)
  }

  nonisolated private static func value<Value>(
    _ attribute: String, element: AXUIElement, type: AXValueType, zero: Value, cannotComplete: inout Bool
  ) -> Value? {
    var raw: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
    if error == .cannotComplete { cannotComplete = true }
    guard error == .success,
          let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    let value = raw as! AXValue
    guard AXValueGetType(value) == type else { return nil }
    var result = zero
    return withUnsafeMutablePointer(to: &result) { pointer in
      AXValueGetValue(value, type, pointer)
    } ? result : nil
  }
}

nonisolated struct ScreenshotProbeBackoff {
  private struct AppState {
    var inFlight = false
    var timedOut = false
    var delay: TimeInterval = 0
    var retryAfter: TimeInterval = 0
  }

  private var apps: [pid_t: AppState] = [:]

  mutating func begin(pid: pid_t, now: TimeInterval) -> Bool {
    var app = apps[pid] ?? AppState()
    guard !app.inFlight, now >= app.retryAfter else { return false }
    app.inFlight = true
    app.timedOut = false
    apps[pid] = app
    return true
  }

  mutating func timeOut(pid: pid_t, now: TimeInterval) {
    guard var app = apps[pid], app.inFlight, !app.timedOut else { return }
    app.timedOut = true
    app.delay = min(8, max(0.5, app.delay * 2))
    app.retryAfter = now + app.delay
    apps[pid] = app
  }

  @discardableResult
  mutating func complete(pid: pid_t, outcome: ScreenshotElementDetection.Result.Outcome, now: TimeInterval) -> Bool {
    guard var app = apps[pid], app.inFlight else { return false }
    app.inFlight = false
    if app.timedOut {
      app.retryAfter = now + app.delay
    } else if outcome == .cannotComplete {
      app.delay = min(8, max(0.5, app.delay * 2))
      app.retryAfter = now + app.delay
    } else if outcome == .success {
      apps[pid] = nil
      return true
    }
    apps[pid] = app
    return !app.timedOut
  }
}

@MainActor
final class ScreenshotElementProbe {
  static let shared = ScreenshotElementProbe()
  static let timeout: Duration = .seconds(1)
  private var backoff = ScreenshotProbeBackoff()

  @discardableResult
  func start(
    at point: NSPoint, in window: ScreenshotElementDetection.Window,
    detect: @escaping @Sendable (NSPoint, ScreenshotElementDetection.Window) -> ScreenshotElementDetection.Result,
    completion: @escaping @MainActor (ScreenshotElementDetection.Result) -> Void
  ) -> Bool {
    guard backoff.begin(pid: window.pid, now: ProcessInfo.processInfo.systemUptime) else { return false }
    let watchdog = Task {
      do { try await Task.sleep(for: Self.timeout) } catch { return }
      backoff.timeOut(pid: window.pid, now: ProcessInfo.processInfo.systemUptime)
      completion(.init(rectangles: [window.frame], outcome: .cannotComplete))
    }
    Task {
      let worker = Task.detached(priority: .userInitiated) { detect(point, window) }
      let result = await worker.value
      watchdog.cancel()
      let usable = backoff.complete(pid: window.pid, outcome: result.outcome, now: ProcessInfo.processInfo.systemUptime)
      guard usable else { return }
      try? await Task.sleep(for: .milliseconds(50))
      completion(result)
    }
    return true
  }
}
