import Defaults
import SwiftUI

@MainActor
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
  let navigation: PreferencesNavigation
  private let prewarmsOnShow: Bool
  private var prewarmTask: Task<Void, Never>?

  init(page: PreferencesView.Page = .general, prewarmsOnShow: Bool = true,
       onLayout: PreferencesView.LayoutObserver? = nil) {
    navigation = PreferencesNavigation(page: page)
    self.prewarmsOnShow = prewarmsOnShow
    let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 800)
    let availableWidth = visibleFrame.width - 24
    let availableHeight = visibleFrame.height - 24
    let initialSize = NSSize(width: min(800, availableWidth), height: min(740, availableHeight))
    let contentRect = NSRect(origin: .zero, size: initialSize)
    let window = PreferencesWindow(
      contentRect: contentRect,
      styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = String(localized: "PreferencesWindowTitle", defaultValue: "Settings", table: "GeneralSettings")
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    let contentView: NSView
    if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      let glass = NSGlassEffectView(frame: contentRect)
      LiquidGlass.apply(to: glass)
      LiquidGlass.followSettings(of: glass, owner: window)
      let content = NSView(frame: contentRect)
      content.autoresizingMask = [.width, .height]
      glass.contentView = content
      contentView = content
      window.contentView = glass
      window.backgroundColor = .clear
      window.isOpaque = false
    } else {
      contentView = NSView(frame: contentRect)
      window.contentView = contentView
      window.backgroundColor = .windowBackgroundColor
    }
    let hostingView = NSHostingView(rootView: PreferencesView(navigation: navigation, onLayout: onLayout))
    hostingView.sizingOptions = []
    hostingView.frame = contentView.bounds
    hostingView.autoresizingMask = [.width, .height]
    contentView.addSubview(hostingView)
    window.contentMinSize = NSSize(width: min(700, availableWidth), height: min(530, availableHeight))
    window.setContentSize(initialSize)
    window.setFrameOrigin(NSPoint(x: visibleFrame.midX - window.frame.width / 2,
                                  y: visibleFrame.midY - window.frame.height / 2))
    super.init(window: window)
    window.delegate = self
  }

  required init?(coder: NSCoder) { nil }

  isolated deinit {
    prewarmTask?.cancel()
  }

  func show() {
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
    window?.orderFrontRegardless()
    if prewarmsOnShow { startPrewarming() }
  }

  func startPrewarming(initialDelay: Duration = .milliseconds(300), pageDelay: Duration = .milliseconds(120)) {
    guard prewarmTask == nil, navigation.retainedPages.count < PreferencesView.Page.allCases.count else { return }
    prewarmTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: initialDelay)
        for page in PreferencesView.Page.allCases {
          try Task.checkCancellation()
          while ScreenshotCapture.shared.isCapturing || AppState.shared.appDelegate?.panel?.isPresented == true
            || NSEvent.pressedMouseButtons != 0 {
            try await Task.sleep(for: .milliseconds(200))
          }
          self?.navigation.prepare(page)
          self?.window?.contentView?.layoutSubtreeIfNeeded()
          try await Task.sleep(for: pageDelay)
        }
      } catch {}
      if !Task.isCancelled { self?.prewarmTask = nil }
    }
  }

  func windowWillClose(_ notification: Notification) {
    prewarmTask?.cancel()
    prewarmTask = nil
    window?.makeFirstResponder(nil)
    navigation.releaseInactivePages()
  }
}

private final class PreferencesWindow: NSWindow {
  override var canBecomeMain: Bool { false }
}

@Observable
final class PreferencesNavigation {
  private(set) var selection: PreferencesView.Page
  private(set) var retainedPages: [PreferencesView.Page]

  init(page: PreferencesView.Page = .general) {
    selection = page
    retainedPages = [page]
  }

  func select(_ page: PreferencesView.Page) {
    guard selection != page else { return }
    prepare(page)
    selection = page
  }

  func prepare(_ page: PreferencesView.Page) {
    if !retainedPages.contains(page) {
      retainedPages.append(page)
    }
  }

  func releaseInactivePages() {
    retainedPages = [selection]
  }
}

struct PreferencesView: View {
  typealias LayoutObserver = @MainActor (String, CGRect) -> Void

  enum Page: String, CaseIterable, Identifiable {
    case general, appearance, shortcuts, storage, ignore, advanced

    var id: String { rawValue }

