import Dispatch
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
import Darwin
import ImageIO
import UniformTypeIdentifiers
#endif

nonisolated struct ScrollingScreenshotStitcher {
  static let recoveryTimeout: Duration = .seconds(1)

  enum AppendResult: Sendable {
    case appended, reanchored, unchanged, upward, unmatched, capped, invalid
  }

  let width: Int
  let frameHeight: Int
  let maximumHeight: Int
  private(set) var chunks: [[UInt8]] = []
  #if canImport(CoreGraphics)
  private var sourceColorSpace: CGColorSpace?
  #endif
  private var signatures = RowSignatures()
  private var rejectedValues: [UInt8]?
  private(set) var appendResult = AppendResult.invalid
  private(set) var matchedShift: Int?
  private(set) var maximumMatchableShift: Int
  private var footerHeight = 0
  private var replacementTailHeight = 0
  // A direction change can move the reference away from the saved edges.
  // Keep the refresh depths with the canvas until that edge grows again.
  private var refreshHead = 0
  private var refreshTail = 0
  private var outputColumns: Range<Int>?
  private(set) var capReached = false
  private(set) var height = 0
  private(set) var isLost = false
  private var failedFrames = 0
  var isTracking: Bool { !chunks.isEmpty && !isLost && failedFrames == 0 }
  private var referenceHeight = 0
  private var recoveryProbe = false
  private var anchors: [Anchor] = []

  private struct Anchor {
    let signatures: RowSignatures
    var height: Int
    let footer: Int
    let tail: Int
  }

  private var anchor: Anchor {
    Anchor(signatures: signatures, height: referenceHeight, footer: footerHeight, tail: replacementTailHeight)
  }

  private mutating func rememberAnchor() {
    anchors.removeAll { abs(referenceHeight - $0.height) > frameHeight * 3 }
    if !anchors.contains(where: { abs(referenceHeight - $0.height) < max(1, frameHeight / 6) }) {
      anchors.append(anchor)
    }
  }

  private struct RowSignatures {
    var values: [UInt8] = []
    var hashes: [[UInt64]] = [[], []]
    var informative: [Bool] = []
  }

  private struct RowInformation {
    var hashes: [UInt64]
    var informative: [Bool]
  }

  private var binCount: Int { min(width, 256) }

  private var scrollbarBinCap: Int {
    guard width > 0 else { return 0 }
    return max(1, max(16, width / 50) * binCount / width)
  }

  private var outputPixelColumns: Range<Int> {
    pixelColumns(for: outputColumns ?? 0..<binCount)
  }

  private func pixelColumns(for columns: Range<Int>) -> Range<Int> {
    guard binCount > 0 else { return 0..<0 }
    return (columns.lowerBound * width / binCount)..<(columns.upperBound * width / binCount)
  }

  var imageWidth: Int { outputPixelColumns.count }

  static func removeTail(byteCount: Int, from chunks: inout [[UInt8]]) -> Bool {
    guard byteCount >= 0 else { return false }
    var remaining = byteCount
    var index = chunks.endIndex
    while remaining > 0, index > chunks.startIndex {
      index -= 1
      let size = chunks[index].count
      if remaining <= size {
        if remaining < size {
          chunks[index].removeLast(remaining)
          index += 1
        }
        chunks.removeSubrange(index...)
        return true
      }
      remaining -= size
    }
    return remaining == 0
  }

  private func hasStaticEdges(in next: RowSignatures, footer: Int, shift: Int? = nil) -> Bool {
    guard binCount >= 8, frameHeight / 16 >= 3, footer + 3 < frameHeight else { return false }
    let edge = max(1, binCount / 16)
    let edges = [0..<edge, (binCount - edge)..<binCount]
    var currentEvidence = [false, false]
    for depth in 0..<3 {
      let row = frameHeight - footer - depth - 1
      let middle = (binCount / 4)..<(binCount * 3 / 4)
      let oldBackground = middle.map { signatures.values[row * binCount + $0] }.sorted()[middle.count / 2]
      let newBackground = middle.map { next.values[row * binCount + $0] }.sorted()[middle.count / 2]
      guard row >= (shift ?? 0), edges.enumerated().allSatisfy({ index, columns in
        columns.contains { column in
          let oldContrast = abs(Int(signatures.values[row * binCount + column]) - Int(oldBackground)) >= 8
          let newContrast = abs(Int(next.values[row * binCount + column]) - Int(newBackground)) >= 8
          let matches = rowsMatch(row, row, in: next, columns: column..<(column + 1))
          if newContrast && matches { currentEvidence[index] = true }
          return (shift == nil ? oldContrast || newContrast : oldContrast && newContrast) && matches
            && (shift.map { !rowsMatch(row, row - $0, in: next, columns: column..<(column + 1)) } ?? true)
        }
      }) else { return false }
    }
    return shift != nil || currentEvidence.allSatisfy { $0 }
  }

  private func cornerFooter(in next: RowSignatures, shift: Int, footer: Int) -> Int {
    guard hasStaticEdges(in: next, footer: footer, shift: shift) else { return 0 }
    return min(frameHeight, footer + frameHeight / 16)
  }

  private struct SignatureBuffers: @unchecked Sendable {
    let bytes: UnsafePointer<UInt8>
    let values: UnsafeMutablePointer<UInt8>
    let firstHashes: UnsafeMutablePointer<UInt64>
    let secondHashes: UnsafeMutablePointer<UInt64>
    let informative: UnsafeMutablePointer<Bool>
  }

  private func rowSignatures(_ rgba: [UInt8]) -> RowSignatures {
    let bins = binCount
    var result = RowSignatures()
    result.values = [UInt8](repeating: 0, count: frameHeight * bins)
    var firstHashes = [UInt64](repeating: 0, count: frameHeight)
    var secondHashes = firstHashes
    result.informative = [Bool](repeating: false, count: frameHeight)
    rgba.withUnsafeBufferPointer { source in
      result.values.withUnsafeMutableBufferPointer { values in
        firstHashes.withUnsafeMutableBufferPointer { first in
          secondHashes.withUnsafeMutableBufferPointer { second in
            result.informative.withUnsafeMutableBufferPointer { informative in
              let buffers = SignatureBuffers(
                bytes: source.baseAddress!, values: values.baseAddress!,
                firstHashes: first.baseAddress!, secondHashes: second.baseAddress!,
                informative: informative.baseAddress!
              )
              let tiles = width * frameHeight >= 1_000_000 ? min(4, frameHeight) : 1
              // Tiles write disjoint rows; concurrentPerform completes before the buffers leave scope.
              DispatchQueue.concurrentPerform(iterations: tiles) { tile in
                Self.fillSignatures(buffers, width: width, bins: bins,
                  rows: (tile * frameHeight / tiles)..<((tile + 1) * frameHeight / tiles))
              }
            }
          }
        }
      }
    }
    result.hashes = [firstHashes, secondHashes]
    normalizeLowContrast(&result)
    return result
  }

  private func normalizeLowContrast(_ result: inout RowSignatures) {
    let bins = binCount
    let columns = (bins / 16)..<(bins - bins / 16)
    var minimum = 255
    var maximum = 0
    for row in (frameHeight / 8)..<(frameHeight * 3 / 4) {
      for column in columns {
        let value = Int(result.values[row * bins + column])
        minimum = min(minimum, value)
        maximum = max(maximum, value)
      }
    }
    guard maximum > minimum, maximum - minimum < 8 else { return }
    for index in result.values.indices {
      result.values[index] = UInt8(clamping: (Int(result.values[index]) - minimum) * 16)
    }
    for row in 0..<frameHeight {
      let start = row * bins
      let values = result.values[start..<(start + bins)]
      let mean = values.reduce(0, { $0 + Int($1) }) / bins
      let hashBins = min(bins, 32)
      var hashes = [UInt64](repeating: 14_695_981_039_346_656_037, count: 2)
      for bin in 0..<hashBins {
        let left = bin * bins / hashBins
        let right = (bin + 1) * bins / hashBins
        let value = result.values[(start + left)..<(start + right)].reduce(0, { $0 + Int($1) })
          / (right - left) - mean + 256
        hashes[0] = (hashes[0] ^ UInt64(value / 16)) &* 1_099_511_628_211
        hashes[1] = (hashes[1] ^ UInt64((value + 8) / 16)) &* 1_099_511_628_211
      }
      result.hashes[0][row] = hashes[0]
      result.hashes[1][row] = hashes[1]
      result.informative[row] = Int(values.max()!) - Int(values.min()!) >= 8
    }
  }

  private static func fillSignatures(_ buffers: SignatureBuffers, width: Int, bins: Int, rows: Range<Int>) {
    let bytes = buffers.bytes
    let values = buffers.values
    var y = rows.lowerBound
    while y < rows.upperBound {
      let start = y * bins
      var minimum = 255
      var maximum = 0
      var total = 0
      var bin = 0
      while bin < bins {
        let left = bin * width / bins
        let right = (bin + 1) * width / bins
        var sum = 0
        var offset = (y * width + left) * 4
        let end = (y * width + right) * 4
        while offset < end {
          sum = sum &+ (Int(bytes[offset]) &* 77) &+ (Int(bytes[offset &+ 1]) &* 150)
            &+ (Int(bytes[offset &+ 2]) &* 29)
          offset = offset &+ 4
        }
        let value = sum / ((right - left) * 256)
        values[start + bin] = UInt8(value)
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        total += value
        bin += 1
      }
      let mean = total / bins
      let hashBins = min(bins, 32)
      var firstHash: UInt64 = 14_695_981_039_346_656_037
      var secondHash = firstHash
      bin = 0
      while bin < hashBins {
        let left = bin * bins / hashBins
        let right = (bin + 1) * bins / hashBins
        var sum = 0
        var column = left
        while column < right {
          sum += Int(values[start + column])
          column += 1
        }
        let normalized = sum / (right - left) - mean + 256
        firstHash = (firstHash ^ UInt64(normalized / 16)) &* 1_099_511_628_211
        secondHash = (secondHash ^ UInt64((normalized + 8) / 16)) &* 1_099_511_628_211
        bin += 1
      }
      buffers.firstHashes[y] = firstHash
      buffers.secondHashes[y] = secondHash
      buffers.informative[y] = maximum - minimum >= 8
      y += 1
    }
  }

  private func rowsMatch(_ old: Int, _ new: Int, in next: RowSignatures,
                         previous: RowSignatures? = nil, columns: Range<Int>? = nil) -> Bool {
    let bins = binCount
    let columns = columns ?? 0..<bins
    return (previous ?? signatures).values.withUnsafeBufferPointer { oldBuffer in
      next.values.withUnsafeBufferPointer { newBuffer in
        let lhs = oldBuffer.baseAddress!
        let rhs = newBuffer.baseAddress!
        var a = old * bins + columns.lowerBound
        var b = new * bins + columns.lowerBound
        let end = old * bins + columns.upperBound
        while a < end {
          let difference = Int(lhs[a]) &- Int(rhs[b])
          if difference > 2 || difference < -2 { return false }
          a = a &+ 1
          b = b &+ 1
        }
        return true
      }
    }
  }

  private func rowDifferences(in next: RowSignatures, rows: Range<Int>, shift: Int) -> [Int] {
    let bins = binCount
    var differences = [Int](repeating: bins, count: rows.count)
    signatures.values.withUnsafeBufferPointer { old in
      next.values.withUnsafeBufferPointer { new in
        differences.withUnsafeMutableBufferPointer { result in
          for row in rows {
            let a = (row + shift) * bins
            let b = row * bins
            var column = 0
            while column < bins {
              let difference = Int(old[a + column]) - Int(new[b + column])
              if difference > 2 || difference < -2 { break }
              column += 1
            }
            result[row - rows.lowerBound] = column
          }
        }
      }
    }
    return differences
  }

  private func matchingColumns(_ differences: [Int]) -> [Range<Int>] {
    let bins = binCount
    let cap = scrollbarBinCap
    guard bins > cap else { return [] }
    var right = bins
    for column in differences where column >= bins - cap { right = min(right, column) }
    return right < bins ? [0..<right] : []
  }

  // Compare at most 32 blocks per row. The first difference is already known.
  private func changedBlockCount(in next: RowSignatures, row: Int, shift: Int,
                                 first: Int, columns: Range<Int>) -> Int {
    let blockWidth = (columns.count + 31) / 32
    var count = 0
    for start in stride(from: first, to: columns.upperBound, by: blockWidth) {
      let block = start..<min(start + blockWidth, columns.upperBound)
      if !rowsMatch(row + shift, row, in: next, columns: block) {
        count += 1
        if count > 5 { break }
      }
    }
    return count
  }

  // Local animation may obscure whole row hashes. Only accept a displacement
  // confirmed independently by distinct, widely separated, intact body rows.
  // Return a clean band between changes, in the lower viewport's coordinates.
  private func stableSeam(in next: RowSignatures, header: Int, shift: Int, differences: ArraySlice<Int>,
                          columns: Range<Int>, information: RowInformation, previousCut: Int? = nil) -> Range<Int>? {
    guard !recoveryProbe, columns.count >= 32, differences.count >= 32 else { return nil }
    let maxRun = min(frameHeight / 8 + shift, frameHeight / 5)
    var changedBlocks = 0
    var changedRows = 0
    var run = 0
    var distinct: Set<UInt64> = []
    var firstMatch = differences.endIndex
    var lastMatch = differences.startIndex
    var cleanStart = differences.startIndex
    var bands: [Range<Int>] = []
    for index in differences.indices {
      let row = header + index
      let left = differences[index]
      if left >= columns.upperBound {
        run = 0
        if information.informative[row] {
          distinct.insert(information.hashes[row])
          firstMatch = min(firstMatch, index)
          lastMatch = index
        }
        continue
      }
      changedRows += 1
      run += 1
      guard run <= maxRun, changedRows * 3 <= differences.count, left > 0,
            rowsMatch(row + shift, row, in: next, columns: (columns.upperBound - 1)..<columns.upperBound)
      else { return nil }
      let blocks = changedBlockCount(in: next, row: row, shift: shift, first: left, columns: columns)
      guard blocks <= 5 else { return nil }
      changedBlocks += blocks
      guard changedBlocks <= differences.count else { return nil }
      if index - cleanStart >= 8 {
        bands.append((header + cleanStart)..<(header + index))
      }
      cleanStart = index + 1
    }
    guard changedRows > 0, distinct.count >= 16, lastMatch - firstMatch >= differences.count / 3 else { return nil }
    if differences.endIndex - cleanStart >= 8 {
      bands.append((header + cleanStart)..<(header + differences.endIndex))
    }
    // Repeated templates can match everywhere except for regularly spaced labels.
    guard let seam = bands.first(where: { $0.count >= differences.count / 4 }) else { return nil }
    // Stay on the same side of a moving overlay across consecutive joins.
    if let previousCut, let prior = bands.first(where: { $0.contains(previousCut) }) { return prior }
    return seam
  }

  private func rowInformation(in next: RowSignatures, columns: Range<Int>) -> RowInformation {
    let bins = binCount
    if columns == 0..<bins { return RowInformation(hashes: next.hashes[0], informative: next.informative) }
    var result = RowInformation(hashes: [UInt64](repeating: 0, count: frameHeight),
      informative: [Bool](repeating: false, count: frameHeight))
    next.values.withUnsafeBufferPointer { values in
      result.hashes.withUnsafeMutableBufferPointer { hashes in
        result.informative.withUnsafeMutableBufferPointer { informative in
          for row in 0..<frameHeight {
            var minimum = 255
            var maximum = 0
            var hash: UInt64 = 14_695_981_039_346_656_037
            var index = row * bins + columns.lowerBound
            let end = row * bins + columns.upperBound
            while index < end {
              let value = values[index]
              minimum = min(minimum, Int(value))
              maximum = max(maximum, Int(value))
              hash = (hash ^ UInt64(value)) &* 1_099_511_628_211
              index += 1
            }
            hashes[row] = hash
            informative[row] = maximum - minimum >= 8
          }
        }
      }
    }
    return result
  }

  private mutating func matchStationary(_ next: RowSignatures, differences: [Int], allowLocal: Bool) -> Bool {
    for columns in [0..<binCount] + matchingColumns(differences) {
      if !allowLocal {
        let lastChange = differences.lastIndex(where: { $0 < columns.upperBound })
        let bodyStart = lastChange.map { $0 + 1 } ?? 0
        let edgeRows = max(4, frameHeight / 16)
        // Window chrome such as Excel's bottom scrollbar can repaint a short
        // edge while the document itself remains stationary.
        let edgeOnly = lastChange != nil && differences.prefix(max(0, frameHeight - edgeRows))
          .allSatisfy { $0 >= columns.upperBound }
        guard bodyStart <= frameHeight / 8 || edgeOnly else { continue }
        if recoveryProbe {
          let start = max(frameHeight / 8, edgeOnly ? 0 : bodyStart)
          let end = frameHeight - max(footerHeight, edgeOnly ? edgeRows : frameHeight / 16)
          guard start < end, canReanchorStationary(next, rows: start..<end, columns: columns) else { continue }
        } else if lastChange != nil, !edgeOnly {
          let information = rowInformation(in: next, columns: columns)
          let rows = (bodyStart..<frameHeight).filter { information.informative[$0] }
          guard rows.count >= min(8, frameHeight),
                Set(rows.map { information.hashes[$0] }).count >= min(4, frameHeight) else { continue }
        }
        signatures = next
      } else {
        // Keep the reference aligned with the pixels already on the canvas.
        // A transient frame must never become a recovery anchor.
        guard stableSeam(in: next, header: 0, shift: 0, differences: differences[(frameHeight / 8)...],
                         columns: columns, information: rowInformation(in: next, columns: columns)) != nil else { continue }
      }
      outputColumns = 0..<min(outputColumns?.upperBound ?? binCount, columns.upperBound)
      return true
    }
    return false
  }

  private struct MatchScore {
    let value: Double
    let header: Int
    let trimmed: Int
    var localized = false
  }

  private func score(shift: Int, in next: RowSignatures, header: Int, trimmed: Int,
                     differences: [Int], columns: Range<Int>, previousCut: Int?,
                     information: (old: RowInformation, new: RowInformation)) -> MatchScore? {
    let end = frameHeight - trimmed - shift
    guard end > header else { return nil }
    let matches = differences.map { $0 >= columns.upperBound }
    var candidateHeader = header
    var cursor = header
    while cursor < end {
      let matched = matches[cursor - header]
      if matched, information.new.informative[cursor] { break }
      if !matched { candidateHeader = cursor + 1 }
      cursor += 1
    }
    if candidateHeader - header > frameHeight / 8 { candidateHeader = header }
    var missed = 0
    var trailingMissed = 0
    for row in candidateHeader..<end {
      if matches[row - header] {
        trailingMissed = 0
      } else {
        missed += 1
        trailingMissed += 1
      }
    }
    if missed > 0, end - candidateHeader >= (frameHeight - candidateHeader - trimmed) / 3,
       let seam = stableSeam(in: next, header: header, shift: shift,
         differences: differences[(candidateHeader - header)...], columns: columns,
         information: information.new, previousCut: previousCut) {
      // Keep the cut inside the clean band. Very thin edges can be invisible
      // to the averaged luminance samples used for alignment.
      return MatchScore(value: 1, header: seam.lowerBound + 4,
                        trimmed: frameHeight - shift - seam.upperBound + 4, localized: true)
    }
    let trailing = trailingMissed == missed && missed <= frameHeight / 4 ? missed : 0
    let candidateTrimmed = trimmed + trailing
    let compared = end - trailing - candidateHeader
    let band = frameHeight - candidateHeader - candidateTrimmed
    let leading = candidateHeader - header
    let overlapHeader = leading > 0 && cursor - header <= frameHeight / 8 ? cursor : candidateHeader
    let overlapBand = frameHeight - overlapHeader - candidateTrimmed
    guard leading + trailing <= frameHeight / 4, leading == 0 || trailing <= 1,
          compared >= max(4, band / 3),
          end - trailing - overlapHeader >= max(4, overlapBand / 3) else { return nil }
    var informativeOverlap = 0
    var informativeMasked = 0
    var informativeCompared = 0
    var informativeMatched = 0
    var unmaskedMatches = 0
    var distinctMatches: Set<UInt64> = []
    for row in header..<end {
      let newInformative = information.new.informative[row]
      let informative = newInformative || information.old.informative[row + shift]
      if informative { informativeOverlap += 1 }
      guard row >= candidateHeader, row < end - trailing else {
        if informative { informativeMasked += 1 }
        continue
      }
      if informative {
        informativeCompared += 1
        if matches[row - header] {
          informativeMatched += 1
          if newInformative { distinctMatches.insert(information.new.hashes[row]) }
        }
      }
      if next.informative[row], differences[row - header] == binCount {
        unmaskedMatches += 1
      }
    }
    let changingHeaderBudget = leading > 0 && columns != 0..<binCount
      && informativeMasked * 100 <= informativeOverlap * 43
    guard informativeMasked * 4 <= informativeOverlap || changingHeaderBudget,
          informativeCompared >= max(min(8, end - header), informativeOverlap / 3),
          informativeMatched >= min(leading + trailing > 0 ? 8 : 4, compared),
          unmaskedMatches >= min(4, compared),
          distinctMatches.count >= min(4, compared) else { return nil }
    return MatchScore(value: Double(informativeMatched) / Double(informativeCompared),
                      header: candidateHeader, trimmed: candidateTrimmed)
  }

  private func candidateShifts(in next: RowSignatures, header: Int, end: Int, maximumShift: Int,
                               previous: RowSignatures? = nil) -> Set<Int> {
    let previous = previous ?? signatures
    var shiftsByRow: [Int: [Int]] = [:]
    for grid in 0..<2 {
      var newRows: [UInt64: Int] = [:]
      for row in header..<end where next.informative[row] {
        let key = next.hashes[grid][row]
        newRows[key] = newRows[key] == nil ? row : -1
      }
      let anchors = (header..<end).filter { newRows[next.hashes[grid][$0]] == $0 }
      guard !anchors.isEmpty else { continue }
      let count = min(16, anchors.count)
      var sampled: [UInt64: Int] = [:]
      for index in 0..<count {
        let row = anchors[index * anchors.count / count]
        sampled[next.hashes[grid][row]] = row
      }
      for previousRow in header..<end where previous.informative[previousRow] {
        guard let row = sampled[previous.hashes[grid][previousRow]] else { continue }
        let shift = previousRow - row
        if shift > 0, shift <= maximumShift { shiftsByRow[row, default: []].append(shift) }
      }
    }
    guard !shiftsByRow.isEmpty else { return [] }
    let contentRows = uniqueContentRowsIfEdgeVaries(in: next, rows: header..<end)
    var votes: [Int: Int] = [:]
    for (row, shifts) in shiftsByRow where contentRows?.contains(row) != false {
      for shift in shifts { votes[shift, default: 0] += 1 }
    }
    return Self.rankedCandidateShifts(votes)
  }

  // A thumb moving over a periodic background can nominate a false shift even
  // when every pixel overlaps. A constant gutter cannot create a unique row.
  private func uniqueContentRowsIfEdgeVaries(in frame: RowSignatures, rows: Range<Int>) -> Set<Int>? {
    let bins = binCount
    guard bins > 2 * scrollbarBinCap else { return nil }
    let right = min(outputColumns?.upperBound ?? bins, bins - scrollbarBinCap)
    let start = rows.lowerBound * bins
    let gutter = frame.values[(start + right)..<(start + bins)]
    guard rows.contains(where: { row in
      let offset = row * bins
      return !frame.values[(offset + right)..<(offset + bins)].elementsEqual(gutter)
    }) else { return nil }
    let positions = rowPositions(in: frame, rows: rows, columns: 0..<right)
    return Set(positions.values.filter { $0 >= 0 })
  }

  private func rowPositions(in frame: RowSignatures, rows: Range<Int>, columns: Range<Int>) -> [UInt64: Int] {
    let information = rowInformation(in: frame, columns: columns)
    var positions: [UInt64: Int] = [:]
    for row in rows where information.informative[row] {
      let key = information.hashes[row]
      positions[key] = positions[key] == nil ? row : -1
    }
    return positions
  }

  static func rankedCandidateShifts(_ votes: [Int: Int]) -> Set<Int> {
    Set(votes.sorted {
      $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
    }.prefix(32).map(\.key))
  }

  private static let anchorBandHeight = 9

  private func canReanchorStationary(_ frame: RowSignatures, rows: Range<Int>, columns: Range<Int>) -> Bool {
    // A stationary crop can be saved while tracking. After a gap, its body
    // must also identify the position independently of stationary window chrome.
    let right = binCount > 2 * scrollbarBinCap ? min(columns.upperBound, binCount - scrollbarBinCap) : columns.upperBound
    let content = 0..<right
    guard rows.count >= min(8, frameHeight), !content.isEmpty else { return false }
    let bands = rows.count >= 4 * Self.anchorBandHeight
    let old = bands ? uniqueBands(in: signatures, rows: rows, columns: content)
      : rowPositions(in: signatures, rows: rows, columns: content)
    guard old.values.contains(where: { $0 >= 0 }) else { return false }
    let new = bands ? uniqueBands(in: frame, rows: rows, columns: content)
      : rowPositions(in: frame, rows: rows, columns: content)
    let starts = new.compactMap { key, start in start >= 0 && old[key] == start ? start : nil }
    return starts.count >= (bands ? 3 : 4)
      && hasSeparatedAnchors(starts, spacing: max(bands ? Self.anchorBandHeight : 1, rows.count / 6))
  }

  private func hasSeparatedAnchors(_ starts: [Int], spacing: Int) -> Bool {
    guard starts.count >= 3, let first = starts.min(), let last = starts.max() else { return false }
    return starts.contains(where: { $0 - first >= spacing && last - $0 >= spacing })
  }

  // Doubled glyph rows and small labels can repeat individually even when their
  // vertical sequence occurs only once. A negative position marks a repeat.
  private func uniqueBands(in frame: RowSignatures, rows: Range<Int>, columns: Range<Int>) -> [UInt64: Int] {
    let information = rowInformation(in: frame, columns: columns)
    let length = Self.anchorBandHeight
    var positions: [UInt64: Int] = [:]
    for start in rows.lowerBound...(rows.upperBound - length) where information.informative[start + length / 2] {
      var key: UInt64 = 14_695_981_039_346_656_037
      for row in start..<(start + length) { key = (key ^ information.hashes[row]) &* 1_099_511_628_211 }
      positions[key] = positions[key] == nil ? start : -1
    }
    return positions
  }

  private func bandOverlap(in next: RowSignatures, rgba: [UInt8], header: Int, trimmed: Int)
    -> (match: Overlap, up: Bool)? {
    let end = frameHeight - trimmed
    let length = Self.anchorBandHeight
    guard end - header >= 4 * length, binCount > scrollbarBinCap else { return nil }
    let rows = header..<end
    let columns = outputColumns ?? 0..<binCount
    // A moving scrollbar can provide two distinctive ends on an otherwise repeating page.
    let anchorColumns = 0..<min(columns.upperBound, binCount - scrollbarBinCap)
    guard !anchorColumns.isEmpty, rows.contains(where: { signatures.informative[$0] }),
          rows.contains(where: { next.informative[$0] }) else { return nil }
    let old = uniqueBands(in: signatures, rows: rows, columns: anchorColumns)
    guard old.values.contains(where: { $0 >= 0 }) else { return nil }
    let new = uniqueBands(in: next, rows: rows, columns: anchorColumns)
    var votes: [Int: [Int]] = [:]
    for (key, newRow) in new where newRow >= 0 {
      guard let oldRow = old[key], oldRow >= 0 else { continue }
      let shift = oldRow - newRow
      if shift != 0, abs(shift) <= rows.count / 4 { votes[shift, default: []].append(newRow) }
    }

    var candidates: [Int] = []
    for (shift, starts) in votes {
      let separation = max(length, (rows.count - abs(shift)) / 6)
      guard hasSeparatedAnchors(starts, spacing: separation) else { continue }
      candidates.append(shift)
      if candidates.count > 4 { return nil }
    }
    // Hashes only nominate positions. Compare every retained pixel in at least
    // three quarters of the body against the canvas, in both proposed directions.
    var verified: (match: Overlap, up: Bool)?
    for shift in candidates {
      let oldStart = header + max(0, shift)
      let newStart = header + max(0, -shift)
      let count = rows.count - abs(shift)
      let canvasStart = referenceHeight - frameHeight + oldStart
      var retained = columns
      if !matchesCanvas(rgba, start: newStart, canvasStart: canvasStart, rowCount: count, columns: retained) {
        // A newly visible scrollbar may cover a minority of the aligned rows.
        let differences = rowDifferences(in: next, rows: newStart..<(newStart + count), shift: shift)
        guard let masked = matchingColumns(differences).first, masked.upperBound < columns.upperBound,
              differences.allSatisfy({ $0 >= masked.upperBound }),
              matchesCanvas(rgba, start: newStart, canvasStart: canvasStart, rowCount: count, columns: masked,
                            trimming: columns)
        else { continue }
        retained = masked
      }
      guard verified == nil else { return nil }
      verified = (Overlap(shift: abs(shift), header: header, trimmed: trimmed, columns: retained, corner: 0,
                          localized: false), shift < 0)
    }
    return verified
  }

  private func matchesCanvas(_ rgba: [UInt8], start: Int, canvasStart: Int, rowCount: Int,
                             columns: Range<Int>, trimming previousColumns: Range<Int>? = nil) -> Bool {
    guard canvasStart >= 0, canvasStart <= height - rowCount else { return false }
    let stride = width * 4
    let visible = pixelColumns(for: columns)
    let count = visible.count * 4
    let trimmedBytes = previousColumns.map { (pixelColumns(for: $0).upperBound - visible.upperBound) * 4 } ?? 0
    var remainingChangedRows = (rowCount - 1) / 2
    let canvasEnd = canvasStart + rowCount
    let fromTail = height - canvasEnd < canvasStart
    var index = fromTail ? chunks.count - 1 : 0
    var edge = fromTail ? height : 0
    while chunks.indices.contains(index) {
      let chunk = chunks[index]
      let chunkHeight = chunk.count / stride
      let chunkStart = fromTail ? edge - chunkHeight : edge
      let chunkEnd = chunkStart + chunkHeight
      let first = max(canvasStart, chunkStart)
      let end = min(canvasEnd, chunkEnd)
      if first < end {
        let matches = chunk.withUnsafeBytes { saved in
          rgba.withUnsafeBytes { frame in
            let old = saved.baseAddress! + (first - chunkStart) * stride + visible.lowerBound * 4
            let new = frame.baseAddress! + (start + first - canvasStart) * stride + visible.lowerBound * 4
            if count == stride { return memcmp(old, new, (end - first) * stride) == 0 }
            for row in 0..<(end - first) {
              let source = old + row * stride
              let target = new + row * stride
              if memcmp(source, target, count) != 0 { return false }
              if trimmedBytes > 0, memcmp(source + count, target + count, trimmedBytes) != 0 {
                guard remainingChangedRows > 0 else { return false }
                remainingChangedRows -= 1
              }
            }
            return true
          }
        }
        if !matches { return false }
      }
      if fromTail ? chunkStart <= canvasStart : chunkEnd >= canvasEnd { return true }
      edge = fromTail ? chunkStart : chunkEnd
      index += fromTail ? -1 : 1
    }
    return false
  }

  init(width: Int, height: Int, maximumPixels: Int) {
    self.width = width
    frameHeight = height
    maximumHeight = width > 0 ? maximumPixels / width : 0
    maximumMatchableShift = max(0, height - max(4, height / 3))
  }

  mutating func prepareForAutoScroll() {
    if failedFrames >= 2 { isLost = true }
  }

  mutating func markGap() {
    guard !chunks.isEmpty, !isTracking else { return }
    isLost = true
  }

  @discardableResult
  mutating func rejectInvalidFrame() -> Bool {
    appendResult = .invalid
    matchedShift = nil
    if !chunks.isEmpty { failedFrames = min(2, failedFrames + 1) }
    return false
  }

  @discardableResult
  mutating func append(rgba: [UInt8], awaitingScrollSettlement: Bool = false) -> Bool {
    matchedShift = nil
    if capReached {
      appendResult = .capped
      return false
    }
    guard width > 0, frameHeight > 0, maximumHeight >= frameHeight,
          width <= Int.max / 4 / frameHeight, rgba.count == width * frameHeight * 4 else {
      return rejectInvalidFrame()
    }
    let next = rowSignatures(rgba)
    if !awaitingScrollSettlement && failedFrames >= 2 { isLost = true }
    if rejectedValues == next.values {
      // Recheck a repeated frame after the scroll settles. This can be a
      // stationary edge frame that was captured during a transient repaint,
      // while an actual gap still needs to remain unmatched.
      if awaitingScrollSettlement && !isLost {
        let differences = rowDifferences(in: next, rows: 0..<frameHeight, shift: 0)
        if matchStationary(next, differences: differences, allowLocal: false) {
          appendResult = .unchanged
          failedFrames = 0
          rejectedValues = nil
          return false
        }
      }
      appendResult = awaitingScrollSettlement ? .unmatched : .unchanged
      return false
    }
    appendResult = .unmatched
    if !isLost {
      if signatures.values == next.values {
        appendResult = .unchanged
        failedFrames = 0
        rejectedValues = nil
        return false
      }
      let changed = matchFrame(rgba: rgba, keys: next)
      if appendResult == .appended || appendResult == .reanchored || appendResult == .upward || appendResult == .unchanged {
        failedFrames = 0
        rejectedValues = nil
        if appendResult != .unchanged { rememberAnchor() }
        return changed
      }
      if appendResult == .invalid { return rejectInvalidFrame() }
      guard !capReached, appendResult == .unmatched else { return false }
      failedFrames = min(2, failedFrames + 1)
      if failedFrames >= 2 && !awaitingScrollSettlement { isLost = true }
    }
    rejectedValues = next.values
    var recovered: Self?
    for anchor in anchors + [self.anchor] {
      var probe = self
      probe.signatures = anchor.signatures
      probe.footerHeight = anchor.footer
      probe.replacementTailHeight = anchor.tail
      probe.referenceHeight = anchor.height
      probe.recoveryProbe = true
      _ = probe.matchFrame(rgba: rgba, keys: next)
      guard probe.appendResult == .reanchored else { continue }
      if let recovered, recovered.referenceHeight != probe.referenceHeight { return false }
      recovered = probe
    }
    guard let recovered else { return false }
    signatures = recovered.signatures
    outputColumns = recovered.outputColumns
    footerHeight = recovered.footerHeight
    replacementTailHeight = recovered.replacementTailHeight
    let distance = abs(referenceHeight - recovered.referenceHeight)
    referenceHeight = recovered.referenceHeight
    maximumMatchableShift = recovered.maximumMatchableShift
    matchedShift = distance > 0 ? distance : nil
    rejectedValues = nil
    failedFrames = 0
    isLost = false
    appendResult = .reanchored
    return false
  }

  @discardableResult
  private mutating func matchFrame(rgba: [UInt8], keys: RowSignatures) -> Bool {
    if chunks.isEmpty {
      chunks = [rgba]
      height = frameHeight
      referenceHeight = height
      signatures = keys
      capReached = height == maximumHeight
      appendResult = .appended
      return true
    }
    let differences = rowDifferences(in: keys, rows: 0..<frameHeight, shift: 0)
    if matchStationary(keys, differences: differences, allowLocal: false) {
      appendResult = recoveryProbe ? .reanchored : .unchanged
      return false
    }
    guard let header = differences.firstIndex(where: { $0 < binCount }) else {
      appendResult = .unchanged
      return false
    }
    let previousLimit = maximumMatchableShift
    let exactFooter = stationaryFooter(in: keys, differences: differences, allowLocal: false)
    var footer = exactFooter
    var overlap = findOverlap(in: keys, header: header, footer: footer)
    if overlap == nil, !recoveryProbe {
      // Only bridge a small interruption inside a fixed footer after testing
      // for moving content at the full scroll range.
      let interrupted = stationaryFooter(in: keys, differences: differences, allowLocal: true)
      if interrupted > footer {
        footer = interrupted
        overlap = findOverlap(in: keys, header: header, footer: footer)
      }
      let trimmed = max(footerHeight, exactFooter, replacementTailHeight)
      if overlap == nil, let match = bandOverlap(in: keys, rgba: rgba, header: header, trimmed: trimmed) {
        footer = exactFooter
        maximumMatchableShift = (frameHeight - trimmed - header) / 4
        overlap = match
      }
    }
    guard let (match, up) = overlap else {
      // Never replace a trusted reference with a transient animation frame.
      if !recoveryProbe, matchStationary(keys, differences: differences, allowLocal: true) {
        maximumMatchableShift = previousLimit
        appendResult = .unchanged
      }
      return false
    }
    if !up { return appendBottom(rgba, keys: keys, match: match, footer: footer) }
    let nextBottom = referenceHeight - match.shift
    let missing = max(0, frameHeight - nextBottom)
    if recoveryProbe && (missing > 0 || nextBottom > height) { return false }
    let count = min(missing, maximumHeight - height)
    if count > 0 {
      let stride = width * 4
      let header = max(match.header, min(refreshHead, frameHeight - match.shift - match.trimmed))
      refreshHead = match.localized ? match.header + missing : 0
      let start = header + missing - count
      var prefix = Array(rgba.prefix(header * stride))
      prefix.append(contentsOf: rgba[(start * stride)..<((start + count) * stride)])
      var replace = header * stride
      while replace > 0 {
        let size = chunks[0].count
        if size > replace { chunks[0].removeFirst(replace); break }
        chunks.removeFirst()
        replace -= size
      }
      chunks.insert(prefix, at: 0)
      for index in anchors.indices { anchors[index].height += count }
      height += count
      outputColumns = match.columns
      capReached = height == maximumHeight
    }
    signatures = keys
    referenceHeight = nextBottom + count
    footerHeight = footer
    replacementTailHeight = match.corner
    matchedShift = match.shift
    appendResult = count > 0 ? .appended : recoveryProbe ? .reanchored : .upward
    return count > 0
  }

  private func stationaryFooter(in keys: RowSignatures, differences: [Int], allowLocal: Bool) -> Int {
    var footer = 0
    var interrupted = 0
    for row in differences.indices.reversed() {
      if differences[row] == binCount {
        footer = frameHeight - row
      } else {
        guard allowLocal, binCount >= 32, frameHeight - row <= frameHeight / 3, interrupted < frameHeight / 8,
              changedBlockCount(in: keys, row: row, shift: 0, first: differences[row], columns: 0..<binCount) <= 1
        else { break }
        interrupted += 1
      }
    }
    if footer > 0, footer < frameHeight {
      var boundary = frameHeight - footer
      while boundary < frameHeight,
            rowsMatch(boundary, boundary - 1, in: signatures, previous: signatures)
              || rowsMatch(boundary, boundary - 1, in: keys, previous: keys) {
        boundary += 1
      }
      footer = frameHeight - boundary
    }
    return footer
  }

  // A repeating layout can align with a local difference in the wrong direction.
  // Prefer an intact overlap in either direction and reject ambiguous local matches.
  private mutating func findOverlap(in keys: RowSignatures, header: Int, footer: Int) -> (match: Overlap, up: Bool)? {
    let trimmed = max(footerHeight, footer, replacementTailHeight)
    let band = frameHeight - header - trimmed
    let minimumOverlap = max(4, band / 3)
    maximumMatchableShift = max(0, band - minimumOverlap)
    guard band > minimumOverlap else { return nil }
    let down = overlap(in: keys, header: header, footer: footer, trimmed: trimmed, up: false)
    if let down, !down.localized { return (down, false) }
    var reverse = self
    reverse.signatures = keys
    if let up = reverse.overlap(in: signatures, header: header, footer: footer, trimmed: trimmed, up: true) {
      guard down == nil || !up.localized else { return nil }
      return (up, true)
    }
    return down.map { ($0, false) }
  }

  private struct Overlap {
    let shift: Int
    let header: Int
    let trimmed: Int
    let columns: Range<Int>
    let corner: Int
    let localized: Bool
  }

  private func overlap(in keys: RowSignatures, header: Int, footer: Int, trimmed: Int, up: Bool) -> Overlap? {
    var bestShift = 0
    var bestHeader = header
    var bestTrimmed = trimmed
    var bestColumns = 0..<binCount
    var bestCorner = 0
    var localized = false
    var bestScore = 0.0
    var runnerUp = 0.0
    let fullInformation = (old: rowInformation(in: signatures, columns: 0..<binCount),
      new: rowInformation(in: keys, columns: 0..<binCount))
    var maskedInformation: [Int: (old: RowInformation, new: RowInformation)] = [:]
    for shift in candidateShifts(in: keys, header: header, end: frameHeight - trimmed,
                                 maximumShift: maximumMatchableShift) {
      let corner = cornerFooter(in: keys, shift: shift, footer: footer)
      let candidateTrimmed = max(trimmed, corner)
      guard frameHeight - candidateTrimmed - shift > header else { continue }
      let differences = rowDifferences(in: keys, rows: header..<(frameHeight - candidateTrimmed - shift), shift: shift)
      let depth = up ? refreshHead : refreshTail
      let previousCut = depth == 0 ? nil : (up ? depth : frameHeight - shift - depth)
      var candidate = score(shift: shift, in: keys, header: header,
                            trimmed: candidateTrimmed, differences: differences,
                            columns: 0..<binCount, previousCut: previousCut, information: fullInformation)
      var candidateColumns = 0..<binCount
      if candidate?.value != 1 || candidate?.header != header || candidate?.trimmed != candidateTrimmed {
        for columns in matchingColumns(differences) {
          let information: (old: RowInformation, new: RowInformation)
          if let cached = maskedInformation[columns.upperBound] { information = cached }
          else {
            information = (old: rowInformation(in: signatures, columns: columns),
              new: rowInformation(in: keys, columns: columns))
            maskedInformation[columns.upperBound] = information
          }
          if let masked = score(shift: shift, in: keys, header: header,
                                trimmed: candidateTrimmed, differences: differences,
                                columns: columns, previousCut: previousCut, information: information),
             masked.value > (candidate?.value ?? 0)
              || (masked.value == candidate?.value && (masked.header < (candidate?.header ?? header)
                || (masked.header == candidate?.header && masked.trimmed < (candidate?.trimmed ?? trimmed)))) {
            candidate = masked
            candidateColumns = columns
          }
        }
      }
      guard let candidate else { continue }
      if candidate.value > bestScore {
        runnerUp = bestScore
        bestScore = candidate.value
        bestShift = shift
        bestHeader = candidate.header
        bestTrimmed = candidate.trimmed
        bestColumns = candidateColumns
        bestCorner = corner
        localized = candidate.localized
      } else { runnerUp = max(runnerUp, candidate.value) }
    }
    guard bestScore >= 0.95, bestScore - runnerUp >= 0.05 else { return nil }
    let previousColumns = outputColumns ?? 0..<binCount
    let columns = max(previousColumns.lowerBound, bestColumns.lowerBound)..<min(
      previousColumns.upperBound, bestColumns.upperBound)
    guard columns.lowerBound == 0, binCount - columns.count <= scrollbarBinCap else { return nil }
    return Overlap(shift: bestShift, header: bestHeader, trimmed: bestTrimmed, columns: columns,
                   corner: bestCorner, localized: localized)
  }

  private mutating func appendBottom(_ rgba: [UInt8], keys: RowSignatures, match: Overlap, footer: Int) -> Bool {
    var footer = footer
    let available = frameHeight - match.header - match.shift
    let trimmed = max(match.trimmed, footer, min(refreshTail, available))
    var start = max(match.header, frameHeight - trimmed - match.shift)
    if footer > 0, height - trimmed + frameHeight - start > maximumHeight {
      let movesWithBody = ((frameHeight - footer)..<frameHeight).allSatisfy {
        rowsMatch($0, $0 - match.shift, in: keys, previous: keys)
      }
      if movesWithBody { footer = 0 }
    }
    let nextReferenceHeight = referenceHeight - trimmed + frameHeight - start
    let nextTail = max(match.corner, hasStaticEdges(in: keys, footer: footer) ? replacementTailHeight : 0)
    if recoveryProbe && nextReferenceHeight > height { return false }
    if recoveryProbe || nextReferenceHeight <= height {
      signatures = keys
      referenceHeight = nextReferenceHeight
      footerHeight = footer
      replacementTailHeight = nextTail
      matchedShift = match.shift
      appendResult = .reanchored
      return false
    }
    start += height - referenceHeight
    guard start >= match.header, start < frameHeight - footer else { return false }
    let contentCount = frameHeight - footer - start
    let count = min(contentCount, maximumHeight - (height - trimmed + footer))
    guard count > 0 else {
      capReached = true
      appendResult = .capped
      return false
    }
    let stride = width * 4
    guard Self.removeTail(byteCount: trimmed * stride, from: &chunks) else {
      appendResult = .invalid
      return false
    }
    chunks.append(Array(rgba[(start * stride)..<((start + count) * stride)]))
    outputColumns = match.columns
    replacementTailHeight = nextTail
    refreshTail = match.localized ? match.trimmed + nextReferenceHeight - height : 0
    if footer > 0 { chunks.append(Array(rgba[((frameHeight - footer) * stride)..<rgba.count])) }
    height = height - trimmed + count + footer
    referenceHeight = height
    footerHeight = footer
    signatures = keys
    capReached = count < contentCount || height == maximumHeight
    matchedShift = match.shift
    appendResult = .appended
    return true
  }
}

