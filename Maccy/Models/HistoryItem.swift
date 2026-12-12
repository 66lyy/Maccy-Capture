import AppKit
import CryptoKit
import Defaults
import libxml2
import Sauce
import SwiftData

@Model
class HistoryItem {
  @MainActor
  static var supportedPins: Set<String> {
    // "a" reserved for select all
    // "q" reserved for quit
    // "v" reserved for paste
    // "w" reserved for close window
    // "z" reserved for undo/redo
    // "," reserved for preferences
    // "`" reserved for cycling through windows
    var keys = Set([
      "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l",
      "m", "n", "o", "p", "r", "s", "t", "u", "x", "y",
      "[", "]", ";", "'", ".", "/", "-", "=", "\\"
    ])

    if let deleteKey = KeyChord.deleteKey,
       let character = Sauce.shared.character(for: Int(deleteKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    if let pinKey = KeyChord.pinKey,
       let character = Sauce.shared.character(for: Int(pinKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }
    if let previewKey = KeyChord.previewKey,
       let character = Sauce.shared.character(for: Int(previewKey.QWERTYKeyCode), modifiers: .cocoa([])) {
      keys.remove(character)
    }

    return keys
  }

  // Letters first, then symbols.
  static func sortedPins(_ pins: some Sequence<String>) -> [String] {
    pins.sorted { lhs, rhs in
      let lhsIsLetter = lhs.first?.isLetter ?? false
      let rhsIsLetter = rhs.first?.isLetter ?? false
      return lhsIsLetter == rhsIsLetter ? lhs < rhs : lhsIsLetter
    }
  }

  @MainActor
  static var availablePins: [String] {
    History.shared.availablePins
  }

  @MainActor
  static func availablePins(in items: [HistoryItem]) -> [String] {
    let assignedPins = Set(items.compactMap(\.pin))
    return Array(supportedPins.subtracting(assignedPins))
  }

  @MainActor
  static var randomAvailablePin: String { availablePins.randomElement() ?? "" }

  private static let transientTypes: [String] = [
    NSPasteboard.PasteboardType.modified.rawValue,
    NSPasteboard.PasteboardType.fromMaccy.rawValue,
    NSPasteboard.PasteboardType.linkPresentationMetadata.rawValue,
    NSPasteboard.PasteboardType.customWebKitPasteboardData.rawValue,
    NSPasteboard.PasteboardType.source.rawValue,
    NSPasteboard.PasteboardType.customChromiumWebData.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceUrl.rawValue,
    NSPasteboard.PasteboardType.chromiumSourceToken.rawValue,
    NSPasteboard.PasteboardType.notesRichText.rawValue
  ]
  private static let imageTypes: [NSPasteboard.PasteboardType] = StorageType.images.types

  var application: String?
  var firstCopiedAt: Date = Date.now
  var lastCopiedAt: Date = Date.now
  var numberOfCopies: Int = 1
  var pin: String?
  var title = ""
  var recognizedText: String?

  @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
  var contents: [HistoryItemContent] = []

  init(contents: [HistoryItemContent] = []) {
    self.firstCopiedAt = firstCopiedAt
    self.lastCopiedAt = lastCopiedAt
    self.contents = contents
  }

  func supersedes(_ item: HistoryItem) -> Bool {
    return item.contents
      .filter { content in
        !Self.transientTypes.contains(content.type)
      }
      .allSatisfy { content in
        contents.contains(where: { $0.type == content.type && $0.value == content.value })
      }
  }

  var comparableContentFingerprint: Set<Data> {
    Set(contents.filter { !Self.transientTypes.contains($0.type) }.map(\.fingerprint))
  }

  @MainActor
  func generateTitle(showSpecialSymbols: Bool = Defaults[.showSpecialSymbols]) -> String {
    guard textRecognitionInput == nil else {
      return recognizedText?.removingScalarsUnsafeForTitleLayout() ?? ""
    }

    // 1k characters is trade-off for performance
    var title = previewableText
      .shortened(to: 1_000)
      .removingScalarsUnsafeForTitleLayout()

    if showSpecialSymbols {
      if let range = title.range(of: "^ +", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      if let range = title.range(of: " +$", options: .regularExpression) {
        title = title.replacingOccurrences(of: " ", with: "·", range: range)
      }
      title = title
        .replacingOccurrences(of: "\n", with: "⏎")
        .replacingOccurrences(of: "\t", with: "⇥")
    } else {
      title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return title
  }

  var previewableText: String {
    if !fileURLs.isEmpty {
      fileURLs
        .compactMap { $0.absoluteString.removingPercentEncoding }
        .joined(separator: "\n")
    } else if let text = text, !text.isEmpty {
      text
    } else if let rtf = rtf, !rtf.string.isEmpty {
      rtf.string
    } else if let text = htmlData.map(ClipboardHTML.text), !text.isEmpty {
      text
    } else {
      text ?? title
    }
  }

  var fileURLs: [URL] {
    guard !universalClipboardText else {
      return []
    }

    return allContentData([.fileURL])
      .compactMap(URL.init(localClipboardData:))
  }

  var htmlData: Data? { contentData([.html]) }

  var imageData: Data? {
    var data: Data?
    data = contentData(Self.imageTypes)
    if data == nil, universalClipboardImage, let url = fileURLs.first {
      data = url.localClipboardFileData()
    }

    return data
  }

  var image: NSImage? {
    guard let data = imageData else {
      return nil
    }

    return NSImage(data: data)
  }

  var rtfData: Data? { contentData([.rtf]) }
  var rtf: NSAttributedString? {
    guard let data = rtfData else {
      return nil
    }

    return NSAttributedString(rtf: data, documentAttributes: nil)
  }

  var text: String? {
    guard let data = contentData([.string]) else {
      return nil
    }

    return String(data: data, encoding: .utf8)
  }

  var modified: Int? {
    guard let data = contentData([.modified]),
          let modified = String(data: data, encoding: .utf8) else {
      return nil
    }

    return Int(modified)
  }

  var fromMaccy: Bool { contentData([.fromMaccy]) != nil }
  @MainActor var isHostOnly: Bool { contents.contains { $0.type == Clipboard.hostOnlyType.rawValue } }
  var universalClipboard: Bool { contentData([.universalClipboard]) != nil }

  private var universalClipboardImage: Bool { universalClipboard && fileURLs.first?.pathExtension == "jpeg" }
  private var universalClipboardText: Bool {
    universalClipboard && contentData([.html, .tiff, .png, .jpeg, .rtf, .string, .heic]) != nil
  }

  private func contentData(_ types: [NSPasteboard.PasteboardType]) -> Data? {
    let content = contents.first(where: { content in
      return types.contains(NSPasteboard.PasteboardType(content.type))
    })

    return content?.value
  }

  private func allContentData(_ types: [NSPasteboard.PasteboardType]) -> [Data] {
    return contents
      .filter { types.contains(NSPasteboard.PasteboardType($0.type)) }
      .compactMap { $0.value }
  }

  @MainActor
  var textRecognitionInput: HistoryOCRCoordinator.Input? {
    let data = contentData(Self.imageTypes)
    let fileURL = universalClipboardImage ? fileURLs.first : nil
    guard data != nil || fileURL != nil else { return nil }
    return HistoryOCRCoordinator.Input(data: data, fileURL: fileURL)
  }

}

nonisolated extension URL {
  init?(localClipboardData: Data) {
    self.init(dataRepresentation: localClipboardData, relativeTo: nil, isAbsolute: true)
    guard isLocalClipboardFile else { return nil }
  }

  var isLocalClipboardFile: Bool {
    isFileURL && (host?.isEmpty != false || host?.lowercased() == "localhost") && path.hasPrefix("/")
  }

  func localClipboardFileData() -> Data? {
    guard isLocalClipboardFile else { return nil }
    return try? Data(contentsOf: self)
  }
}

nonisolated enum ClipboardHTML {
  private static let blocks: Set<String> = ["p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote"]

  static func text(_ data: Data) -> String {
    guard !data.isEmpty, let length = Int32(exactly: data.count) else { return "" }
    let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
    let utf8 = String(data: data, encoding: .utf8) != nil
    let document = data.withUnsafeBytes { bytes in
      htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, length, nil, utf8 ? "UTF-8" : nil, Int32(options))
    }
    guard let document else { return "" }
    defer { xmlFreeDoc(document) }
    var result = ""
    func visit(_ first: xmlNodePtr?) {
      var current = first
      while let node = current?.pointee {
        current = node.next
        if node.type == XML_TEXT_NODE, let content = node.content {
          result += String(cString: content)
        } else if node.type == XML_ELEMENT_NODE, let name = node.name {
          let tag = String(cString: name)
          if ["head", "script", "style", "template"].contains(tag) { continue }
          let block = blocks.contains(tag)
          if block && !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
          if tag == "br" { result += "\n" }
          visit(node.children)
          if block && !result.hasSuffix("\n") { result += "\n" }
        }
      }
    }
    visit(xmlDocGetRootElement(document))
    return result.trimmingCharacters(in: .newlines)
  }
}

@MainActor
final class HistoryOCRCoordinator {
  typealias Recognizer = @Sendable (Data?, URL?) throws -> String?
  typealias CancellableRecognizer = @Sendable (Data?, URL?, TextRecognition.Cancellation) throws -> String?

  struct Input: Sendable {
    let data: Data?
    let fileURL: URL?

    var key: String {
      if let data {
        return "data:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      }
      return "url:" + (fileURL?.absoluteString ?? "")
    }
  }

  private struct Job {
    let id = UUID()
    let key: String
    let input: Input
    let cancellation = TextRecognition.Cancellation()
  }

  @MainActor
  private final class Target {
    weak var item: HistoryItem?
    weak var history: History?
    let generation: UUID

    init(item: HistoryItem, history: History, generation: UUID) {
      self.item = item
      self.history = history
      self.generation = generation
    }
  }

  private let maximumPending: Int
  private let recognize: CancellableRecognizer
  private var active: Job?
  private var pending: [Job] = []
  private var targets: [ObjectIdentifier: Target] = [:]

  var pendingCount: Int { pending.count }
  var isRunning: Bool { active != nil }

  init(maximumPending: Int = 3, cancellableRecognize: @escaping CancellableRecognizer = {
    try TextRecognition.performClipboardRecognition(imageData: $0, fileURL: $1, cancellation: $2)
  }) {
    precondition(maximumPending > 0)
    self.maximumPending = maximumPending
    self.recognize = cancellableRecognize
  }

  convenience init(maximumPending: Int = 3, recognize: @escaping Recognizer) {
    self.init(maximumPending: maximumPending, cancellableRecognize: { data, url, cancellation in
      try cancellation.checkCancellation()
      let text = try recognize(data, url)
      try cancellation.checkCancellation()
      return text
    })
  }

  func enqueue(_ item: HistoryItem, in history: History) {
    guard item.recognizedText == nil, let input = item.textRecognitionInput else {
      cancel(item)
      return
    }
    let key = input.key
    let job: Job
    if let existing = ([active].compactMap { $0 } + pending).first(where: {
      $0.key == key && !$0.cancellation.isCancelled
    }) {
      job = existing
    } else {
      job = Job(key: key, input: input)
      if pending.count == maximumPending {
        let dropped = pending.removeFirst()
        targets = targets.filter { $0.value.generation != dropped.id }
      }
      pending.append(job)
    }
    targets[ObjectIdentifier(item)] = Target(item: item, history: history, generation: job.id)
    prunePending()
    startNext()
  }

  func replace(_ item: HistoryItem, with replacement: HistoryItem, in history: History) {
    if targets[ObjectIdentifier(item)] != nil {
      enqueue(replacement, in: history)
    }
    cancel(item)
  }

  func cancel(_ item: HistoryItem) {
    targets.removeValue(forKey: ObjectIdentifier(item))
    prunePending()
  }

  func cancelAll() {
    targets.removeAll()
    pending.removeAll()
    active?.cancellation.cancel()
  }

  private func prunePending() {
    targets = targets.filter { $0.value.item != nil && $0.value.history != nil }
    let generations = Set(targets.values.map(\.generation))
    pending.removeAll { !generations.contains($0.id) }
    if let active, !generations.contains(active.id) { active.cancellation.cancel() }
  }

  private func startNext() {
    guard active == nil, !pending.isEmpty else { return }
    let job = pending.removeFirst()
    active = job
    let input = job.input
    let generation = job.id
    let recognize = recognize
    let cancellation = job.cancellation
    TextRecognition.clipboardQueue.async { [weak self] in
      let result = Result { try autoreleasepool { try recognize(input.data, input.fileURL, cancellation) } }
      Task { @MainActor [weak self] in
        self?.finish(generation, result: result)
      }
    }
  }

  private func finish(_ generation: UUID, result: Result<String?, any Error>) {
    guard active?.id == generation else { return }
    active = nil
    let completed = targets.filter { $0.value.generation == generation }
    for (identity, target) in completed {
      guard targets[identity]?.generation == generation else { continue }
      targets.removeValue(forKey: identity)
      if case .success(let text?) = result, !text.isEmpty,
         let item = target.item, let history = target.history {
        history.applyRecognizedText(text, to: item)
      }
    }
    prunePending()
    startNext()
  }
}
