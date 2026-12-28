import AppKit
import Defaults

nonisolated enum ScreenshotToolbarItem: String, CaseIterable, Sendable {
  case undo, redo, longScreenshot, recognizeText, save, copy, pin, cancel, palette, customColor, size

  // Keep primary output actions together for a clean first-use layout. Saved orders still take precedence.
  static let defaultOrder: [Self] = [.copy, .save, .pin, .recognizeText, .longScreenshot, .cancel, .undo, .redo,
    .palette, .customColor, .size]

  enum Group: String, CaseIterable, Sendable {
    case tools, history, output, style

    var titleKey: String {
      switch self {
      case .tools: "AnnotationTools"
      case .history: "ToolbarHistoryGroup"
      case .output: "ToolbarOutputGroup"
      case .style: "ToolbarStyleGroup"
      }
    }

    static func ordered(_ order: [String]) -> [Self] {
      var groups: [Self] = []
      for group in order.compactMap(Self.init(rawValue:)) + allCases where !groups.contains(group) {
        groups.append(group)
      }
      return groups
    }

    func reordered(translation: CGFloat, positions: [Self: CGFloat], order: [String]) -> [String]? {
      guard translation.isFinite, let position = positions[self] else { return nil }
      var groups = Self.ordered(order)
      guard let source = groups.firstIndex(of: self) else { return nil }
      var destination = source
      var distance = abs(translation)
      for (index, group) in groups.enumerated() {
        guard let target = positions[group] else { continue }
        let targetDistance = abs((target - position) - translation)
        if targetDistance < distance {
          destination = index
          distance = targetDistance
        }
      }
      guard source != destination else { return nil }
      groups.remove(at: source)
      groups.insert(self, at: destination)
      return groups.map(\.rawValue)
    }
  }

  var group: Group {
    switch self {
    case .undo, .redo: .history
    case .palette, .customColor, .size: .style
    default: .output
    }
  }

  var titleKey: String {
    switch self {
    case .undo: "AnnotationUndo"
    case .redo: "AnnotationRedo"
    case .longScreenshot: "ScreenshotLong"
    case .recognizeText: "AnnotationRecognizeText"
    case .pin: "ToolbarPinOrApply"
    case .save: "AnnotationSave"
    case .copy: "AnnotationCopy"
    case .cancel: "ScreenshotCancel"
    case .palette: "ToolbarPalette"
    case .customColor: "AnnotationColor"
    case .size: "ToolbarSize"
    }
  }

  var symbol: String {
    switch self {
    case .undo: "arrow.uturn.backward"
    case .redo: "arrow.uturn.forward"
    case .longScreenshot: "arrow.up.arrow.down"
    case .recognizeText: "text.viewfinder"
    case .pin: "pin.fill"
    case .save: "square.and.arrow.down"
    case .copy: "doc.on.doc"
    case .cancel: "xmark"
    case .palette: "circle.grid.2x2"
    case .customColor: "paintpalette"
    case .size: "slider.horizontal.3"
    }
  }

  // Items follow the order chosen in Settings within their toolbar group; items added later are appended.
  static func items(in group: Group, order: [String], disabled: [String]) -> [Self] {
    var items: [Self] = []
    let preferred = order.isEmpty ? defaultOrder : order.compactMap(Self.init(rawValue:))
    for item in preferred + allCases where item.group == group && !items.contains(item) {
      items.append(item)
    }
    return items.filter { !disabled.contains($0.rawValue) }
  }

  static func styleRows(order: [String], disabled: [String], narrow: Bool) -> [[Self]] {
    let style = items(in: .style, order: order, disabled: disabled)
    guard narrow, let size = style.firstIndex(of: .size) else { return style.isEmpty ? [] : [style] }
    return [Array(style[..<size]), [.size], Array(style[(size + 1)...])].filter { !$0.isEmpty }
  }
}

extension ScreenshotAnnotationWindow {
  static func toolbarFrame(beside imageFrame: NSRect, bounds: NSRect, size: NSSize) -> NSRect {
    let margin: CGFloat = min(8, bounds.width / 4, bounds.height / 4)
    let available = bounds.insetBy(dx: margin, dy: margin)
    let width = min(size.width, available.width)
    let height = min(size.height, available.height)
    let below = imageFrame.minY - height - 10
    let above = imageFrame.maxY + 10
    let preferredY = below >= available.minY ? below
      : above + height <= available.maxY ? above : available.minY
    return NSRect(
      x: max(available.minX, min(imageFrame.midX - width / 2, available.maxX - width)),
      y: max(available.minY, min(preferredY, available.maxY - height)),
      width: width, height: height
    )
  }

