@testable import Bonzai
import SwiftUI
import Testing

@Test func `surface layout uses brand levels and keeps the last one`() {
  let outer = SurfaceStyle.Layout(padding: 24, cornerRadius: 16)
  let middle = SurfaceStyle.Layout(padding: 12, cornerRadius: 8)
  let inner = SurfaceStyle.Layout(padding: 6, cornerRadius: 4)
  let style = SurfaceStyle(outer: outer, nested: [middle, inner], background: Color.clear)

  #expect(style.layout(atDepth: 0) == outer)
  #expect(style.layout(atDepth: 1) == middle)
  #expect(style.layout(atDepth: 2) == inner)
  #expect(style.layout(atDepth: 20) == inner)
  #expect(SurfaceStyle(outer: outer, background: Color.clear).layout(atDepth: 2) == outer)
}
