import SwiftUI
import Defaults

struct StorageSettingsPane: View {
  @Default(.size) private var size
  @Default(.sortBy) private var sortBy
  @Default(.enabledPasteboardTypes) private var enabledTypes
  @Default(.historyImageCacheLimit) private var historyImageCacheLimit

  @State private var storageSize = ""

  private static let sizeFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.minimum = 1
    formatter.maximum = 999
    return formatter
  }()

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      PreferencesGroup(title: Text("Save", tableName: "StorageSettings"), symbol: "square.on.square") {
        storageToggle("Files", types: StorageType.files.types)
        Divider()
        storageToggle("Images", types: StorageType.images.types)
        Divider()
        storageToggle("Text", types: StorageType.text.types)
        Text("SaveDescription", tableName: "StorageSettings")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .padding(.bottom, 10)
      }

      PreferencesGroup(title: Text("HistorySection", tableName: "StorageSettings"), symbol: "clock") {
        PreferencesRow(title: Text("Size", tableName: "StorageSettings")) {
          HStack {
            Text(storageSize)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .help(Text("CurrentSizeTooltip", tableName: "StorageSettings"))
              .onAppear { storageSize = Storage.shared.size }
            TextField("", value: $size, formatter: Self.sizeFormatter)
              .frame(width: 74)
              .help(Text("SizeTooltip", tableName: "StorageSettings"))
              .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
            Stepper("", value: $size, in: 1...999)
              .labelsHidden()
              .accessibilityLabel(Text("Size", tableName: "StorageSettings"))
          }
        }
        Divider()

        PreferencesRow(title: Text("SortBy", tableName: "StorageSettings")) {
          Picker("", selection: $sortBy) {
            ForEach(Sorter.By.allCases) { mode in
              Text(mode.description)
            }
          }
          .labelsHidden()
          .frame(width: 176, alignment: .trailing)
          .help(Text("SortByTooltip", tableName: "StorageSettings"))
          .accessibilityLabel(Text("SortBy", tableName: "StorageSettings"))
        }
      }

      memorySettings
    }
  }

  private var memorySettings: some View {
    PreferencesGroup(title: Text("MemorySection", tableName: "StorageSettings"), symbol: "memorychip") {
      PreferencesRow(title: Text("ImageCacheLimit", tableName: "StorageSettings")) {
        Picker("", selection: $historyImageCacheLimit) {
          ForEach(HistoryImageCache.limitOptions, id: \.self) { limit in
            if limit == 0 {
              Text("ImageCacheDisabled", tableName: "StorageSettings").tag(limit)
            } else {
              Text(verbatim: "\(limit) MiB").tag(limit)
            }
          }
        }
        .labelsHidden()
        .frame(width: 176, alignment: .trailing)
        .accessibilityLabel(Text("ImageCacheLimit", tableName: "StorageSettings"))
      }
      Divider()
      PreferencesRow(title: Text("ImageCacheUsage", tableName: "StorageSettings")) {
        HStack(spacing: 12) {
          Text(ByteCountFormatter.string(fromByteCount: Int64(HistoryImageCache.shared.totalCost), countStyle: .memory))
            .monospacedDigit()
            .foregroundStyle(.secondary)
          Button { HistoryImageCache.shared.removeAll() } label: {
            Text("ClearImageCache", tableName: "StorageSettings")
          }
          .disabled(HistoryImageCache.shared.totalCost == 0)
        }
      }
      Text("ImageCacheDescription", tableName: "StorageSettings")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 10)
    }
  }

  static func typeBinding(
    _ types: [NSPasteboard.PasteboardType], enabledTypes: Binding<Set<NSPasteboard.PasteboardType>>
  ) -> Binding<Bool> {
    Binding(
      get: { enabledTypes.wrappedValue.isSuperset(of: types) },
      set: { enabled in
        var updated = enabledTypes.wrappedValue
        if enabled { updated.formUnion(types) } else { updated.subtract(types) }
        if updated != enabledTypes.wrappedValue { enabledTypes.wrappedValue = updated }
      }
    )
  }

  private func storageToggle(_ key: LocalizedStringKey, types: [NSPasteboard.PasteboardType]) -> some View {
    PreferencesRow(title: Text(key, tableName: "StorageSettings")) {
      Toggle(isOn: Self.typeBinding(types, enabledTypes: $enabledTypes)) { Text(key, tableName: "StorageSettings") }
        .toggleStyle(.switch)
        .labelsHidden()
        .accessibilityLabel(Text(key, tableName: "StorageSettings"))
    }
  }
}

#Preview {
  StorageSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
