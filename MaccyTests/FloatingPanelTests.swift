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
  struct PopupLifecycleTests {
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
