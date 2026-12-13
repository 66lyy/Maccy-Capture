import Defaults
import SwiftUI
import Testing
@testable import Maccy

@MainActor
@Suite(.serialized)
struct FloatingPanelTests {
  @Observable final class Rows {
    var count = 1
  }

  @Test("Background changes do not animate a hidden panel, but visible panels still resize")
  func resizeOnlyWhenVisible() async throws {
    try #require(AppDelegate.isTesting)
    let originalSize = Defaults[.windowSize]
    defer { Defaults[.windowSize] = originalSize }
    let panel = FloatingPanel(contentRect: NSRect(x: 100, y: 200, width: 450, height: 210), onClose: {}) {
      EmptyView()
    }
    panel.isReleasedWhenClosed = false
    defer { panel.close() }
    let original = panel.frame
    let target = original.height + 50
    try #require(!panel.isVisible)
    panel.verticallyResize(to: target)
    try await Task.sleep(for: .milliseconds(350))
    #expect(panel.frame == original)
    panel.orderBack(nil)
    let top = panel.frame.maxY
    panel.verticallyResize(to: target)
    let deadline = ContinuousClock.now + .seconds(2)
    while panel.frame.height != target && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(panel.frame.height == target)
    #expect(panel.frame.maxY == top)
  }

  @Test("Changing scroll content cannot resize the clipboard panel during layout")
  func panelOwnsWindowSize() async throws {
    try #require(AppDelegate.isTesting)
    let savedSize = Defaults[.windowSize]
    defer { Defaults[.windowSize] = savedSize }
    let rows = Rows()
    let initialSize = NSSize(width: 450, height: 210)
    let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: initialSize), onClose: {}) {
      ScrollView {
        VStack {
          ForEach(0..<rows.count, id: \.self) { index in Text("Row \(index)") }
        }
      }
      .frame(minHeight: rows.count > 10 ? 380 : 80)
    }
    panel.isReleasedWhenClosed = false
    defer { panel.close() }
    panel.orderBack(nil)
    let contentView = try #require(panel.contentView)
    let hostedView = try #require(contentView.subviews.first)
    for size in [initialSize, NSSize(width: 500, height: 240)] {
      panel.setContentSize(size)
      for count in [40, 1] {
        withAnimation(.linear(duration: 0.05)) { rows.count = count }
        try await Task.sleep(for: .milliseconds(150))
        panel.layoutIfNeeded()
        #expect(panel.contentRect(forFrameRect: panel.frame).size == size)
        #expect(contentView.bounds.size == size)
        #expect(hostedView.frame == contentView.bounds)
      }
    }
  }
}

