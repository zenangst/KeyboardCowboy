import SwiftUI

public extension Color {
  init(hex string: String) {
    var hex = string.hasPrefix("#")
      ? String(string.dropFirst())
      : string

    guard [3, 4, 6, 8].contains(hex.count) else {
      self = Color(red: 1.0, green: 0.0, blue: 1.0)
      return
    }

    if hex.count == 3 || hex.count == 4 {
      for (index, char) in hex.enumerated() {
        hex.insert(char, at: hex.index(hex.startIndex, offsetBy: index * 2))
      }
    }

    if hex.count == 6 {
      hex.append("FF")
    }

    guard let intCode = Int(hex, radix: 16) else {
      self = Color(red: 1.0, green: 0.0, blue: 1.0)
      return
    }

    let red = Double((intCode >> 24) & 0xFF) / 255.0
    let green = Double((intCode >> 16) & 0xFF) / 255.0
    let blue = Double((intCode >> 8) & 0xFF) / 255.0
    let alpha = Double((intCode >> 0) & 0xFF) / 255.0

    self = Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
  }

  static func hex(_ string: String) -> Color {
    Color(hex: string)
  }

  func toHex() -> String {
    let rgb = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    return "#" + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
      .map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }
      .joined()
  }
}
