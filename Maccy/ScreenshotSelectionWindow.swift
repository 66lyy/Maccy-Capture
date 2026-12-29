import AppKit
import CoreGraphics

@MainActor
final class ScreenshotSelectionWindow: ScreenshotAnnotationWindow {
  var onCancel: (() -> Void)?
  let selectionView: ScreenshotSelectionView
  let allowsLongScreenshot: Bool
  var onLongScreenshot: (() -> Void)?
  var longScreenshotButton: NSButton?
  var scrollingPanel: ScrollingScreenshotPanel?

  @objc func beginLongScreenshot() {
    guard allowsLongScreenshot, canvas == nil, !isPreparingImage, selectionView.selectedRect != nil else { return }
    onLongScreenshot?()
  }

  init(
    frame: NSRect, visibleFrame: NSRect, scale: CGFloat, pinImmediately: Bool,
    frozen: CGImage? = nil, pixelSize: CGSize? = nil
  ) {
    allowsLongScreenshot = !pinImmediately
    selectionView = ScreenshotSelectionView(
      frame: NSRect(origin: .zero, size: frame.size), scale: scale, pinImmediately: pinImmediately, pixelSize: pixelSize
    )
    selectionView.setFrozenImage(frozen)
    super.init(display: frame, visibleFrame: visibleFrame, deferToolbar: true)
    animationBehavior = .none
    level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
    collectionBehavior.insert(.canJoinAllApplications)
    ignoresMouseEvents = false
    contentView = selectionView
    initialFirstResponder = selectionView
    selectionView.onCancel = { [weak self] in self?.cancelOperation(nil) }
    selectionView.onValidSelection = { [weak self] rectangle in
      guard let self else { return }
      showToolbar(beside: rectangle)
      longScreenshotButton?.isHidden = selectionView.selectedWindows.count > 1
    }
    selectionView.onChooseDrawingTool = { [weak self] in self?.chooseTool(.arrow) }
  }

  override func complete(_ action: OutputAction) {
    if canvas != nil {
      super.complete(action)
    } else if !isPreparingImage {
      selectionView.captureSelection(pinToScreen: action == .pin)
    }
  }

  override func keyDown(with event: NSEvent) {
    if canvas != nil || isPreparingImage {
      super.keyDown(with: event)
    } else if event.keyCode == 53 {
      cancelOperation(nil)
    } else {
      selectionView.keyDown(with: event)
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if canvas == nil, !isPreparingImage, selectionView.isPickingColor, selectionView.handleColorShortcut(event) {
      return true
    }
    if canvas == nil, !isPreparingImage, selectionView.handleSelectionShortcut(event) {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func windowWillClose(_ notification: Notification) {
    scrollingPanel?.orderOut(nil)
    scrollingPanel?.close()
    scrollingPanel = nil
    onLongScreenshot = nil
    let handler = onCancel
    onCancel = nil
    super.windowWillClose(notification)
    handler?()
  }
}

@MainActor
final class ScrollingScreenshotActivityMonitor {
  private static let mask: NSEvent.EventTypeMask = [
    .scrollWheel, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
  ]
  private let addLocal: (@escaping (NSEvent) -> NSEvent?) -> Any?
  private let addGlobal: (@escaping (NSEvent) -> Void) -> Any?
  private let remove: (Any) -> Void
  private let pointerLocation: () -> NSPoint
  private var tokens: [Any] = []
  private let installClickStop: @MainActor (@escaping () -> Void) -> (() -> Void)?
  private var removeClickStop: (() -> Void)?
  var isMonitoring: Bool { !tokens.isEmpty }
  var mouseLocation: NSPoint { pointerLocation() }

  init(
    addLocal: @escaping (@escaping (NSEvent) -> NSEvent?) -> Any? = {
      NSEvent.addLocalMonitorForEvents(matching: ScrollingScreenshotActivityMonitor.mask, handler: $0)
    },
    addGlobal: @escaping (@escaping (NSEvent) -> Void) -> Any? = {
      AppDelegate.isTesting ? nil : NSEvent.addGlobalMonitorForEvents(matching: ScrollingScreenshotActivityMonitor.mask, handler: $0)
    },
    remove: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) },
    installClickStop: @escaping @MainActor (@escaping () -> Void) -> (() -> Void)? = ScrollStopClickTap.install,
    pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }
  ) {
    self.addLocal = addLocal
    self.addGlobal = addGlobal
    self.remove = remove
    self.installClickStop = installClickStop
    self.pointerLocation = pointerLocation
  }

  func armStopClick(_ stop: @escaping () -> Void) -> Bool {
    disarmStopClick()
    removeClickStop = installClickStop(stop)
    return removeClickStop != nil
  }

  func disarmStopClick() {
    removeClickStop?()
    removeClickStop = nil
  }