  func configureToolbar(originalWasCopied: Bool) {
    annotationToolbar.setAccessibilityLabel(text("AnnotationTools"))
    let availableTools = ScreenshotAnnotationDocument.Tool.toolbarTools(
      order: Defaults[.annotationToolOrder], disabled: Defaults[.disabledAnnotationTools]
    )
    if let selected = selectedTool, !availableTools.contains(selected) { selectedTool = availableTools.first }
    toolButtons = availableTools.map { tool in
      let control = button(tool.titleKey, symbol: Self.symbol(for: tool), action: #selector(selectTool(_:)))
      control.tag = tool.rawValue
      control.isChosen = tool == selectedTool
      return control
    }
    undoButton = button("AnnotationUndo", symbol: "arrow.uturn.backward", action: #selector(undoMark))
    redoButton = button("AnnotationRedo", symbol: "arrow.uturn.forward", action: #selector(redoMark))
    copyButton = button("AnnotationCopy", symbol: "doc.on.doc", action: #selector(copyImage))
    addShortcutHint(to: copyButton, [ScopedShortcut.copyCapture, .copyCaptureWithCommand])
    pinButton = makePinButton()
    addShortcutHint(to: pinButton, [ScopedShortcut.pinCapture])
    recognitionButton = button("AnnotationRecognizeText", symbol: "text.viewfinder", action: #selector(recognizeText))
    let saveButton = button("AnnotationSave", symbol: "square.and.arrow.down", action: #selector(saveImage))
    addShortcutHint(to: saveButton, [ScopedShortcut.saveCapture])
    var controls: [ScreenshotToolbarItem: NSView] = [
      .undo: undoButton, .redo: redoButton, .recognizeText: recognitionButton, .pin: pinButton, .save: saveButton,
      .copy: copyButton, .cancel: button("ScreenshotCancel", symbol: "xmark", action: #selector(cancelEditor))
    ]
    if let selection = self as? ScreenshotSelectionWindow, selection.allowsLongScreenshot {
      let symbol = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil) != nil
        ? "arrow.up.and.down.text.horizontal" : "arrow.up.arrow.down"
      let control = button(
        "ScreenshotLong", symbol: symbol, action: #selector(ScreenshotSelectionWindow.beginLongScreenshot)
      )
      selection.longScreenshotButton = control
      controls[.longScreenshot] = control
    }
    swatches = palette.enumerated().map { index, entry in
      let swatch = button(entry.1, symbol: "", action: #selector(selectColor(_:)))
      swatch.tag = index
      swatch.swatchColor = entry.0
      swatch.isChosen = index == 0
      return swatch
    }
    colorWell.colorWellStyle = .minimal
    colorWell.supportsAlpha = false
    colorWell.color = palette[0].0
    colorWell.target = self
    colorWell.action = #selector(selectCustomColor)
    colorWell.setAccessibilityLabel(text("AnnotationColor"))
    colorWell.toolTip = text("AnnotationColor")
    colorWell.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      colorWell.widthAnchor.constraint(equalToConstant: 32),
      colorWell.heightAnchor.constraint(equalToConstant: 30)
    ])
    styleSlider.target = self
    styleSlider.action = #selector(changeSize)
    styleSlider.isContinuous = true
    styleSlider.controlSize = .regular
    styleLabel.font = .systemFont(ofSize: 13, weight: .medium)
    let labelWidth = ["AnnotationFontSize", "AnnotationMosaicSize", "AnnotationMagnification", "AnnotationWidth"]
      .map { key -> CGFloat in
        styleLabel.stringValue = text(key)
        return ceil(styleLabel.intrinsicContentSize.width)
      }.max() ?? 0
    styleLabel.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
    styleLabel.alignment = .right
    styleValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    styleValue.alignment = .center
    refreshStyle()
    let info = NSImageView(image: NSImage(
      systemSymbolName: "info.circle", accessibilityDescription: text("AnnotationInlineHelp")
    ) ?? NSImage())
    info.toolTip = text("AnnotationInlineHelp") + "\n" + text(
      originalWasCopied ? "AnnotationExistingOriginalNotice" : "AnnotationPrivateNotice"
    )
    info.contentTintColor = .secondaryLabelColor
    statusLabel.font = .systemFont(ofSize: 11)
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.isHidden = true
    statusLabel.lineBreakMode = .byTruncatingTail
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    controls[.palette] = row(swatches)
    controls[.customColor] = colorWell
    let value = NSBox()
    value.boxType = .custom
    value.borderWidth = 0
    value.cornerRadius = 7
    value.fillColor = .quaternaryLabelColor
    value.contentViewMargins = .zero
    value.titlePosition = .noTitle
    value.addSubview(styleValue)
    styleValue.translatesAutoresizingMaskIntoConstraints = false
    styleValue.centerXAnchor.constraint(equalTo: value.centerXAnchor).isActive = true
    styleValue.centerYAnchor.constraint(equalTo: value.centerYAnchor).isActive = true
    value.widthAnchor.constraint(equalToConstant: 54).isActive = true
    value.heightAnchor.constraint(equalToConstant: 22).isActive = true
    controls[.size] = row([styleLabel, styleSlider, value], spacing: 12)
    let order = Defaults[.toolbarItemOrder], disabled = Defaults[.disabledToolbarItems]
    colorWell.showsSelection = disabled.contains(ScreenshotToolbarItem.palette.rawValue)
    func items(_ group: ScreenshotToolbarItem.Group) -> [ScreenshotToolbarItem] {
      ScreenshotToolbarItem.items(in: group, order: order, disabled: disabled).filter { controls[$0] != nil }
    }
    var tools: [NSView] = toolButtons
    if editingPin {
      let crop = button("AnnotationCropPin", symbol: "crop", action: #selector(togglePinCrop))
      crop.toolTip = PinnedScreenshotWindow.localized("AnnotationPinCropHelp")
      crop.setAccessibilityLabel(PinnedScreenshotWindow.localized("AnnotationCropPin"))
      cropButton = crop
      tools.append(crop)
    }
    // Allow for the display margins and the glass surface's horizontal padding.
    let horizontalPadding: CGFloat = 11
    let available = max(1, toolbarBounds.width - 2 * (8 + horizontalPadding))
    let groupSpacing: CGFloat = 7
    let dividerWidth = 2 * groupSpacing + 1
    var rows: [NSView] = []
    var styleIndex: Int?
    var pending: [NSView] = []
    var pendingWidth: CGFloat = 0
    func flushRow() {
      guard !pending.isEmpty else { return }
      rows.append(row(pending, spacing: groupSpacing))
      pending = []
      pendingWidth = 0
    }
    for group in ScreenshotToolbarItem.Group.ordered(Defaults[.toolbarGroupOrder]) {
      if group == .style && !items(.style).isEmpty {
        flushRow()
        styleIndex = rows.count
        continue
      }
      let views: [NSView] = switch group {
      case .tools: tools
      case .history, .output: items(group).compactMap { controls[$0] }
      case .style: [info]
      }
      for section in buttonSections(views, available: available) {
        let width = section.fittingSize.width
        if pendingWidth + dividerWidth + width > available { flushRow() }
        if !pending.isEmpty {
          pending.append(separator())
          pendingWidth += dividerWidth
        }
        pending.append(section)
        pendingWidth += width
      }
    }
    flushRow()
    if let styleIndex {
      let preferred = rows.map { $0.fittingSize.width }.max() ?? 0
      let styles = styleControlRows(controls, order: order, disabled: disabled, info: info,
                                   available: available, preferred: preferred)
      rows.insert(contentsOf: styles, at: styleIndex)
    }
    let width = ceil(rows.map { $0.fittingSize.width }.max() ?? 0)
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 5
    stack.translatesAutoresizingMaskIntoConstraints = false
    for (index, line) in rows.enumerated() {
      if index > 0 {
        let rule = NSBox()
        rule.boxType = .separator
        rule.widthAnchor.constraint(equalToConstant: width - 8).isActive = true
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stack.addArrangedSubview(rule)
      }
      stack.addArrangedSubview(line)
    }
    stack.addArrangedSubview(statusLabel)
    let fitting = stack.fittingSize
    toolbarSize = NSSize(width: width + 2 * horizontalPadding, height: ceil(fitting.height) + 18)
    let controlsView = annotationToolbar.controlsView
    controlsView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.widthAnchor.constraint(equalToConstant: width),
      stack.centerXAnchor.constraint(equalTo: controlsView.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: controlsView.centerYAnchor)
    ])
  }

  private func buttonSections(_ controls: [NSView], available: CGFloat) -> [NSStackView] {
    var sections: [NSStackView] = []
    var section = row([])
    var width: CGFloat = 0
    for control in controls {
      let buttonWidth = control.fittingSize.width
      if let previous = section.arrangedSubviews.last {
        let gap: CGFloat = previous === pinButton || control === pinButton ? 6 : 0
        if width + gap + buttonWidth > available {
          sections.append(section)
          section = row([])
          width = 0
        } else {
          section.setCustomSpacing(gap, after: previous)
          width += gap
        }
      }
      section.addArrangedSubview(control)
      width += buttonWidth
    }
    if !section.arrangedSubviews.isEmpty { sections.append(section) }
    return sections
  }

  private func styleControlRows(
    _ controls: [ScreenshotToolbarItem: NSView], order: [String], disabled: [String], info: NSView,
    available: CGFloat, preferred: CGFloat
  ) -> [NSStackView] {
    let items = ScreenshotToolbarItem.items(in: .style, order: order, disabled: disabled)
    let colors = items.filter { $0 != .size }.compactMap { controls[$0] }
    let colorsWidth = colors.reduce(0) { $0 + $1.fittingSize.width }
    let compactInfo = colorsWidth + 14 + 32 > available
    let infoGap: CGFloat = compactInfo ? 6 : 14
    info.widthAnchor.constraint(equalToConstant: compactInfo ? 18 : 32).isActive = true
    let minimumGap: CGFloat = 8
    let sliderWidth = styleSlider.widthAnchor.constraint(equalToConstant: 100)
    sliderWidth.isActive = true
    let dividers = zip(items, items.dropFirst()).filter { $0 == .size || $1 == .size }.count
    let minimumWidth = colorsWidth + (controls[.size]?.fittingSize.width ?? 0)
      + CGFloat(dividers) * (2 * minimumGap + 1) + infoGap + info.fittingSize.width
    let lines = ScreenshotToolbarItem.styleRows(order: order, disabled: disabled, narrow: minimumWidth > available)
    return lines.enumerated().map { index, line in
      var views: [NSView] = []
      var separators: [(NSView, NSView)] = []
      for item in line {
        if let previous = views.last, item == .size || previous === controls[.size] {
          let divider = separator()
          separators.append((previous, divider))
          views.append(divider)
        }
        if let control = controls[item] { views.append(control) }
      }
      let stack = row(views)
      if index == lines.count - 1, let last = views.last {
        stack.addArrangedSubview(info)
        stack.setCustomSpacing(infoGap, after: last)
      }
      if line.contains(.size) {
        // Grow the slider first, then share the remaining width around the dividers.
        let gaps = CGFloat(2 * separators.count)
        let fixedWidth = stack.fittingSize.width - sliderWidth.constant
        let target = min(available, max(preferred, fixedWidth + 100 + gaps * minimumGap))
        sliderWidth.constant = max(60, min(160, target - fixedWidth - gaps * minimumGap))
        if gaps > 0 {
          let gap = min(48, max(minimumGap, (target - fixedWidth - sliderWidth.constant) / gaps))
          for (before, divider) in separators {
            stack.setCustomSpacing(gap, after: before)
            stack.setCustomSpacing(gap, after: divider)
          }
        }
      }
      return stack
    }
  }

  static func symbol(for tool: ScreenshotAnnotationDocument.Tool) -> String {
    let candidates: [String] = switch tool {
    case .arrow: ["arrow.up.right"]
    case .rectangle: ["rectangle"]
    case .ellipse: ["oval"]
    case .pen: ["pencil.tip"]
    case .text: ["character.cursor.ibeam", "character"]
    case .number: ["1.circle", "number.circle"]
    case .magnifier: ["plus.magnifyingglass", "magnifyingglass"]
    case .redact: ["rectangle.fill"]
    case .mosaic: ["checkerboard.rectangle", "square.grid.3x3.fill"]
    case .eraser: ["eraser", "eraser.fill", "delete.left"]
    }
    return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? candidates[0]
  }

  private func addShortcutHint(to button: NSButton, _ shortcuts: [ScopedShortcut]) {
    let keys = shortcuts.compactMap { $0.current?.description }.joined(separator: " / ")
    guard !keys.isEmpty, let title = button.toolTip else { return }
    button.toolTip = "\(title)  \(keys)"
  }

  private func row(_ views: [NSView], spacing: CGFloat = 0) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.spacing = spacing
    stack.alignment = .centerY
    stack.setHuggingPriority(.required, for: .horizontal)
    return stack
  }

  private func separator() -> NSBox {
    let divider = NSBox()
    divider.boxType = .separator
    divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
    divider.heightAnchor.constraint(equalToConstant: 19).isActive = true
    return divider
  }

  private func makePinButton() -> NSButton {
    let button = AnnotationPrimaryButton(
      title: text(editingPin ? "AnnotationApplyShort" : "ScreenshotLongPin"), target: self,
      action: editingPin ? #selector(applyImage) : #selector(pinImage)
    )
    let label = text(editingPin ? "AnnotationApply" : "ScreenshotPinImage")
    button.toolTip = label
    button.setAccessibilityLabel(label)
    let symbol = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
      .applying(.init(paletteColors: [.white]))
    button.image = NSImage(systemSymbolName: editingPin ? "checkmark" : "pin.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(symbol)
    button.image?.isTemplate = false
    button.imagePosition = .imageLeading
    button.isBordered = false
    button.attributedTitle = NSAttributedString(string: button.title, attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white
    ])
    let width = max(70, ceil(button.attributedTitle.size().width + (button.image?.size.width ?? 0)) + 26)
    button.widthAnchor.constraint(equalToConstant: width).isActive = true
    button.heightAnchor.constraint(equalToConstant: 30).isActive = true
    return button
  }

  private func button(_ key: String, symbol: String, action: Selector) -> ScreenshotToolbarButton {
    let button = ScreenshotToolbarButton(frame: .zero)
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text(key))?
      .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
    button.target = self
    button.action = action
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.isChosen = false
    button.toolTip = text(key)
    button.setAccessibilityLabel(text(key))
    button.translatesAutoresizingMaskIntoConstraints = false
    button.widthAnchor.constraint(equalToConstant: 32).isActive = true
    button.heightAnchor.constraint(equalToConstant: 30).isActive = true
    return button
  }

  func refreshHistoryButtons() {
    undoButton.isEnabled = canvas?.document.canUndo == true
    redoButton.isEnabled = canvas?.document.canRedo == true
    refreshStyle()
    if let canvas {
      canvas.needsDisplay = true
      invalidateCursorRects(for: canvas)
    }
  }

  @objc private func selectTool(_ sender: NSButton) {
    guard let tool = ScreenshotAnnotationDocument.Tool(rawValue: sender.tag) else { return }
    chooseTool(tool)
  }

  func chooseTool(_ tool: ScreenshotAnnotationDocument.Tool) {
    setPinCropMode(false)
    canvas?.cancelTextDrag()
    canvas?.commitText()
    let tools = ScreenshotAnnotationDocument.Tool.toolbarTools(
      order: Defaults[.annotationToolOrder], disabled: Defaults[.disabledAnnotationTools]
    )
    selectedTool = tools.contains(tool) ? tool : tools.first
    updateTool()
    withCanvas { [weak self] canvas in self?.makeFirstResponder(canvas) }
  }

  func updateTool() {
    if let selectedTool { canvas?.tool = selectedTool }
    for button in toolButtons { button.isChosen = canvas?.isCroppingPin != true && button.tag == selectedTool?.rawValue }
    refreshHistoryButtons()
  }

  @objc private func selectColor(_ sender: NSButton) {
    guard palette.indices.contains(sender.tag) else { return }
    applyColor(palette[sender.tag].0, selectedSwatch: sender.tag)
    if let canvas { makeFirstResponder(canvas) }
  }

  @objc private func selectCustomColor() {
    let color = colorWell.color.withAlphaComponent(1)
    applyColor(color, selectedSwatch: palette.firstIndex { $0.0.withAlphaComponent(1) == color })
  }

  private func applyColor(_ color: NSColor, selectedSwatch: Int?) {
    canvas?.commitText()
    colorWell.color = color
    colorWell.showsSelection = selectedSwatch == nil || swatches.first?.window == nil
    canvas?.color = color
    for swatch in swatches { swatch.isChosen = swatch.tag == selectedSwatch }
  }

  private func refreshStyle() {
    let tool = selectedTool ?? .arrow
    let label = text(
      tool == .text || tool == .number ? "AnnotationFontSize"
        : tool == .mosaic ? "AnnotationMosaicSize" : tool == .magnifier ? "AnnotationMagnification" : "AnnotationWidth"
    )
    styleLabel.stringValue = label
    styleSlider.setAccessibilityLabel(label)
    switch tool {
    case .text, .number:
      styleSlider.minValue = 10
      styleSlider.maxValue = 120
      styleSlider.doubleValue = fontSize
    case .magnifier:
      styleSlider.minValue = 2
      styleSlider.maxValue = 6
      styleSlider.doubleValue = magnifierZoom
    case .mosaic:
      styleSlider.minValue = 4
      styleSlider.maxValue = 40
      styleSlider.doubleValue = mosaicSize
    default:
      styleSlider.minValue = 1
      styleSlider.maxValue = 40
      styleSlider.doubleValue = lineWidth
    }
    styleSlider.isEnabled = tool.styleKind != nil
    styleLabel.textColor = styleSlider.isEnabled ? .labelColor : .disabledControlTextColor
    let size = canvas?.selectedMarkSize(for: tool) ?? styleSlider.doubleValue
    styleSlider.doubleValue = size
    updateStyleValue(size)
  }

  private func updateStyleValue(_ size: CGFloat) {
    let value = Int(size.rounded())
    styleValue.stringValue = switch (selectedTool ?? .arrow).styleKind {
    case .zoom: "\(value)×"
    case .mosaic, .font, .line: "\(value) pt"
    case nil: "—"
    }
  }

  @objc private func changeSize() {
    let size = CGFloat(styleSlider.doubleValue.rounded())
    switch selectedTool {
    case .text, .number:
      fontSize = size
      canvas?.fontSize = size
    case .magnifier:
      magnifierZoom = size
      canvas?.magnifierZoom = size
    case .mosaic:
      mosaicSize = size
      canvas?.mosaicSize = size
    case .redact, .eraser:
      return
    default:
      lineWidth = size
      canvas?.lineWidth = size
    }
    updateStyleValue(size)
    if let tool = selectedTool {
      // One slider drag is one undo step; each click or key press is its own.
      if NSApp.currentEvent?.type != .leftMouseDragged { canvas?.endStyleResize() }
      canvas?.resizeSelectedMark(to: size, as: tool)
    }
  }
}

@MainActor
private final class AnnotationPrimaryButton: NSButton {
  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

  override func draw(_ dirtyRect: NSRect) {
    let accent = NSColor.controlAccentColor
    let fill = isHighlighted ? accent.shadow(withLevel: 0.18) ?? accent : accent
    fill.withAlphaComponent(isEnabled ? 1 : 0.4).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: bounds.midY, yRadius: bounds.midY).fill()
    let label = attributedTitle
    let iconSize = image?.size ?? .zero
    let iconWidth = iconSize.width + (image == nil ? 0 : 6)
    let start = bounds.midX - (iconWidth + label.size().width) / 2
    let iconRect = NSRect(x: start, y: bounds.midY - iconSize.height / 2, width: iconSize.width, height: iconSize.height)
    image?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    label.draw(at: NSPoint(x: start + iconWidth, y: bounds.midY - label.size().height / 2))
  }
}

@MainActor
final class ScreenshotToolbarButton: NSButton {
  var isChosen = false {
    didSet {
      setAccessibilityValue(isChosen)
      refreshAppearance()
    }
  }
  var swatchColor: NSColor? { didSet { refreshAppearance() } }

  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

