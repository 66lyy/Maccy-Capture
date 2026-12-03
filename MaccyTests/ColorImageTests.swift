import Testing
@testable import Maccy

@MainActor
struct ColorImageTests {
  @Test("Color image from hex", arguments: ["fff", "#ff8942", "abcd", "#12345678"])
  func colorImageFromHex(hex: String) {
    #expect(ColorImage.from(hex) != nil)
  }

  @Test("Color image from non-hex string")
  func colorImageFromNonHexString() {
    #expect(ColorImage.from("foo") == nil)
  }

  @Test("Equivalent hex strings reuse the color swatch")
  func reusesColorSwatch() throws {
    let image = try #require(ColorImage.from("#aBc123"))
    #expect(ColorImage.from("ABC123") === image)
  }

  @Test("Invalid or oversized titles are not parsed as colors", arguments: [
    "", "#", "12", "+fff", "-fff", "12345", "#123456789", " 123456", "ＦＦＦ", String(repeating: "f", count: 100_000)
  ])
  func invalidColorTitles(title: String) {
    #expect(ColorImage.from(title) == nil)
  }
}