    var title: Text {
      switch self {
      case .general: Text("Title", tableName: "GeneralSettings")
      case .appearance: Text("Title", tableName: "AppearanceSettings")
      case .shortcuts: Text("ShortcutSettingsTitle", tableName: "GeneralSettings")
      case .storage: Text("Title", tableName: "StorageSettings")
      case .ignore: Text("Title", tableName: "IgnoreSettings")
      case .advanced: Text("Title", tableName: "AdvancedSettings")
      }
    }

    var symbol: String {
      switch self {
      case .general: "gearshape"
      case .appearance: "paintpalette"
      case .shortcuts: "keyboard"
      case .storage: "externaldrive"
      case .ignore: "nosign"
      case .advanced: "slider.horizontal.3"
      }
    }
  }

  private let sidebarWidth: CGFloat = 186
  private let contentInset: CGFloat = 22
  private let onLayout: LayoutObserver?
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @State private var navigation: PreferencesNavigation
  private var selection: Page { navigation.selection }

  init(navigation: PreferencesNavigation = PreferencesNavigation(), onLayout: LayoutObserver? = nil) {
    _navigation = State(initialValue: navigation)
    self.onLayout = onLayout
  }

  var body: some View {
    GeometryReader { geometry in
      columns(in: geometry.size)
    }
    .coordinateSpace(name: "preferences")
    .background {
      Color(nsColor: .windowBackgroundColor)
        .opacity(LiquidGlass.isActive(reduceTransparency: reduceTransparency) ? 0 : 1)
        .overlay {
          if !reduceTransparency, !LiquidGlass.isActive(reduceTransparency: reduceTransparency) {
            let strength = colorScheme == .dark ? 0.21 : 0.27
            RadialGradient(colors: [.blue.opacity(strength), .clear],
                           center: .topLeading, startRadius: 16, endRadius: 560)
            RadialGradient(colors: [.teal.opacity(strength * 0.8), .clear],
                           center: .bottomTrailing, startRadius: 12, endRadius: 500)
          }
        }
        .ignoresSafeArea()
    }
  }

  private func columns(in size: CGSize) -> some View {
    HStack(spacing: 0) {
      sidebar
        .frame(width: sidebarWidth, height: size.height, alignment: .top)
      detail(for: selection)
        .frame(width: max(0, size.width - sidebarWidth), height: size.height, alignment: .topLeading)
    }
  }

  private func detail(for page: Page) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      page.title
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
        .reportPreferencesLayout("title.\(page.id)", to: onLayout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, contentInset)
        .padding(.vertical, 12)

      Divider()

