import AppKit
import Defaults
import Fuse

class Search {
  nonisolated enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable, Sendable {
    case exact
    case fuzzy
    case regexp
    case mixed

    var id: Self { self }

    var description: String {
      switch self {
      case .exact:
        return NSLocalizedString("Exact", tableName: "GeneralSettings", comment: "")
      case .fuzzy:
        return NSLocalizedString("Fuzzy", tableName: "GeneralSettings", comment: "")
      case .regexp:
        return NSLocalizedString("Regex", tableName: "GeneralSettings", comment: "")
      case .mixed:
        return NSLocalizedString("Mixed", tableName: "GeneralSettings", comment: "")
      }
    }
  }

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  typealias Searchable = HistoryItemDecorator

  nonisolated enum Tag: String, CaseIterable, Sendable {
    case image
    case code

    private static let codePattern = [
      #"^\s*(?:func|def|function|fn)\s+\w+\s*\("#,
      #"^\s*(?:const|let|var|val)\s+\w+[^\n=]*="#,
      #"^\s*(?:class|struct|enum)\s+\w+[^\n]*[{:]"#,
      #"^\s*#include\s*[<"]"#,
      #"^\s*<(?:\?xml|!DOCTYPE|html\b)"#,
      #"^\s*select\b[^\n]+\bfrom\b"#
    ].joined(separator: "|")

    @MainActor func matches(_ item: Searchable) -> Bool {
      switch self {
      case .image:
        return item.item.textRecognitionInput != nil
      case .code:
        guard let text = item.item.text else { return false }
        return Self.looksLikeCode(text)
      }
    }

    static func looksLikeCode(_ text: String) -> Bool {
      let sample = String(text.prefix(4096)).trimmingCharacters(in: .whitespacesAndNewlines)
      if sample.hasPrefix("```") || sample.hasPrefix("#!") { return true }
      if JSONFormatter.isCandidate(text),
         (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return true }
      return sample.range(
        of: "(?im)" + codePattern,
        options: .regularExpression
      ) != nil
    }
  }

  nonisolated struct Query: Sendable {
    let tag: Tag?
    let text: String

    init(_ query: String) {
      if let token = query.split(maxSplits: 1, whereSeparator: \.isWhitespace).first,
         token.first == "#", let filter = Tag(rawValue: token.dropFirst().lowercased()) {
        tag = filter
        text = String(query[token.endIndex...].drop(while: \.isWhitespace))
      } else {
        tag = nil
        text = query
      }
    }

    var cyclingTag: String {
      let tags = Tag.allCases
      let nextIndex = tag.flatMap { tags.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
      guard nextIndex < tags.count else { return text }
      return "#\(tags[nextIndex].rawValue) \(text)"
    }
  }

  nonisolated struct Snapshot: Sendable {
    let id: UUID
    let title: String
    let recognizedText: String?
    let textData: Data?
    let isImage: Bool
    var fingerprint: Data? = nil
  }

  nonisolated struct Match: Sendable {
    var score: Double?
    let object: Snapshot
    var ranges: [Range<String.Index>] = []
  }

  func snapshots(_ items: [Searchable], query: String) -> [Snapshot] {
    let tag = Query(query).tag
    return items.map {
      let content = tag == .code ? $0.item.contents.first { $0.type == NSPasteboard.PasteboardType.string.rawValue } : nil
      return Snapshot(id: $0.id, title: $0.title, recognizedText: $0.item.recognizedText,
                      textData: content?.value, isImage: tag == .image && $0.item.textRecognitionInput != nil,
                      fingerprint: content?.fingerprint)
    }
  }

  actor Worker {
    private let engine = Engine()
    private let pinnedEngine = Engine()

    func search(string: String, within: [Snapshot], mode: Mode) -> [Match] {
      guard !Task.isCancelled else { return [] }
      return engine.search(string: string, within: within, mode: mode)
    }

    func search(string: String, pinned: [Snapshot], unpinned: [Snapshot], mode: Mode) -> [Match] {
      guard !Task.isCancelled else { return [] }
      let pinnedMatches = pinnedEngine.search(string: string, within: pinned, mode: mode)
      let unpinnedMatches = engine.search(string: string, within: unpinned, mode: mode)
      return pinnedMatches + unpinnedMatches
    }
  }

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    let rows = Dictionary(uniqueKeysWithValues: within.map { ($0.id, $0) })
    return Engine().search(string: string, within: snapshots(within, query: string), mode: Defaults[.searchMode])
      .compactMap { match in
        rows[match.object.id].map { SearchResult(score: match.score, object: $0, ranges: match.ranges) }
      }
  }

