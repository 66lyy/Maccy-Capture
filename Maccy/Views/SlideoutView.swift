import SwiftUI

struct SlideoutView<Content, Slideout>: View
where Content: View, Slideout: View {
  let controller: SlideoutController

  @ViewBuilder var content: () -> Content
  @ViewBuilder var slideout: () -> Slideout
  @State private var dividerStartWidth: CGFloat?

  var leftToRight: Bool {
    return controller.placement == .right
  }
  @ViewBuilder
  private func resizeDivider() -> some View {
    Divider()
      .padding(.vertical)
      .padding(.horizontal, Popup.horizontalPadding)
      // macOS 26 broke gestures if no background is present.
      // The slight opcaity white background is a workaround
      .background(Color.white.opacity(0.001))
      .excludeFromWindowMovableByBackground()
      .onHover(perform: { inside in
        if inside {
          if #available(macOS 15.0, *) {
            NSCursor.columnResize.push()
          } else {
            NSCursor.resizeLeftRight.push()
          }
        } else {
          NSCursor.pop()
        }
      })
      .gesture(
        DragGesture()
          .onChanged({ value in
            if let window = controller.nswindow {
              if dividerStartWidth == nil { dividerStartWidth = controller.slideoutResizeWidth }
              controller.slideoutWidth = min(
                max(
                  controller.minimumSlideoutWidth,
                  (dividerStartWidth ?? controller.slideoutResizeWidth) + (leftToRight ? -1 : 1)
                    * value.translation.width
                ),
                window.frame.width - controller.minimumContentWidth
              )
              controller.contentWidth = window.frame.width - controller.slideoutWidth
            }
          })
          .onEnded({ _ in
            controller.slideoutWidth = controller.slideoutResizeWidth
            controller.contentWidth = controller.contentResizeWidth
            dividerStartWidth = nil
          })
      )
      .disabled(controller.state != .open)
      .frame(maxWidth: 0)
      .opacity(controller.state != .closed ? 1 : 0)
  }

  var body: some View {
    GeometryReader { geometry in
      let widths = controller.layoutWidths(availableWidth: geometry.size.width)
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          content()
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: widths.content, height: geometry.size.height, alignment: .topLeading)
        .clipped()
        .readWidth(controller, into: \.contentResizeWidth)

        resizeDivider()

        VStack(spacing: 0) {
          if controller.state != .closed {
            slideout()
          }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: controller.state.isAnimating ? controller.slideoutWidth : widths.preview,
               height: geometry.size.height, alignment: .topLeading)
        .frame(width: widths.preview, alignment: leftToRight ? .leading : .trailing)
        .clipped()
        .allowsHitTesting(controller.state == .open)
        .accessibilityHidden(controller.state != .open)
        .readWidth(controller, into: \.slideoutResizeWidth)
      }
      .environment(\.layoutDirection, leftToRight ? .leftToRight : .rightToLeft)
      .transaction { $0.animation = nil }
    }
  }
}
