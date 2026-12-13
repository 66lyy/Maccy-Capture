import AppKit
import KeyboardShortcuts
import SwiftUI
import Testing
@testable import Maccy

@MainActor
@Suite(.serialized)
struct PreferencesWindowTests {
  @Test("Startup leaves settings unallocated until the user opens them")
  func settingsAreCreatedOnDemand() async throws {
    try #require(AppDelegate.isTesting)
    let state = AppState(history: History(), footer: Footer())
    let keyWindow = NSApp.keyWindow
    try await Task.sleep(for: .milliseconds(1400))
    #expect(state.settingsWindowController == nil)
    #expect(NSApp.keyWindow === keyWindow)
    state.openPreferences()
    let controller = try #require(state.settingsWindowController)
    defer { controller.window?.close() }
    #expect(controller.navigation.retainedPages == [.general])
    state.openPreferences()
    #expect(state.settingsWindowController === controller)
  }

  @Test("Opening settings loads only the selected page even after the old warmup delay")
  func openingDoesNotPrewarmHiddenPages() async throws {
    let controller = PreferencesWindowController()
    let window = try #require(controller.window)
    defer { window.close() }
    #expect(!window.isVisible && !window.isKeyWindow)
    controller.show()
    try await Task.sleep(for: .milliseconds(1400))
    #expect(controller.navigation.retainedPages == [.general])
    _ = try await stableRecorders(in: try #require(window.contentView), count: 0)
    controller.navigation.select(.storage)
    window.close()
    #expect(controller.navigation.retainedPages == [.storage])
    controller.show()
    try await Task.sleep(for: .milliseconds(350))
    #expect(controller.navigation.selection == .storage)
    #expect(controller.navigation.retainedPages == [.storage])
  }

  @Test("Command-W closes settings and releases inactive pages")
  func closesSettingsWithCommandW() throws {
    let controller = PreferencesWindowController()
    let window = try #require(controller.window)
    defer { if window.isVisible { window.close() } }
    controller.show()
    controller.navigation.select(.storage)
    try #require(window.isVisible)

    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13
    ))
    #expect(window.performKeyEquivalent(with: event))
    #expect(!window.isVisible)
    #expect(controller.navigation.retainedPages == [.storage])
  }

  @Test("Preferences navigation renders the selected page without deferred selection")
  func navigationRenderLatency() async throws {
    try #require(AppDelegate.isTesting)
    var rendered: Set<String> = []
    let controller = PreferencesWindowController { id, _ in rendered.insert(id) }
    let window = try #require(controller.window)
    defer { window.close() }
    controller.show()
    try await Task.sleep(for: .milliseconds(400))
    for page in [PreferencesView.Page.appearance, .shortcuts, .storage, .ignore, .advanced,
                 .general, .appearance, .shortcuts, .storage] {
      rendered.removeAll()
      let start = ContinuousClock.now
      controller.navigation.select(page)
      #expect(controller.navigation.selection == page)
      let deadline = start + .seconds(3)
      while !rendered.contains("detail.\(page.id)") && ContinuousClock.now < deadline {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(5))
      }
      print("Preferences rendering \(page.id): \(start.duration(to: .now))")
      #expect(rendered.contains("detail.\(page.id)"))
    }
  }

  @Test("Preferences reuse visited pages until the window closes")
  func retainsVisitedPagesUntilClose() {
    let navigation = PreferencesNavigation()
    #expect(navigation.retainedPages == [.general])
    navigation.select(.storage)
    #expect(navigation.retainedPages == [.general, .storage])
    navigation.select(.general)
    #expect(navigation.retainedPages == [.general, .storage])
    navigation.select(.appearance)
    #expect(navigation.selection == .appearance)
    #expect(navigation.retainedPages == [.general, .storage, .appearance])
    for page in PreferencesView.Page.allCases {
      navigation.select(page)
      #expect(navigation.retainedPages.count <= PreferencesView.Page.allCases.count)
      #expect(navigation.retainedPages.contains(page))
    }
    #expect(Set(navigation.retainedPages) == Set(PreferencesView.Page.allCases))
    navigation.releaseInactivePages()
    #expect(navigation.retainedPages == [navigation.selection])
    navigation.select(navigation.selection)
    #expect(navigation.retainedPages == [navigation.selection])
  }

  @Test("Storage toggle reads never write back or discard partially enabled types")
  func storageToggleReadsDoNotWrite() {
    var types: Set<NSPasteboard.PasteboardType> = [.png, .string]
    var writes = 0
    let binding = Binding(get: { types }, set: { types = $0; writes += 1 })
    let images = StorageSettingsPane.typeBinding([.png, .tiff], enabledTypes: binding)
    #expect(!images.wrappedValue)
    #expect(types == [.png, .string])
    #expect(writes == 0)
    images.wrappedValue = true
    #expect(types == [.png, .tiff, .string])
    #expect(writes == 1)
    images.wrappedValue = true
    #expect(writes == 1)
    types = [.tiff, .string]
    #expect(!images.wrappedValue)
    #expect(writes == 1)
    images.wrappedValue = false
    #expect(types == [.string])
    #expect(writes == 2)
  }

  @Test("Ignored application metadata is reused and removed with its rule")
  func ignoredApplicationMetadataIsBounded() {
    let cache = IgnoredApplicationDetailsCache()
    var requests: [String] = []
    let resolve: (String) -> IgnoredApplicationDetailsCache.Details? = { identifier in
      requests.append(identifier)
      guard identifier != "missing" else { return nil }
      return .init(name: identifier, icon: NSImage(size: NSSize(width: 16, height: 16)))
    }
    cache.synchronize(["first", "missing"], resolve: resolve)
    cache.synchronize(["first", "missing"], resolve: resolve)
    #expect(requests == ["first", "missing"])
    cache.synchronize(["second"], resolve: resolve)
    #expect(Set(cache.values.keys) == ["second"])
    cache.synchronize(["missing"], resolve: resolve)
    #expect(requests == ["first", "missing", "second", "missing"])
    #expect(cache.values.isEmpty)
  }

  @Test("Editing an ignore rule preserves neighboring rules and rejects duplicates and invalid expressions")
  func ignoreRuleEdits() {
    typealias Rules = IgnoreRegexpsSettingsView
    let input = ["^first", "^other", "^first", ""]
    #expect(Rules.uniqueRules(input) == ["^first", "^other"])
    #expect(Rules.replacing("^first", with: "^updated", in: input) == ["^updated", "^other"])
    for draft in ["", "[", "^first", "^other"] {
      #expect(Rules.replacing("^first", with: draft, in: input) == nil)
    }
    #expect(Rules.replacing("^missing", with: "^new", in: input) == nil)
  }

  @Test("Visiting other preferences pages preserves native shortcut controls until close")
  func switchingPagesReusesControls() async throws {
    try #require(AppDelegate.isTesting)
    let controller = PreferencesWindowController(page: .shortcuts)
    let window = try #require(controller.window)
    defer { window.close() }
    controller.show()
    let contentView = try #require(window.contentView)
    let original = try await stableRecorders(in: contentView, count: 9)
    controller.navigation.select(.advanced)
    _ = try await stableRecorders(in: contentView, count: 9, matching: original)
    controller.navigation.select(.shortcuts)
    let reused = try await stableRecorders(in: contentView, count: 9, matching: original)
    #expect(reused == original)
    controller.navigation.select(.advanced)
    controller.navigation.select(.storage)
    controller.navigation.select(.appearance)
    _ = try await stableRecorders(in: contentView, count: 9, matching: original)
    controller.navigation.select(.shortcuts)
    _ = try await stableRecorders(in: contentView, count: 9, matching: original)
    controller.navigation.select(.storage)
    window.close()
    let evicted = try await stableRecorders(in: contentView, count: 0)
    #expect(evicted.isEmpty)
    #expect(controller.navigation.retainedPages == [.storage])
    controller.show()
    controller.navigation.select(.shortcuts)
    let rebuilt = try await stableRecorders(in: contentView, count: 9)
    #expect(rebuilt.count == 9)
  }

  private func stableRecorders(
    in view: NSView, count: Int, matching expected: Set<ObjectIdentifier>? = nil
  ) async throws -> Set<ObjectIdentifier> {
    let deadline = ContinuousClock.now + .seconds(3)
    var candidate: Set<ObjectIdentifier>?
    var stableSince = ContinuousClock.now
    while ContinuousClock.now < deadline {
      view.layoutSubtreeIfNeeded()
      view.window?.displayIfNeeded()
      let current = Set(recorders(in: view).map(ObjectIdentifier.init))
      if current.count == count, expected == nil || current == expected {
        if candidate != current {
          candidate = current
          stableSince = .now
        } else if stableSince.duration(to: .now) >= .milliseconds(150) {
          return current
        }
      } else {
        candidate = nil
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    try #require(Bool(false), "Shortcut controls did not settle at the expected count and identities")
    return []
  }

  @Test("Opening settings keeps enough height for the sidebar and controls")
  func opensAtUsableSize() async throws {
    try #require(AppDelegate.isTesting)
    let controller = PreferencesWindowController()
    let window = try #require(controller.window)
    defer { window.close() }

    controller.show()
    try await Task.sleep(for: .milliseconds(350))
    let contentView = try #require(window.contentView)
    contentView.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let settingsView = try #require(contentView.subviews.first)

    #expect(window.isVisible)
    #expect(window.contentLayoutRect.height >= window.contentMinSize.height - 44)
    #expect(window.frame.height >= window.contentMinSize.height - 1)
    #expect(contentView.bounds.width >= window.contentMinSize.width - 1)
    #expect(contentView.bounds.height >= window.contentMinSize.height - 1)
    #expect(settingsView.frame == contentView.bounds)
  }

  @Test("Navigation labels, page titles, and settings controls fit the window", arguments: [false, true])
  func settingsContentFits(useMinimumSize: Bool) async throws {
    try #require(AppDelegate.isTesting)
    for page in [PreferencesView.Page.appearance, .shortcuts, .ignore, .storage] {
      var frames: [String: CGRect] = [:]
      let controller = PreferencesWindowController(page: page) { id, frame in
        frames[id] = frame
      }
      let window = try #require(controller.window)
      defer { window.close() }

      if useMinimumSize {
        window.setContentSize(window.contentMinSize)
      }
      controller.show()
      try await Task.sleep(for: .milliseconds(350))
      let contentView = try #require(window.contentView)
      contentView.layoutSubtreeIfNeeded()
      window.displayIfNeeded()

      let visibleBounds = contentView.bounds
      let title = try #require(frames["title.\(page.id)"])
      #expect(title.width > 0)
      #expect(visibleBounds.contains(title))
      for item in PreferencesView.Page.allCases {
        let label = try #require(frames["navigation.\(item.id)"])
        #expect(label.width > 0)
        #expect(visibleBounds.contains(label))
        #expect(label.maxX < title.minX)
      }
      let detail = try #require(frames["detail.\(page.id)"])
      #expect(detail.minX >= title.minX - 1)
      #expect(detail.maxX <= visibleBounds.maxX)

      if page == .ignore {
        let categories = try ["applications", "pasteboardTypes", "regexp"].map { category in
          try #require(frames["ignore.category.\(category)"])
        }
        for label in categories {
          #expect(label.width > 20)
          #expect(detail.contains(label))
          #expect(visibleBounds.contains(label))
        }
        for (previous, next) in zip(categories, categories.dropFirst()) {
          #expect(!previous.intersects(next))
        }
      }

      if page == .shortcuts {
        let recorders = recorders(in: contentView)
        #expect(recorders.count == 9)
        for recorder in recorders {
          let frame = recorder.convert(recorder.bounds, to: contentView)
          #expect(frame.width > 0)
          #expect(frame.minX >= visibleBounds.minX && frame.maxX <= visibleBounds.maxX)
          if !useMinimumSize {
            #expect(visibleBounds.contains(frame))
          }
        }
      }
    }
  }

  @Test("A shortcut change ignores unrelated conflicts and its own stored assignment")
  func checksOnlyEditedShortcut() {
    let edited = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .option])
    let unrelated = KeyboardShortcuts.Shortcut(.l, modifiers: [.control, .option])
    let candidate = ShortcutAssignment(id: "edited", title: "Edited", scope: .selection, shortcut: edited)
    var assignments = [
      candidate,
      ShortcutAssignment(id: "otherWindow", title: "Other window", scope: .pinnedImage, shortcut: edited),
      ShortcutAssignment(id: "oldFirst", title: "Old first", scope: .capture, shortcut: unrelated),
      ShortcutAssignment(id: "oldSecond", title: "Old second", scope: .global, shortcut: unrelated)
    ]
    #expect(candidate.conflicts(in: assignments).isEmpty)

    assignments.append(ShortcutAssignment(id: "global", title: "Global", scope: .global, shortcut: edited))
    #expect(candidate.conflicts(in: assignments).map(\.id) == ["global"])
  }

  private func recorders(in view: NSView) -> [KeyboardShortcuts.RecorderCocoa] {
    if let recorder = view as? KeyboardShortcuts.RecorderCocoa { return [recorder] }
    return view.subviews.flatMap { recorders(in: $0) }
  }
}

