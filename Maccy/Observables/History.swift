// swiftlint:disable file_length
import AppKit.NSRunningApplication
import AppKit.NSSound
import Defaults
import Foundation
import Logging
import Observation
import Sauce
import Settings
import SwiftData

@Observable
class History: ItemsContainer { // swiftlint:disable:this type_body_length
  static let shared = History()
  let logger: Logger

  var pasteStack: PasteStack?

  var items: ConcatenatedCollection<HistoryItemDecorator> {
    switch Defaults[.pinTo] {
    case .top:
      ConcatenatedCollection(pinnedItems, unpinnedItems)
    case .bottom:
      ConcatenatedCollection(unpinnedItems, pinnedItems)
    }
  }
  var pinnedItems: [HistoryItemDecorator] {
    searchQuery.isEmpty ? allPinnedItems : filteredPinnedItems
  }
  var unpinnedItems: [HistoryItemDecorator] {
    searchQuery.isEmpty ? allUnpinnedItems : filteredUnpinnedItems
  }
  var availablePins: [String] { pinManager.availablePins }

  var firstPinnedItem: HistoryItemDecorator? { pinnedItems.first }
  var firstUnpinnedItem: HistoryItemDecorator? { unpinnedItems.first }

  var searchQuery: String = "" {
    didSet(previousSearchQuery) {
      guard searchQuery != previousSearchQuery else { return }
      if searchQuery.isEmpty {
        throttler.cancel()
        searchSelectionPolicy = searchClearSelectionPolicy
        updateSearchResults()
        return
      }
      searchTask?.cancel()
      searchGeneration &+= 1
      searchSelectionPolicy = .first
      let generation = searchGeneration
      throttler.throttle { [weak self] in
        guard let self, generation == searchGeneration else { return }
        updateSearchResults()
      }
    }
  }

  var pressedShortcutItem: HistoryItemDecorator? {
    guard let event = NSApp.currentEvent else {
      return nil
    }

    let modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)

    guard HistoryItemAction(modifierFlags) != .unknown else {
      return nil
    }

    let key = Sauce.shared.key(for: Int(event.keyCode))
    return items.first { $0.shortcuts.contains(where: { $0.key == key }) }
  }

  private let search = Search()
  private enum SearchSelectionPolicy { case preserve, first, firstIfAvailable }
  @ObservationIgnored private let searchWorker = Search.Worker()
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration = 0
  @ObservationIgnored private var searchSelectionPolicy: SearchSelectionPolicy = .preserve
  @ObservationIgnored private var searchClearSelectionPolicy: SearchSelectionPolicy = .first
  private let sorter = Sorter()
  private let throttler = Throttler(minimumDelay: 0.2)
  private let pinManager = PinManager()
  private let notifyNewItem: (String, NSSound?) -> Void
  private var allPinnedItems: [HistoryItemDecorator] { pinManager.pinnedItems }
  private var allUnpinnedItems: [HistoryItemDecorator] = []
  private var filteredPinnedItems: [HistoryItemDecorator] = []
  private var filteredUnpinnedItems: [HistoryItemDecorator] = []

  @ObservationIgnored
  private(set) var sessionLog: [Int: HistoryItem] = [:]
  @ObservationIgnored
  let ocrCoordinator: HistoryOCRCoordinator

  private struct IndexedItem {
    let decorator: HistoryItemDecorator
    let contents: [HistoryItemContent]
    let fingerprint: Set<Data>
  }

  static let maximumSessionAliases = 4_096
  @ObservationIgnored private var sessionAliases: [Int] = []

  @ObservationIgnored private var duplicateIndex: [Data: Set<ObjectIdentifier>] = [:]
  @ObservationIgnored private var indexedItems: [ObjectIdentifier: IndexedItem] = [:]
  @ObservationIgnored private var dirtyIndexedItems: Set<ObjectIdentifier> = []
  @ObservationIgnored private var loadGeneration = 0
  @ObservationIgnored private var loadTask: Task<Void, Error>?
  private var unpinnedSortBy = Defaults[.sortBy]