  override func highlight(_ flag: Bool) {
    super.highlight(flag)
    refreshAppearance(pressed: flag)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance(pressed: Bool = false) {
    if let swatchColor {
      image = Self.swatchImage(swatchColor, chosen: isChosen)
      return
    }
    wantsLayer = true
    layer?.cornerRadius = 9
    layer?.cornerCurve = .continuous
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let accent = NSColor.controlAccentColor
      let selected = dark ? accent.blended(withFraction: 0.3, of: .white) ?? accent : accent
      let foreground: NSColor = isChosen ? selected : (dark ? .white : .black)
      image = image?.withSymbolConfiguration(.init(paletteColors: [foreground]))
      image?.isTemplate = false
      let fill = isChosen ? accent.withAlphaComponent(dark ? 0.26 : 0.13)
        : pressed ? NSColor.labelColor.withAlphaComponent(0.1) : NSColor.clear
      layer?.backgroundColor = fill.cgColor
      layer?.borderColor = accent.withAlphaComponent(dark ? 0.28 : 0.15).cgColor
      layer?.borderWidth = isChosen ? 1 : 0
    }
  }

  static func swatchImage(_ color: NSColor, chosen: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 26, height: 26), flipped: false) { rect in
      let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 4.5, dy: 4.5))
      color.setFill()
      dot.fill()
      NSColor.labelColor.withAlphaComponent(0.2).setStroke()
      dot.lineWidth = 0.8
      dot.stroke()
      if chosen {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
        let lightColor = (color.usingColorSpace(.genericGray)?.whiteComponent ?? 0) > 0.65
        let contrast: NSColor = lightColor ? .black : .white
        color.blended(withFraction: 0.18, of: .labelColor)?.setStroke()
        ring.lineWidth = 1.8
        ring.stroke()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 9, y: 13))
        check.line(to: NSPoint(x: 12, y: 10))
        check.line(to: NSPoint(x: 17, y: 16))
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.lineWidth = 1.9
        contrast.setStroke()
        check.stroke()
      }
      return true
    }
    image.isTemplate = false
    return image
  }
}

