import AppKit
import SwiftHEXColors

class ColorImage {
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 128
    return cache
  }()

  static func from(_ colorHex: String) -> NSImage? {
    guard colorHex.utf8.prefix(10).count <= 9 else { return nil }
    let hex = colorHex.hasPrefix("#") ? colorHex.dropFirst() : colorHex[...]
    guard [3, 4, 6, 8].contains(hex.utf8.count),
          hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
      return nil
    }
    let key = hex.uppercased() as NSString
    if let image = cache.object(forKey: key) { return image }
    guard let color = NSColor(hexString: String(hex)) else { return nil }

    let image = NSImage(size: NSSize(width: 12, height: 12))
    image.lockFocus()
    color.drawSwatch(in: NSRect(x: 0, y: 0, width: 12, height: 12))
    image.unlockFocus()
    cache.setObject(image, forKey: key)

    return image
  }
}
