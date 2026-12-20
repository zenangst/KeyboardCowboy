import Commands
@testable import HostInput
import Testing

@MainActor
@Test func `unconfirmed sidebar write stops dependent work without fallback`() async {
  let command = Command.UIElement(role: .staticText, property: .value, value: "Target", meta: .init(name: "Fixture"))
  var submissions = 0
  await #expect(throws: HostInput.StaticTextFailure.submittedUnconfirmed) {
    _ = try await HostInput.runSavedUIElement(command, clickStaticText: { _ in
      submissions += 1
      throw HostInput.StaticTextFailure.submittedUnconfirmed
    }, pressButton: { _, _, _ in
      Issue.record("Unexpected fallback")
      return true
    })
    Issue.record("Unexpected dependent action")
  }
  #expect(submissions == 1)
}

@MainActor
@Test(arguments: [
  (Command.UIElement.Role.staticText, Command.UIElement.Property.value, nil as String?, true),
  (.staticText, .title, nil, false),
  (.button, .value, nil, false),
  (.button, .title, "AXButton", true),
  (.radioButton, .identifier, "AXRadioButton", true),
  (.popUpButton, .description, "AXPopUpButton", true),
  (.menuButton, .title, "AXMenuButton", true),
  (.wildcard, .title, nil, true),
  (.wildcard, .description, nil, true),
  (.wildcard, .identifier, nil, true),
  (.wildcard, .value, nil, false),
])
func `saved UI Element dispatches static text to click and buttons to AXPress`(
  role: Command.UIElement.Role, property: Command.UIElement.Property, expectedAXRole: String?, supported: Bool,
) async throws {
  let value = "  Target  "
  let command = Command.UIElement(role: role, property: property, value: value, meta: .init(name: "Fixture"))
  var clicks: [String] = []
  var presses: [String?] = []
  let changed = try await HostInput.runSavedUIElement(command, clickStaticText: {
    clicks.append($0)
    return true
  }, pressButton: { axRole, matchProperty, matchValue in
    #expect(matchProperty == property && matchValue == value)
    presses.append(axRole)
    return true
  })
  #expect(changed == supported)
  #expect(clicks == (supported && role == .staticText ? [value] : []))
  #expect(presses == (supported && role != .staticText ? [expectedAXRole] : []))
}

@MainActor
@Test func `a failed static text click does not retry or press`() async {
  let command = Command.UIElement(role: .staticText, property: .value, value: "Target", meta: .init(name: "Fixture"))
  var clicks = 0
  await #expect(throws: CancellationError.self) {
    try await HostInput.runSavedUIElement(command, clickStaticText: { _ in
      clicks += 1
      throw CancellationError()
    }, pressButton: { _, _, _ in
      Issue.record("Unexpected AXPress fallback")
      return true
    })
  }
  #expect(clicks == 1)
}

@MainActor
@Test func `a failed wildcard press never retries or clicks`() async {
  enum FixtureError: Error { case unverifiedButton }
  let command = Command.UIElement(role: .wildcard, property: .title, value: "Target", meta: .init(name: "Fixture"))
  var presses = 0
  await #expect(throws: FixtureError.unverifiedButton) {
    try await HostInput.runSavedUIElement(command, clickStaticText: { _ in
      Issue.record("Unexpected pointer fallback")
      return true
    }, pressButton: { role, _, _ in
      #expect(role == nil)
      presses += 1
      throw FixtureError.unverifiedButton
    })
  }
  #expect(presses == 1)
}