nonisolated struct ScrollingScreenshotHintState {
  enum Warning: Sendable { case normal, tooFast, lostTrack }

  private(set) var consecutiveFailures = 0
  private(set) var warning = Warning.normal
  private var fastFrames = 0
  private var calmFrames = 0
  private var unchangedSince: Duration?
  var shouldShowSlowScrollHint: Bool { warning != .normal }

  mutating func record(_ result: ScrollingScreenshotStitcher.AppendResult,
                       shift: Int? = nil, maximumShift: Int = 0, automaticScroll: Bool = false,
                       now: Duration = .zero) {
    if result != .unchanged { unchangedSince = nil }
    switch result {
    case .unmatched:
      fastFrames = 0
      calmFrames = 0
      consecutiveFailures = min(2, consecutiveFailures + 1)
      if automaticScroll || consecutiveFailures == 2 { warning = .lostTrack }
    case .appended:
      consecutiveFailures = 0
      if warning == .lostTrack { warning = .normal }
      guard let shift, shift > 0, maximumShift > 0 else { return }
      let fraction = Double(shift) / Double(maximumShift)
      fastFrames = fraction > 0.7 ? fastFrames + 1 : 0
      calmFrames = fraction < 0.5 ? calmFrames + 1 : 0
      if fraction > 0.85 || fastFrames >= 2 { warning = .tooFast }
      else if calmFrames >= 3 { warning = .normal }
    case .reanchored, .capped:
      self = Self()
    case .upward:
      self = Self()
    case .unchanged:
      if unchangedSince == nil { unchangedSince = now }
      if warning == .tooFast, let unchangedSince, now - unchangedSince >= .seconds(1) {
        warning = .normal
        fastFrames = 0
        calmFrames = 0
      }
    case .invalid:
      if automaticScroll { warning = .lostTrack }
    }
  }
}

