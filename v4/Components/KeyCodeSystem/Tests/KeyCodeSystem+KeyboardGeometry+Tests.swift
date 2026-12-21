import Carbon
import KeyCodeSystem
import Testing

private typealias Geometry = KeyCodeSystem.KeyboardGeometry

@Test(arguments: Geometry.allCases)
func `compact keyboard has unique keys within its bounds`(_ geometry: KeyCodeSystem.KeyboardGeometry) {
  let keys = geometry.keys
  #expect(Set(keys.map(\.id)).count == keys.count)
  for key in keys {
    #expect(key.x >= 0 && key.y >= 0 && key.width > 0 && key.height > 0)
    #expect(key.x + key.width <= Geometry.width && key.y + key.height <= Geometry.height)
  }
  let rectangles = keys.flatMap { key -> [CGRect] in
    if key.lowerInset == 0 {
      return [CGRect(x: key.x, y: key.y, width: key.width, height: key.height)]
    }
    return [
      CGRect(x: key.x, y: key.y, width: key.width, height: key.height / 2),
      CGRect(
        x: key.x + key.lowerInset,
        y: key.y + key.height / 2,
        width: key.width - key.lowerInset,
        height: key.height / 2,
      ),
    ]
  }
  for index in rectangles.indices {
    for other in rectangles.dropFirst(index + 1) {
      let overlap = rectangles[index].intersection(other)
      #expect(overlap.isEmpty)
    }
  }
}

@Test func `regional templates include their physical differences`() throws {
  func key(_ code: Int, in geometry: Geometry) -> Geometry.Key? { geometry.keys.first { $0.id == UInt16(code) } }
  #expect(key(kVK_ISO_Section, in: .ansi) == nil)
  #expect(key(kVK_ISO_Section, in: .iso) != nil)
  #expect(try #require(key(kVK_Return, in: .ansi)).height == 1)
  #expect(try #require(key(kVK_Return, in: .iso)).lowerInset > 0)
  for code in [kVK_JIS_Yen, kVK_JIS_Underscore, kVK_JIS_Eisu, kVK_JIS_Kana] {
    #expect(key(code, in: .jis) != nil)
    #expect(key(code, in: .ansi) == nil)
  }
  #expect(try #require(key(kVK_Space, in: .jis)).width < #require(key(kVK_Space, in: .ansi)).width)
}