#if DEBUG
  nonisolated static let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
#endif

  init(
    ocrCoordinator: HistoryOCRCoordinator = HistoryOCRCoordinator(),
    logger: Logger = Logger(label: "org.p0deje.Maccy"),
    notifyNewItem: @escaping (String, NSSound?) -> Void = { title, sound in
      Notifier.notify(body: title, sound: sound)
    }
  ) {
    self.ocrCoordinator = ocrCoordinator
    self.logger = logger
    self.notifyNewItem = notifyNewItem
    #if DEBUG
    guard !Self.isRunningUnitTests else { return }
    #endif

    Task {
      for await _ in Defaults.updates(.pasteByDefault, initial: false) {
        updateShortcuts()
      }
    }

    Task {
      for await _ in Defaults.updates(.sortBy, initial: false) {
        try? await load()
      }
    }

    Task {
      for await _ in Defaults.updates(.pinTo, initial: false) {
        try? await load()
      }
    }

    Task {
      for await _ in Defaults.updates(.showSpecialSymbols, initial: false) {
        updateTitlesForSpecialSymbols()
      }
    }

  }

  @MainActor
  func load(waitForTurn: @escaping @MainActor () async -> Void = {}) async throws {
    try Task.checkCancellation()
    loadGeneration &+= 1
    let generation = loadGeneration
    loadTask?.cancel()
    let task = Task {
      try checkLoad(generation: generation)
      await waitForTurn()
      try checkLoad(generation: generation)
    }
    loadTask = task
    defer {
      if generation == loadGeneration {
        loadTask = nil
      }
    }

    do {
      try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      try runLoad(generation: generation)
      await searchTask?.value
    } catch is CancellationError where generation != loadGeneration {
      try Task.checkCancellation()
    }
  }

  private func checkLoad(generation: Int) throws {
    try Task.checkCancellation()
    guard generation == loadGeneration else { throw CancellationError() }
  }

  private func runLoad(generation: Int) throws {
    try checkLoad(generation: generation)

    let context = Storage.shared.context
    let sort: [SortDescriptor<HistoryItem>] = switch Defaults[.sortBy] {
    case .firstCopiedAt: [SortDescriptor(\HistoryItem.firstCopiedAt, order: .reverse)]
    case .lastCopiedAt: [SortDescriptor(\HistoryItem.lastCopiedAt, order: .reverse)]
    case .numberOfCopies: [SortDescriptor(\HistoryItem.numberOfCopies, order: .reverse)]
    }
    let maxSize = max(0, Defaults[.size])
    var descriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin == nil }, sortBy: sort)
    descriptor.fetchLimit = max(1, maxSize)
    let unpinned = maxSize == 0 ? [] : try context.fetch(descriptor)
    let pinned = try context.fetch(FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin != nil }))
    descriptor.fetchLimit = nil
    descriptor.fetchOffset = maxSize
    let exceedingItems = try context.fetch(descriptor)
    let retainedItems = sorter.sort(pinned + unpinned)
    try checkLoad(generation: generation)
    let decorators = try retainedItems.map {
      try Task.checkCancellation()
      return HistoryItemDecorator($0)
    }
    try checkLoad(generation: generation)
    if !exceedingItems.isEmpty {
      try persistChanges(operation: "trimming history") { context in exceedingItems.forEach(context.delete) }
      exceedingItems.forEach { forget($0) }
    }
    pinManager.load(from: decorators)
    allUnpinnedItems = decorators.filter(\.isUnpinned)
    unpinnedSortBy = Defaults[.sortBy]
    rebuildDuplicateIndex(decorators)
    reconcileRows()
    if searchQuery.isEmpty {
      searchTask?.cancel()
      searchGeneration &+= 1
    } else {
      updateSearchResults()
    }
    if context.hasChanges {
      do {
        try context.save()
      } catch {
        logger.warning("Unable to save history lookup metadata")
      }
    }

    updateShortcuts()
  }

  @MainActor
  private func limitHistorySize(to maxSize: Int) {
    for row in allUnpinnedItems.dropFirst(maxSize) {
      deleteFromStorage(row.item)
      removeRow(row, pin: nil)
    }
  }

  @MainActor
  func insertIntoStorage(_ item: HistoryItem) throws {
    try Storage.shared.requireWritableStore()
    logger.info("Saving history item")
    if item.modelContext == nil {
      Storage.shared.context.insert(item)
    }
    Storage.shared.context.processPendingChanges()
    try Storage.shared.context.save()
  }

  @discardableResult
  @MainActor
  func add(
    _ item: HistoryItem, saveToStorage: Bool = true, indexImage: Bool = false, playNotificationSound: Bool = true
  ) -> HistoryItemDecorator {
    if item.modelContext == nil {
      Storage.shared.context.insert(item)
    }

    var replacedRow: HistoryItemDecorator?
    if let existingHistoryItem = findSimilarItem(item) {
      let modified = isModified(item) === existingHistoryItem
      if !modified {
        transferContents(from: existingHistoryItem, to: item)
        item.recognizedText = existingHistoryItem.recognizedText
      } else if existingHistoryItem.isHostOnly && !item.isHostOnly {
        item.contents.append(HistoryItemContent(type: Clipboard.hostOnlyType.rawValue, value: Data()))
      }
      item.firstCopiedAt = existingHistoryItem.firstCopiedAt
      item.numberOfCopies += existingHistoryItem.numberOfCopies
      item.pin = existingHistoryItem.pin
      if !existingHistoryItem.title.isEmpty, !modified || existingHistoryItem.title != existingHistoryItem.generateTitle() {
        item.title = existingHistoryItem.title
      }
      if !item.fromMaccy {
        item.application = existingHistoryItem.application
      }
      logger.info("Removing duplicate history item")
      if let existingDecorator = indexedItems[ObjectIdentifier(existingHistoryItem)]?.decorator {
        cleanup(existingDecorator)
        allUnpinnedItems.removeAll { $0 == existingDecorator }
        replacedRow = existingDecorator
      }
      deleteFromStorage(existingHistoryItem, replacingWith: item)
    } else {
      notifyNewItem(item.title, playNotificationSound ? .write : nil)
    }

    // Remove exceeding items. Do this after the item is added to avoid removing something
    // if a duplicate was found as then the size already stayed the same.
    let reservedSlots = item.pin == nil ? 1 : 0
    let existingItemLimit = max(Defaults[.size], reservedSlots) - reservedSlots
    let willTrim = allUnpinnedItems.count > existingItemLimit
    limitHistorySize(to: existingItemLimit)

    recordSessionAlias(Clipboard.shared.changeCount, item: item)

    let itemDecorator: HistoryItemDecorator
    if let pin = item.pin {
      itemDecorator = HistoryItemDecorator(item, shortcuts: KeyShortcut.create(character: pin))
      if let replacedRow {
        pinManager.replace(replacedRow, with: itemDecorator)
      } else {
        pinManager.add(itemDecorator)
      }
    } else {
      itemDecorator = HistoryItemDecorator(item)
      insertUnpinned(itemDecorator)
    }
    index(itemDecorator)
    if replacedRow != nil || willTrim {
      reconcileRows(replacing: replacedRow, with: itemDecorator)
    }

    if searchQuery.isEmpty {
      updateUnpinnedShortcuts()
    } else {
      updateSearchResults()
    }
    if saveToStorage {
      do {
        try insertIntoStorage(item)
      } catch {
        logger.error("Failed to save history")
      }
    }
    if indexImage || item.title.isEmpty {
      ocrCoordinator.enqueue(item, in: self)
    }
    return itemDecorator
  }

  @MainActor
  private func persistChanges(operation: String, _ stage: (ModelContext) throws -> Void) throws {
    let context = Storage.shared.context
    do {
      try Storage.shared.requireWritableStore()
      if context.hasChanges { try context.save() }
      do {
        try context.transaction {
          try stage(context)
          try context.save()
        }
      } catch {
        context.rollback()
        throw error
      }
    } catch {
      logger.error("Failed while \(operation)")
      throw error
    }
  }

  @MainActor
  @discardableResult
  func clear(includingPinned: Bool = false) -> Bool {
    do {
      try clearPersisted(includingPinned: includingPinned)
      return true
    } catch {
      return false
    }
  }

  @MainActor
  func clearAll() {
    clear(includingPinned: true)
  }

  @MainActor
  func clearPersisted(includingPinned: Bool) throws {
    let removed = includingPinned ? allPinnedItems + allUnpinnedItems : allUnpinnedItems
    let removedAliases = sessionLog.compactMap { includingPinned || $0.value.pin == nil ? $0.key : nil }
    let orphaned = FetchDescriptor<HistoryItemContent>(predicate: #Predicate { $0.item == nil })
    let descriptor = includingPinned ? FetchDescriptor<HistoryItem>()
      : FetchDescriptor(predicate: #Predicate<HistoryItem> { $0.pin == nil })
    try persistChanges(operation: includingPinned ? "clearing all history" : "clearing history") { context in
      for orphan in try context.fetch(orphaned) { context.delete(orphan) }
      for item in try context.fetch(descriptor) { context.delete(item) }
    }
    throttler.cancel()
    searchTask?.cancel()
    searchGeneration &+= 1
    searchSelectionPolicy = .preserve

    for row in removed {
      ocrCoordinator.cancel(row.item)
      unindex(row.item)
      cleanup(row)
    }
    for key in removedAliases { sessionLog.removeValue(forKey: key) }
    sessionAliases.removeAll { sessionLog[$0] == nil }
    allUnpinnedItems.removeAll()
    filteredUnpinnedItems.removeAll()
    if includingPinned {
      pinManager.removeAll()
      filteredPinnedItems.removeAll()
    }
    interruptPasteStack()
    if self === Self.shared { AppState.shared.navigator.select() }
    Clipboard.shared.clear()
    AppState.shared.popup.close()
  }

  @MainActor
  func delete(_ item: HistoryItemDecorator?) {
    guard let item else { return }
    do { try deletePersisted([item]) } catch { reportDeleteFailure() }
  }

  func reportDeleteFailure() {
    let alert = NSAlert()
    alert.messageText = NSLocalizedString("history_delete_failed", comment: "")
    alert.runFocusedModal()
  }

  func deletePersisted(_ rows: [HistoryItemDecorator]) throws {
    guard rows.allSatisfy(isCurrent) else { throw EditError.missingItem }
    let removed = rows.map { ($0, $0.item.pin) }
    try persistChanges(operation: "deleting a history item") { context in rows.forEach { context.delete($0.item) } }
    for (row, pin) in removed {
      forget(row.item)
      removeRow(row, pin: pin)
    }
    if let stack = pasteStack, rows.contains(where: stack.items.contains) { interruptPasteStack() }
    if self === Self.shared && rows.contains(where: AppState.shared.navigator.selection.items.contains) {
      AppState.shared.navigator.select()
    }
    updateUnpinnedShortcuts()
  }

  private func removeRow(_ item: HistoryItemDecorator, pin: String?) {
    cleanup(item)
    pinManager.remove(item, pin: pin)
    allUnpinnedItems.removeAll { $0 == item }
    filteredPinnedItems.removeAll { $0 == item }
    filteredUnpinnedItems.removeAll { $0 == item }
  }

  private func isCurrent(_ row: HistoryItemDecorator) -> Bool {
    indexedItems[ObjectIdentifier(row.item)]?.decorator === row && !row.item.isDeleted && row.item.modelContext != nil
  }

  private func reconcileRows(replacing old: HistoryItemDecorator? = nil, with new: HistoryItemDecorator? = nil) {
    func resolve(_ row: HistoryItemDecorator) -> HistoryItemDecorator? {
      if row === old { return new }
      return indexedItems[ObjectIdentifier(row.item)]?.decorator
    }
    if searchQuery.isEmpty {
      filteredPinnedItems.removeAll()
      filteredUnpinnedItems.removeAll()
    } else {
      filteredPinnedItems = filteredPinnedItems.compactMap(resolve)
      filteredUnpinnedItems = filteredUnpinnedItems.compactMap(resolve)
    }
    if self === Self.shared { AppState.shared.navigator.reconcileSelection(resolve) }
    if let stack = pasteStack {
      let current = stack.items.compactMap(resolve)
      if current.count != stack.items.count { interruptPasteStack() }
      else if current != stack.items { stack.items = current }
    }
  }

  @MainActor
  private func transferContents(from existingItem: HistoryItem, to newItem: HistoryItem) {
    deleteContents(of: newItem)
    newItem.contents = existingItem.contents
    existingItem.contents = []
  }

  @MainActor
  private func deleteFromStorage(_ item: HistoryItem, replacingWith replacement: HistoryItem? = nil) {
    forget(item, replacingWith: replacement)
    deleteContents(of: item)
    Storage.shared.context.delete(item)
  }

  private func forget(_ item: HistoryItem, replacingWith replacement: HistoryItem? = nil) {
    unindex(item)
    if let replacement {
      ocrCoordinator.replace(item, with: replacement, in: self)
    } else {
      ocrCoordinator.cancel(item)
    }
    updateSessionLog(removing: { $0 === item }, replacingWith: replacement)
  }

  private func updateSessionLog(
    removing predicate: (HistoryItem) -> Bool,
    replacingWith replacement: HistoryItem? = nil
  ) {
    let changeCounts = sessionLog.filter { predicate($0.value) }.map(\.key)
    for changeCount in changeCounts {
      sessionLog[changeCount] = replacement
    }
    if replacement == nil { sessionAliases.removeAll { sessionLog[$0] == nil } }
  }

  func recordSessionAlias(_ changeCount: Int, item: HistoryItem) {
    if sessionLog[changeCount] == nil { sessionAliases.append(changeCount) }
    sessionLog[changeCount] = item
    if sessionAliases.count > Self.maximumSessionAliases {
      let excess = sessionAliases.count - Self.maximumSessionAliases
      for key in sessionAliases.prefix(excess) { sessionLog.removeValue(forKey: key) }
      sessionAliases.removeFirst(excess)
    }
  }

  @MainActor
  private func deleteContents(of item: HistoryItem) {
    item.contents.forEach(Storage.shared.context.delete)
  }

  @MainActor
  private func cleanup(_ item: HistoryItemDecorator) {
    item.cleanupImages()
  }

  @MainActor
  func select(_ item: HistoryItemDecorator?, flags modifierFlags: NSEvent.ModifierFlags) {
    guard let item, isCurrent(item) else {
      return
    }

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
      if Defaults[.pasteByDefault] {
        Clipboard.shared.paste()
      }
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .paste:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
        Clipboard.shared.paste()
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item, removeFormatting: true)
        Clipboard.shared.paste()
      case .unknown:
        return
      }
    }

    Task {
      searchQuery = ""
    }
  }

  @MainActor
  func startPasteStack(selection: inout Selection<HistoryItemDecorator>, flags modifierFlags: NSEvent.ModifierFlags) {
    guard AppState.shared.multiSelectionEnabled else { return }
    guard let item = selection.first, selection.items.allSatisfy(isCurrent) else { return }
    PasteStack.initializeIfNeeded()

    let stack = PasteStack(items: selection.items, modifierFlags: modifierFlags)
    pasteStack = stack

    logger.info("Initialising PasteStack with \(stack.items.count) items")

    if modifierFlags.isEmpty {
      AppState.shared.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .paste:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item)
      case .pasteWithoutFormatting:
        AppState.shared.popup.close()
        Clipboard.shared.copy(item.item, removeFormatting: true)
        Clipboard.shared.paste()
      case .unknown:
        return
      }
    }

    Task {
      searchQuery = ""
    }
  }

  func handlePasteStack() {
    guard let stack = pasteStack else {
      return
    }

    guard !stack.items.isEmpty else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    stack.items.removeFirst()

    guard let item = stack.items.first else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.info("Copying from PasteStack. \(stack.items.count) items remaining.")

    Task {
      guard self.pasteStack === stack, stack.items.first === item, isCurrent(item) else { return }
      if stack.modifierFlags.isEmpty {
        Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
      } else {
        switch HistoryItemAction(stack.modifierFlags) {
        case .copy:
          Clipboard.shared.copy(item.item)
        case .paste:
          Clipboard.shared.copy(item.item)
        case .pasteWithoutFormatting:
          Clipboard.shared.copy(item.item, removeFormatting: true)
        case .unknown:
          return
        }
      }
    }
  }

  func interruptPasteStack() {
    guard pasteStack != nil else {
      return
    }
    logger.info("Interrupting PasteStack")
    pasteStack = nil
  }

  @MainActor
  func togglePin(_ item: HistoryItemDecorator?) {
    guard let item, isCurrent(item) else { return }

    let wasPinned = item.isPinned
    pinManager.toggle(item)
    guard item.isPinned != wasPinned else { return }

    if wasPinned {
      insertUnpinned(item)
    } else {
      allUnpinnedItems.removeAll { $0 == item }
    }

    let previousPolicy = searchClearSelectionPolicy
    searchClearSelectionPolicy = .preserve
    defer { searchClearSelectionPolicy = previousPolicy }
    searchQuery = ""
    updateUnpinnedShortcuts()
    if item.isUnpinned {
      AppState.shared.navigator.scroll(to: item.id)
    }
  }

  @MainActor
  func movePin(from source: IndexSet, to destination: Int) {
    guard searchQuery.isEmpty else { return }
    pinManager.move(from: source, to: destination)
  }

  private enum EditError: Error { case missingItem, invalidPin, invalidContent }

  @MainActor
  func edit(_ row: HistoryItemDecorator, title: String, text: String? = nil, pin: String? = nil) throws {
    let item = row.item
    guard isCurrent(row), item.modelContext === Storage.shared.context else { throw EditError.missingItem }
    let oldPin = item.pin
    if let pin, pin != oldPin, !availablePins.contains(pin) { throw EditError.invalidPin }
    if text != nil {
      guard !row.hasImage, !row.hasFileURLs, row.hasPlainText || row.hasRichText,
            !row.previewText.isTruncated else { throw EditError.invalidContent }
    }

    let automaticTitle = text != nil && title == item.title && item.title == item.generateTitle()
    let canEditTitle = !row.hasImage
    try persistChanges(operation: "editing a history item") { context in
      if let text {
        let discarded = item.contents.filter { $0.type != Clipboard.hostOnlyType.rawValue }
        let plain = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8))
        item.contents = item.contents.filter { $0.type == Clipboard.hostOnlyType.rawValue } + [plain]
        discarded.forEach(context.delete)
        item.recognizedText = nil
      }
      if canEditTitle {
        item.title = automaticTitle ? item.generateTitle() : title.removingScalarsUnsafeForTitleLayout()
      }
      if let pin { item.pin = pin }
    }

    if pin != nil, oldPin != item.pin {
      pinManager.didUpdatePin(of: row, from: oldPin)
      if oldPin == nil { allUnpinnedItems.removeAll { $0 == row } }
      updateShortcuts()
    }
    if text != nil { index(row) }
    if text != nil || row.title != item.title {
      row.title = item.title
      row.attributedTitle = nil
      row.invalidateTextPreview()
    }
    if !searchQuery.isEmpty { updateSearchResults() }
  }

  @MainActor
  private func findSimilarItem(_ item: HistoryItem) -> HistoryItem? {
    refreshDuplicateIndex()
    let fingerprint = item.comparableContentFingerprint
    var identities: Set<ObjectIdentifier>
    if fingerprint.isEmpty {
      identities = Set(indexedItems.keys)
    } else {
      let buckets = fingerprint.map { duplicateIndex[$0] ?? [] }.sorted { $0.count < $1.count }
      identities = buckets[0]
      for bucket in buckets.dropFirst() {
        identities.formIntersection(bucket)
        if identities.isEmpty { break }
      }
    }
    let candidates = identities.compactMap { indexedItems[$0]?.decorator.item }
      .filter { $0 != item && $0.supersedes(item) }
    if candidates.count == 1 {
      return candidates[0]
    }
    if candidates.count > 1 {
      let matches = Set(candidates.map(ObjectIdentifier.init))
      return firstStoredItem(where: { matches.contains(ObjectIdentifier($0.item)) })?.item
    }

    return isModified(item)
  }

  private func index(_ decorator: HistoryItemDecorator) {
    let identity = ObjectIdentifier(decorator.item)
    unindex(decorator.item)
    let contents = decorator.item.contents
    let fingerprint = withObservationTracking {
      for content in contents {
        _ = content.type
        _ = content.value
        _ = content.fingerprintDigest
      }
      return decorator.item.comparableContentFingerprint
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        _ = self?.dirtyIndexedItems.insert(identity)
      }
    }
    indexedItems[identity] = IndexedItem(decorator: decorator, contents: contents, fingerprint: fingerprint)
    for content in fingerprint {
      duplicateIndex[content, default: []].insert(identity)
    }
  }

  private func unindex(_ item: HistoryItem) {
    let identity = ObjectIdentifier(item)
    dirtyIndexedItems.remove(identity)
    guard let indexed = indexedItems.removeValue(forKey: identity) else { return }
    for content in indexed.fingerprint {
      duplicateIndex[content]?.remove(identity)
      if duplicateIndex[content]?.isEmpty == true {
        duplicateIndex.removeValue(forKey: content)
      }
    }
  }

  private func refreshDuplicateIndex() {
    let dirty = dirtyIndexedItems
    dirtyIndexedItems.removeAll()
    for identity in dirty {
      if let decorator = indexedItems[identity]?.decorator {
        index(decorator)
      }
    }
  }

  private func rebuildDuplicateIndex(_ decorators: [HistoryItemDecorator]) {
    duplicateIndex.removeAll()
    indexedItems.removeAll()
    dirtyIndexedItems.removeAll()
    decorators.forEach(index)
  }

  private func isModified(_ item: HistoryItem) -> HistoryItem? {
    guard let modified = item.modified, let previous = sessionLog[modified], previous !== item else { return nil }
    return previous
  }

  private func updateSearchResults(selection: SearchSelectionPolicy = .preserve) {
    searchTask?.cancel()
    searchGeneration &+= 1
    if selection == .first || (selection == .firstIfAvailable && searchSelectionPolicy == .preserve) {
      searchSelectionPolicy = selection
    }
    let generation = searchGeneration
    let query = searchQuery
    guard !query.isEmpty else {
      filteredPinnedItems.removeAll()
      filteredUnpinnedItems.removeAll()
      for row in items { row.highlight("", []) }
      updateUnpinnedShortcuts()
      if searchSelectionPolicy == .first, self === Self.shared {
        AppState.shared.navigator.select(item: firstUnpinnedItem)
      }
      searchSelectionPolicy = .preserve
      return
    }
    let pinned = allPinnedItems
    let unpinned = allUnpinnedItems
    let pinnedSnapshots = search.snapshots(pinned, query: query)
    let unpinnedSnapshots = search.snapshots(unpinned, query: query)
    let mode = Defaults[.searchMode]
    let worker = searchWorker
    searchTask = Task { [weak self] in
      let matches = await worker.search(string: query, pinned: pinnedSnapshots, unpinned: unpinnedSnapshots, mode: mode)
      guard !Task.isCancelled, let self, generation == searchGeneration, query == searchQuery else { return }
      let pinnedIDs = Set(pinned.map(\.id))
      let rows = Dictionary(uniqueKeysWithValues: (allPinnedItems + allUnpinnedItems).map { ($0.id, $0) })
      let results = matches.compactMap { match -> Search.SearchResult? in
        guard let row = rows[match.object.id], row.title == match.object.title else { return nil }
        return Search.SearchResult(score: match.score, object: row, ranges: match.ranges)
      }
      filteredPinnedItems = filteredItems(from: results.filter { pinnedIDs.contains($0.object.id) })
      filteredUnpinnedItems = filteredItems(from: results.filter { !pinnedIDs.contains($0.object.id) })
      updateUnpinnedShortcuts()
      if self === Self.shared {
        let navigator = AppState.shared.navigator
        if searchSelectionPolicy == .first || (searchSelectionPolicy == .firstIfAvailable && !items.isEmpty) {
          navigator.highlightFirst()
        } else if !navigator.selection.isEmpty {
          let matched = Set(results.map(\.object.id))
          navigator.reconcileSelection { matched.contains($0.id) ? $0 : nil }
        }
      }
      searchSelectionPolicy = .preserve
      searchTask = nil
    }
  }

  private func filteredItems(from results: [Search.SearchResult]) -> [HistoryItemDecorator] {
    results.map { result in
      let item = result.object
      item.highlight(searchQuery, result.ranges)

      return item
    }
  }

  private func firstStoredItem(
    where predicate: (HistoryItemDecorator) -> Bool
  ) -> HistoryItemDecorator? {
    allPinnedItems.first(where: predicate) ?? allUnpinnedItems.first(where: predicate)
  }

  private func insertUnpinned(_ item: HistoryItemDecorator) {
    let by = Defaults[.sortBy]
    if unpinnedSortBy != by {
      allUnpinnedItems.sort { sorter.precedes($0.item, $1.item, by: by) }
      unpinnedSortBy = by
    }
    var lower = 0
    var upper = allUnpinnedItems.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if sorter.precedes(item.item, allUnpinnedItems[middle].item, by: by) {
        upper = middle
      } else {
        lower = middle + 1
      }
    }
    allUnpinnedItems.insert(item, at: lower)
  }

  private func updateShortcuts() {
    for item in pinManager.pinnedItems {
      if let pin = item.item.pin {
        item.shortcuts = KeyShortcut.create(character: pin)
      }
    }

    updateUnpinnedShortcuts()
  }

  @MainActor
  func updateTitlesForSpecialSymbols() {
    let showSymbols = Defaults[.showSpecialSymbols]
    for row in allPinnedItems + allUnpinnedItems {
      let item = row.item
      if let input = item.textRecognitionInput {
        guard input.data == nil else { continue }
        ocrCoordinator.enqueue(item, in: self)
      } else if item.title != item.generateTitle(showSpecialSymbols: !showSymbols) {
        continue
      }
      let title = item.generateTitle(showSpecialSymbols: showSymbols)
      if item.title != title { updateTitle(item: row, title: title) }
    }
    if !searchQuery.isEmpty { updateSearchResults() }
  }

  @MainActor
  private func updateTitle(item: HistoryItemDecorator, title: String) {
    item.title = title
    item.attributedTitle = nil
    item.item.title = title
  }

  func applyRecognizedText(_ text: String, to item: HistoryItem) {
    guard !item.isDeleted, let context = item.modelContext, item.textRecognitionInput != nil,
          let decorator = firstStoredItem(where: { $0.item === item }) else { return }
    item.recognizedText = text
    if item.title.isEmpty {
      updateTitle(item: decorator, title: text.removingScalarsUnsafeForTitleLayout())
    }
    if !searchQuery.isEmpty {
      let hadResults = !items.isEmpty
      updateSearchResults(selection: hadResults ? .preserve : .firstIfAvailable)
    }
    do {
      try context.save()
    } catch {
      logger.error("Failed to save recognized image text")
    }
  }

  func waitForSearch() async {
    await searchTask?.value
  }

  private func updateUnpinnedShortcuts() {
    var index = 1
    for item in unpinnedItems {
      if item.isVisible && index <= 9 {
        item.shortcuts = KeyShortcut.create(character: String(index))
        index += 1
      } else if !item.shortcuts.isEmpty {
        item.shortcuts = []
      }
    }
  }
}