#if canImport(CoreGraphics)
extension ScrollingScreenshotStitcher {
  nonisolated mutating func append(_ image: CGImage, awaitingScrollSettlement: Bool = false) -> Bool {
    guard image.width == width, image.height == frameHeight, width > 0, frameHeight > 0,
          width <= Int.max / 4 / frameHeight else { return rejectInvalidFrame() }
    let colorSpace = chunks.isEmpty ? ScreenshotColorSpace.rgb(image.colorSpace) : outputColorSpace
    var bytes = [UInt8](repeating: 0, count: width * frameHeight * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: frameHeight,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
        bitmapInfo: format) else { return false }
      context.setBlendMode(.copy)
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: frameHeight))
      return true
    }
    guard drawn else { return rejectInvalidFrame() }
    guard append(rgba: bytes, awaitingScrollSettlement: awaitingScrollSettlement) else { return false }
    sourceColorSpace = colorSpace
    return true
  }

  private nonisolated var outputColorSpace: CGColorSpace { sourceColorSpace ?? CGColorSpaceCreateDeviceRGB() }

  nonisolated var image: CGImage? {
    var copy = self
    return try? copy.takeImage(rows: 0..<height)
  }

  nonisolated mutating func takeImage(rows: Range<Int>, fileBacked: Bool = false) throws -> CGImage? {
    let columns = outputPixelColumns
    guard !chunks.isEmpty, !columns.isEmpty, !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= height
    else { return nil }
    defer { chunks.removeAll() }
    let sourceStride = width * 4
    let stride = columns.count * 4
    let byteCount = stride * rows.count
    let file = fileBacked ? Self.openTemporaryRaster() : nil
    guard !fileBacked || file != nil else { return nil }
    defer { if let file { fclose(file) } }
    var pixels = fileBacked ? nil : UnsafeMutableRawPointer.allocate(
      byteCount: byteCount, alignment: MemoryLayout<UInt32>.alignment
    )
    defer { pixels?.deallocate() }
    var row = 0
    for index in chunks.indices {
      try Task.checkCancellation()
      let chunk = chunks[index]
      chunks[index] = []
      let start = row
      row += chunk.count / sourceStride
      guard let overlap = (start..<row).overlap(with: rows) else { continue }
      let written = chunk.withUnsafeBytes { buffer -> Bool in
        let source = buffer.baseAddress! + (overlap.lowerBound - start) * sourceStride + columns.lowerBound * 4
        if stride == sourceStride {
          let count = overlap.count * stride
          if let file { return fwrite(source, 1, count, file) == count }
          (pixels! + (overlap.lowerBound - rows.lowerBound) * stride).copyMemory(from: source, byteCount: count)
        } else {
          for rowIndex in 0..<overlap.count {
            let input = source + rowIndex * sourceStride
            if let file {
              guard fwrite(input, 1, stride, file) == stride else { return false }
            } else {
              let offset = (overlap.lowerBound - rows.lowerBound + rowIndex) * stride
              (pixels! + offset).copyMemory(from: input, byteCount: stride)
            }
          }
        }
        return true
      }
      guard written else { return nil }
    }
    guard row >= rows.upperBound else { return nil }
    let provider: CGDataProvider
    if let file {
      guard fflush(file) == 0 else { return nil }
      let mapping = mmap(nil, byteCount, PROT_READ, MAP_PRIVATE, fileno(file), 0)
      guard let mapping, mapping != MAP_FAILED else { return nil }
      guard let mapped = CGDataProvider(dataInfo: nil, data: mapping, size: byteCount,
        releaseData: { _, bytes, count in munmap(UnsafeMutableRawPointer(mutating: bytes), count) }) else {
        munmap(mapping, byteCount)
        return nil
      }
      provider = mapped
    } else {
      guard let direct = CGDataProvider(dataInfo: nil, data: pixels!, size: byteCount,
        releaseData: { _, bytes, _ in UnsafeMutableRawPointer(mutating: bytes).deallocate() }) else { return nil }
      pixels = nil
      provider = direct
    }
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    return CGImage(width: columns.count, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: stride, space: outputColorSpace, bitmapInfo: CGBitmapInfo(rawValue: format),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  private nonisolated static func openTemporaryRaster() -> UnsafeMutablePointer<FILE>? {
    let template = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyRaster.XXXXXX").path
    var path = Array(template.utf8CString)
    return path.withUnsafeMutableBufferPointer { buffer in
      let path = buffer.baseAddress!
      let descriptor = mkstemp(path)
      guard descriptor >= 0 else { return nil }
      guard unlink(path) == 0, let file = fdopen(descriptor, "wb") else {
        close(descriptor)
        return nil
      }
      return file
    }
  }

  nonisolated private enum ImageBytes {
    static func chunkEnds(_ chunks: [[UInt8]]) -> [Int] {
      var end = 0
      return chunks.map {
        end += $0.count
        return end
      }
    }

    static func read(_ buffer: UnsafeMutableRawPointer, chunks: [[UInt8]], ends: [Int],
                     offset: Int, count: Int) -> Int {
      guard offset >= 0, count > 0 else { return 0 }
      var low = 0
      var high = ends.count
      while low < high {
        let middle = low + (high - low) / 2
        if ends[middle] <= offset { low = middle + 1 }
        else { high = middle }
      }
      var copied = 0
      for index in low..<ends.count {
        let position = offset + copied
        let start = index == 0 ? 0 : ends[index - 1]
        let size = min(count - copied, ends[index] - position)
        guard size > 0 else { continue }
        chunks[index].withUnsafeBytes { bytes in
          buffer.advanced(by: copied).copyMemory(from: bytes.baseAddress! + (position - start), byteCount: size)
        }
        copied += size
        if copied == count { break }
      }
      return copied
    }
  }

  nonisolated func thumbnail(maximumWidth: Int = 264, maximumHeight: Int = 120,
                             rows: Range<Int>? = nil) -> CGImage? {
    let rows = rows ?? 0..<height
    guard !chunks.isEmpty, !rows.isEmpty, maximumWidth > 0, maximumHeight > 0 else { return nil }
    let scale = min(1, Double(maximumWidth) / Double(imageWidth), Double(maximumHeight) / Double(rows.count))
    let thumbnailWidth = max(1, Int(Double(imageWidth) * scale))
    let thumbnailHeight = max(1, Int(Double(rows.count) * scale))
    let colorSpace = outputColorSpace
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let context = CGContext(data: nil, width: thumbnailWidth, height: thumbnailHeight,
      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: format)
    else { return nil }
    context.interpolationQuality = .low
    var row = 0
    for chunk in chunks {
      let chunkStart = row
      let chunkHeight = chunk.count / (width * 4)
      row += chunkHeight
      guard let overlap = (chunkStart..<row).overlap(with: rows) else { continue }
      let drawn = chunk.withUnsafeBytes { buffer -> Bool in
        guard let provider = CGDataProvider(dataInfo: nil, data: buffer.baseAddress!, size: buffer.count,
          releaseData: { _, _, _ in }),
          let source = CGImage(width: width, height: chunkHeight, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: format), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent) else { return false }
        let top = Double(overlap.lowerBound - rows.lowerBound) * Double(thumbnailHeight) / Double(rows.count)
        let bottom = Double(overlap.upperBound - rows.lowerBound) * Double(thumbnailHeight) / Double(rows.count)
        guard let cropped = source.cropping(to: CGRect(x: outputPixelColumns.lowerBound,
          y: overlap.lowerBound - chunkStart, width: imageWidth, height: overlap.count)) else { return false }
        context.draw(cropped, in: CGRect(x: 0, y: Double(thumbnailHeight) - bottom,
          width: Double(thumbnailWidth), height: bottom - top))
        return true
      }
      guard drawn else { return nil }
    }
    return context.makeImage()
  }

  nonisolated mutating func applyMosaic(_ edit: ScrollingScreenshotEdit) throws {
    guard !edit.cells.isEmpty else { return }
    let stride = width * 4
    let columnOffset = outputPixelColumns.lowerBound
    let ends = ImageBytes.chunkEnds(chunks)
    let groups = Dictionary(grouping: edit.cells, by: \.y).sorted { $0.key < $1.key }
    var chunkIndex = 0
    for (tileRow, cells) in groups {
      try Task.checkCancellation()
      let firstRow = tileRow * edit.blockSize
      let tileRows = firstRow..<min(height, firstRow + edit.blockSize)
      guard let visibleRows = tileRows.overlap(with: edit.rows) else { continue }
      let fills = cells.map { cell in
        let firstColumn = cell.x * edit.blockSize
        let columns = (firstColumn + columnOffset)..<(min(imageWidth, firstColumn + edit.blockSize) + columnOffset)
        var sums = SIMD4<UInt64>.zero
        var bytes = [UInt8](repeating: 0, count: columns.count * 4)
        for row in tileRows {
          bytes.withUnsafeMutableBytes { buffer in
            _ = ImageBytes.read(buffer.baseAddress!, chunks: chunks, ends: ends,
              offset: row * stride + columns.lowerBound * 4, count: buffer.count)
          }
          for pixel in Swift.stride(from: 0, to: bytes.count, by: 4) {
            sums &+= SIMD4(UInt64(bytes[pixel]), UInt64(bytes[pixel + 1]),
                          UInt64(bytes[pixel + 2]), UInt64(bytes[pixel + 3]))
          }
        }
        let count = UInt64(tileRows.count * columns.count)
        return (columns, SIMD4<UInt8>(truncatingIfNeeded: sums / count))
      }
      for row in visibleRows {
        let offset = row * stride
        while ends[chunkIndex] <= offset { chunkIndex += 1 }
        let localOffset = offset - (chunkIndex == 0 ? 0 : ends[chunkIndex - 1])
        chunks[chunkIndex].withUnsafeMutableBytes { buffer in
          for (columns, color) in fills {
            for column in columns { buffer.storeBytes(of: color, toByteOffset: localOffset + column * 4, as: SIMD4<UInt8>.self) }
          }
        }
      }
    }
  }
}

