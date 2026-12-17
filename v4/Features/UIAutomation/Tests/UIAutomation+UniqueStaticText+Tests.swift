import AccessibilitySystem
import CoreGraphics
import Testing
@testable import UIAutomationFeature

@Test(arguments: ["unique", "missing", "twoSplits", "twoOutlines", "foreign", "replaced", "collapsed"])
func `sidebar search stays in the original leading outline`(scenario: String) throws {
  func find() throws -> Int {
    try UIAutomation.sidebarOutline(in: 0, previous: scenario == "replaced" ? 9 : 3, children: { node in
      switch node {
      case 0: return scenario == "twoSplits" ? [1, 5] : [1]
      case 1: return scenario == "collapsed" ? [2] : [2, 4]
      case 2: return scenario == "missing" ? [] : scenario == "twoOutlines" ? [3, 6] : [3]
      default: Issue.record("Searched content pane"); return []
      }
    }, role: { node in
      switch node {
      case 1, 5: .init(rawValue: "AXSplitGroup")
      case 2, 4: .scrollArea
      default: .outline
      }
    }, owns: { child, parent in child == parent + 1 && scenario != "foreign" })
  }
  if scenario == "unique" { #expect(try find() == 3) }
  else { #expect(throws: UIAutomation.StaticTextFailure.sidebarUnavailable) { try find() } }
}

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
        try visit(decoy, "\(value) now")
        if scenario != .noExactMatch {
          try visit(scenario == .replacedTarget && searches == 2 ? 6 : target, value)
        }
        try visit(5, value.lowercased())
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) || (scenario == .duplicateBeforeSend && preparingEffect) {
          try visit(6, value)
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
      effect: { match, point, verify, _ in
        #expect(match == target)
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
    #expect(searches == 2)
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