  nonisolated final class Engine {
    private let fuse = Fuse(threshold: 0.7, isCaseSensitive: true)
    private let fuzzySearchLimit = 5_000
    private struct Classification { let fingerprint: Data?; let isCode: Bool }
    private var classifications: [UUID: Classification] = [:]
    private var deadline = ContinuousClock.now

    func search(string: String, within: [Snapshot], mode: Mode) -> [Match] {
      guard !Task.isCancelled else { return [] }
      let ids = Set(within.map(\.id))
      classifications = classifications.filter { ids.contains($0.key) }
      let query = Query(string)
      let string = query.text
      let within = query.tag.map { tag in
        within.filter { item in
          guard !Task.isCancelled else { return false }
          if tag == .image { return item.isImage }
          if let fingerprint = item.fingerprint, let cached = classifications[item.id],
             cached.fingerprint == fingerprint {
            return cached.isCode
          }
          let isCode = item.textData.flatMap { String(data: $0, encoding: .utf8) }.map(Tag.looksLikeCode) ?? false
          if item.fingerprint != nil {
            classifications[item.id] = Classification(fingerprint: item.fingerprint, isCode: isCode)
          }
          return isCode
        }
      } ?? within
      guard !Task.isCancelled else { return [] }
      guard !string.isEmpty else {
        return within.map { Match(object: $0) }
      }

      switch mode {
      case .mixed:
        return mixedSearch(string: string, within: within)
      case .regexp:
        return simpleSearch(string: string, within: within, options: .regularExpression)
      case .fuzzy:
        return fuzzySearch(string: string, within: within)
      default:
        return simpleSearch(string: string, within: within, options: .caseInsensitive)
      }
    }

    private func fuzzySearch(string: String, within: [Snapshot]) -> [Match] {
      let patternText = string.lowercased()
      guard patternText.count <= Int.bitWidth else {
        return simpleSearch(string: string, within: within, options: .caseInsensitive)
      }
      guard let pattern = fuse.createPattern(from: patternText) else { return [] }
      let searchResults: [Match] = within.compactMap { item in
        guard !Task.isCancelled else { return nil }
        let titleMatch = fuzzySearch(for: pattern, in: item.title, of: item)
        guard let text = item.recognizedText, text != item.title,
              let imageMatch = fuzzySearch(for: pattern, in: text, of: item, highlight: false) else { return titleMatch }
        guard let titleMatch else { return imageMatch }
        return (imageMatch.score ?? 0) < (titleMatch.score ?? 0) ? imageMatch : titleMatch
      }
      let sortedResults = searchResults.sorted(by: { ($0.score ?? 0) < ($1.score ?? 0) })
      return sortedResults
    }

    private func fuzzySearch(
      for pattern: Fuse.Pattern,
      in searchString: String,
      of item: Snapshot,
      highlight: Bool = true
    ) -> Match? {
      var searchString = searchString
      if searchString.count > fuzzySearchLimit {
        // shortcut to avoid slow search
        let stopIndex = searchString.index(searchString.startIndex, offsetBy: fuzzySearchLimit)
        searchString = "\(searchString[...stopIndex])"
      }

      let normalized = searchString.lowercased()
      // A literal match in this suffix would make Fuse's Character-indexed match mask overrun.
      if normalized.suffix(pattern.len - 1).range(of: pattern.text, options: .literal) != nil {
        return Match(score: 0, object: item)
      }

      if let fuzzyResult = fuse.search(pattern, in: normalized) {
        return Match(
          score: fuzzyResult.score,
          object: item,
          ranges: highlight ? fuzzyResult.ranges.map {
            let startIndex = searchString.startIndex
            let lowerBound = searchString.index(startIndex, offsetBy: $0.lowerBound)
            let upperBound = searchString.index(startIndex, offsetBy: $0.upperBound + 1)

            return lowerBound..<upperBound
          } : []
        )
      } else {
        return nil
      }
    }

    private func simpleSearch(
      string: String,
      within: [Snapshot],
      options: NSString.CompareOptions
    ) -> [Match] {
      if options.contains(.regularExpression) { deadline = .now + .milliseconds(150) }
      let regex = options.contains(.regularExpression) ? try? NSRegularExpression(pattern: string) : nil
      if options.contains(.regularExpression), regex == nil { return [] }
      return within.compactMap {
        guard !Task.isCancelled else { return nil }
        return simpleSearch(for: string, in: $0.title, of: $0, options: options, regex: regex)
      }
    }

    private func simpleSearch(
      for string: String,
      in searchString: String,
      of item: Snapshot,
      options: NSString.CompareOptions,
      regex: NSRegularExpression?
    ) -> Match? {
      if let range = match(string, in: searchString, options: options, regex: regex) {
        return Match(object: item, ranges: [range])
      } else if let text = item.recognizedText, text != searchString,
                match(string, in: text, options: options, regex: regex) != nil {
        return Match(object: item)
      } else {
        return nil
      }
    }

    private func match(_ query: String, in text: String, options: NSString.CompareOptions,
                       regex: NSRegularExpression?) -> Range<String.Index>? {
      guard let regex else { return text.range(of: query, options: options) }
      guard ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
      var found: NSRange?
      regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) {
        result, _, stop in
        if Task.isCancelled || ContinuousClock.now >= self.deadline { stop.pointee = true; return }
        if let result { found = result.range; stop.pointee = true }
      }
      return found.flatMap { Range($0, in: text) }
    }

    private func mixedSearch(string: String, within: [Snapshot]) -> [Match] {
      var results = simpleSearch(string: string, within: within, options: .caseInsensitive)
      guard results.isEmpty else {
        return results
      }

      results = simpleSearch(string: string, within: within, options: .regularExpression)
      guard results.isEmpty else {
        return results
      }

      results = fuzzySearch(string: string, within: within)
      guard results.isEmpty else {
        return results
      }

      return []
    }
  }
}
