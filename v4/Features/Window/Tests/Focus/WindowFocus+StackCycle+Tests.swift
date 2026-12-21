import CoreGraphics
import Testing
@testable import WindowFeature

private func stackWindow(_ id: CGWindowID, x: CGFloat = -300, width: CGFloat = 100) -> WindowFocus.SpatialWindow {
  .init(id: id, frame: CGRect(x: x, y: 420, width: width, height: 100))
}

@Test func `stack cycles in captured order after raises and wraps`() {
  let a = stackWindow(1)
  let b = stackWindow(2, x: -280)
  let c = stackWindow(3, x: -260)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, b, c], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [a, c, b], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [b, a, c], focusedWindowID: b.id) == c.id)
  #expect(cycle.select(windows: [c, b, a], focusedWindowID: c.id) == a.id)
}

@Test func `stack wraps past verified non key overlays in both directions`() {
  let a = stackWindow(1)
  let overlayB = stackWindow(20)
  let b = stackWindow(2)
  let c = stackWindow(3)
  let overlayA = stackWindow(10)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, overlayB, b, c, overlayA], focusedWindowID: a.id) == overlayB.id)
  #expect(cycle.target(.next, from: a.id, excluding: [overlayB.id]) == b.id)
  #expect(cycle.target(.next, from: b.id, excluding: []) == c.id)
  #expect(cycle.target(.next, from: c.id, excluding: [overlayA.id]) == a.id)
  #expect(cycle.target(.previous, from: a.id, excluding: [overlayA.id]) == c.id)
  #expect(cycle.target(.previous, from: c.id, excluding: []) == b.id)
  #expect(cycle.target(.previous, from: b.id, excluding: [overlayB.id]) == a.id)
  #expect(cycle.target(.next, from: a.id, excluding: [overlayA.id, overlayB.id, b.id, c.id]) == nil)
}

@Test func `stack only includes substantial direct overlap behind the anchor`() {
  let anchor = stackWindow(1)
  let inFront = stackWindow(2)
  let half = stackWindow(3, x: -250)
  let chain = stackWindow(4, x: -201)
  let edgeTouch = stackWindow(5, x: -200)
  let nested = stackWindow(6, width: 30)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [inFront, anchor, half, chain, edgeTouch, nested], focusedWindowID: anchor.id) == half
    .id)
  #expect(cycle.select(windows: [half, inFront, anchor, chain, edgeTouch, nested], focusedWindowID: half.id) == nested
    .id)
  #expect(cycle.select(windows: [nested, half, inFront, anchor, chain, edgeTouch], focusedWindowID: nested.id) == anchor
    .id)
}

@Test func `stack skips missing members and reanchors on outside focus or reset`() {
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

@Test func `stack reverses from the focused member despite repeated raises`() {
  var inventory = (1 ... 5).map { stackWindow(CGWindowID($0)) }
  var cycle = WindowFocus.StackCycle()
  var focused: CGWindowID = 1

  func step(_ direction: WindowFocus.StackCycle.Direction, expected: CGWindowID) {
    #expect(cycle.select(direction, windows: inventory, focusedWindowID: focused) == expected)
    focused = expected
    if let index = inventory.firstIndex(where: { $0.id == expected }) {
      inventory.insert(inventory.remove(at: index), at: 0)
    }
  }

  for expected: CGWindowID in [2, 3, 4, 5, 1, 2, 3] { step(.next, expected: expected) }
  for expected: CGWindowID in [2, 1, 5, 4, 3] { step(.previous, expected: expected) }
  step(.next, expected: 4)
  focused = 1
  step(.next, expected: 2)
  step(.next, expected: 3)
  step(.previous, expected: 2)
  step(.previous, expected: 1)
  focused = 3 // An external focus jump does not redefine Previous.
  step(.previous, expected: 2)
}

@Test func `stack inserts new windows without moving survivors`() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let c = stackWindow(3)
  let d = stackWindow(4)
  let added = stackWindow(8)
  let back = stackWindow(9)
  let outside = stackWindow(10, x: 500)
  var cycle = WindowFocus.StackCycle()
  #expect(cycle.select(windows: [a, b, c, d], focusedWindowID: a.id) == b.id)

  let inventory = [b, a, added, c, d, back, outside]
  #expect(cycle.select(windows: inventory, focusedWindowID: b.id) == added.id)
  #expect(cycle.select(.previous, windows: inventory, focusedWindowID: c.id) == added.id)
  #expect(cycle.select(windows: inventory, focusedWindowID: d.id) == back.id)
  #expect(cycle.select(windows: inventory, focusedWindowID: back.id) == a.id)

  let afterClose = inventory.filter { $0.id != b.id }
  #expect(cycle.select(.previous, windows: afterClose, focusedWindowID: added.id) == a.id)
  #expect(cycle.select(windows: afterClose, focusedWindowID: added.id) == c.id)
}

@Test func `stack uses the live member behind A newly focused window as tie breaker`() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let c = stackWindow(3)
  let new = stackWindow(8)
  var cycle = WindowFocus.StackCycle()
  #expect(cycle.select(windows: [a, b, c], focusedWindowID: a.id) == b.id)

  // C has been raised above B. In live order, the new member is before B;
  // the captured order becomes A, new, B, C, not C, new, B, A.
  let live = [c, new, b, a]
  #expect(cycle.select(.previous, windows: live, focusedWindowID: new.id) == a.id)
  #expect(cycle.select(windows: live, focusedWindowID: new.id) == b.id)
  #expect(cycle.select(windows: live, focusedWindowID: b.id) == c.id)
}

@Test func `stack drops A moved member and reinserts it without reordering survivors`() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let c = stackWindow(3)
  let d = stackWindow(4)
  let movedB = stackWindow(b.id, x: 500)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, b, c, d], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [a, movedB, c, d], focusedWindowID: a.id) == c.id)
  #expect(cycle.select(.previous, windows: [c, movedB, d, a], focusedWindowID: c.id) == a.id)
  #expect(cycle.select(windows: [c, b, d, a], focusedWindowID: c.id) == b.id)
  #expect(cycle.select(windows: [b, d, c, a], focusedWindowID: b.id) == d.id)
  #expect(cycle.select(.previous, windows: [d, b, c, a], focusedWindowID: d.id) == b.id)
  #expect(cycle.select(windows: [d, b, c, a], focusedWindowID: d.id) == a.id)
}

@Test func `stack adds an already visible window when it moves into overlap`() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let outsider = stackWindow(3, x: 500)
  let entered = stackWindow(outsider.id, x: -280)
  let inFront = stackWindow(4)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [inFront, a, b, outsider], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [b, inFront, a, entered], focusedWindowID: b.id) == entered.id)
  #expect(cycle.select(windows: [entered, b, inFront, a], focusedWindowID: entered.id) == a.id)
}

@Test func `stack rechecks other windows against the moved reference`() {
  let a = stackWindow(1)
  let b = stackWindow(2)
  let c = stackWindow(3, x: 520)
  let movedA = stackWindow(a.id, x: 500)
  var cycle = WindowFocus.StackCycle()

  #expect(cycle.select(windows: [a, b, c], focusedWindowID: a.id) == b.id)
  #expect(cycle.select(windows: [movedA, b, c], focusedWindowID: a.id) == c.id)
  #expect(cycle.select(.previous, windows: [c, movedA, b], focusedWindowID: c.id) == a.id)
}
