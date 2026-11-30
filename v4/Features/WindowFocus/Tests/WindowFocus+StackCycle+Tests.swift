import CoreGraphics
import Testing
import WindowFocusFeature

private func stackWindow(_ id: CGWindowID, x: CGFloat = -300, width: CGFloat = 100) -> WindowFocus.SpatialWindow {
  .init(id: id, frame: CGRect(x: x, y: 420, width: width, height: 100))
}

@Test func stackCyclesInCapturedOrderAfterRaisesAndWraps() {
  let a = stackWindow(1)
  let b = stackWindow(2, x: -280)
  let c = stackWindow(3, x: -260)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, b, c], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [a, c, b], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [b, a, c], focusedWindowID: b.id) == c.id)
  #expect(cycle.select(windows: [c, b, a], focusedWindowID: c.id) == a.id)
}

@Test func stackOnlyIncludesSubstantialDirectOverlapBehindTheAnchor() {
  let anchor = stackWindow(1)
  let inFront = stackWindow(2)
  let half = stackWindow(3, x: -250)
  let chain = stackWindow(4, x: -201)
  let edgeTouch = stackWindow(5, x: -200)
  let nested = stackWindow(6, width: 30)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [inFront, anchor, half, chain, edgeTouch, nested], focusedWindowID: anchor.id) == half.id)
  #expect(cycle.select(windows: [half, inFront, anchor, chain, edgeTouch, nested], focusedWindowID: half.id) == nested.id)
  #expect(cycle.select(windows: [nested, half, inFront, anchor, chain, edgeTouch], focusedWindowID: nested.id) == anchor.id)
}

@Test func stackSkipsMissingMembersAndReanchorsOnOutsideFocusOrReset() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let c = stackWindow(3)
  let d = stackWindow(4, x: 500)
  let e = stackWindow(5, x: 520)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, b, c, d, e], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [a, c, d, e], focusedWindowID: a.id) == c.id)
  #expect(cycle.select(windows: [d, a, b, c, e], focusedWindowID: d.id) == e.id)
  #expect(cycle.select(windows: [d, e], focusedWindowID: a.id) == nil)
  #expect(cycle.select(windows: [a, c, b], focusedWindowID: a.id) == c.id)
  cycle.reset()
  #expect(cycle.select(windows: [a, b, c], focusedWindowID: a.id) == b.id)
}