@MainActor
final class AnnotationColorWell: NSColorWell {
  var showsSelection = false { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    let center = NSPoint(x: bounds.midX, y: bounds.midY)
    if showsSelection {
      let image = ScreenshotToolbarButton.swatchImage(color, chosen: true)
      image.draw(at: NSPoint(x: center.x - 13, y: center.y - 13), from: .zero, operation: .sourceOver, fraction: 1)
      return
    }
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let colors: [NSColor] = [.red, .orange, .yellow, .green, .cyan, .blue, .magenta, .red]
    let spectrum = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: colors.map(\.cgColor) as CFArray, locations: nil)
    context.saveGState()
    context.addEllipse(in: NSRect(x: center.x - 8.5, y: center.y - 8.5, width: 17, height: 17))
    context.setLineWidth(2.5)
    context.replacePathWithStrokedPath()
    context.clip()
    CGContextDrawConicGradient(context, spectrum, center, 0)
    context.restoreGState()
    NSColor.labelColor.setFill()
    NSRect(x: center.x - 4, y: center.y - 0.75, width: 8, height: 1.5).fill()
    NSRect(x: center.x - 0.75, y: center.y - 4, width: 1.5, height: 8).fill()
  }
}

@MainActor
final class ScreenshotAnnotationToolbar: GlassSurfaceView {
  var movementBounds = NSRect.zero
  var onMove: (() -> Void)?
  private var dragOrigin: NSPoint?
  private var originalFrame = NSRect.zero

