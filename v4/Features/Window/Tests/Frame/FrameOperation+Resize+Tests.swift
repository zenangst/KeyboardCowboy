import CoreGraphics
import Testing
@testable import WindowFeature

private let original = CGRect(x: -400, y: 100, width: 200, height: 100)

@Test func `resize chain preflights every edge before moving`() {
  let bounds = CGRect(x: 0, y: 0, width: 1600, height: 1200)
  let displays = [WindowManagement.Display(bounds: bounds, visibleBounds: bounds)]
  let start = CGRect(x: 120, y: 120, width: 1100, height: 900)
  let grow: [WindowManagement.ResizeStep] = [
    .init(.grow, .top, distance: 40, padding: 8),
    .init(.grow, .bottom, distance: 40, padding: 8),
    .init(.grow, .trailing, distance: 20, padding: 8),
    .init(.grow, .leading, distance: 20, padding: 8),
  ]
  let shrink: [WindowManagement.ResizeStep] = [
    .init(.shrink, .bottom, distance: 400, padding: 0),
    .init(.shrink, .leading, distance: 300, padding: 0),
    .init(.shrink, .trailing, distance: 300, padding: 0),
    .init(.shrink, .top, distance: 400, padding: 0),
  ]
  for (steps, expected) in [(grow, start.insetBy(dx: -20, dy: -40)), (shrink, start.insetBy(dx: 300, dy: 400))] {
    #expect(WindowManagement.combinedResizeFrame(from: start, steps: steps, displays: displays) == expected)
  }
  #expect(WindowManagement.combinedResizeFrame(from: start, steps: [], displays: displays) == nil)
  #expect(WindowManagement
    .combinedResizeFrame(from: start.offsetBy(dx: -100, dy: 0), steps: grow, displays: displays) == nil)
  #expect(WindowManagement
    .combinedResizeFrame(from: start.insetBy(dx: 0, dy: 50), steps: shrink, displays: displays) == nil)
  #expect(WindowManagement
    .combinedResizeFrame(from: start.insetBy(dx: 250, dy: 0), steps: shrink, displays: displays) == nil)
}

@Test(arguments: [
  (WindowManagement.Direction.topLeading, -1, -1), (.top, 0, -1), (.topTrailing, 1, -1),
  (.leading, -1, 0), (.trailing, 1, 0),
  (.bottomLeading, -1, 1), (.bottom, 0, 1), (.bottomTrailing, 1, 1),
])
func `grow moves only selected edges and shrink reverses it`(
  direction: WindowManagement.Direction,
  x: Int,
  y: Int,
) throws {
  let grow = try FrameOperation.Resize(change: .grow, direction: direction, distance: 25, constraint: .unconstrained)
  let shrink = try FrameOperation.Resize(
    change: .shrink,
    direction: direction,
    distance: 25,
    constraint: .unconstrained,
  )
  let expected = CGRect(
    x: original.minX + CGFloat(min(0, x) * 25),
    y: original.minY + CGFloat(min(0, y) * 25),
    width: original.width + CGFloat(abs(x) * 25),
    height: original.height + CGFloat(abs(y) * 25),
  )
  #expect(grow.requestedFrame(for: original) == expected)
  #expect(shrink.requestedFrame(for: expected) == original)
}

@Test func `constrained growth stops at padded bounds without moving opposite edges`() throws {
  let display = WindowManagement.Display(
    bounds: CGRect(x: -800, y: -200, width: 800, height: 800),
    visibleBounds: CGRect(x: -750, y: -170, width: 750, height: 750),
  )
  let operation = try FrameOperation.Resize(
    change: .grow,
    direction: .topLeading,
    distance: 600,
    constraint: .visibleArea(displays: [display], padding: 20),
  )
  #expect(operation.requestedFrame(for: original) == CGRect(x: -730, y: -150, width: 530, height: 350))
  #expect(operation.requestedFrame(for: original.offsetBy(dx: 250, dy: 0)) == nil)
}

@Test func `shrink never requests zero or negative size`() throws {
  let operation = try FrameOperation.Resize(
    change: .shrink,
    direction: .topLeading,
    distance: 500,
    constraint: .unconstrained,
  )
  #expect(operation.requestedFrame(for: original) == CGRect(x: -201, y: 199, width: 1, height: 1))
}

@Test func `resize rejects invalid inputs and zero distance preserves the frame`() throws {
  #expect(throws: WindowManagement.ResizeError.invalidDistance) {
    try FrameOperation.Resize(change: .shrink, direction: .bottom, distance: .nan, constraint: .unconstrained)
  }
  #expect(throws: WindowManagement.ResizeError.invalidPadding) {
    try FrameOperation.Resize(
      change: .grow,
      direction: .trailing,
      distance: 10,
      constraint: .visibleArea(displays: [], padding: -1),
    )
  }
  let operation = try FrameOperation.Resize(change: .grow, direction: .top, distance: 0, constraint: .unconstrained)
  #expect(operation.requestedFrame(for: original) == original)
}