@MainActor
@Suite(.serialized)
struct AppLanguageTests {
  private let localizations = ["Base", "en", "zh-Hans", "zh-Hant", "ja"]

  @Test("Inherited language preferences still display Follow System")
  func followsSystem() throws {
    try withPreferences { defaults, domain in
      defaults.register(defaults: [AppLanguage.preferenceKey: ["en"]])
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      #expect(language.selection == AppLanguage.system)
      #expect(!language.requiresRestart)
    }
  }

  @Test("Selecting Simplified Chinese stores an app-only override")
  func selectSimplifiedChinese() throws {
    try withPreferences { defaults, domain in
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      language.select("zh-Hans")
      #expect(language.selection == "zh-Hans")
      #expect(language.requiresRestart)
      #expect(defaults.persistentDomain(forName: domain)?[AppLanguage.preferenceKey] as? [String] == ["zh-Hans"])
      #expect(defaults.bool(forKey: "fixtureSetting"))
    }
  }

  @Test("A new launch restores the selected language without another restart notice")
  func restoresSelection() throws {
    try withPreferences { defaults, domain in
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      language.select("zh-Hans")
      let relaunched = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      #expect(relaunched.selection == "zh-Hans")
      #expect(!relaunched.requiresRestart)
    }
  }

  @Test("Follow System removes only the per-app language override")
  func removeOverride() throws {
    try withPreferences { defaults, domain in
      defaults.set(["zh-Hans"], forKey: AppLanguage.preferenceKey)
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      language.select(AppLanguage.system)
      #expect(language.selection == AppLanguage.system)
      #expect(language.requiresRestart)
      #expect(defaults.persistentDomain(forName: domain)?[AppLanguage.preferenceKey] == nil)
      #expect(defaults.bool(forKey: "fixtureSetting"))
    }
  }