      ZStack(alignment: .topLeading) {
        ForEach(navigation.retainedPages) { retainedPage in
          ScrollView {
            settingsContent(for: retainedPage)
              .reportPreferencesLayout("detail.\(retainedPage.id)", to: onLayout, enabled: retainedPage == page)
              .frame(maxWidth: 720, alignment: .leading)
              .frame(maxWidth: .infinity)
              .padding(.horizontal, contentInset)
              .padding(.vertical, 16)
          }
          .frame(maxHeight: .infinity)
          .opacity(retainedPage == page ? 1 : 0)
          .clipped()
          .allowsHitTesting(retainedPage == page)
          .accessibilityHidden(retainedPage != page)
          .disabled(retainedPage != page)
          .environment(\.preferencesPageActive, retainedPage == page)
        }
      }
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 9) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .frame(width: 26, height: 26)
          .accessibilityHidden(true)
        Text(verbatim: "Maccy Capture")
          .font(.headline)
      }
      .padding(.horizontal, 12)
      .padding(.top, 12)

      ScrollView {
        VStack(spacing: 3) {
          ForEach(Page.allCases) { page in
            navigationButton(for: page)
          }
        }
        .padding(.horizontal, 7)
      }
      .padding(.bottom, 8)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .modifier(PreferencesGlassSurface(radius: 18))
    .padding(.leading, 10)
    .padding(.vertical, 8)
  }

  private func navigationButton(for page: Page) -> some View {
    let isSelected = page == selection
    return Button {
      guard selection != page else { return }
      NSApp.keyWindow?.makeFirstResponder(nil)
      var transaction = Transaction(animation: nil)
      transaction.disablesAnimations = true
      withTransaction(transaction) { navigation.select(page) }
    } label: {
      HStack(spacing: 9) {
        Image(systemName: page.symbol)
          .frame(width: 22)
          .foregroundStyle(isSelected
            ? (LiquidGlass.isActive(reduceTransparency: reduceTransparency) ? Color.primary : Color.accentColor)
            : Color(nsColor: .secondaryLabelColor))
          .accessibilityHidden(true)
        page.title
          .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
          .reportPreferencesLayout("navigation.\(page.id)", to: onLayout)
      }
      .padding(.horizontal, 9)
      .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
      .modifier(GlassSelection(isSelected: isSelected, cornerRadius: 8, fallbackOpacity: 0.16))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("preferences-navigation-\(page.id)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  @ViewBuilder private func settingsContent(for page: Page) -> some View {
    switch page {
    case .general: GeneralSettingsPane()
    case .appearance: AppearanceSettingsPane()
    case .shortcuts: ShortcutSettingsPane()
    case .storage: StorageSettingsPane()
    case .ignore: IgnoreSettingsPane(onLayout: onLayout)
    case .advanced: AdvancedSettingsPane()
    }
  }
}

extension View {
  @ViewBuilder func reportPreferencesLayout(
    _ id: String, to observer: PreferencesView.LayoutObserver?, enabled: Bool = true
  ) -> some View {
    if let observer {
      modifier(PreferencesLayoutReporter(id: id, observer: observer, enabled: enabled))
    } else {
      self
    }
  }
}

private struct PreferencesPageActiveKey: EnvironmentKey {
  static let defaultValue = true
}

private extension EnvironmentValues {
  var preferencesPageActive: Bool {
    get { self[PreferencesPageActiveKey.self] }
    set { self[PreferencesPageActiveKey.self] = newValue }
  }
}

private struct PreferencesLayoutReporter: ViewModifier {
  let id: String
  let observer: PreferencesView.LayoutObserver
  let enabled: Bool
  @Environment(\.preferencesPageActive) private var pageActive

  func body(content: Content) -> some View {
    let isActive = enabled && pageActive
    return content.onGeometryChange(for: CGRect.self) { geometry in
      isActive ? geometry.frame(in: .named("preferences")) : .zero
    } action: { frame in
      if isActive { observer(id, frame) }
    }
  }
}

private struct PreferencesGlassSurface: ViewModifier {
  let radius: CGFloat
  @Default(.glassTransparency) private var glassTransparency
  @Default(.glassStyle) private var glassStyle
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius)
    Group {
      if reduceTransparency {
        content.background(Color(nsColor: .controlBackgroundColor), in: shape)
      } else if #available(macOS 26.0, *) {
        content.glassEffect(
          LiquidGlass.glass(glassStyle)
            .tint(Color(nsColor: LiquidGlass.dimming(transparency: glassTransparency, style: glassStyle))),
          in: shape
        )
      } else {
        content.background(.regularMaterial, in: shape)
      }
    }
      .overlay {
        if reduceTransparency {
          shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false)
        } else {
          let highlight = colorScheme == .dark ? 0.23 : 0.80
          shape.strokeBorder(.primary.opacity(0.10))
            .overlay {
              shape.strokeBorder(LinearGradient(
                colors: [.white.opacity(highlight), .clear, .white.opacity(highlight * 0.25)],
                startPoint: .topLeading, endPoint: .bottomTrailing
              ))
            }
            .allowsHitTesting(false)
        }
      }
  }
}

struct GlassSelection: ViewModifier {
  let isSelected: Bool
  let cornerRadius: CGFloat
  let fallbackOpacity: Double
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    content
      .background {
        if isSelected, LiquidGlass.isActive(reduceTransparency: reduceTransparency) {
          shape.fill(Color(nsColor: LiquidGlass.selectionFill))
        }
      }
      .liquidGlass(in: shape, interactive: true, enabled: isSelected) {
      shape.fill(Color.accentColor.opacity(fallbackOpacity))
    }
  }
}

struct PreferencesGroup<Content: View>: View {
  let title: Text
  let symbol: String
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label {
        title
      } icon: {
        Image(systemName: symbol).foregroundStyle(.secondary)
      }
      .font(.headline)
      .accessibilityAddTraits(.isHeader)

      VStack(alignment: .leading, spacing: 0) {
        content
      }
      .padding(.horizontal, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(.primary.opacity(0.07))
          .allowsHitTesting(false)
      }
    }
  }
}

struct PreferencesRow<Content: View>: View {
  let title: Text
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 12) {
      title
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      content
    }
    .frame(minHeight: 34)
  }
}
