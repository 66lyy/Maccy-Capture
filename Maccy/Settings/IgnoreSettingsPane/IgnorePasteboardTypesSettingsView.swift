import Defaults
import SwiftUI

struct IgnorePasteboardTypesSettingsView: View {
  @Default(.ignoredPasteboardTypes) private var ignoredPasteboardTypes

  @FocusState private var focus: String.ID?
  @State private var selection: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach(ignoredPasteboardTypes.sorted()) { type in
          IgnoreRuleField(rule: type, focus: $focus) { draft in
            var types = ignoredPasteboardTypes
            guard !types.contains(draft), types.remove(type) != nil else { return false }
            types.insert(draft)
            ignoredPasteboardTypes = types
            if selection == type { selection = draft }
            return true
          }
        }
      }
      .ignoreRulesList(isEmpty: ignoredPasteboardTypes.isEmpty)
      .onDeleteCommand {
        remove(selection)
      }

      HStack {
        ControlGroup {
          Button("", systemImage: "plus") {
            ignoredPasteboardTypes.insert("xxx.yyy.zzz")
            selection = "xxx.yyy.zzz"
            focus = "xxx.yyy.zzz"
          }
          .accessibilityLabel(Text("AddIgnoreRule", tableName: "IgnoreSettings"))
          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(selection.map { !ignoredPasteboardTypes.contains($0) } ?? true)
          .accessibilityLabel(Text("RemoveIgnoreRule", tableName: "IgnoreSettings"))
        }
        .frame(width: 50)

        Spacer()

        Button {
          selection = nil
          Defaults.reset(.ignoredPasteboardTypes)
        } label: {
          Text("IgnoredPasteboardTypesReset", tableName: "IgnoreSettings")
        }
      }

      Text("IgnoredPasteboardTypesDescription", tableName: "IgnoreSettings")
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.secondary)
    }
  }

  private func remove(_ type: String?) {
    guard let type else { return }

    ignoredPasteboardTypes.remove(type)
    selection = nil
  }
}

#Preview {
  IgnorePasteboardTypesSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
