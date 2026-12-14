import AppKit

@MainActor
final class ScreenshotAnnotationCanvas: NSView, NSTextFieldDelegate {
  private struct MarkDrag {
    let index: Int
    let start: NSPoint
    let original: ScreenshotAnnotationDocument.Mark
    let handle: ResizeHandle?
    var current: ScreenshotAnnotationDocument.Mark
  }

  private struct ResizeHandle {
    let index: Int
    let point: NSPoint
    let hitRect: NSRect
    let cursor: NSCursor
  }

  private static let handleSize: CGFloat = 8
  private static let handleReach = handleSize / 2 + 2
  private var canEditMarks: Bool { !isCroppingPin && tool != .pen && tool != .eraser }
  private var drawingCursor: NSCursor { tool == .text && !isCroppingPin ? .iBeam : .crosshair }

  let document: ScreenshotAnnotationDocument
  var onChange: (() -> Void)?
  var onCancel: (() -> Void)?
  var onBeginMark: (() -> Void)?
  var tool: ScreenshotAnnotationDocument.Tool = .arrow
  var color = NSColor.red
  var lineWidth: CGFloat = 3
  var fontSize: CGFloat = 24 {
    didSet { resizeTextField() }
  }
  var mosaicSize: CGFloat = 12
  var magnifierZoom: CGFloat = 2
  var imageInset: CGFloat = 16
  var canvasBackgroundColor = NSColor.underPageBackgroundColor
  var isCroppingPin = false {
    didSet {
      cropDrag = nil
      needsDisplay = true
    }
  }
  private(set) var pinCrop: CGRect?
  private var cropDrag: (start: NSPoint, end: NSPoint)?
  private(set) var textField: NSTextField?
  private var textOrigin: NSPoint?
  private var textScale: CGFloat = 1
  private var pendingMark: ScreenshotAnnotationDocument.Mark?
  private var markDrag: MarkDrag?
  private var erasing: (last: NSPoint, indices: Set<Int>)?
  private var selection: (index: Int, revision: Int)?
  private var styleResize: (index: Int, revision: Int)?
  var isMovingMark: Bool { markDrag != nil }
  var isMovingText: Bool { isMovingMark }
  var selectedMarkIndex: Int? {
    if let markDrag { return markDrag.index }
    guard let selection, selection.revision == document.revision,
          document.marks.indices.contains(selection.index) else { return nil }
    return selection.index
  }

  // The toolbar size of the selected mark, when it is the kind of size the given tool's slider sets.
  func selectedMarkSize(for tool: ScreenshotAnnotationDocument.Tool) -> CGFloat? {
    guard let kind = tool.styleKind, let index = selectedMarkIndex else { return nil }
    let mark = markDrag?.current ?? document.marks[index]
    guard mark.tool.styleKind == kind else { return nil }
    return mark.styleSize * (kind == .zoom ? 1 : imageScale)
  }

  var imageRect: NSRect {
    Self.imageRect(imageSize: document.imageSize, bounds: bounds.insetBy(dx: imageInset, dy: imageInset))
  }
  private var imageScale: CGFloat { imageRect.width / document.imageSize.width }