private extension Range<Int> {
  nonisolated func overlap(with other: Range<Int>) -> Range<Int>? {
    overlaps(other) ? clamped(to: other) : nil
  }
}

nonisolated struct ScrollingScreenshotEdit: Sendable {
  struct Cell: Hashable, Sendable { let x: Int; let y: Int }

  let width: Int
  let height: Int
  let blockSize: Int
  private(set) var rows: Range<Int>
  private(set) var cells: Set<Cell> = []

  init(width: Int, height: Int, blockSize: Int) {
    self.width = width
    self.height = height
    self.blockSize = max(1, blockSize)
    rows = 0..<height
  }

  mutating func crop(at fraction: CGFloat, top: Bool) {
    let row = Int((min(1, max(0, fraction)) * CGFloat(height)).rounded())
    rows = top ? min(row, rows.upperBound - 1)..<rows.upperBound
      : rows.lowerBound..<max(row, rows.lowerBound + 1)
  }

  mutating func paint(_ normalizedRect: CGRect) {
    let rect = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    guard !rect.isEmpty else { return }
    let x = Int(rect.minX * CGFloat(width)) / blockSize
    let y = Int(rect.minY * CGFloat(height)) / blockSize
    let lastX = (Int(ceil(rect.maxX * CGFloat(width))) - 1) / blockSize
    let lastY = (Int(ceil(rect.maxY * CGFloat(height))) - 1) / blockSize
    for row in y...lastY {
      for column in x...lastX { cells.insert(Cell(x: column, y: row)) }
    }
  }
}

