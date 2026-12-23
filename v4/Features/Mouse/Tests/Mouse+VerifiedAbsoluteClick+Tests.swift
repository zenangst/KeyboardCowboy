import CoreGraphics
import Foundation
@testable import MouseFeature
import Testing

private enum AbsoluteClickScenario: CaseIterable {
  case verified, outsideWindow, onWindowEdge, offDisplay, changedFocus, mismatchedHit, lostAuthorization
  case overlay, sameAppOverlay, wrongOwner, wrongLayer, duplicateWindow, unavailableWindows
}

@Test(arguments: AbsoluteClickScenario.allCases, [Mouse.ClickKind.click, .rightClick])
private func `absolute click requires an uncovered verified original window`(
  _ scenario: AbsoluteClickScenario, _ kind: Mouse.ClickKind,
) throws {
  let point = CGPoint(x: -35, y: -15)
  let pid: pid_t = 1
  let window: CGWindowID = 42
  let windows = windowList(scenario, window: window, point: point)
  var prepared: [CGEventType] = []
  var sent: [CGEvent] = []
  let posted = try Mouse.AbsoluteClickChecks(
    stillMatchesFocusedHit: { location, originalWindow in
      #expect(location == point)
      #expect(originalWindow == window)
      let focusedWindow: CGWindowID = scenario == .changedFocus ? 43 : window
      let hitWindow: CGWindowID = scenario == .mismatchedHit ? 44 : window
      return focusedWindow == originalWindow && hitWindow == originalWindow
    },
    isOnDisplay: { location in
      #expect(location == point)
      return scenario != .offDisplay
    },
    onScreenWindows: { windows },
    stillAuthorized: { scenario != .lostAuthorization },
  )
  .post((-40, -20), target: (pid, window)) { location, verify in
    try Mouse.postClick((kind, location), canPost: { true },
                        stillVerified: verify,
                        makeEvent: { type, point, button in
                          prepared.append(type)
                          return CGEvent(
                            mouseEventSource: nil,
                            mouseType: type,
                            mouseCursorPosition: point,
                            mouseButton: button,
                          )
                        },
                        send: { sent.append($0) })
  }
  #expect(posted == (scenario == .verified))
  let pair: [CGEventType] = kind == .click ? [.leftMouseDown, .leftMouseUp] : [.rightMouseDown, .rightMouseUp]
  #expect(prepared == pair)
  #expect(sent.map(\.type) == (scenario == .verified ? pair : []))
  #expect(sent.map(\.location) == (scenario == .verified ? [point, point] : []))
}

@Test func `absolute click rejects points AX would round before verification or posting`() throws {
  let posted = try Mouse.AbsoluteClickChecks(
    stillMatchesFocusedHit: { _, _ in false },
    isOnDisplay: { _ in false },
    onScreenWindows: { nil },
    stillAuthorized: { false },
  )
  .post((16_777_212, 10), target: (1, 42)) { _, _ in
    Issue.record("Unexpected event preparation")
    return false
  }
  #expect(!posted)
}

private func windowList(_ scenario: AbsoluteClickScenario, window: CGWindowID, point: CGPoint) -> [[String: Any]]? {
  let frame = CGRect(x: -50, y: -30, width: 40, height: 40)
  func windowInfo(
    _ id: CGWindowID, owner: pid_t = 1, layer: Int = 0, bounds: CGRect,
  ) -> [String: Any] {
    [
      kCGWindowNumber as String: id,
      kCGWindowOwnerPID as String: owner,
      kCGWindowLayer as String: layer,
      kCGWindowBounds as String: bounds.dictionaryRepresentation,
    ]
  }

  let target = windowInfo(window, bounds: frame)
  return switch scenario {
  case .outsideWindow: [windowInfo(window, bounds: frame.offsetBy(dx: 100, dy: 0))]
  case .onWindowEdge: [windowInfo(window, bounds: CGRect(x: point.x, y: -30, width: 40, height: 40))]
  case .overlay: [windowInfo(43, owner: 2, layer: 20, bounds: frame), target]
  case .sameAppOverlay: [windowInfo(43, bounds: frame), target]
  case .wrongOwner: [windowInfo(window, owner: 2, bounds: frame)]
  case .wrongLayer: [windowInfo(window, layer: 20, bounds: frame)]
  case .duplicateWindow: [target, target]
  case .unavailableWindows: nil
  default:
    // A non-overlapping window above and an overlapping window below do not obscure the point.
    [windowInfo(43, bounds: frame.offsetBy(dx: 100, dy: 0)), target, windowInfo(44, bounds: frame)]
  }
}