  init(document: ScreenshotAnnotationDocument) {
    self.document = document
    super.init(frame: .zero)
    setAccessibilityLabel(text("AnnotationCanvasHelp"))
  }

  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }

  override func resetCursorRects() {
    addCursorRect(imageRect, cursor: drawingCursor)
    guard canEditMarks, let index = selectedMarkIndex else { return }
    let mark = markDrag?.current ?? document.marks[index]
    if let area = moveArea(for: mark) { addCursorRect(area, cursor: .openHand) }
    for handle in resizeHandles(for: mark) {
      let rect = handle.hitRect.intersection(visibleRect)
      if !rect.isEmpty { addCursorRect(rect, cursor: handle.cursor) }
    }
  }

  private func resizeHandles(for mark: ScreenshotAnnotationDocument.Mark) -> [ResizeHandle] {
    let origin = imageRect.origin, scale = imageScale
    guard scale > 0 else { return [] }
    let points = mark.handlePoints
    let endpoints = points.count == 2
    guard endpoints || points.count == 8 else { return [] }
    let centers = points.map { NSPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) }
    let first = centers[0], opposite = centers[endpoints ? 1 : 2]
    let horizontal = abs(opposite.x - first.x) >= abs(opposite.y - first.y)

    // Keep the middle draggable. For lines, split only along the longer axis.
    func span(_ coordinate: CGFloat, between a: CGFloat, and b: CGFloat, split: Bool) -> ClosedRange<CGFloat> {
      let reach = Self.handleReach
      guard split else { return (coordinate - reach)...(coordinate + reach) }
      let lower = min(a, b), upper = max(a, b)
      let inset = min(reach, (upper - lower) / 4)
      if coordinate == lower { return (lower - reach)...(lower + inset) }
      if coordinate == upper { return (upper - inset)...(upper + reach) }
      return (lower + inset)...(upper - inset)
    }
    return points.indices.map { index in
      let x = span(centers[index].x, between: first.x, and: opposite.x, split: !endpoints || horizontal)
      let y = span(centers[index].y, between: first.y, and: opposite.y, split: !endpoints || !horizontal)
      let rect = NSRect(x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound,
                        height: y.upperBound - y.lowerBound)
      let cursor: NSCursor
      if mark.tool == .arrow {
        cursor = .crosshair
      } else if endpoints {
        cursor = horizontal ? .resizeLeftRight : .resizeUpDown
      } else if #available(macOS 15.0, *) {
        let positions: [NSCursor.FrameResizePosition] = [
          .bottomLeft, .bottomRight, .topRight, .topLeft, .bottom, .right, .top, .left
        ]
        cursor = .frameResize(position: positions[index], directions: .all)
      } else {
        switch index {
        case 4, 6: cursor = .resizeUpDown
        case 5, 7: cursor = .resizeLeftRight
        default: cursor = .crosshair
        }
      }
      return ResizeHandle(index: index, point: points[index], hitRect: rect, cursor: cursor)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    canvasBackgroundColor.setFill()
    bounds.fill(using: .copy)
    guard let context = NSGraphicsContext.current?.cgContext, imageScale > 0 else { return }
    context.saveGState()
    context.translateBy(x: imageRect.minX, y: imageRect.minY)
    context.scaleBy(x: imageScale, y: imageScale)
    document.draw(
      in: context, preview: pendingMark, replacing: markDrag.map { ($0.index, $0.current) },
      hiddenMarks: erasing?.indices ?? []
    )
    context.restoreGState()
    if !isCroppingPin { drawSelection() }
    drawPinCrop()
  }

  private func drawPinCrop() {
    let preview = cropDrag.flatMap { cropPixels(from: $0.start, to: $0.end) }
    guard let crop = preview ?? pinCrop else { return }
    let image = imageRect
    let scale = imageScale
    let selection = NSRect(
      x: image.minX + crop.minX * scale, y: image.maxY - crop.maxY * scale,
      width: crop.width * scale, height: crop.height * scale
    )
    let outside = NSBezierPath(rect: image)
    outside.appendRect(selection)
    outside.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.48).setFill()
    outside.fill()
    let border = NSBezierPath(rect: selection)
    border.lineWidth = 1
    NSColor.white.setStroke()
    border.stroke()
  }

  private func cropPixels(from start: NSPoint, to end: NSPoint) -> CGRect? {
    Self.cropPixels(from: start, to: end, imageRect: imageRect, pixelSize: document.imageSize)
  }

  static func cropPixels(from start: NSPoint, to end: NSPoint, imageRect: NSRect, pixelSize: NSSize) -> CGRect? {
    guard imageRect.contains(start), imageRect.width > 0, imageRect.height > 0,
          end.x.isFinite, end.y.isFinite else { return nil }
    let end = NSPoint(
      x: min(imageRect.maxX, max(imageRect.minX, end.x)),
      y: min(imageRect.maxY, max(imageRect.minY, end.y))
    )
    let selection = CGRect(
      x: min(start.x, end.x) - imageRect.minX, y: imageRect.maxY - max(start.y, end.y),
      width: abs(start.x - end.x), height: abs(start.y - end.y)
    )
    let pixels = ScreenshotSelectionController.Display.pixelBounds(
      for: selection, canvasSize: imageRect.size, rasterSize: pixelSize
    )
    return pixels.isEmpty ? nil : pixels
  }

  func clearPinCrop() {
    pinCrop = nil
    cropDrag = nil
    changed()
  }

  private func drawSelection() {
    guard erasing == nil, let index = selectedMarkIndex else { return }
    let mark = markDrag?.current ?? document.marks[index]
    let origin = imageRect.origin, scale = imageScale
    func view(_ point: NSPoint) -> NSPoint { NSPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale) }
    let box = mark.bounds
    let frame = NSRect(origin: view(box.origin), size: NSSize(width: box.width * scale, height: box.height * scale))
      .insetBy(dx: -3, dy: -3)
    let outline = NSBezierPath(rect: frame)
    outline.lineWidth = 1
    outline.setLineDash([4, 3], count: 2, phase: 0)
    NSColor.controlAccentColor.setStroke()
    outline.stroke()
    let points = mark.handlePoints
    let span = points.count == 2 ? max(frame.width, frame.height) : min(frame.width, frame.height)
    let size = min(Self.handleSize, max(3, span / 4))
    for point in points.map(view) {
      let handle = NSBezierPath(rect: NSRect(
        x: point.x - size / 2, y: point.y - size / 2, width: size, height: size
      ))
      NSColor.white.setFill()
      handle.fill()
      handle.lineWidth = 1
      NSColor.controlAccentColor.setStroke()
      handle.stroke()
    }
  }

  override func keyDown(with event: NSEvent) {
    if [51, 117].contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
       deleteSelectedMark() {
      return
    }
    super.keyDown(with: event)
  }

  @discardableResult
  func deleteSelectedMark() -> Bool {
    guard markDrag == nil, let index = selectedMarkIndex else { return false }
    selection = nil
    guard document.removeMarks(at: [index]) else { return false }
    changed()
    return true
  }

  override func mouseDown(with event: NSEvent) {
    commitText()
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    if isCroppingPin {
      if imageRect.contains(point) { cropDrag = (point, point) }
    } else {
      beginMark(at: point)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if isCroppingPin {
      cropDrag?.end = point
      needsDisplay = true
      return
    }
    updateMark(to: point)
    if let drag = markDrag { (drag.handle?.cursor ?? .closedHand).set() }
  }

  override func mouseUp(with event: NSEvent) {
    if isCroppingPin {
      if let cropDrag, let crop = cropPixels(from: cropDrag.start, to: convert(event.locationInWindow, from: nil)) {
        pinCrop = crop
      }
      cropDrag = nil
      changed()
      return
    }
    let point = convert(event.locationInWindow, from: nil)
    let wasMoving = isMovingMark
    endMark(at: point)
    if wasMoving {
      if let handle = resizeHandle(at: point) {
        handle.cursor.set()
      } else if let index = selectedMarkIndex, moveArea(for: document.marks[index])?.contains(point) == true {
        NSCursor.openHand.set()
      } else {
        drawingCursor.set()
      }
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    onCancel?()
  }

  func beginMark(at point: NSPoint) {
    if let index = selectedMarkIndex, let handle = resizeHandle(at: point) {
      onBeginMark?()
      let mark = document.marks[index]
      markDrag = MarkDrag(index: index, start: point, original: mark, handle: handle, current: mark)
      needsDisplay = true
      return
    }
    guard let imagePoint = imagePoint(at: point) else { return }
    onBeginMark?()
    if canEditMarks, let index = movableMark(at: point, imagePoint: imagePoint) {
      let mark = document.marks[index]
      markDrag = MarkDrag(index: index, start: point, original: mark, handle: nil, current: mark)
      needsDisplay = true
      return
    }
    selection = nil
    if tool == .text {
      beginText(at: point)
      return
    }
    if tool == .eraser {
      erasing = (imagePoint, [])
      erase(along: imagePoint, to: imagePoint)
      return
    }
    pendingMark = ScreenshotAnnotationDocument.Mark(
      tool: tool, points: [imagePoint], color: color,
      lineWidth: (tool == .mosaic ? mosaicSize : tool == .magnifier ? 3 : lineWidth) / imageScale,
      text: tool == .number ? "\(document.nextNumber)" : "",
      fontSize: fontSize / imageScale, zoom: magnifierZoom
    )
    needsDisplay = true
  }

  private func moveArea(for mark: ScreenshotAnnotationDocument.Mark) -> NSRect? {
    guard mark.tool == .rectangle || mark.tool == .ellipse || mark.tool == .pen else { return nil }
    let box = mark.bounds, scale = imageScale
    let frame = NSRect(x: imageRect.minX + box.minX * scale, y: imageRect.minY + box.minY * scale,
                       width: box.width * scale, height: box.height * scale)
    guard !frame.isEmpty else { return nil }
    let interior = frame.insetBy(dx: min(Self.handleReach, frame.width / 4), dy: min(Self.handleReach, frame.height / 4))
    // Leave room to draw inside an outline with another tool, keeping its center draggable.
    if mark.tool == tool { return interior }
    return interior.intersection(NSRect(x: frame.midX - 8, y: frame.midY - 8, width: 16, height: 16))
  }

  private func movableMark(at point: NSPoint, imagePoint: NSPoint) -> Int? {
    let tolerance = (tool == .text ? 3 : 4) / imageScale
    if let index = document.markIndex(at: imagePoint, tolerance: tolerance) { return index }
    guard let index = selectedMarkIndex, moveArea(for: document.marks[index])?.contains(point) == true else { return nil }
    return index
  }

  private func resizeHandle(at point: NSPoint) -> ResizeHandle? {
    guard canEditMarks, let index = selectedMarkIndex else { return nil }
    return resizeHandles(for: document.marks[index]).first { $0.hitRect.contains(point) }
  }

  func updateMark(to point: NSPoint) {
    if let drag = markDrag {
      guard point.x.isFinite, point.y.isFinite, imageScale > 0 else { return }
      let dx = (point.x - drag.start.x) / imageScale, dy = (point.y - drag.start.y) / imageScale
      if point == drag.start {
        markDrag?.current = drag.original
      } else if let handle = drag.handle {
        let start = handle.point
        let size = document.imageSize
        let snapsHandle = drag.original.tool.styleKind != .font
        func coordinate(_ origin: CGFloat, by delta: CGFloat, limit: CGFloat) -> CGFloat {
          if snapsHandle && delta.rounded() == 0 { return origin }
          let target = origin + delta
          return max(0, min(limit, snapsHandle ? target.rounded() : target))
        }
        let target = NSPoint(x: coordinate(start.x, by: dx, limit: size.width),
                             y: coordinate(start.y, by: dy, limit: size.height))
        markDrag?.current = target == start ? drag.original : drag.original.resized(handle: handle.index, to: target)
      } else {
        let x = dx.rounded(), y = dy.rounded()
        markDrag?.current = x == 0 && y == 0 ? drag.original
          : drag.original.moved(by: x, y, within: document.imageSize)
      }
      needsDisplay = true
      return
    }
    if let last = erasing?.last {
      guard let imagePoint = imagePoint(at: point, clamped: true) else { return }
      erase(along: last, to: imagePoint)
      return
    }
    guard let tool = pendingMark?.tool, let imagePoint = imagePoint(at: point, clamped: true) else { return }
    if tool == .pen {
      if (pendingMark?.points.count ?? 0) < 50_000 { pendingMark?.points.append(imagePoint) }
    } else if tool == .number {
      pendingMark?.points = [imagePoint]
    } else {
      guard let first = pendingMark?.points.first else { return }
      pendingMark?.points = [first, imagePoint]
    }
    needsDisplay = true
  }

  func endMark(at point: NSPoint) {
    updateMark(to: point)
    if let drag = markDrag {
      markDrag = nil
      document.replaceMark(at: drag.index, with: drag.current)
      select(drag.index)
      changed()
      return
    }
    if let erased = erasing?.indices {
      erasing = nil
      document.removeMarks(at: erased)
      changed()
      return
    }
    guard let mark = pendingMark else { return }
    pendingMark = nil
    if document.append(mark), mark.tool != .pen { select(document.marks.count - 1) }
    changed()
  }

  @discardableResult
  func resizeSelectedMark(to size: CGFloat, as tool: ScreenshotAnnotationDocument.Tool) -> Bool {
    guard markDrag == nil, imageScale > 0, let kind = tool.styleKind, let index = selectedMarkIndex,
          document.marks[index].tool.styleKind == kind else { return false }
    let merging = styleResize.map { $0.index == index && $0.revision == document.revision } ?? false
    if document.restyleMark(at: index, size: kind == .zoom ? size : size / imageScale, merging: merging) {
      select(index)
      styleResize = (index, document.revision)
      changed()
    }
    return true
  }

  func endStyleResize() {
    styleResize = nil
  }

  private func select(_ index: Int) {
    selection = (index, document.revision)
  }

  func commitText() {
    guard let field = textField, var origin = textOrigin else { return }
    textField = nil
    textOrigin = nil
    let value = field.currentEditor()?.string ?? field.stringValue
    if let typed = typedTextOrigin(field) { origin = typed }
    field.removeFromSuperview()
    if document.append(.init(
      tool: .text, points: [origin], color: field.textColor ?? color,
      text: value, fontSize: (field.font?.pointSize ?? fontSize) / textScale
    )) {
      select(document.marks.count - 1)
    }
    changed()
  }

  // Where the field editor drew the first glyph, so committed text stays where it was typed.
  private func typedTextOrigin(_ field: NSTextField) -> NSPoint? {
    guard let editor = field.currentEditor() as? NSTextView, let layout = editor.layoutManager,
          layout.numberOfGlyphs > 0 else { return nil }
    let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
    let inset = editor.textContainerOrigin
    let start = convert(NSRect(
      x: line.minX + layout.location(forGlyphAt: 0).x + inset.x, y: line.minY + inset.y, width: 0, height: line.height
    ), from: editor)
    let scrolled = (editor.superview as? NSClipView).map { $0.bounds.minX - editor.frame.minX } ?? 0
    guard start.minX.isFinite, start.minY.isFinite, scrolled.isFinite else { return nil }
    return imagePoint(at: NSPoint(x: max(start.minX + scrolled, field.frame.minX), y: start.minY), clamped: true)
  }

  func discardPendingMark() {
    cancelTextDrag()
    pendingMark = nil
    let field = textField
    textField = nil
    textOrigin = nil
    field?.removeFromSuperview()
    changed()
  }

  func cancelTextDrag() {
    guard isMovingMark || erasing != nil else { return }
    markDrag = nil
    erasing = nil
    needsDisplay = true
  }

  private func erase(along start: NSPoint, to end: NSPoint) {
    guard imageScale > 0 else { return }
    let tolerance = 5 / imageScale
    let steps = max(1, Int((hypot(end.x - start.x, end.y - start.y) / tolerance).rounded(.up)))
    var indices = erasing?.indices ?? []
    for step in 0...steps {
      let fraction = CGFloat(step) / CGFloat(steps)
      let point = NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
      if let index = document.markIndex(at: point, tolerance: tolerance, excluding: indices) {
        indices.insert(index)
      }
    }
    erasing = (end, indices)
    needsDisplay = true
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    commitText()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      commitText()
      window?.makeFirstResponder(self)
      return true
    }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      discardPendingMark()
      window?.makeFirstResponder(self)
      return true
    }
    return false
  }

  func imagePoint(at point: NSPoint, clamped: Bool = false) -> NSPoint? {
    let rectangle = imageRect
    guard point.x.isFinite, point.y.isFinite, imageScale > 0,
          clamped || rectangle.contains(point) else { return nil }
    return NSPoint(
      x: max(0, min(document.imageSize.width, (point.x - rectangle.minX) / imageScale)),
      y: max(0, min(document.imageSize.height, (point.y - rectangle.minY) / imageScale))
    )
  }

  static func imageRect(imageSize: NSSize, bounds: NSRect) -> NSRect {
    guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
    let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
    let size = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
    return NSRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height
    )
  }

  private func beginText(at point: NSPoint) {
    let field = NSTextField()
    field.font = .systemFont(ofSize: fontSize, weight: .semibold)
    field.textColor = color.withAlphaComponent(1)
    field.backgroundColor = .textBackgroundColor
    field.drawsBackground = true
    field.isBordered = true
    field.placeholderString = text("AnnotationEnterText")
    field.delegate = self
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.cell?.wraps = false
    field.cell?.isScrollable = true
    let width = min(360, imageRect.width)
    let height = textFieldHeight(field)
    field.frame = NSRect(
      x: max(imageRect.minX, min(point.x, imageRect.maxX - width)),
      y: max(imageRect.minY, min(point.y, imageRect.maxY - height)), width: width, height: height
    )
    textOrigin = imagePoint(at: field.frame.origin, clamped: true)
    textScale = imageScale
    textField = field
    addSubview(field)
    window?.makeFirstResponder(field)
    changed()
  }

  // Tall enough for the font's full line, so descenders are not clipped at large sizes.
  private func textFieldHeight(_ field: NSTextField) -> CGFloat {
    min(max(ceil(field.intrinsicContentSize.height), fontSize + 12), imageRect.height)
  }

  private func resizeTextField() {
    guard let field = textField else { return }
    field.font = .systemFont(ofSize: fontSize, weight: .semibold)
    let height = textFieldHeight(field)
    field.frame = NSRect(
      x: field.frame.minX, y: max(imageRect.minY, min(field.frame.minY, imageRect.maxY - height)),
      width: field.frame.width, height: height
    )
    textOrigin = imagePoint(at: field.frame.origin, clamped: true)
    textScale = imageScale
  }

  private func changed() {
    needsDisplay = true
    onChange?()
  }

  private func text(_ key: String) -> String {
    NSLocalizedString(key, tableName: "GeneralSettings", comment: "")
  }
}
