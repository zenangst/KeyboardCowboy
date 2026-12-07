import Commands
@testable import MenuBarFeature
import Testing

@Test func `manual command requires a target matching the saved application`() throws {
  let bundleIdentifier = "com.example.editor"
  let command = Command.MenuBar(
    application: .init(bundleIdentifier: bundleIdentifier, bundleName: "Editor", path: "/Applications/Editor.app"),
    tokens: [.menuItem(name: "File"), .menuItem(name: "Close")],
  )
  try MenuBar.validateManualCommand(command, bundleIdentifier: bundleIdentifier)
  #expect(throws: MenuBar.ManualSelectionError.savedApplicationDoesNotMatch) {
    try MenuBar.validateManualCommand(command, bundleIdentifier: "com.example.other")
  }
}

@Test(arguments: [
  MenuBar.Token.menuItem(name: ""),
  .menuItem(name: "  "),
  .menuItems(name: "Save", fallbackName: ""),
])
func `manual command rejects blank titles that could match unrelated items`(token: MenuBar.Token) {
  #expect(throws: MenuBar.ManualSelectionError.invalidTokenTitle) {
    try MenuBar.validateManualCommand(.init(tokens: [token]), bundleIdentifier: nil)
  }
}

@Test func `a saved command without an application allows the verified frontmost app`() throws {
  try MenuBar.validateManualCommand(
    .init(tokens: [.menuItem(name: "File"), .menuItems(name: "Save", fallbackName: "Save As")]),
    bundleIdentifier: nil,
  )
}

@Test(arguments: [
  (false, true, true),
  (true, false, true),
  (true, true, false),
])
func `manual selection rejects anything other than an enabled leaf menu item`(
  isMenuItem: Bool, isLeaf: Bool, isEnabled: Bool,
) {
  #expect(throws: MenuBar.ManualSelectionError.notSelectableMenuItem) {
    try MenuBar.pressManualItem(
      isMenuItem: isMenuItem, isLeaf: isLeaf, isEnabled: isEnabled,
      verifyTarget: {}, perform: { _ in Issue.record("Unexpected action") },
    )
  }
}

@Test(arguments: [
  MenuBar.ManualSelectionError.frontmostTargetChanged,
  .accessibilityRequired,
])
func `manual selection does not press if target verification fails`(error: MenuBar.ManualSelectionError) {
  #expect(throws: error) {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: { throw error }, perform: { _ in Issue.record("Unexpected action") },
    )
  }
}

@Test(arguments: [false, true])
func `manual selection presses once even when action fails`(failPress: Bool) throws {
  enum ActionFailure: Error { case noAcknowledgment }
  var events: [String] = []
  func select() throws {
    try MenuBar.pressManualItem(
      isMenuItem: true, isLeaf: true, isEnabled: true,
      verifyTarget: { events.append("verified") },
      perform: { action in
        guard case .press = action else { Issue.record("Expected AXPress"); return }

        events.append("pressed")
        if failPress { throw ActionFailure.noAcknowledgment }
      },
    )
  }
  if failPress {
    #expect(throws: ActionFailure.noAcknowledgment) { try select() }
  } else {
    try select()
  }
  #expect(events == ["verified", "pressed"])
}
