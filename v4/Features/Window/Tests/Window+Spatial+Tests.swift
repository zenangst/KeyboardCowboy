import CoreGraphics
import Testing
import WindowFeature

@MainActor
@Test func spatialWindowAndFocusAreAvailableThroughWindowFeature() {
  let frame = CGRect(x: -200, y: 100, width: 500, height: 400)
  let window = Window.Spatial.Window(id: 42, frame: frame)
  #expect(window.id == 42)
  #expect(window.frame == frame)

  let focus = Window.Spatial.Focus()
  focus.reset()
}