  override var mouseDownCanMoveWindow: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    var candidate: NSView? = hit
    while let view = candidate, view !== self {
      if view is NSControl { return hit }
      candidate = view.superview
    }
    return self
  }

  override func mouseDown(with event: NSEvent) {
    beginMove(at: superview?.convert(event.locationInWindow, from: nil) ?? .zero)
  }

  override func mouseDragged(with event: NSEvent) {
    move(to: superview?.convert(event.locationInWindow, from: nil) ?? .zero)
  }

  override func mouseUp(with event: NSEvent) {
    dragOrigin = nil
  }

  func beginMove(at point: NSPoint) {
    dragOrigin = point
    originalFrame = frame
  }

  func move(to point: NSPoint) {
    guard let dragOrigin, point.x.isFinite, point.y.isFinite else { return }
    let bounds = movementBounds.insetBy(dx: 8, dy: 8)
    setFrameOrigin(alignedOrigin(NSPoint(
      x: max(bounds.minX, min(originalFrame.minX + point.x - dragOrigin.x, bounds.maxX - frame.width)),
      y: max(bounds.minY, min(originalFrame.minY + point.y - dragOrigin.y, bounds.maxY - frame.height))
    )))
    onMove?()
  }

  // Keeps the glass and its symbols on whole backing pixels so icons render crisply.
  func alignedOrigin(_ origin: NSPoint) -> NSPoint {
    guard let superview else { return NSPoint(x: origin.x.rounded(), y: origin.y.rounded()) }
    let rect = NSRect(origin: origin, size: frame.size)
    return superview.backingAlignedRect(rect, options: .alignAllEdgesNearest).origin
  }
}
