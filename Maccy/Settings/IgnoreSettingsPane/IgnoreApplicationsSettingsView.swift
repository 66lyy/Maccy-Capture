import SwiftUI
import Defaults

@Observable
final class IgnoredApplicationDetailsCache {
  struct Details {
    let name: String
    let icon: NSImage
  }

  private(set) var values: [String: Details] = [:]
  private var resolved: Set<String> = []

  func synchronize(
    _ identifiers: [String],
    resolve: (String) -> Details? = { identifier in
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
      return Details(name: NSWorkspace.shared.applicationName(url: url), icon: NSWorkspace.shared.icon(forFile: url.path))
    }
  ) {
    let retained = Set(identifiers)
    values = values.filter { retained.contains($0.key) }
    resolved.formIntersection(retained)
    for identifier in identifiers where resolved.insert(identifier).inserted {
      values[identifier] = resolve(identifier)
    }
  }
}

struct IgnoreApplicationsSettingsView: View {
  @Default(.ignoredApps) private var ignoredApps

  @State private var isAdding = false
  @State private var selection = ""
  @State private var details = IgnoredApplicationDetailsCache()

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      List(selection: $selection) {
        ForEach($ignoredApps) { $app in
          if let application = details.values[app] {
            Label(
              title: {
                Text(application.name)
                  .padding(.horizontal, 5)
              },
              icon: {
                Image(nsImage: application.icon)
              }
            ).frame(height: 32).padding(.horizontal, 5)
          } else {
            Label(
              title: { Text(app).padding(.horizontal, 5) },
              icon: { Image(systemName: "questionmark.circle").imageScale(.large) }
            ).frame(height: 32).padding(.horizontal, 5)
          }
        }
      }
      .ignoreRulesList(isEmpty: ignoredApps.isEmpty)
      .onDeleteCommand {
        remove(selection)
      }

      HStack {
        ControlGroup {
          Button("", systemImage: "plus") {
            isAdding = true
          }
          .accessibilityLabel(Text("AddIgnoreRule", tableName: "IgnoreSettings"))

          Button("", systemImage: "minus") {
            remove(selection)
          }
          .disabled(!ignoredApps.contains(selection))
          .accessibilityLabel(Text("RemoveIgnoreRule", tableName: "IgnoreSettings"))
        }
        .frame(width: 50)
        .fileDialogDefaultDirectory(URL(fileURLWithPath: "/Applications", isDirectory: true))
        .fileImporter(
          isPresented: $isAdding,
          allowedContentTypes: [.application]
        ) { result in
          switch result {
          case .success(let appUrl):
            // Sandbox only allows reading apps outside /Applications
            // (e.g. ~/Applications) through the security-scoped URL.
            let isAccessing = appUrl.startAccessingSecurityScopedResource()
            defer {
              if isAccessing {
                appUrl.stopAccessingSecurityScopedResource()
              }
            }

            if let bundle = Bundle(path: appUrl.path),
               let bundleIdentifier = bundle.bundleIdentifier,
               !ignoredApps.contains(bundleIdentifier) {
              ignoredApps.append(bundleIdentifier)
            }
          case .failure(let error):
            print("Failed to select application: \(error)")
          }
        }

        Defaults.Toggle(key: .ignoreAllAppsExceptListed) {
          Text("IgnoredAllAppsExceptListed", tableName: "IgnoreSettings")
        }
      }

      Text("IgnoredAppsDescription", tableName: "IgnoreSettings")
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.secondary)
    }
    .task(id: ignoredApps) { details.synchronize(ignoredApps) }
  }

  private func remove(_ app: String?) {
    guard let app else { return }

    ignoredApps.removeAll(where: { $0 == app })
  }
}

#Preview {
  IgnoreApplicationsSettingsView()
    .environment(\.locale, .init(identifier: "en"))
}
