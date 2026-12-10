import CoreGraphics
import Testing
@testable import WindowFeature

private typealias Window = WindowFocus.SpaceRing.Window

private func window(
  _ id: CGWindowID, owner: pid_t = 10, width: CGFloat = 301, height: CGFloat = 201,
  alpha: Double = 1, onScreen: Bool = true, name: String = "",
) -> Window {
  .init(id: id, owner: owner, frame: CGRect(x: 0, y: CGFloat(id), width: width, height: height),
        alpha: alpha, isOnScreen: onScreen, ownerName: name)
}

@Test func `stage ring uses legacy filter and window server order in both directions`() {
  var ring = WindowFocus.StageRing()
  let a = window(30), b = window(10, owner: 20, alpha: 0.1), c = window(20)
  let rows = [
    a, window(1, onScreen: false), window(2, width: 300), window(3, height: 200),
    window(4, alpha: 0), window(5, name: "borders"), window(6, name: "WindowManager"),
    window(7, name: "Window Server"), window(0), b, c,
  ]
  #expect(rows.filter(\.isStageEligible) == [a, b, c])
  ring.observe(.init(windowID: a.id, owner: a.owner), in: rows)
  #expect(ring.select(.previous) == c.id)
  ring.cancelSelection()
  for target in [b, c, a] {
    #expect(ring.select(.next) == target.id)
    ring.observe(.init(windowID: target.id, owner: target.owner), in: rows)
  }
}

@Test func `stage ring prefers external focus history and drops missing predecessor`() {
  var ring = WindowFocus.StageRing()
  let a = window(1), b = window(2), c = window(3, owner: 20), d = window(4)
  ring.observe(.init(windowID: a.id, owner: a.owner), in: [a, b, c, d])
  // Clicking C puts it in the cursor slot. D is its backward neighbor, but A was last focused.
  ring.observe(.init(windowID: c.id, owner: c.owner), in: [c, a, b, d])
  #expect(ring.select(.previous) == a.id)
  ring.cancelSelection()
  ring.observe(.init(windowID: c.id, owner: c.owner), in: [c, b, d])
  #expect(ring.select(.previous) == d.id)
}

@Test func `saved app space and stage focus select different windows from the same inventory`() throws {
  let a = window(1), small = window(2, owner: 20, width: 200), app = window(3), stage = window(4, owner: 20)
  let rows = [a, stage, small, app]
  for (scope, target): (WindowFocus.SavedScope, Window) in [(.app, app), (.space, small), (.stage, stage)] {
    var ring = WindowFocus.StageRing()
    ring.observe(.init(windowID: a.id, owner: a.owner), in: rows, scope: scope)
    let selected = ring.select(.next)
    let next = try #require(selected)
    var raised: [CGWindowID] = []
    let result = try Operation.RaiseVerifiedWindow.run(
      id: next, windows: { rows }, identity: { $0.id }, isCurrent: { true }, raise: { raised.append($0.id) },
    )
    #expect(result == .raised && raised == [target.id])
    ring.observe(.init(windowID: target.id, owner: target.owner), in: rows, scope: scope)
    #expect(ring.select(.previous) == a.id)
  }
}

@Test func `stage selection does not raise after source or target changes`() throws {
  var ring = WindowFocus.StageRing()
  let source = window(1), target = window(2, owner: 20)
  ring.observe(.init(windowID: source.id, owner: source.owner), in: [source, target])
  let selected = ring.select(.next)
  let id = try #require(selected)
  for (frontmost, fresh) in [
    (target.owner, [source, target]), (source.owner, [source]),
    (source.owner, [source, window(id, owner: 30)]),
  ] {
    let result = try Operation.RaiseVerifiedWindow.run(
      id: id, windows: { [target] }, identity: { $0.id },
      isCurrent: {
        Operation.SpatialFocus.isSelectionCurrent(anchor: source, target: target, in: fresh,
                                                  originalAppIsFrontmost: frontmost == source.owner)
      },
      raise: { _ in Issue.record("Raised stale stage selection") },
    )
    #expect(result == .stale)
  }
}
