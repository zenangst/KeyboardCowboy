import CoreGraphics
import Testing
import WindowFeature

@Test func `frame is available through window feature`() {
  let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
  let display = Window.Frame.Display(bounds: bounds, visibleBounds: bounds)
  #expect(display.visibleBounds == bounds)
}
