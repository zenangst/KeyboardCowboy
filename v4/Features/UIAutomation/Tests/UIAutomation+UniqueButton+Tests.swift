import AccessibilitySystem
import Testing
@testable import UIAutomationFeature

private enum ButtonScenario: CaseIterable {
  case unique, missing, duplicate, incomplete, staleApplication, staleWindow, replacedButton, newDuplicate, disabled,
       pressError
  case actionUnsupported, cancelled, incompleteVerification, buttonMovedDuringActionRead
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
  var buttonWindow = 1
  func run() throws -> Bool {
    try UIAutomation.ButtonSearch<Int>(
      predicate: .init(matchingRole: .button, value: "Open"),
      isFrontmost: { scenario != .staleApplication || focusChecks < 3 },
      focusedWindow: {
        focusChecks += 1
        return scenario == .staleWindow && focusChecks == 3 ? 2 : 1
      },
      traverse: { window, includingRoot, visit in
        #expect(window == 1)
        #expect(!includingRoot)
        searches += 1
        try visit(scenario == .replacedButton && searches == 2 ? 12 : 11, scenario == .missing ? "open" : "Open")
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) { try visit(12, "Open") }
        if scenario == .incomplete ||
          (scenario == .incompleteVerification && searches == 2) { throw FakeFailure.incomplete }
      },
      role: { _ in .button },
      text: { _ in scenario == .missing ? "open" : "Open" },
      windowContaining: { _ in buttonWindow },
      enabled: { _ in scenario != .disabled },
      supportsPress: { _ in
        if scenario == .buttonMovedDuringActionRead { buttonWindow = 2 }
        return scenario != .actionUnsupported
      },
      checkpoint: {
        if scenario == .cancelled, focusChecks == 3 { throw CancellationError() }
      },
      press: { target in
        presses.append(target)
        if scenario == .pressError { throw FakeFailure.press }
      },
    ).run()
  }

  try checkButton(scenario, run: run, searches: searches)
  #expect(presses == (scenario == .unique || scenario == .pressError ? [11] : []))
}

private enum WildcardScenario: CaseIterable {
  case uniqueButton, checkBox, disabledCheckBox, missingPress, titleCheckBox
  case staticText, cell, link, menuItem, crossRoleDuplicate, rootDuplicate, changedRole, wrongWindow
  case menuItemTitle, menuItemIdentifier
}

