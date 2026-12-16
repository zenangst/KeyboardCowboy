import CoreGraphics
import Testing
@testable import UIAutomationFeature

private enum StaticTextScenario: CaseIterable {
  case unique, noExactMatch, duplicate, newDuplicate, incomplete, replacedTarget
  case staleApp, staleWindow, movedTarget, changedValue, differentHit, noHit, invalidPoint, outsideWindow, cancelled
  case changedBeforeSend, cancelledBeforeSend
  case missingParent, reparented, replacedMenuBeforeSend, duplicateBeforeSend
}

private enum StaticTextFixtureError: Error { case traversalLimit, noHit }

@Test(arguments: StaticTextScenario.allCases)
private func `only the verified unique static text reaches the effect`(scenario: StaticTextScenario) throws {
  let window = 1
  let target = 2
  let decoy = 3
  let value = "Stop Capture"
  let point = CGPoint(x: -120, y: 45)
  var searches = 0
  var hitChecked = false
  var preparingEffect = false
  var effects: [CGPoint] = []

  func run() throws -> Bool {
    try UIAutomation.withVerifiedUniqueStaticText(
      value: value,
      isFrontmost: { scenario != .staleApp || !hitChecked },
      focusedWindow: { scenario == .staleWindow && hitChecked ? 9 : window },
      traverse: { root, visit in
        #expect(root == window)
        searches += 1
        try visit(decoy)
        if scenario != .noExactMatch {
          try visit(scenario == .replacedTarget && searches == 2 ? 6 : target)
        }
        try visit(4) // Exact value on the wrong role.
        try visit(5) // Case mismatch.
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) || (scenario == .duplicateBeforeSend && preparingEffect) {
          try visit(6)
        }
        if scenario == .incomplete {
          throw StaticTextFixtureError.traversalLimit
        }
      },
      role: { $0 == 4 ? .cell : .staticText },
      textValue: {
        switch $0 {
        case decoy: "\(value) now"
        case 5: value.lowercased()
        case target where scenario == .changedValue && hitChecked: nil
        default: value
        }
      },
      parent: { _ in
        if scenario == .missingParent { return nil }
        if scenario == .reparented && searches > 1 || scenario == .replacedMenuBeforeSend && preparingEffect { return 8 }
        return 7
      },
      windowContaining: { _ in scenario == .movedTarget ? 9 : window },
      frame: { element in
        if element == window {
          return CGRect(x: -200, y: 0, width: 200, height: 100)
        }
        return switch scenario {
        case .invalidPoint: CGRect(x: -130, y: 40, width: CGFloat.infinity, height: 10)
        case .outsideWindow: CGRect(x: 100, y: 40, width: 20, height: 10)
        default: CGRect(x: -130, y: 40, width: 20, height: 10)
        }
      },
      hit: { hitPoint in
        #expect(hitPoint == point)
        hitChecked = true
        if scenario == .noHit {
          throw StaticTextFixtureError.noHit
        }
        // Same role, value and window, but a different AX identity.
        return scenario == .differentHit || (scenario == .changedBeforeSend && preparingEffect) ? 6 : target
      },
      checkpoint: {
        if (scenario == .cancelled && hitChecked) || (scenario == .cancelledBeforeSend && preparingEffect) {
          throw CancellationError()
        }
      },
      effect: { point, verify in
        preparingEffect = true
        try verify()
        effects.append(point)
        return true
      },
    )
  }

  switch scenario {
  case .unique:
    #expect(try run())
    #expect(searches == 3)
  case .noExactMatch:
    #expect(try !run())
    #expect(!hitChecked)
  case .duplicate, .newDuplicate, .duplicateBeforeSend:
    #expect(throws: UIAutomation.StaticTextFailure.ambiguousMatch) { try run() }
  case .incomplete:
    #expect(throws: StaticTextFixtureError.traversalLimit) { try run() }
  case .noHit:
    #expect(throws: StaticTextFixtureError.noHit) { try run() }
  case .staleApp, .staleWindow, .movedTarget, .changedValue, .replacedTarget, .missingParent, .reparented, .replacedMenuBeforeSend:
    #expect(throws: UIAutomation.StaticTextFailure.targetChanged) { try run() }
  case .differentHit, .changedBeforeSend:
    #expect(throws: UIAutomation.StaticTextFailure.unverifiedHit) { try run() }
  case .invalidPoint, .outsideWindow:
    #expect(throws: UIAutomation.StaticTextFailure.unverifiedHit) { try run() }
    #expect(!hitChecked)
  case .cancelled, .cancelledBeforeSend:
    #expect(throws: CancellationError.self) { try run() }
  }
  #expect(effects == (scenario == .unique ? [point] : []))
}