  @Test("Restoring the original selection removes the restart notice")
  func restoreOriginalSelection() throws {
    try withPreferences { defaults, domain in
      defaults.set(["en"], forKey: AppLanguage.preferenceKey)
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      language.select("zh-Hans")
      #expect(language.requiresRestart)
      language.select("en")
      #expect(!language.requiresRestart)
      #expect(defaults.stringArray(forKey: AppLanguage.preferenceKey) == ["en"])
    }
  }

  @Test("Unsupported language identifiers do not modify preferences")
  func rejectUnsupportedLanguage() throws {
    try withPreferences { defaults, domain in
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      language.select("unsupported-fixture")
      #expect(language.selection == AppLanguage.system)
      #expect(!language.requiresRestart)
      #expect(defaults.persistentDomain(forName: domain)?[AppLanguage.preferenceKey] == nil)
    }
  }

  @Test("Language options prioritize Chinese and English without dropping existing translations")
  func availableOptions() {
    let options = AppLanguage.languageOptions(from: localizations + ["en", "", "de"])
    #expect(Array(options.prefix(3)) == ["zh-Hans", "en", "zh-Hant"])
    #expect(Set(options) == Set(["en", "zh-Hans", "zh-Hant", "ja", "de"]))
    #expect(options.count == 5)
    #expect(AppLanguage.displayName(for: "zh-Hans") == "简体中文")
    #expect(AppLanguage.displayName(for: "zh-Hant") == "繁體中文")
    #expect(AppLanguage.displayName(for: "en") == "English")
  }

