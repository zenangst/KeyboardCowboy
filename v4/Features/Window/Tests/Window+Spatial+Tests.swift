import CoreGraphics
import Testing
import WindowFeature

@Test func executionContextRejectsAChangedPinnedWindowAndAllowsUnpinnedFocus() {
  let pinned = Window.ExecutionContext(processIdentifier: 42, expectedWindowID: 100)
  #expect(pinned.processIdentifier == 42)
  #expect(pinned.accepts(100))
  #expect(!pinned.accepts(101))
  #expect(Window.ExecutionContext(processIdentifier: 42).accepts(101))
}

@MainActor
@Test func spatialWindowAndFocusAreAvailableThroughWindowFeature() {
  let frame = CGRect(x: -200, y: 100, width: 500, height: 400)
  let window = Window.Spatial.Window(id: 42, frame: frame)
  #expect(window.id == 42)
  #expect(window.frame == frame)

  let focus = Window.Spatial.Focus()
  focus.reset()
}