@Test(arguments: [true, false], ["unique", "duplicate", "changed", "partial", "disabled", "wrongRole"])
@MainActor func `button alternatives and suffix require one stable label`(suffix: Bool, scenario: String) throws {
  var passes = 0
  var pressed: [Int] = []
  let menu = AccessibilitySystem.Role(rawValue: "AXMenuButton")
  func label(_ id: Int) -> String {
    if scenario == "partial" { return suffix ? "Options here" : "Two items" }
    if id == 3 || (passes > 1 && scenario == "changed") { return suffix ? "Other Options" : "One" }
    return suffix ? "More Options" : "Two"
  }
  func run() throws -> Bool {
    try UIAutomation.ButtonSearch<Int>(
      predicate: .init(matchingRole: suffix ? menu : nil, value: suffix ? "Options" : "One",
                       descriptionSuffix: suffix, alternativeTitles: suffix ? [] : ["Two"]),
      isFrontmost: { true }, focusedWindow: { 1 },
      traverse: { _, _, visit in
        passes += 1
        if suffix, scenario == "wrongRole" { return }
        try visit(2, label(2))
        if scenario == "duplicate" { try visit(3, label(3)) }
      },
      role: { _ in scenario == "wrongRole" ? .staticText : menu },
      text: label,
      windowContaining: { _ in 1 }, enabled: { _ in scenario != "disabled" }, supportsPress: { _ in true },
      checkpoint: {}, press: { pressed.append($0) },
    ).run()
  }
  if scenario == "unique" {
    #expect(try run())
  } else if scenario == "partial" || (scenario == "wrongRole" && suffix) {
    #expect(try !run())
  } else { #expect(throws: UIAutomation.ButtonFailure.self) { try run() } }
  #expect(pressed == (scenario == "unique" ? [2] : []))
}

@Test(arguments: WildcardScenario.allCases)
private func `wildcard counts every role before choosing a button effect`(scenario: WildcardScenario) throws {
  let originalWindow = 1
  let candidate = 2
  let label = 3
  var searches = 0
  var presses: [Int] = []

  func run() throws -> Bool {
    try UIAutomation.ButtonSearch<Int>(
      predicate: .init(matchingRole: nil, value: "Open", property: scenario.property),
      isFrontmost: { true },
      focusedWindow: { originalWindow },
      traverse: { window, includingRoot, visit in
        #expect(includingRoot)
        searches += 1
        if includingRoot { try visit(window, scenario == .rootDuplicate ? "Open" : "Window") }
        try visit(label, scenario == .crossRoleDuplicate ? "Open" : "Open now")
        try visit(candidate, "Open")
      },
      role: { element in
        if element == originalWindow { return .window }
        if element == label { return .staticText }
        return scenario.role(searches: searches)
      },
      text: { element in
        switch element {
        case originalWindow: scenario == .rootDuplicate ? "Open" : "Window"
        case label: scenario == .crossRoleDuplicate ? "Open" : "Open now"
        default: "Open"
        }
      },
      windowContaining: { _ in scenario == .wrongWindow ? 9 : originalWindow },
      enabled: { _ in scenario != .disabledCheckBox },
      supportsPress: { _ in scenario != .missingPress },
      checkpoint: {},
      press: { presses.append($0) },
    ).run()
  }

  try checkWildcard(scenario, run: run, searches: searches)
  #expect(presses == (scenario == .uniqueButton || scenario == .checkBox ? [candidate] : []))
}

private extension WildcardScenario {
  var property: UIAutomation.Property {
    switch self {
    case .titleCheckBox, .menuItemTitle: .title
    case .menuItemIdentifier: .identifier
    default: .description
    }
  }

  func role(searches: Int) -> AccessibilitySystem.Role {
    switch self {
    case .staticText: .staticText
    case .cell: .cell
    case .link: .link
    case .menuItem, .menuItemTitle, .menuItemIdentifier: .init(rawValue: "AXMenuItem")
    case .checkBox, .disabledCheckBox, .missingPress, .titleCheckBox: .init(rawValue: "AXCheckBox")
    case .changedRole where searches == 2: .init(rawValue: "AXMenuButton")
    default: .button
    }
  }
}

private func checkButton(
  _ scenario: ButtonScenario, run: () throws -> Bool, searches: @autoclosure () -> Int,
) throws {
  switch scenario {
  case .unique:
    #expect(try run())
    #expect(searches() == 2)
  case .missing:
    #expect(try !run())
  case .duplicate, .newDuplicate:
    #expect(throws: UIAutomation.ButtonFailure.ambiguousMatch) { try run() }
  case .incomplete, .incompleteVerification:
    #expect(throws: FakeFailure.incomplete) { try run() }
    #expect(searches() == (scenario == .incomplete ? 1 : 2))
  case .staleApplication, .staleWindow, .replacedButton, .buttonMovedDuringActionRead:
    #expect(throws: UIAutomation.ButtonFailure.targetChanged) { try run() }
  case .disabled:
    #expect(throws: UIAutomation.ButtonFailure.disabled) { try run() }
  case .actionUnsupported:
    #expect(throws: UIAutomation.ButtonFailure.missingPress) { try run() }
  case .cancelled:
    #expect(throws: CancellationError.self) { try run() }
  case .pressError:
    #expect(throws: FakeFailure.press) { try run() }
  }
}

private func checkWildcard(
  _ scenario: WildcardScenario, run: () throws -> Bool, searches: @autoclosure () -> Int,
) throws {
  switch scenario {
  case .uniqueButton, .checkBox:
    #expect(try run())
    #expect(searches() == 2)
  case .disabledCheckBox:
    #expect(throws: UIAutomation.ButtonFailure.disabled) { try run() }
  case .missingPress:
    #expect(throws: UIAutomation.ButtonFailure.missingPress) { try run() }
  case .staticText, .cell, .link, .menuItem, .menuItemTitle, .menuItemIdentifier, .titleCheckBox:
    #expect(throws: UIAutomation.ButtonFailure.unsupportedRole) { try run() }
  case .crossRoleDuplicate, .rootDuplicate:
    #expect(throws: UIAutomation.ButtonFailure.ambiguousMatch) { try run() }
  case .changedRole, .wrongWindow:
    #expect(throws: UIAutomation.ButtonFailure.targetChanged) { try run() }
  }
}