nonisolated struct ScrollingScreenshotCadence {
  static let minimumDelay: Duration = .milliseconds(17)
  private var unchangedFrames = 0
  var isIdle: Bool { unchangedFrames >= 4 }

  mutating func delay(after result: ScrollingScreenshotStitcher.AppendResult, elapsed: Duration,
                      scrollIsActive: Bool = false, automaticScroll: Bool = false) -> Duration {
    unchangedFrames = result == .unchanged ? min(4, unchangedFrames + 1) : 0
    if automaticScroll {
      let interval: Duration = unchangedFrames >= 2 ? .milliseconds(100) : .milliseconds(50)
      return max(Self.minimumDelay, interval - max(.zero, elapsed))
    }
    if scrollIsActive { return Self.minimumDelay }
    return max(Self.minimumDelay, (isIdle ? .milliseconds(150) : .milliseconds(50)) - max(.zero, elapsed))
  }
}

actor ScrollingScreenshotProcessor {
  private static let inMemoryRasterPixelLimit = 16 * 1024 * 1024

  struct Output: Sendable {
    let data: Data
    let image: CGImage
    let preview: CGImage?
  }

  struct Update: Sendable {
    let thumbnail: CGImage?
    let width: Int
    let height: Int
    let capReached: Bool
    let showSlowScrollHint: Bool
    let warning: ScrollingScreenshotHintState.Warning
    let appendResult: ScrollingScreenshotStitcher.AppendResult
    let isTracking: Bool
    let matchedShift: Int?
    let maximumMatchableShift: Int
  }

  enum Failure: Error { case invalidFrame, unresolvedGap }
  enum ExportScope: Sendable { case continuous, confirmedPortion }

  private var stitcher: ScrollingScreenshotStitcher?
  private var needsPreview = false
  private var hintState = ScrollingScreenshotHintState()
  private var lossBeganAt: ContinuousClock.Instant?
  private let clockOrigin = ContinuousClock.now

  func append(_ image: CGImage?, refreshPreview: Bool, maximumPixels: Int,
              startsAutoScroll: Bool = false, automaticScroll: Bool = false,
              now: ContinuousClock.Instant = .now) throws -> Update {
    try Task.checkCancellation()
    let validFrame = image.flatMap { frame in
      frame.width > 0 && frame.height > 0 && frame.width <= maximumPixels / frame.height ? frame : nil
    }
    if stitcher == nil {
      guard let validFrame else { throw Failure.invalidFrame }
      stitcher = ScrollingScreenshotStitcher(width: validFrame.width, height: validFrame.height, maximumPixels: maximumPixels)
    }
    if startsAutoScroll { stitcher?.prepareForAutoScroll() }
    if let lossBeganAt, lossBeganAt.duration(to: now) >= ScrollingScreenshotStitcher.recoveryTimeout {
      stitcher?.markGap()
    }
    let automatic = automaticScroll || startsAutoScroll
    let previousWidth = stitcher!.imageWidth
    let changed = validFrame.map { stitcher!.append($0, awaitingScrollSettlement: automatic) }
      ?? stitcher!.rejectInvalidFrame()
    guard stitcher!.height > 0 else { throw Failure.invalidFrame }
    if stitcher!.isTracking {
      lossBeganAt = nil
      if hintState.consecutiveFailures > 0 || hintState.warning == .lostTrack { hintState = ScrollingScreenshotHintState() }
    } else if automatic && lossBeganAt == nil {
      lossBeganAt = now
    }
    hintState.record(stitcher!.appendResult, shift: stitcher!.matchedShift,
      maximumShift: stitcher!.maximumMatchableShift, automaticScroll: automatic || stitcher!.appendResult == .invalid,
      now: clockOrigin.duration(to: now))
    needsPreview = needsPreview || changed || previousWidth != stitcher!.imageWidth
    try Task.checkCancellation()
    let capped = stitcher!.capReached
    let thumbnail = needsPreview && (refreshPreview || capped || startsAutoScroll) ? stitcher!.thumbnail() : nil
    if thumbnail != nil { needsPreview = false }
    return Update(thumbnail: thumbnail, width: stitcher!.imageWidth, height: stitcher!.height,
      capReached: capped, showSlowScrollHint: hintState.shouldShowSlowScrollHint,
      warning: hintState.warning, appendResult: stitcher!.appendResult,
      isTracking: stitcher!.isTracking,
      matchedShift: stitcher!.matchedShift, maximumMatchableShift: stitcher!.maximumMatchableShift)
  }

  func editingPreview() throws -> Update? {
    try Task.checkCancellation()
    guard let stitcher, let thumbnail = stitcher.thumbnail(maximumHeight: 4096) else { return nil }
    return Update(thumbnail: thumbnail, width: stitcher.imageWidth, height: stitcher.height,
      capReached: stitcher.capReached, showSlowScrollHint: !stitcher.isTracking,
      warning: stitcher.isTracking ? .normal : .lostTrack,
      appendResult: stitcher.appendResult, isTracking: stitcher.isTracking, matchedShift: stitcher.matchedShift,
      maximumMatchableShift: stitcher.maximumMatchableShift)
  }

  func export(includePreview: Bool = false, edit: ScrollingScreenshotEdit? = nil, scope: ExportScope = .continuous,
              encodePNG: @Sendable (CGImage) -> Data? = ScrollingScreenshotProcessor.mappedPNG) throws -> Output? {
    guard scope == .confirmedPortion || stitcher?.isTracking != false else { throw Failure.unresolvedGap }
    guard let (image, preview) = try takeExportImages(includePreview: includePreview, edit: edit) else { return nil }
    try Task.checkCancellation()
    guard let data = encodePNG(image) else { return nil }
    try Task.checkCancellation()
    return Output(data: data, image: image, preview: preview)
  }

  private func takeExportImages(includePreview: Bool, edit: ScrollingScreenshotEdit?) throws
    -> (CGImage, CGImage?)? {
    defer {
      stitcher = nil
      needsPreview = false
      lossBeganAt = nil
      hintState = ScrollingScreenshotHintState()
    }
    try Task.checkCancellation()
    guard let rows = stitcher.map({ 0..<$0.height }) else { return nil }
    if let edit {
      guard edit.width == stitcher?.imageWidth, edit.height == rows.count else { return nil }
      try stitcher?.applyMosaic(edit)
    }
    let outputRows = edit?.rows ?? rows
    let preview = includePreview
      ? stitcher?.thumbnail(maximumWidth: 440, maximumHeight: 300, rows: outputRows) : nil
    guard let width = stitcher?.imageWidth else { return nil }
    let fileBacked = outputRows.count * width > Self.inMemoryRasterPixelLimit
    guard let image = try stitcher?.takeImage(rows: outputRows, fileBacked: fileBacked) else { return nil }
    return (image, preview)
  }

  private static func mappedPNG(_ image: CGImage) -> Data? {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
    defer { try? FileManager.default.removeItem(at: url) }
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return try? Data(contentsOf: url, options: .alwaysMapped)
  }
}
#endif
