import CoreGraphics
import Testing
import WindowFeature

@Test func `tiling is available through window feature`() {
  let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
  let target = Window.Tiling.targetFrame(for: .left, window: bounds, in: bounds, margin: 0)
  #expect(target == CGRect(x: 0, y: 0, width: 50, height: 100))
}
