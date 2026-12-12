import SwiftUI
import Defaults

struct IgnoreRegexpsSettingsView: View {
  @Default(.ignoreRegexp) private var ignoredRegexps

  @FocusState private var focus: String.ID?
  @State private var selection: String?

  static func uniqueRules(_ rules: [String]) -> [String] {
    var seen: Set<String> = []
    return rules.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  static func replacing(_ rule: String, with draft: String, in rules: [String]) -> [String]? {
    var result = uniqueRules(rules)
    guard let index = result.firstIndex(of: rule), !draft.isEmpty, !result.contains(draft),
          (try? NSRegularExpression(pattern: draft)) != nil else { return nil }
    result[index] = draft
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach(Self.uniqueRules(ignoredRegexps)) { regexp in
          IgnoreRuleField(rule: regexp, focus: $focus) { draft in
            guard let rules = Self.replacing(regexp, with: draft, in: ignoredRegexps) else { return false }
            ignoredRegexps = rules
            if selection == regexp { selection = draft }
            return true
          }
        }
      }
      .ignoreRulesList(isEmpty: Self.uniqueRules(ignoredRegexps).isEmpty)
      .onDeleteCommand {
        remove(selection)
      }

      ControlGroup {
        Button("", systemImage: "plus") {
          let example = "^[a-zA-Z0-9]{50}$"
          ignoredRegexps = Self.uniqueRules(ignoredRegexps + [example])
          selection = example
          focus = example
        }
        .accessibilityLabel(Text("AddIgnoreRule", tableName: "IgnoreSettings"))
        Button("", systemImage: "minus") {
          remove(selection)
        }
        .disabled(selection.map { !ignoredRegexps.contains($0) } ?? true)
        .accessibilityLabel(Text("RemoveIgnoreRule", tableName: "IgnoreSettings"))
      }
      .frame(width: 50)

      Text("IgnoredRegexpsDescription", tableName: "IgnoreSettings")
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.secondary)
    }
  }

  private func remove(_ regexp: String?) {
    guard let regexp else { return }

    ignoredRegexps.removeAll(where: { $0 == regexp })
    selection = nil
  }
}

#Preview {
  IgnoreRegexpsSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
