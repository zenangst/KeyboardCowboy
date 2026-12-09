import Commands
@testable import HostInput
import Testing

@MainActor
@Test(arguments: [
  (Command.UIElement.Role.staticText, Command.UIElement.Property.value, true),
  (.staticText, .title, false),
  (.button, .value, false),
  (.button, .title, true),
  (.radioButton, .identifier, true),
  (.popUpButton, .description, true),
  (.menuButton, .title, true),
])
func `saved UI Element dispatches static text to click and buttons to AXPress`(
  role: Command.UIElement.Role, property: Command.UIElement.Property, supported: Bool,
) async throws {
  let value = "  Target  "
  let command = Command.UIElement(role: role, property: property, value: value, meta: .init(name: "Fixture"))
  var clicks: [String] = []
  var presses: [Command.UIElement.Role] = []
  let changed = try await HostInput.runSavedUIElement(command, clickStaticText: {
    clicks.append($0)
    return true
  }, pressButton: {
    #expect($0.property == property && $0.value == value)
    presses.append($0.role)
    return true
  })
  #expect(changed == supported)
  #expect(clicks == (supported && role == .staticText ? [value] : []))
  #expect(presses == (supported && role != .staticText ? [role] : []))
}

@MainActor
@Test func `a failed static text click does not retry or press`() async {
  let command = Command.UIElement(role: .staticText, property: .value, value: "Target", meta: .init(name: "Fixture"))
  var clicks = 0
  await #expect(throws: CancellationError.self) {
    try await HostInput.runSavedUIElement(command, clickStaticText: { _ in
      clicks += 1
      throw CancellationError()
    }, pressButton: { _ in
      Issue.record("Unexpected AXPress fallback")
      return true
    })
  }
  #expect(clicks == 1)
}
