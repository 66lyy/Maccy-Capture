import CryptoKit
import Foundation
import SwiftData

@Model
class HistoryItemContent {
  @Attribute(originalName: "type")
  private var storedType: String = ""
  @Attribute(originalName: "value")
  private var storedValue: Data?

  var type: String {
    get { storedType }
    set {
      storedType = newValue
      fingerprintDigest = nil
    }
  }
  var value: Data? {
    get { storedValue }
    set {
      storedValue = newValue
      fingerprintDigest = nil
    }
  }
  var fingerprintDigest: Data?

  var fingerprint: Data {
    if let fingerprintDigest { return fingerprintDigest }
    var digest = SHA256()
    digest.update(data: Data(SHA256.hash(data: Data(type.utf8))))
    digest.update(data: Data([value == nil ? 0 : 1]))
    if let value { digest.update(data: value) }
    let fingerprint = Data(digest.finalize())
    if modelContext?.container.configurations.allSatisfy(\.allowsSave) != false {
      fingerprintDigest = fingerprint
    }
    return fingerprint
  }

  @Relationship
  var item: HistoryItem?

  init(type: String, value: Data? = nil) {
    self.storedType = type
    self.storedValue = value
  }
}
