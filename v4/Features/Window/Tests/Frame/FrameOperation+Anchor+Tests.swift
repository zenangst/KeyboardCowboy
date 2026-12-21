import CoreGraphics
import Foundation
import Testing
@testable import WindowFeature

private let display = WindowManagement.Display(
  bounds: CGRect(x: -1000, y: -200, width: 1000, height: 700),
  visibleBounds: CGRect(x: -940, y: -170, width: 940, height: 640),
)
private let original = CGRect(x: -800, y: -100, width: 440, height: 390)

@Test(arguments: [
  (WindowManagement.Direction.topLeading, -920, -150, 450, 300),
  (.top, -920, -150, 900, 400),
  (.topTrailing, -470, -150, 450, 300),
  (.leading, -920, -150, 450, 600),
  (.trailing, -470, -150, 450, 600),
  (.bottomLeading, -920, 150, 450, 300),
  (.bottom, -920, 50, 900, 400),
  (.bottomTrailing, -470, 150, 450, 300),
])
func `anchor uses padded visible area for all directions`(
  direction: WindowManagement.Direction, x: Int, y: Int, width: Int, height: Int,
) throws {
  let anchor = try FrameOperation.Anchor(direction: direction, displays: [display], padding: 20)
  #expect(anchor.requestedFrame(for: original) == CGRect(x: x, y: y, width: width, height: height))
}

@Test func `anchor chooses smaller band on A tie and rejects unusable targets`() throws {
  let anchor = try FrameOperation.Anchor(direction: .leading, displays: [display], padding: 20)
  #expect(anchor.requestedFrame(for: CGRect(x: -800, y: -100, width: 375, height: 390))?.width == 300)
  #expect(anchor.requestedFrame(for: original.offsetBy(dx: 1200, dy: 0)) == nil)
  let noRoom = try FrameOperation.Anchor(direction: .bottomTrailing, displays: [display], padding: 320)
  #expect(noRoom.requestedFrame(for: original) == nil)
  #expect(throws: WindowManagement.AnchorError.invalidPadding) {
    try FrameOperation.Anchor(direction: .top, displays: [display], padding: .infinity)
  }
}

@Test func `anchor rounds inward with fractional padding`() throws {
  let anchor = try FrameOperation.Anchor(direction: .bottomTrailing, displays: [display], padding: 20.25)
  let result = try #require(anchor.requestedFrame(for: original))
  #expect(result.maxX == -21)
  #expect(result.maxY == 449)
  #expect(display.visibleBounds.insetBy(dx: 20.25, dy: 20.25).contains(result))
}

@Test func `anchor cycles only from A matching frame and wraps`() throws {
  let anchor = try FrameOperation.Anchor(direction: .bottomTrailing, displays: [display], padding: 20, mode: .cycle)
  let small = CGRect(x: -320, y: 250, width: 300, height: 200)
  let middle = CGRect(x: -470, y: 150, width: 450, height: 300)
  let large = CGRect(x: -620, y: 50, width: 600, height: 400)
  #expect(anchor.requestedFrame(for: small) == middle)
  #expect(anchor.requestedFrame(for: middle) == large)
  #expect(anchor.requestedFrame(for: large) == small)
  #expect(anchor.requestedFrame(for: middle.offsetBy(dx: -2, dy: 0)) == middle)
  #expect(anchor.requestedFrame(for: middle.insetBy(dx: 0, dy: 5)) == middle)
}

@Test func `cardinal cycle uses its anchored axis and skips identical bands`() throws {
  let top = try FrameOperation.Anchor(direction: .top, displays: [display], padding: 20, mode: .cycle)
  let small = CGRect(x: -920, y: -150, width: 900, height: 200)
  #expect(top.requestedFrame(for: small) == CGRect(x: -920, y: -150, width: 900, height: 300))
  let tiny = CGRect(x: 0, y: 0, width: 4, height: 3)
  let leading = try FrameOperation.Anchor(
    direction: .leading,
    displays: [.init(bounds: tiny, visibleBounds: tiny)],
    padding: 0,
    mode: .cycle,
  )
  #expect(leading.requestedFrame(for: CGRect(x: 0, y: 0, width: 2, height: 3)) == CGRect(
    x: 0,
    y: 0,
    width: 3,
    height: 3,
  ))
}

@Test func `anchor fits known minimum before positioning and cycles distinct frames`() throws {
  let anchor = try FrameOperation.Anchor(
    direction: .bottomTrailing,
    displays: [display],
    padding: 20,
    mode: .cycle,
    minimumSize: CGSize(width: 450, height: 299.5),
  )
  let minimum = CGRect(x: -470, y: 150, width: 450, height: 300)
  let large = CGRect(x: -620, y: 50, width: 600, height: 400)
  #expect(anchor.requestedFrame(for: original) == minimum)
  #expect(anchor.requestedFrame(for: minimum) == large)
  #expect(anchor.requestedFrame(for: large) == minimum)
}

@Test func `anchor rejects invalid minimum or one that cannot fit`() throws {
  #expect(throws: WindowManagement.AnchorError.invalidMinimumSize) {
    try FrameOperation.Anchor(
      direction: .top,
      displays: [display],
      padding: 20,
      minimumSize: CGSize(width: -1, height: 200),
    )
  }
  let tooWide = try FrameOperation.Anchor(
    direction: .top,
    displays: [display],
    padding: 20,
    minimumSize: CGSize(width: 900.25, height: 200),
  )
  #expect(tooWide.requestedFrame(for: original) == nil)
}

@Test func `anchor continues from A clamped band only for the matching window`() throws {
  let anchor = try FrameOperation.Anchor(direction: .top, displays: [display], padding: 20, mode: .cycle)
  let small = CGRect(x: -920, y: -150, width: 900, height: 200)
  let clamped = CGRect(x: -920, y: -150, width: 900, height: 230)
  let middle = CGRect(x: -920, y: -150, width: 900, height: 300)
  let launch = Date(timeIntervalSince1970: 100)
  let point = WindowManagement.AnchorCyclePoint(
    pid: 42,
    launchDate: launch,
    id: 12,
    direction: .top,
    requested: small,
    observed: clamped,
  )
  func band(
    id: CGWindowID = 12,
    direction: WindowManagement.Direction = .top,
    date: Date = launch,
    cg: CGRect = clamped,
  ) -> CGRect? {
    point.band(in: (42, date), id: id, direction: direction, current: clamped, onScreen: cg)
  }
  #expect(anchor.requestedFrame(for: clamped, continuingFrom: band()) == middle)
  #expect(anchor.requestedFrame(for: clamped, continuingFrom: band(id: 13)) == small)
  #expect(band(direction: .bottom) == nil)
  #expect(band(date: launch + 1) == nil)
  #expect(band(cg: clamped.offsetBy(dx: 2, dy: 0)) == nil)
  #expect(anchor.requestedFrame(for: clamped, continuingFrom: small.offsetBy(dx: 1, dy: 0)) == small)
}
