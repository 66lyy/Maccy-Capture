import SwiftUI

struct SizeReaderModifier: ViewModifier {
  @Environment(\.displayScale) private var displayScale
  @Binding var value: CGFloat
  let mapper: @Sendable (CGSize) -> CGFloat

  func body(content: Content) -> some View {
    let mapper = mapper
    let scale = max(1, displayScale)
    return content.onGeometryChange(for: CGFloat?.self) { proxy in
      let dimension = mapper(proxy.size)
      let pixels = dimension * scale
      guard pixels.isFinite, pixels >= 0 else { return nil }
      return pixels.rounded() / scale
    } action: { newValue in
      guard let newValue, value != newValue else { return }
      value = newValue
    }
  }
}

fileprivate extension Binding {
  init<State>(
    _ object: State,
    keyPath: ReferenceWritableKeyPath<State, Value>
  ) {
    self.init(
      get: { object[keyPath: keyPath] },
      set: { object[keyPath: keyPath] = $0 }
    )
  }
}

extension View {
  func readHeight<State>(
    _ state: State,
    into keyPath: ReferenceWritableKeyPath<State, CGFloat>
  ) -> some View {
    readHeight(Binding(state, keyPath: keyPath))
  }

  func readWidth<State>(
    _ state: State,
    into keyPath: ReferenceWritableKeyPath<State, CGFloat>
  ) -> some View {
    readWidth(Binding(state, keyPath: keyPath))
  }

  func readWidth(_ value: Binding<CGFloat>) -> some View {
    modifier(SizeReaderModifier(value: value, mapper: \.width))
  }

  func readHeight(_ value: Binding<CGFloat>) -> some View {
    modifier(SizeReaderModifier(value: value, mapper: \.height))
  }
}
