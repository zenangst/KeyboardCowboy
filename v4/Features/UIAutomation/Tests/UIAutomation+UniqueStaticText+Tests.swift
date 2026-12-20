import AccessibilitySystem
import CoreGraphics
import Testing
@testable import UIAutomationFeature

@Test(arguments: [
  "unique",
  "siblings",
  "missing",
  "twoSplits",
  "twoOutlines",
  "foreign",
  "replaced",
  "collapsed",
  "wrongSplit",
  "wrongPane",
  "wrongOutline",
  "cancelled"
])
func `sidebar search stays in the original leading outline`(scenario: String) throws {
  var paired = [Int](), separate = [Int]()
  func role(_ node: Int) -> AccessibilitySystem.Role {
    switch node {
    case 1, 5: scenario == "wrongSplit" ? .group : .init(rawValue: "AXSplitGroup")
    case 2, 4: scenario == "wrongPane" ? .group : .scrollArea
    case 3, 6: scenario == "wrongOutline" ? .group : .outline
    default: .button
    }
  }
  func find() throws -> Int {
    try UIAutomation.sidebarOutline(in: 0, previous: scenario == "replaced" ? 9 : 3, children: { node in
      switch node {
      case 0: return scenario == "siblings" ? [7, 1] : scenario == "twoSplits" ? [1, 5] : [1]
      case 1: return scenario == "collapsed" ? [2] : [2, 4]
      case 2: return scenario == "siblings" ? [3, 8] : scenario == "missing" ? [] : scenario == "twoOutlines" ? [3, 6] :
        [3]
      default: Issue.record("Searched content pane"); return []
      }
    }, role: { node in
      separate.append(node)
      return role(node)
    }, owns: { child, parent, requiredRole in
      #expect(child < 4)
      if let requiredRole {
        paired.append(child)
        if scenario == "cancelled", child == 2 { throw CancellationError() }
        guard role(child) == requiredRole else { return false }
      }
      return child == parent + 1 && scenario != "foreign"
    })
  }
  if scenario == "unique" || scenario == "siblings" {
    #expect(try find() == 3)
    #expect(paired == (scenario == "unique" ? [1, 2, 3] : [2]))
    #expect(separate == (scenario == "unique" ? [] : [7, 1, 3, 8]))
  } else if scenario == "cancelled" { #expect(throws: CancellationError.self) { try find() } }
  else { #expect(throws: UIAutomation.StaticTextFailure.sidebarUnavailable) { try find() } }
}

@Test func `preferred sidebar row is a label hint not a substitute for verification`() throws {
  func find(_ row: Int?, previous: Int?, labels: [String]) throws -> Int? {
    try UIAutomation.matchingSidebarRow(row, previous: previous, value: "Target") { _, visit in
      for (index, label) in labels.enumerated() { try visit(index, label) }
    }
  }
  #expect(try find(nil, previous: nil, labels: []) == nil)
  #expect(try find(1, previous: nil, labels: ["Other"]) == nil)
  #expect(try find(1, previous: nil, labels: ["Other", "Target"]) == 1)
  #expect(throws: UIAutomation.StaticTextFailure.ambiguousMatch) { try find(
    1,
    previous: nil,
    labels: ["Target", "Other", "Target"]
  ) }
  #expect(throws: UIAutomation.StaticTextFailure.targetChanged) { try find(2, previous: 1, labels: ["Target"]) }
  #expect(throws: UIAutomation.StaticTextFailure.targetChanged) { try find(1, previous: 1, labels: ["Other"]) }
}

private enum StaticTextScenario: CaseIterable {
  case unique, noExactMatch, duplicate, newDuplicate, incomplete, replacedTarget
  case staleApp, staleWindow, movedTarget, changedValue, differentHit, noHit, invalidPoint, outsideWindow, cancelled
  case changedBeforeSend, cancelledBeforeSend
  case missingParent, reparented, replacedMenuBeforeSend, duplicateBeforeSend
}

@Test func `unconfirmed native selection never clicks as fallback`() throws {
  var clicks = 0

  #expect(throws: UIAutomation.StaticTextFailure.submittedUnconfirmed) {
    try UIAutomation.resolveSidebarSelection(.submittedUnconfirmed) {
      clicks += 1
      return true
    }
  }
  #expect(clicks == 0)
  #expect(try UIAutomation.resolveSidebarSelection(.submitted) { clicks += 1; return true })
  #expect(try !UIAutomation.resolveSidebarSelection(.unchanged) { clicks += 1; return true })
  #expect(clicks == 0)
  #expect(try UIAutomation.resolveSidebarSelection(.unsupported) { clicks += 1; return true })
  #expect(clicks == 1)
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
      traverse: { root, offscreen, visit in
        #expect(!offscreen)
        #expect(root == window)
        searches += 1
        try visit(decoy, "\(value) now")
        if scenario != .noExactMatch {
          try visit(scenario == .replacedTarget && searches == 2 ? 6 : target, value)
        }
        try visit(5, value.lowercased())
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) ||
          (scenario == .duplicateBeforeSend && preparingEffect) {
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
        if scenario == .reparented && searches > 1 || scenario == .replacedMenuBeforeSend &&
          preparingEffect { return 8 }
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
        try effects.append(#require(point))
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
  case .staleApp, .staleWindow, .movedTarget, .changedValue, .replacedTarget, .missingParent, .reparented,
       .replacedMenuBeforeSend:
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

@Test(arguments: ["visible", "hidden", "duplicate", "changed", "failed", "visibleDuplicate"])
func `visible first searches only fall back on a complete miss`(_ scenario: String) throws {
  var passes = [Bool]()
  var submitted = false
  func run() throws -> Bool {
    try UIAutomation.withVerifiedUniqueStaticText(
      value: "Target", isFrontmost: { true }, focusedWindow: { 1 }, allowOffscreen: true,
      traverse: { _, full, visit in
        passes.append(full)
        if scenario == "failed" { throw StaticTextFixtureError.traversalLimit }
        if full || scenario == "visible" || scenario == "visibleDuplicate" {
          try visit(scenario == "changed" && passes.count == 3 ? 4 : 2, "Target")
          if scenario == "visibleDuplicate" || (scenario == "duplicate" && passes.count == 3) { try visit(5, "Target") }
        }
      },
      role: { _ in .staticText }, textValue: { _ in "Target" }, parent: { _ in 3 }, windowContaining: { _ in 1 },
      frame: { _ in
        #expect(scenario == "visible")
        return CGRect(x: 0, y: 0, width: 100, height: 100)
      },
      hit: { _ in
        #expect(scenario == "visible")
        return 2
      }, checkpoint: {},
      effect: { _, point, verify, recheck in
        #expect((point != nil) == (scenario == "visible"))
        try verify()
        try recheck()
        submitted = true
        return true
      },
    )
  }
  switch scenario {
  case "visible", "hidden": #expect(try run())
  case "changed": #expect(throws: UIAutomation.StaticTextFailure.targetChanged) { try run() }
  case "failed": #expect(throws: StaticTextFixtureError.traversalLimit) { try run() }
  default: #expect(throws: UIAutomation.StaticTextFailure.ambiguousMatch) { try run() }
  }
  #expect(submitted == (scenario == "visible" || scenario == "hidden"))
  #expect(passes ==
    (scenario == "visible" ? [false, false] : ["failed", "visibleDuplicate"].contains(scenario) ? [false] : [
      false,
      true,
      true
    ]))
}
