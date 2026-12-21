import CoreGraphics
import Foundation
@testable import MouseFeature
import Testing

@Test(
  arguments: [Mouse.Anchor.leading, .topLeading, .trailing],
  ["caret", "selection", "wrapped", "multiple", "shifted", "scrolled", "resized", "short", "boundary", "overflow"],
)
func `editor anchors stay inside one stable visual row`(anchor: Mouse.Anchor, scenario: String) throws {
  let range = NSRange(location: scenario == "overflow" ? Int.max - 1 : 7, length: scenario == "caret" ? 0 : 3)
  let height: CGFloat = switch scenario {
  case "short": 5
  case "boundary": anchor == .topLeading ? 6 : 10
  case "multiple": 40
  default: 20
  }
  var reads = 0
  func resolve() throws -> CGPoint {
    let frame = try Mouse.textRangeFrame(at: anchor, applicationBundleIdentifier: "com.apple.dt.Xcode", selection: {
      reads += 1
      return scenario == "shifted" && reads > 1 ? NSRange(location: 8, length: 3) : range
    }, bounds: { requested in
      #expect(scenario != "overflow")
      let moved = scenario == "scrolled" && reads > 1 || scenario == "wrapped" && requested.location == range.upperBound
      return CGRect(
        x: 100,
        y: moved ? 60 : 40,
        width: requested.length == 0 ? 0 : 8,
        height: requested.length == 0 && scenario == "multiple" ? 20 : height,
      )
    }, controlFrame: { CGRect(x: 0, y: 0, width: scenario == "resized" && reads > 1 ? 500 : 600, height: 400) })
    return anchor.point(in: frame)
  }
  if ["caret", "selection"].contains(scenario) || scenario == "boundary" && anchor == .topLeading {
    #expect(try resolve().y == (anchor == .topLeading ? 45 : 55))
  } else {
    #expect(throws: Mouse.TargetError.unverifiedLine) { try resolve() }
  }
}

@Test(arguments: [
  (Mouse.Anchor.leading, CGPoint(x: -87, y: 30)),
  (.top, CGPoint(x: -77, y: 25)),
  (.custom(x: -8, y: 10), CGPoint(x: -3, y: 15)),
])
func `xcode noncenter anchors use legacy editor increments`(_ anchor: Mouse.Anchor, _ expected: CGPoint) throws {
  let bounds = CGRect(x: 40, y: 20, width: 20, height: 10)
  let frame = try Mouse.textTargetFrame(bounds, at: anchor, applicationBundleIdentifier: "com.apple.dt.Xcode") {
    CGRect(x: -100, y: 0, width: 400, height: 200)
  }
  #expect(anchor.point(in: frame) == expected)
}

@Test(arguments: [0, 10, 11, 20, 100])
func `trailing selection cannot target the next pane`(width: Int) throws {
  func frame() throws -> CGRect {
    try Mouse.textTargetFrame(
      CGRect(x: 40, y: 20, width: width, height: 10),
      at: .trailing,
      applicationBundleIdentifier: "com.apple.dt.Xcode",
    ) {
      CGRect(x: -100, y: 0, width: 400, height: 200)
    }
  }
  if width >= 11 {
    #expect(throws: Mouse.TargetError.outsideControl) { try frame() }
  } else {
    #expect(try Mouse.Anchor.trailing.point(in: frame()) == CGPoint(x: 289 + width, y: 30))
  }
}

@Test func `xcode center and other apps do not read control frame`() throws {
  let bounds = CGRect(x: 40, y: 20, width: 20, height: 10)
  func unexpectedFrame() -> CGRect {
    Issue.record("Unexpected control frame read")
    return .zero
  }

  #expect(try Mouse.textTargetFrame(
    bounds,
    at: .center,
    applicationBundleIdentifier: "com.apple.dt.Xcode",
    controlFrame: unexpectedFrame,
  ) == bounds)
  #expect(try Mouse.textTargetFrame(
    bounds,
    at: .leading,
    applicationBundleIdentifier: "com.apple.TextEdit",
    controlFrame: unexpectedFrame,
  ) == bounds)
}

@Test func `xcode noncenter anchor propagates control frame failure`() {
  enum Failure: Error { case missingFrame }
  #expect(throws: Failure.missingFrame) {
    try Mouse.textTargetFrame(.zero, at: .leading, applicationBundleIdentifier: "com.apple.dt.Xcode") {
      throw Failure.missingFrame
    }
  }
}