extension SharedStateTests {
  @MainActor
  struct PopupLayoutTests {
    @Test("Long text previews keep the footer compact inside the actual panel")
    func longTextPreviewLayout() async throws {
      try #require(AppDelegate.isTesting)
      let appState = AppState.shared
      let panel = try #require(appState.appDelegate?.panel)
      let originalFrame = panel.frame
      let originalSize = Defaults[.windowSize]
      let originalAutoOpen = Defaults[.openPreviewAutomatically]
      let originalWidth = appState.preview.contentWidth
      let originalPreviewWidth = appState.preview.slideoutWidth
      let originalFooter = Defaults[.showFooter]
      let originalPlacement = appState.preview.placement
      let originalPosition = Defaults[.windowPosition]
      Defaults[.openPreviewAutomatically] = false
      Defaults[.showFooter] = true
      appState.history.clearAll()
      defer {
        panel.close()
        appState.preview.state = .closed
        appState.preview.contentWidth = originalWidth
        appState.preview.slideoutWidth = originalPreviewWidth
        appState.preview.placement = originalPlacement
        appState.history.clearAll()
        Defaults[.windowSize] = originalSize
        Defaults[.openPreviewAutomatically] = originalAutoOpen
        Defaults[.showFooter] = originalFooter
        Defaults[.windowPosition] = originalPosition
        panel.setFrame(originalFrame, display: false)
      }
      let fixture = String(repeating: "SyntheticCompiler.swift: synthetic compilation output for layout testing only.\n", count: 70)
      for index in 0..<8 {
        let item = HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                                           value: Data("\(index) \(fixture)".utf8))])
        Storage.shared.context.insert(item)
        item.title = item.generateTitle()
        appState.history.add(item)
      }
      Defaults[.windowSize] = NSSize(width: 530, height: 355)
      panel.setContentSize(Defaults[.windowSize])
      appState.preview.contentWidth = 330
      appState.preview.slideoutWidth = 200
      appState.preview.state = .open
      appState.navigator.select(item: appState.history.firstUnpinnedItem)
      panel.orderBack(nil)
      try await Task.sleep(for: .seconds(2))
      for placement in [SlideoutPlacement.left, .right] {
        appState.preview.placement = placement
        for width: CGFloat in [430, 530, 900, 400] {
          panel.setContentSize(NSSize(width: width, height: 355))
          try await Task.sleep(for: .milliseconds(150))
          panel.contentView?.layoutSubtreeIfNeeded()
          panel.displayIfNeeded()
          let measuredWidth = appState.preview.contentResizeWidth + appState.preview.slideoutResizeWidth
          #expect(panel.contentView?.bounds.width == width)
          #expect(abs(measuredWidth - width) <= 1)
          #expect(appState.preview.contentResizeWidth >= 200)
          #expect(appState.preview.slideoutResizeWidth >= 200)
          #expect(appState.popup.footerHeight < 160)
        }
      }
      let constrained = panel.windowWillResize(panel, to: NSSize(width: 300, height: 355))
      #expect(constrained.width == 400)
      for state in [SlideoutState.closed, .open, .closed] {
        appState.navigator.select(item: appState.history.firstUnpinnedItem)
        appState.preview.togglePreview()
        let deadline = ContinuousClock.now + .seconds(2)
        while appState.preview.state != state && ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(300))
        panel.layoutIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        #expect(appState.preview.state == state)
        let container = try #require(panel.contentView)
        let hosted = try #require(container.subviews.first)
        #expect(container.bounds.width == panel.frame.width)
        #expect(hosted.frame == container.bounds)
        #expect(hosted.bounds.size == container.bounds.size)
        let measuredWidth = appState.preview.contentResizeWidth + appState.preview.slideoutResizeWidth
        #expect(abs(measuredWidth - panel.frame.width) <= 1)
        #expect(appState.preview.contentResizeWidth == 330)
        #expect(appState.preview.slideoutResizeWidth == (state == .open ? 200 : 0))
      }
    }

    @Test("Column widths follow the available width through resizing and preview transitions")
    func columnWidthsStayInsideWindow() {
      let controller = SlideoutController(onContentResize: { _ in }, onSlideoutResize: { _ in })
      controller.contentWidth = 330
      controller.slideoutWidth = 200
      for state in [SlideoutState.closed, .opening, .open, .closing] {
        controller.state = state
        for mode in [ResizingMode.none, .content, .slideout] {
          controller.resizingMode = mode
          for width: CGFloat in [0, 150, 330, 400, 430, 530, 900] {
            let columns = controller.layoutWidths(availableWidth: width)
            #expect(columns.content >= 0)
            #expect(columns.preview >= 0)
            #expect(columns.content + columns.preview == width)
            if state == .closed { #expect(columns.preview == 0) }
            if state == .open, width >= 400 {
              #expect(columns.content >= 200)
              #expect(columns.preview >= 200)
            }
          }
        }
      }
      controller.state = .open
      controller.resizingMode = .content
      #expect(controller.layoutWidths(availableWidth: 600).content == 400)
      #expect(controller.layoutWidths(availableWidth: 600).preview == 200)
      controller.resizingMode = .slideout
      #expect(controller.layoutWidths(availableWidth: 600).content == 330)
      #expect(controller.layoutWidths(availableWidth: 600).preview == 270)
      #expect(controller.layoutWidths(availableWidth: .infinity).content == 0)
      #expect(controller.layoutWidths(availableWidth: .nan).preview == 0)
    }
  }

  @MainActor
  struct PopupLifecycleTests {
    @available(macOS 27, *)
    @Test("Showing the status item again restores its icon, accessibility and panel action")
    func statusItemReattaches() async throws {
      try #require(AppDelegate.isTesting)
      let delegate = try #require(AppState.shared.appDelegate)
      let panel = try #require(delegate.panel)
      let originalFrame = panel.frame
      let originalVisibility = Defaults[.showInStatusBar]
      let originalIcon = Defaults[.menuIcon]
      defer {
        if panel.isPresented { panel.close() }
        panel.setFrame(originalFrame, display: false)
        Defaults[.menuIcon] = originalIcon
        Defaults[.showInStatusBar] = originalVisibility
      }

      func setVisibility(_ visible: Bool) async throws {
        Defaults[.showInStatusBar] = visible
        let deadline = ContinuousClock.now + .seconds(3)
        while (panel.statusBarButton != nil) != visible && ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(20))
        }
        try #require((panel.statusBarButton != nil) == visible)
      }

      try await setVisibility(true)
      let originalButton = try #require(panel.statusBarButton)
      try await setVisibility(false)
      Defaults[.menuIcon] = originalIcon == .clipboard ? .scissors : .clipboard
      try await setVisibility(true)
      let button = try #require(panel.statusBarButton)
      #expect(button !== originalButton)
      #expect(button.window?.screen != nil)
      #expect(button.image == Defaults[.menuIcon].image)
      #expect(button.accessibilityLabel()?.isEmpty == false)
      #expect(button.target === delegate)
      try #require(!panel.isPresented)
      button.performClick(nil)
      #expect(panel.isPresented)
      #expect(panel.isVisible)
    }

    @Test("Popup event monitoring can be disabled and enabled repeatedly")
    func eventMonitoringRestarts() {
      let popup = Popup(registerShortcut: false)
      for _ in 0..<3 {
        #expect(popup.isMonitoringEvents)
        popup.deinitEventsMonitor()
        popup.deinitEventsMonitor()
        #expect(!popup.isMonitoringEvents)
        popup.initEventsMonitor()
        popup.initEventsMonitor()
      }
      #expect(popup.isMonitoringEvents)
      popup.deinitEventsMonitor()
    }

    @Test("Local event monitoring does not retain the popup")
    func popupReleasesOwner() {
      weak var released: Popup?
      autoreleasepool {
        let popup = Popup(registerShortcut: false)
        released = popup
        #expect(popup.isMonitoringEvents)
      }
      #expect(released == nil)
    }

    @Test("Preview resize callbacks only receive changed finite pixel widths")
    func resizeIgnoresDuplicatePixels() {
      var contentWidths: [CGFloat] = []
      var previewWidths: [CGFloat] = []
      let controller = SlideoutController(onContentResize: { contentWidths.append($0) },
                                          onSlideoutResize: { previewWidths.append($0) })
      for width in [CGFloat(300), 300.1, 300.4, 301, .infinity, .nan, 100, 0] {
        controller.contentWidth = width
        controller.slideoutWidth = width
      }
      #expect(contentWidths == [300, 301, 200])
      #expect(previewWidths == [300, 301, 200])
      #expect(controller.contentWidth == 200)
      #expect(controller.slideoutWidth == 200)
    }

    @Test("Waiting to open a preview does not retain its controller")
    func autoOpenReleasesOwner() async throws {
      try #require(AppDelegate.isTesting)
      let savedEnabled = Defaults[.openPreviewAutomatically]
      let savedDelay = Defaults[.previewDelay]
      defer {
        Defaults[.openPreviewAutomatically] = savedEnabled
        Defaults[.previewDelay] = savedDelay
      }
      Defaults[.openPreviewAutomatically] = true
      Defaults[.previewDelay] = 60_000
      weak var released: SlideoutController?
      var controller: SlideoutController? = SlideoutController(onContentResize: { _ in }, onSlideoutResize: { _ in })
      released = controller
      controller?.startAutoOpen()
      try await Task.sleep(for: .milliseconds(20))
      controller = nil
      #expect(released == nil)
    }
  }
}