  @Test("Regional language overrides resolve to a shipped localization")
  func regionalOverride() throws {
    try withPreferences { defaults, domain in
      defaults.set(["zh-Hans-CN"], forKey: AppLanguage.preferenceKey)
      let language = AppLanguage(defaults: defaults, domain: domain, localizations: localizations)
      #expect(language.selection == "zh-Hans")
    }
  }

  @Test("The built app includes Simplified Chinese language and capture settings")
  func bundledChineseTranslations() throws {
    #expect(Bundle.main.localizations.contains("zh-Hans"))
    let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
    let bundle = try #require(Bundle(path: path))
    #expect(bundle.localizedString(forKey: "Language", value: nil, table: "GeneralSettings") == "语言：")
    #expect(
      bundle.localizedString(forKey: "LanguageFollowSystem", value: nil, table: "GeneralSettings") == "跟随系统"
    )
    #expect(
      bundle.localizedString(forKey: "LanguageRestart", value: nil, table: "GeneralSettings") == "重启以应用"
    )
    #expect(
      bundle.localizedString(forKey: "ScreenshotSection", value: nil, table: "GeneralSettings") != "ScreenshotSection"
    )
  }

  @Test("Chinese translations cover every English key and use matching formats", arguments: [
    "Localizable", "GeneralSettings", "AdvancedSettings", "PinsSettings", "IgnoreSettings",
    "AppearanceSettings", "StorageSettings", "PreviewItemView"
  ])
  func chineseKeyParity(resource: String) throws {
    func table(_ localization: String) throws -> [String: String] {
      let path = try #require(Bundle.main.path(forResource: localization, ofType: "lproj"))
      let file = try #require(Bundle(path: path)?.url(forResource: resource, withExtension: "strings"))
      let data = try Data(contentsOf: file)
      let propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
      return try #require(propertyList as? [String: String])
    }

    let english = try table("en")
    let simplified = try table("zh-Hans")
    let traditional = try table("zh-Hant")
    #expect(Set(english.keys).isSubset(of: Set(traditional.keys)),
      "Missing English keys: \(Set(english.keys).subtracting(traditional.keys).sorted())")
    #expect(Set(simplified.keys) == Set(traditional.keys),
      "Missing in Traditional: \(Set(simplified.keys).subtracting(traditional.keys).sorted())")
    #expect(Set(traditional.keys).subtracting(simplified.keys).isEmpty,
      "Unexpected Traditional keys: \(Set(traditional.keys).subtracting(simplified.keys).sorted())")
    if resource == "GeneralSettings" { #expect(traditional["sc_previousItem"] == "上一個項目") }
    for (key, value) in traditional {
      #expect(!value.isEmpty && !value.contains("\u{FFFD}"), "Invalid translation: \(key)")
      if key.hasPrefix("sc_") {
        #expect(value.rangeOfCharacter(from: .newlines) == nil, "Multiline shortcut: \(key)")
      }
      let format = /%(?:[0-9]+\$)?(?:@|l?d)/
      #expect(value.matches(of: format).map { String($0.output) }.sorted() ==
        simplified[key]?.matches(of: format).map { String($0.output) }.sorted(), "Format mismatch: \(key)")
    }
  }

  @Test("Traditional Chinese settings are UTF-8 and every key occupies one source line")
  func traditionalChineseSource() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Maccy/Settings/zh-Hant.lproj/GeneralSettings.strings")
    let source = try String(contentsOf: file, encoding: .utf8)
    var keys = Set<String>()
    for line in source.split(whereSeparator: \.isNewline) where line.first == "\"" {
      let entry = try #require(line.wholeMatch(of: /"([^"]+)" = ".*";/))
      #expect(keys.insert(String(entry.1)).inserted, "Duplicate translation: \(entry.1)")
    }
    #expect(source.split(separator: "\n").contains(#""sc_previousItem" = "上一個項目";"#))
  }

  @Test("The status item accessibility label uses the app's display name in every shipped locale")
  func statusItemAccessibilityName() throws {
    let displayName = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
    for localization in Bundle.main.localizations where localization != "Base" {
      let path = try #require(Bundle.main.path(forResource: localization, ofType: "lproj"))
      let bundle = try #require(Bundle(path: path))
      let label = bundle.localizedString(forKey: "status_item_accessibility_label", value: nil, table: nil)
      #expect(label.hasPrefix("\(displayName) — "), "\(localization): \(label)")
    }
  }

  @Test("Advanced settings shell examples target the running app's defaults domain")
  func advancedSettingsShellExamples() throws {
    let identifier = try #require(Bundle.main.bundleIdentifier)
    var checkedExamples = 0
    for localization in Bundle.main.localizations {
      guard let path = Bundle.main.path(forResource: localization, ofType: "lproj"),
            let bundle = Bundle(path: path) else { continue }
      for key in ["TurnOffShellScript", "TurnOffNextShellScript"] {
        let example = bundle.localizedString(forKey: key, value: nil, table: "AdvancedSettings")
        guard !example.isEmpty && example != key else { continue }
        #expect(example.contains(identifier), "\(localization): \(key) is missing the app's defaults domain")
        #expect(!example.localizedCaseInsensitiveContains(AppIdentity.originalIdentifier))
        checkedExamples += 1
      }
    }
    #expect(checkedExamples > 0)
  }

  @Test("The slow-scroll hint is translated in every shipped localization")
  func slowScrollHintTranslated() throws {
    let english = "Scroll more slowly"
    let localizations = Bundle.main.localizations.filter { $0 != "en" && $0 != "Base" }
    #expect(localizations.count >= 30)
    for localization in localizations {
      guard let path = Bundle.main.path(forResource: localization, ofType: "lproj"),
            let bundle = Bundle(path: path),
            bundle.path(forResource: "GeneralSettings", ofType: "strings") != nil else { continue }
      let value = bundle.localizedString(forKey: "ScreenshotLongSlowScroll", value: nil, table: "GeneralSettings")
      #expect(value != english && value != "ScreenshotLongSlowScroll", "\(localization) is untranslated")
    }
  }

  @Test("The color format hint is translated in every shipped localization")
  func colorFormatHintTranslated() throws {
    let english = "Hold C · Space to switch"
    let localizations = Bundle.main.localizations.filter { $0 != "en" && $0 != "Base" }
    #expect(localizations.count >= 30)
    for localization in localizations {
      guard let path = Bundle.main.path(forResource: localization, ofType: "lproj"),
            let bundle = Bundle(path: path),
            bundle.path(forResource: "GeneralSettings", ofType: "strings") != nil else { continue }
      let value = bundle.localizedString(forKey: "ScreenshotColorFormatHint", value: nil, table: "GeneralSettings")
      #expect(value != english && value != "ScreenshotColorFormatHint", "\(localization) is untranslated")
    }
  }

  @Test("The history footer's update check is translated in every shipped localization")
  func checkForUpdatesTranslated() throws {
    let localizations = Bundle.main.localizations.filter { $0 != "en" && $0 != "Base" }
    #expect(localizations.count >= 30)
    for localization in localizations {
      let path = try #require(Bundle.main.path(forResource: localization, ofType: "lproj"))
      let bundle = try #require(Bundle(path: path))
      for (key, english) in [
        ("check_for_updates", "Check for Updates"),
        ("check_for_updates_tooltip", "Check for a new version of the application.")
      ] {
        let value = bundle.localizedString(forKey: key, value: nil, table: nil)
        #expect(!value.isEmpty && value != english && value != key, "\(localization): \(key) is untranslated")
      }
      let title = bundle.localizedString(forKey: "check_for_updates", value: nil, table: nil)
      #expect(!title.hasSuffix("…"), "\(localization): \(title)")
    }
  }

  @Test("The history footer's Preferences label has no trailing ellipsis in any localization")
  func preferencesLabelHasNoEllipsis() throws {
    let localizations = Bundle.main.localizations.filter { $0 != "Base" }
    #expect(localizations.count >= 30)
    for localization in localizations {
      let path = try #require(Bundle.main.path(forResource: localization, ofType: "lproj"))
      let bundle = try #require(Bundle(path: path))
      let title = bundle.localizedString(forKey: "preferences", value: nil, table: nil)
      #expect(!title.hasSuffix("…"), "\(localization): \(title)")
    }
  }

  private func withPreferences(_ body: (UserDefaults, String) -> Void) throws {
    let domain = "local.maccy.language.fixture.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    defaults.setPersistentDomain(["fixtureSetting": true], forName: domain)
    body(defaults, domain)
  }
}