  func start(_ observe: @escaping (NSEvent) -> Void) {
    stop()
    tokens = [addLocal { event in observe(event); return event }, addGlobal(observe)].compactMap { $0 }
  }

  func stop() {
    disarmStopClick()
    tokens.forEach(remove)
    tokens.removeAll()
  }

  isolated deinit { stop() }
}

@MainActor
private final class ScrollStopClickTap {
  private let stop: () -> Void

  private init(stop: @escaping () -> Void) { self.stop = stop }

  static func install(_ stop: @escaping () -> Void) -> (() -> Void)? {
    guard !AppDelegate.isTesting else { return nil }
    let handler = ScrollStopClickTap(stop: stop)
    let mask = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(CGEventMask(0)) {
      $0 | (1 << $1.rawValue)
    }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: mask, callback: { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let handler = Unmanaged<ScrollStopClickTap>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { handler.stop() }
        return type == .tapDisabledByTimeout || type == .tapDisabledByUserInput ? Unmanaged.passUnretained(event) : nil
      }, userInfo: Unmanaged.passUnretained(handler).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return nil }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    return { [handler] in
      withExtendedLifetime(handler) {
        CFMachPortInvalidate(tap)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      }
    }
  }
}

@MainActor
final class ScrollingScreenshotPanel: NSPanel {
  private static let automaticScrollPointerJitterTolerance: CGFloat = 6
  var onFinish: ((Bool) -> Void)?
  var onCopyConfirmedPortion: (() -> Void)?
  var onEdit: (() -> Void)?
  var onCancel: (() -> Void)?
  var onScrollActivity: (() -> Void)?
  var onAutoScroll: ((ScrollingScreenshotAutoScroll.Direction) -> Void)?
  var onStopAutoScroll: (() -> Void)?
  private(set) var isAutoScrolling = false
  private var autoScrollPointerOrigin = NSPoint.zero
  private var autoHint: String?
  private var awaitingAutomaticRecovery = false
  private var trackingWarning: ScrollingScreenshotHintState.Warning = .normal
  private var captureCapped = false
  private(set) var isFinishing = false
  private(set) var hasGap = false
  private(set) var displayedHintKey = "ScreenshotLongHint"
  private lazy var directions = NSSegmentedControl(labels: [text("ScreenshotLongUp"), text("ScreenshotLongDown")],
    trackingMode: .momentary, target: self, action: #selector(scrollInSelectedDirection(_:)))
  private lazy var speedControl = NSSegmentedControl(
    labels: [text("ScreenshotLongSpeedSlow"), text("ScreenshotLongSpeedStandard"), text("ScreenshotLongSpeedFast")],
    trackingMode: .selectOne, target: nil, action: nil)
  var scrollSpeed: ScrollingScreenshotAutoScroll.Speed {
    ScrollingScreenshotAutoScroll.Speed(rawValue: speedControl.selectedSegment) ?? .slow
  }
  private lazy var accessButton = iconButton("gearshape", label: "ScreenshotOpenSettings", action: #selector(openAutoScrollSettings))
  private let autoLine = NSStackView()
  private let activityMonitor: ScrollingScreenshotActivityMonitor
  private var controls: [NSControl] = []
  private(set) var image: CGImage?
  private let thumbnail = NSImageView()
  private let editorScroll = NSScrollView()
  private let editor = ScrollingScreenshotEditView()
  private let preview = NSView()
  private var editButton: NSButton?
  private var undoButton: NSButton?
  private var editing = false
  var edit: ScrollingScreenshotEdit? { editor.edit }
  private let dimensions = NSTextField(labelWithString: "")
  private let status = NSTextField(labelWithString: "")
  private let statusIcon = NSImageView()
  private let hint = NSTextField(wrappingLabelWithString: "")
  private let warningIcon = NSImageView()
  private lazy var copyButton = actionButton("ScreenshotLongCopy", symbol: "doc.on.doc", help: "AnnotationCopy",
                                             action: #selector(copyResult))
  private lazy var partialCopyButton = actionButton("ScreenshotLongCopyConfirmedPortion", symbol: "doc.on.doc",
    help: "ScreenshotLongCopyConfirmedPortionHelp", action: #selector(copyConfirmedPortion))
  private lazy var pinButton = actionButton("ScreenshotLongPin", symbol: "pin", help: "ScreenshotPinImage",
                                            action: #selector(pinResult))
  private var showsPartialCopy: Bool {
    hasGap && !awaitingAutomaticRecovery && image != nil && !isAutoScrolling && !editing
  }
  var canCopyConfirmedPortion: Bool { showsPartialCopy && !isFinishing }
  private var hasUncertainAutoHint: Bool {
    autoHint == "ScreenshotLongAutoUncertain" || autoHint == "ScreenshotLongAutoEdgeUncertain"
  }
  var isMonitoringScrollEvents: Bool { activityMonitor.isMonitoring }
  var canBeginAutoScroll: Bool {
    !editing && !isAutoScrolling && directions.isEnabled
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  isolated deinit {
    stopMonitoringScrollEvents()
  }

  nonisolated static func placement(beside rectangle: NSRect, bounds: NSRect, size: NSSize) -> NSRect {
    guard bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else {
      return NSRect(origin: bounds.origin, size: .zero)
    }
    let size = NSSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
    let x = min(max(rectangle.midX - size.width / 2, bounds.minX), bounds.maxX - size.width)
    let y = min(max(rectangle.midY - size.height / 2, bounds.minY), bounds.maxY - size.height)
    let below = rectangle.minY - bounds.minY - size.height
    let above = bounds.maxY - rectangle.maxY - size.height
    let right = bounds.maxX - rectangle.maxX - size.width
    let left = rectangle.minX - bounds.minX - size.width
    let candidates = [
      NSPoint(x: x, y: rectangle.minY - size.height - min(8, max(0, below))),
      NSPoint(x: x, y: rectangle.maxY + min(8, max(0, above))),
      NSPoint(x: rectangle.maxX + min(8, max(0, right)), y: y),
      NSPoint(x: rectangle.minX - size.width - min(8, max(0, left)), y: y)
    ]
    for origin in candidates {
      let frame = NSRect(origin: origin, size: size)
      if bounds.contains(frame), !frame.intersects(rectangle) { return frame }
    }
    return NSRect(x: min(max(rectangle.maxX - size.width, bounds.minX), bounds.maxX - size.width),
      y: min(max(rectangle.minY - size.height - 8, bounds.minY), bounds.maxY - size.height),
      width: size.width, height: size.height)
  }

  init(beside rectangle: NSRect, bounds: NSRect, level: Int,
       activityMonitor: ScrollingScreenshotActivityMonitor = .init()) {
    self.activityMonitor = activityMonitor
    let frame = Self.placement(
      beside: rectangle, bounds: bounds, size: NSSize(width: 360, height: 380)
    )
    super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    self.level = NSWindow.Level(rawValue: level)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    let surface = GlassSurfaceView(frame: NSRect(origin: .zero, size: frame.size), cornerRadius: 20)
    let group = GlassContainerView(frame: surface.bounds)
    group.autoresizingMask = [.width, .height]
    surface.controlsView.addSubview(group)
    contentView = surface
    preview.wantsLayer = true
    preview.layer?.cornerRadius = 10
    preview.layer?.masksToBounds = true
    preview.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.05).cgColor
    preview.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.4).cgColor
    preview.layer?.borderWidth = 0.5
    thumbnail.imageScaling = .scaleProportionallyUpOrDown
    for view in [thumbnail, editorScroll] {
      view.frame = preview.bounds
      view.autoresizingMask = [.width, .height]
      preview.addSubview(view)
    }
    editorScroll.hasVerticalScroller = true
    editorScroll.drawsBackground = false
    editorScroll.documentView = editor
    editorScroll.isHidden = true
    let title = NSTextField(labelWithString: text("ScreenshotLong"))
    title.font = .systemFont(ofSize: 14, weight: .semibold)
    dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    dimensions.textColor = .secondaryLabelColor
    let cancel = iconButton("xmark", label: "ScreenshotCancel", action: #selector(cancelResult))
    let header = NSStackView(views: [title, NSView(), cancel])
    header.spacing = 8
    status.font = .systemFont(ofSize: 11, weight: .medium)
    status.setContentCompressionResistancePriority(.required, for: .horizontal)
    statusIcon.imageScaling = .scaleProportionallyDown
    statusIcon.widthAnchor.constraint(equalToConstant: 12).isActive = true
    statusIcon.heightAnchor.constraint(equalToConstant: 12).isActive = true
    let summary = NSStackView(views: [statusIcon, status, NSView(), dimensions])
    summary.spacing = 6
    summary.alignment = .centerY
    hint.stringValue = text("ScreenshotLongHint")
    hint.font = .systemFont(ofSize: 11)
    hint.textColor = .secondaryLabelColor
    hint.preferredMaxLayoutWidth = frame.width - 56
    hint.maximumNumberOfLines = 3
    warningIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
    warningIcon.contentTintColor = .systemOrange
    warningIcon.isHidden = true
    warningIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
    warningIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true
    let hintLine = NSStackView(views: [warningIcon, hint, NSView()])
    hintLine.spacing = 6
    hintLine.alignment = .centerY
    hint.setContentCompressionResistancePriority(.required, for: .vertical)
    for button in [copyButton, partialCopyButton] {
      button.bezelColor = .controlAccentColor
      button.applyGlassBezel(tint: .controlAccentColor)
      button.setAccessibilityLabel(button.title)
      button.setAccessibilityHelp(button.toolTip)
    }
    partialCopyButton.isHidden = true
    let edit = actionButton("ScreenshotLongEdit", symbol: "crop", help: "ScreenshotLongFinishScrolling", action: #selector(beginEditing))
    let undo = actionButton("AnnotationUndo", symbol: "arrow.uturn.backward", help: "AnnotationUndo", action: #selector(undoEdit))
    edit.isBordered = false
    undo.isBordered = false
    editButton = edit
    undoButton = undo
    directions.setAccessibilityLabel(text("ScreenshotLongAutoScroll"))
    for (index, symbol, help) in [(0, "arrow.up", "ScreenshotLongAutoUp"), (1, "arrow.down", "ScreenshotLongAutoDown")] {
      directions.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
      directions.setToolTip(text(help), forSegment: index)
    }
    directions.segmentDistribution = .fillEqually
    directions.controlSize = .large
    directions.segmentStyle = .rounded
    directions.isEnabled = false
    speedControl.selectedSegment = ScrollingScreenshotAutoScroll.Speed.slow.rawValue
    speedControl.segmentDistribution = .fillEqually
    speedControl.controlSize = .small
    speedControl.setAccessibilityLabel(text("ScreenshotLongSpeed"))
    let speedLabel = NSTextField(labelWithString: text("ScreenshotLongSpeed"))
    speedLabel.font = .systemFont(ofSize: 11)
    speedLabel.textColor = .secondaryLabelColor
    let speedRow = NSStackView(views: [speedLabel, NSView(), accessButton, speedControl])
    speedRow.spacing = 8
    autoLine.orientation = .vertical
    autoLine.alignment = .leading
    autoLine.spacing = 10
    [directions, speedRow].forEach { autoLine.addArrangedSubview($0) }
    directions.widthAnchor.constraint(equalTo: autoLine.widthAnchor).isActive = true
    speedRow.widthAnchor.constraint(equalTo: autoLine.widthAnchor).isActive = true
    speedControl.widthAnchor.constraint(equalToConstant: 180).isActive = true
    accessButton.isHidden = true
    controls = [copyButton, partialCopyButton, pinButton, cancel, edit, undo, accessButton, directions, speedControl]
    undo.isHidden = true
    let actions = NSStackView(views: [edit, undo, NSView(), pinButton, copyButton, partialCopyButton])
    actions.spacing = 8
    let separator = NSBox()
    separator.boxType = .separator
    let rows = [header, summary, preview, autoLine, hintLine, separator, actions]
    let stack = NSStackView(views: rows)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    group.controlsView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: group.controlsView.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: group.controlsView.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: group.controlsView.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: group.controlsView.bottomAnchor, constant: -14)
    ] + rows.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    let previewMinimum = preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 100)
    previewMinimum.priority = .defaultHigh
    previewMinimum.isActive = true
    refreshHint()
    editor.onChange = { [weak self] in
      guard let self, let edit = self.editor.edit else { return }
      dimensions.stringValue = "\(edit.width) × \(edit.rows.count) px"
      undoButton?.isEnabled = self.editor.canUndo
    }
    let notifications = NotificationCenter.default
    notifications.addObserver(self, selector: #selector(pauseScrollMonitoring(_:)),
                              name: NSApplication.didHideNotification, object: nil)
    notifications.addObserver(self, selector: #selector(resumeScrollMonitoring(_:)),
                              name: NSApplication.didUnhideNotification, object: nil)
  }

  private func startMonitoringScrollEvents() {
    guard isVisible, !editing, !isMonitoringScrollEvents else { return }
    activityMonitor.start { [weak self] event in
      guard let self else { return }
      let pointer = activityMonitor.mouseLocation
      let moved = hypot(pointer.x - autoScrollPointerOrigin.x, pointer.y - autoScrollPointerOrigin.y)
        > Self.automaticScrollPointerJitterTolerance
      if isAutoScrolling, !ScrollingScreenshotAutoScroll.isAutomaticEvent(event),
         event.type != .mouseMoved || moved {
        onStopAutoScroll?()
      }
      if event.type == .scrollWheel { onScrollActivity?() }
      else { updateMousePassthrough(at: pointer) }
    }
    contentView?.layoutSubtreeIfNeeded()
    updateMousePassthrough(at: activityMonitor.mouseLocation)
  }

  private func stopMonitoringScrollEvents() {
    if isAutoScrolling { onStopAutoScroll?() }
    activityMonitor.stop()
  }

  @objc private func pauseScrollMonitoring(_ notification: Notification) { stopMonitoringScrollEvents() }
  @objc private func resumeScrollMonitoring(_ notification: Notification) { startMonitoringScrollEvents() }

  nonisolated static func ignoresMouse(at point: NSPoint, controls: [NSRect]) -> Bool {
    !controls.contains { $0.contains(point) }
  }

  func updateMousePassthrough(at point: NSPoint) {
    let frames = controls.filter { !$0.isHiddenOrHasHiddenAncestor }.map { convertToScreen($0.convert($0.bounds, to: nil)) }
    ignoresMouseEvents = isAutoScrolling || Self.ignoresMouse(at: point, controls: frames)
  }

  override func orderFrontRegardless() {
    super.orderFrontRegardless()
    startMonitoringScrollEvents()
  }

  override func orderFront(_ sender: Any?) {
    super.orderFront(sender)
    startMonitoringScrollEvents()
  }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    super.makeKeyAndOrderFront(sender)
    startMonitoringScrollEvents()
  }

  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    if place == .out { stopMonitoringScrollEvents() }
    super.order(place, relativeTo: otherWin)
    if place != .out { startMonitoringScrollEvents() }
  }

  override func orderOut(_ sender: Any?) {
    stopMonitoringScrollEvents()
    super.orderOut(sender)
  }

  override func close() {
    stopMonitoringScrollEvents()
    onScrollActivity = nil
    onAutoScroll = nil
    onStopAutoScroll = nil
    onEdit = nil
    onCopyConfirmedPortion = nil
    ignoresMouseEvents = false
    super.close()
  }

  func stopMonitoring() { stopMonitoringScrollEvents() }

  @objc private func scrollInSelectedDirection(_ sender: NSSegmentedControl) {
    switch sender.selectedSegment {
    case 0: onAutoScroll?(.up)
    case 1: onAutoScroll?(.down)
    default: break
    }
  }

  @objc private func openAutoScrollSettings() {
    guard !AppDelegate.isTesting,
          let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    else { return }
    onCancel?()
    NSWorkspace.shared.open(url)
  }

  func armStopClick() -> Bool {
    activityMonitor.armStopClick { [weak self] in self?.onStopAutoScroll?() }
  }

  func setAutoScrolling(_ active: Bool, hintKey: String) {
    // Measure from the start of this run: jitter may oscillate inside the
    // tolerance, but many small deliberate moves must still yield control.
    if active { autoScrollPointerOrigin = activityMonitor.mouseLocation }
    isAutoScrolling = active
    autoHint = hintKey
    if !active {
      awaitingAutomaticRecovery = false
      activityMonitor.disarmStopClick()
      if hintKey == "ScreenshotLongAutoReachedEnd" {
        // Only a trusted stitch update can close a gap, including at a verified scroll edge.
        if hasGap {
          autoHint = "ScreenshotLongAutoEdgeUncertain"
        } else {
          trackingWarning = .normal
        }
      } else if hasUncertainAutoHint {
        hasGap = true
      } else if !hasGap && (hintKey == "ScreenshotLongAutoStopped" || hintKey == "ScreenshotLongAutoNoProgress") {
        trackingWarning = .normal
      }
    }
    accessButton.isHidden = hintKey != "ScreenshotLongAutoPermission" && hintKey != "ScreenshotLongAutoClickUnavailable"
    refreshHint()
    updateMousePassthrough(at: activityMonitor.mouseLocation)
  }

  func setFinishing(_ active: Bool) {
    isFinishing = active
    if !active {
      autoHint = "ScreenshotLongFinishRetry"
    } else if !hasGap {
      autoHint = nil
    }
    refreshHint()
  }

  func update(_ image: CGImage, width: Int, height: Int, capped: Bool) {
    self.image = image
    thumbnail.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    dimensions.stringValue = "\(width) × \(height) px"
    captureCapped = capped
    refreshHint()
  }

  func updateHint(capped: Bool, showSlowScrollHint: Bool) {
    updateHint(capped: capped, warning: showSlowScrollHint ? .tooFast : .normal)
  }

  func updateHint(capped: Bool, warning: ScrollingScreenshotHintState.Warning, isTracking: Bool? = nil,
                  appendResult: ScrollingScreenshotStitcher.AppendResult? = nil) {
    if let isTracking {
      if isTracking || appendResult == .invalid {
        awaitingAutomaticRecovery = false
      } else if isAutoScrolling, !hasGap, appendResult == .unmatched {
        awaitingAutomaticRecovery = true
      }
      hasGap = !isTracking
    }
    let movedAfterStop = (autoHint == "ScreenshotLongAutoNoProgress" || autoHint == "ScreenshotLongAutoReachedEnd") &&
      (appendResult == .appended || appendResult == .upward || appendResult == .reanchored)
    if isTracking == true, hasUncertainAutoHint || autoHint == "ScreenshotLongLostTrack" || movedAfterStop {
      autoHint = nil
    }
    trackingWarning = hasGap ? .lostTrack : warning
    captureCapped = capped
    refreshHint()
  }

  private func refreshHint() {
    guard !editing else { return }
    let canOutput = image != nil && !hasGap && !isFinishing
    let partialCopy = showsPartialCopy
    // Each button keeps the action the user pressed, even if tracking changes before mouse-up.
    if copyButton.isHidden != partialCopy {
      copyButton.isHidden = partialCopy
      partialCopyButton.isHidden = !partialCopy
      contentView?.layoutSubtreeIfNeeded()
      if isMonitoringScrollEvents { updateMousePassthrough(at: activityMonitor.mouseLocation) }
    }
    copyButton.isEnabled = canOutput
    partialCopyButton.isEnabled = canCopyConfirmedPortion
    pinButton.isEnabled = canOutput
    editButton?.isEnabled = canOutput
    directions.isEnabled = image != nil && !isAutoScrolling && !captureCapped && !isFinishing
    speedControl.isEnabled = !isAutoScrolling && !isFinishing
    // The controller owns the recovery deadline and may still be checking the scroll position.
    guard !awaitingAutomaticRecovery || captureCapped else { return }
    let explicitFailure = ["ScreenshotLongAutoPermission", "ScreenshotLongAutoTarget", "ScreenshotLongAutoTargetChanged",
      "ScreenshotLongAutoEventUnavailable", "ScreenshotLongAutoClickUnavailable",
      "ScreenshotLongFinishRetry"].contains(autoHint ?? "")
    if captureCapped {
      displayedHintKey = "ScreenshotLongLimit"
    } else if let autoHint, hasUncertainAutoHint {
      displayedHintKey = autoHint
    } else if hasGap && autoHint != "ScreenshotLongAutoTargetChanged" {
      displayedHintKey = "ScreenshotLongLostTrack"
    } else if isFinishing {
      displayedHintKey = "ScreenshotLongFinishing"
    } else if let autoHint, !isAutoScrolling, explicitFailure || autoHint == "ScreenshotLongAutoNoProgress" {
      displayedHintKey = autoHint
    } else if trackingWarning == .lostTrack || autoHint == "ScreenshotLongLostTrack" {
      displayedHintKey = "ScreenshotLongLostTrack"
    } else if trackingWarning == .tooFast {
      displayedHintKey = "ScreenshotLongSlowScroll"
    } else {
      displayedHintKey = autoHint ?? "ScreenshotLongHint"
    }
    hint.stringValue = text(displayedHintKey)
    let warns = !captureCapped && (displayedHintKey == "ScreenshotLongLostTrack" ||
      displayedHintKey == "ScreenshotLongSlowScroll" || (explicitFailure && displayedHintKey == autoHint))
    let paused = (hasUncertainAutoHint || autoHint == "ScreenshotLongAutoNoProgress") && displayedHintKey == autoHint
    let summary: (key: String, symbol: String, color: NSColor)
    if warns {
      summary = ("ScreenshotLongStatusAttention", "exclamationmark.circle.fill", .systemOrange)
    } else if paused {
      summary = ("ScreenshotLongStatusPaused", "pause.circle", .secondaryLabelColor)
    } else if isAutoScrolling {
      summary = ("ScreenshotLongStatusCapturing", "record.circle", .controlAccentColor)
    } else {
      summary = ("ScreenshotLongStatusReady", "checkmark.circle", .secondaryLabelColor)
    }
    status.stringValue = text(summary.key)
    status.textColor = summary.color
    statusIcon.image = NSImage(systemSymbolName: summary.symbol, accessibilityDescription: nil)
    statusIcon.contentTintColor = summary.color
    hint.textColor = warns ? .systemOrange : .secondaryLabelColor
    warningIcon.isHidden = !warns
    contentView?.wantsLayer = true
    contentView?.layer?.cornerRadius = 20
    contentView?.layer?.borderWidth = warns ? 1 : 0
    contentView?.layer?.borderColor = NSColor.systemOrange.cgColor
  }

  @objc private func beginEditing() {
    guard !editing, !hasGap, !isFinishing, image != nil else { return }
    onEdit?()
  }

  func showEditor(_ image: CGImage, width: Int, height: Int, frame: NSRect) {
    isFinishing = false
    updateHint(capped: false, warning: .normal)
    editing = true
    status.stringValue = text("ScreenshotLongEdit")
    statusIcon.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
    stopMonitoringScrollEvents()
    autoLine.isHidden = true
    ignoresMouseEvents = false
    editButton?.isEnabled = false
    let instructions = text("ScreenshotLongEditHint")
    hint.stringValue = instructions
    setFrame(frame, display: true)
    thumbnail.isHidden = true
    editorScroll.isHidden = false
    editButton?.isHidden = true
    undoButton?.isHidden = false
    contentView?.layoutSubtreeIfNeeded()
    editor.setAccessibilityLabel(instructions)
    editor.load(image, width: width, height: height, viewport: editorScroll.contentSize)
    editorScroll.contentView.scroll(to: .zero)
    editorScroll.reflectScrolledClipView(editorScroll.contentView)
    copyButton.isEnabled = true
    pinButton.isEnabled = true
  }

  @objc private func undoEdit() { editor.undo() }

  override func keyDown(with event: NSEvent) {
    if !handleKey(event) { super.keyDown(with: event) }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handleKey(event) || super.performKeyEquivalent(with: event)
  }

  private func handleKey(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if (event.keyCode == 53 && modifiers.isEmpty) || (key == "w" && modifiers == .command) {
      cancelResult()
    } else if ((event.keyCode == 36 || event.keyCode == 76) && modifiers.isEmpty)
                || (key == "c" && modifiers == .command) {
      copyResult()
    } else if key == "p" && modifiers.isEmpty {
      pinResult()
    } else if key == "z" && modifiers == .command && editing {
      undoEdit()
    } else { return false }
    return true
  }

  @objc private func copyResult() {
    guard copyButton.isEnabled, !hasGap, !isFinishing else { return }
    onFinish?(false)
  }
  @objc private func copyConfirmedPortion() {
    guard canCopyConfirmedPortion else { return }
    onCopyConfirmedPortion?()
  }
  @objc private func pinResult() {
    guard pinButton.isEnabled, !hasGap, !isFinishing else { return }
    onFinish?(true)
  }
  @objc private func cancelResult() { onCancel?() }

  private func iconButton(_ symbol: String, label: String, action: Selector) -> NSButton {
    let button = NSButton(title: text(label), target: self, action: action)
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    button.imagePosition = .imageOnly
    button.isBordered = false
    button.contentTintColor = .secondaryLabelColor
    button.toolTip = text(label)
    button.setAccessibilityLabel(text(label))
    button.widthAnchor.constraint(equalToConstant: 28).isActive = true
    button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    return button
  }

  private func actionButton(_ label: String, symbol: String, help: String, action: Selector) -> NSButton {
    let button = NSButton(title: text(label), target: self, action: action)
    button.bezelStyle = .rounded
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    button.imagePosition = .imageLeading
    button.toolTip = text(help)
    button.font = .systemFont(ofSize: 12, weight: .medium)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
    return button
  }

  private func text(_ key: String) -> String {
    PinnedScreenshotWindow.localized(key)
  }
}

@MainActor
private final class ScrollingScreenshotEditView: NSView {
  private enum Drag { case top, bottom, mosaic }

  private(set) var edit: ScrollingScreenshotEdit?
  var onChange: (() -> Void)?
  var canUndo: Bool { !undoStack.isEmpty }
  private var thumbnail: CGImage?
  private var displayImage: NSImage?
  private var tiles: [ScrollingScreenshotEdit.Cell: NSImage] = [:]
  private var imageRect = NSRect.zero
  private var drag: Drag?
  private var dragStart: ScrollingScreenshotEdit?
  private var previousPoint = NSPoint.zero
  private var cropOffset: CGFloat = 0
  private var undoStack: [ScrollingScreenshotEdit] = []
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func load(_ image: CGImage, width: Int, height: Int, viewport: NSSize) {
    thumbnail = image
    displayImage = NSImage(cgImage: image, size: .zero)
    let scale = min(1, max(1, viewport.width - 24) / CGFloat(width), 16_384 / CGFloat(height))
    let displayWidth = CGFloat(width) * scale
    let displayHeight = CGFloat(height) * scale
    imageRect = NSRect(x: (viewport.width - displayWidth) / 2, y: 10, width: displayWidth, height: displayHeight)
    frame.size = NSSize(width: viewport.width, height: max(viewport.height, imageRect.maxY + 10))
    edit = ScrollingScreenshotEdit(width: width, height: height, blockSize: max(6, Int(8 / scale)))
    onChange?()
    needsDisplay = true
  }

  private func position(of row: Int) -> CGFloat {
    imageRect.minY + CGFloat(row) * imageRect.height / CGFloat(edit?.height ?? 1)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let edit else { return }
    displayImage?.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
      respectFlipped: true, hints: nil)
    for cell in edit.cells {
      let x = CGFloat(cell.x * edit.blockSize) * imageRect.width / CGFloat(edit.width)
      let y = position(of: cell.y * edit.blockSize)
      let rect = NSRect(x: imageRect.minX + x, y: y,
        width: CGFloat(edit.blockSize) * imageRect.width / CGFloat(edit.width),
        height: CGFloat(edit.blockSize) * imageRect.height / CGFloat(edit.height)).intersection(imageRect)
      guard dirtyRect.intersects(rect), let tile = tile(for: cell, rect: rect) else { continue }
      tile.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    }
    let top = position(of: edit.rows.lowerBound)
    let bottom = position(of: edit.rows.upperBound)
    NSColor.black.withAlphaComponent(0.6).setFill()
    NSRect(x: imageRect.minX, y: imageRect.minY, width: imageRect.width, height: top - imageRect.minY).fill()
    NSRect(x: imageRect.minX, y: bottom, width: imageRect.width, height: imageRect.maxY - bottom).fill()
    for (edge, y) in [(Drag.top, top), (.bottom, bottom)] {
      NSColor.controlAccentColor.setFill()
      NSRect(x: imageRect.minX, y: y - 1, width: imageRect.width, height: 2).fill()
      let center = handleCenter(edge)
      NSBezierPath(roundedRect: NSRect(x: center.x - 12, y: center.y - 4, width: 24, height: 8),
        xRadius: 4, yRadius: 4).fill()
      NSColor.white.setFill()
      NSRect(x: center.x - 6, y: center.y - 1, width: 12, height: 2).fill()
    }
  }

  private func handleCenter(_ edge: Drag) -> NSPoint {
    guard let edit else { return .zero }
    let top = edge == .top
    return NSPoint(x: imageRect.midX + (top ? -16 : 16),
      y: position(of: top ? edit.rows.lowerBound : edit.rows.upperBound))
  }

  private func tile(for cell: ScrollingScreenshotEdit.Cell, rect: NSRect) -> NSImage? {
    if let tile = tiles[cell] { return tile }
    guard let thumbnail else { return nil }
    let x = CGFloat(thumbnail.width) / imageRect.width
    let y = CGFloat(thumbnail.height) / imageRect.height
    let sample = NSRect(x: (rect.minX - imageRect.minX) * x, y: (imageRect.maxY - rect.maxY) * y,
      width: rect.width * x, height: rect.height * y)
    guard let pixel = ScreenshotAnnotationDocument.pixelated(thumbnail, in: sample,
      blockSize: max(sample.width, sample.height).rounded(.up) + 2) else { return nil }
    let tile = NSImage(cgImage: pixel, size: .zero)
    tiles[cell] = tile
    return tile
  }

  override func mouseDown(with event: NSEvent) {
    guard let edit else { return }
    let point = convert(event.locationInWindow, from: nil)
    let handles = [Drag.top, .bottom].map { edge in (edge, handleCenter(edge)) }
    if let (edge, center) = handles.first(where: {
      abs(point.x - $0.1.x) <= 14 && abs(point.y - $0.1.y) <= 7
    }) {
      drag = edge
      cropOffset = point.y - center.y
    } else if imageRect.contains(point) {
      drag = .mosaic
      previousPoint = point
    } else { return }
    dragStart = edit
    if drag == .mosaic { applyDrag(at: point) }
  }

  override func mouseDragged(with event: NSEvent) {
    guard drag != nil else { return }
    autoscroll(with: event)
    applyDrag(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    guard let original = dragStart, let edit else { return }
    if original.rows != edit.rows || original.cells != edit.cells {
      undoStack.append(original)
    }
    drag = nil
    dragStart = nil
    onChange?()
  }

  private func applyDrag(at point: NSPoint) {
    guard let drag, var edit else { return }
    switch drag {
    case .top, .bottom:
      edit.crop(at: (point.y - cropOffset - imageRect.minY) / imageRect.height, top: drag == .top)
    case .mosaic:
      let point = NSPoint(x: min(imageRect.maxX, max(imageRect.minX, point.x)),
        y: min(imageRect.maxY, max(imageRect.minY, point.y)))
      let dx = point.x - previousPoint.x
      let dy = point.y - previousPoint.y
      let steps = max(1, Int(ceil(hypot(dx, dy) / 4)))
      for step in 1...steps {
        let progress = CGFloat(step) / CGFloat(steps)
        let x = previousPoint.x + dx * progress - imageRect.minX
        let y = previousPoint.y + dy * progress - imageRect.minY
        edit.paint(NSRect(x: (x - 10) / imageRect.width, y: (y - 10) / imageRect.height,
          width: 20 / imageRect.width, height: 20 / imageRect.height))
      }
      previousPoint = point
    }
    self.edit = edit
    onChange?()
    needsDisplay = true
  }

  func undo() {
    guard drag == nil, let previous = undoStack.popLast() else { return }
    edit = previous
    onChange?()
    needsDisplay = true
  }
}
