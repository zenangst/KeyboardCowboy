import Testing
@testable import UIAutomationFeature

private enum ButtonScenario: CaseIterable {
  case unique, missing, duplicate, incomplete, staleApplication, staleWindow, replacedButton, newDuplicate, disabled, pressError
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

@Test(arguments: ButtonScenario.allCases)
private func `unique button press`(scenario: ButtonScenario) throws {
  var presses: [Int] = []
  var searches = 0
  var focusChecks = 0
  func run() throws -> Bool {
    try UIAutomation.pressUniqueButton(
      isFrontmost: { scenario != .staleApplication || focusChecks < 3 },
      focusedWindow: {
        focusChecks += 1
        return scenario == .staleWindow && focusChecks == 3 ? 2 : 1
      },
      search: { window, record in
        #expect(window == 1)
        searches += 1
        guard scenario != .missing else { return }

        try record(scenario == .replacedButton && searches == 2 ? 12 : 11)
        if scenario == .duplicate || (scenario == .newDuplicate && searches == 2) { try record(12) }
        if scenario == .incomplete { throw FakeFailure.incomplete }
      },
      verify: { _, _ in scenario != .disabled },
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
  case .disabled:
    #expect(throws: UIAutomation.ButtonFailure.unverifiedButton) { try run() }
  case .pressError:
    #expect(throws: FakeFailure.press) { try run() }
  }
  #expect(presses == (scenario == .unique || scenario == .pressError ? [11] : []))
}
