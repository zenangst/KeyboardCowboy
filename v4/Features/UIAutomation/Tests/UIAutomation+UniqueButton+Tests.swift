import AccessibilitySystem
import Testing
@testable import UIAutomationFeature

private enum ButtonScenario: CaseIterable {
  case unique, missing, duplicate, incomplete, staleApplication, staleWindow, replacedButton, newDuplicate, disabled, pressError
  case actionUnsupported, cancelled
}

private enum FakeFailure: Error { case incomplete, press }

@MainActor
@Test func `unique button accepts an exact AX description and keeps rejecting unsupported predicates`() async {
  await #expect(throws: UIAutomation.ButtonFailure.targetChanged) {
    try await UIAutomation.pressUniqueButton(property: .description, value: "Stop Capture", in: nil)
  }
  await #expect(throws: UIAutomation.ButtonFailure.invalidPredicate) {
    try await UIAutomation.pressUniqueButton(property: .description, value: " \t", in: nil)
  }
  await #expect(throws: UIAutomation.ButtonFailure.invalidPredicate) {
    try await UIAutomation.pressUniqueButton(property: .value, value: "Stop Capture", in: nil)
  }
}

@MainActor
@Test(arguments: ["AXButton", "AXRadioButton", "AXPopUpButton", "AXMenuButton"])
func `unique button press accepts each named button role`(role: String) async {
  await #expect(throws: UIAutomation.ButtonFailure.targetChanged) {
    try await UIAutomation.pressUniqueButton(role: .init(rawValue: role), property: .title, value: "Open", in: nil)
  }
}

@MainActor
@Test(arguments: ["*", "AXCell", "AXStaticText", "AXMenuItem"])
func `unique button press rejects wildcard and unsupported roles`(role: String) async {
  await #expect(throws: UIAutomation.ButtonFailure.invalidPredicate) {
    try await UIAutomation.pressUniqueButton(role: .init(rawValue: role), property: .title, value: "Open", in: nil)
  }
}

@MainActor
@Test(arguments: [UIAutomation.Property.title, .description, .identifier])
func `explicit wildcard accepts exact button properties`(property: UIAutomation.Property) async {
  await #expect(throws: UIAutomation.ButtonFailure.targetChanged) {
    try await UIAutomation.pressUniqueButton(matchingAnyRoleBy: property, value: "Open", in: nil)
  }
  await #expect(throws: UIAutomation.ButtonFailure.invalidPredicate) {
    try await UIAutomation.pressUniqueButton(matchingAnyRoleBy: property, value: " ", in: nil)
  }
  await #expect(throws: UIAutomation.ButtonFailure.invalidPredicate) {
    try await UIAutomation.pressUniqueButton(matchingAnyRoleBy: .value, value: "Open", in: nil)
  }
}

@Test(arguments: ButtonScenario.allCases)
private func `unique button press`(scenario: ButtonScenario) throws {
  var presses: [Int] = []
  var searches = 0
  var focusChecks = 0
  func run() throws -> Bool {
    try UIAutomation.pressUniqueButton(
      matchingRole: .button, value: "Open",
      isFrontmost: { scenario != .staleApplication || focusChecks < 3 },
      focusedWindow: {
        focusChecks += 1
        return scenario == .staleWindow && focusChecks == 3 ? 2 : 1
      },
      traverse: { window, includingRoot, visit in
        #expect(window == 1)
        #expect(!includingRoot)
        searches += 1
        try visit(scenario == .replacedButton && searches == 2 ? 12 : 11)
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) { try visit(12) }
        if scenario == .incomplete { throw FakeFailure.incomplete }
      },
      role: { _ in .button },
      text: { _ in scenario == .missing ? "open" : "Open" },
      windowContaining: { _ in 1 },
      enabled: { _ in scenario != .disabled },
      supportsPress: { _ in scenario != .actionUnsupported },
      checkpoint: {
        if scenario == .cancelled, focusChecks == 3 { throw CancellationError() }
      },
      press: { target in
        presses.append(target)
        if scenario == .pressError { throw FakeFailure.press }
      },
    )
  }

  switch scenario {
  case .unique:
    #expect(try run())
    #expect(searches == 2)
  case .missing:
    #expect(try !run())
  case .duplicate, .newDuplicate:
    #expect(throws: UIAutomation.ButtonFailure.ambiguousMatch) { try run() }
  case .incomplete:
    #expect(throws: FakeFailure.incomplete) { try run() }
  case .staleApplication, .staleWindow, .replacedButton:
    #expect(throws: UIAutomation.ButtonFailure.targetChanged) { try run() }
  case .disabled, .actionUnsupported:
    #expect(throws: UIAutomation.ButtonFailure.unverifiedButton) { try run() }
  case .cancelled:
    #expect(throws: CancellationError.self) { try run() }
  case .pressError:
    #expect(throws: FakeFailure.press) { try run() }
  }
  #expect(presses == (scenario == .unique || scenario == .pressError ? [11] : []))
}

private enum WildcardScenario: CaseIterable {
  case uniqueButton, staticText, cell, link, crossRoleDuplicate, rootDuplicate, changedRole, wrongWindow
}

@Test(arguments: WildcardScenario.allCases)
private func `wildcard counts every role before choosing a button effect`(scenario: WildcardScenario) throws {
  let originalWindow = 1
  let candidate = 2
  let label = 3
  var searches = 0
  var presses: [Int] = []

  func run() throws -> Bool {
    try UIAutomation.pressUniqueButton(
      matchingRole: nil, value: "Open",
      isFrontmost: { true },
      focusedWindow: { originalWindow },
      traverse: { window, includingRoot, visit in
        #expect(includingRoot)
        searches += 1
        if includingRoot { try visit(window) }
        try visit(label)
        try visit(candidate)
      },
      role: { element in
        if element == originalWindow { return .window }
        if element == label { return .staticText }
        return switch scenario {
        case .staticText: .staticText
        case .cell: .cell
        case .link: .link
        case .changedRole where searches == 2: .init(rawValue: "AXMenuButton")
        default: .button
        }
      },
      text: { element in
        switch element {
        case originalWindow: scenario == .rootDuplicate ? "Open" : "Window"
        case label: scenario == .crossRoleDuplicate ? "Open" : "Open now"
        default: "Open"
        }
      },
      windowContaining: { _ in scenario == .wrongWindow ? 9 : originalWindow },
      enabled: { _ in true },
      supportsPress: { _ in true },
      checkpoint: {},
      press: { presses.append($0) },
    )
  }

  switch scenario {
  case .uniqueButton:
    #expect(try run())
    #expect(searches == 2)
  case .staticText, .cell, .link, .wrongWindow:
    #expect(throws: UIAutomation.ButtonFailure.unverifiedButton) { try run() }
  case .crossRoleDuplicate, .rootDuplicate:
    #expect(throws: UIAutomation.ButtonFailure.ambiguousMatch) { try run() }
  case .changedRole:
    #expect(throws: UIAutomation.ButtonFailure.targetChanged) { try run() }
  }
  #expect(presses == (scenario == .uniqueButton ? [candidate] : []))
}
