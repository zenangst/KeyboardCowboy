@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor @Test func `shared rules follow saved root and path winner order`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  var file = try #require(EditorFixture.snapshot().file)
  file.configurations[0].groups[0].applicationScope = .init(.allow([EditorFixture.app]), id: "scope")
  file.configurations[0].groups[0].workflows = [
    orderClaim("shadowed", root: "z", leaf: "f"),
    orderClaim("other-root-first", root: "a", leaf: "h"),
    orderClaim("first-winner", root: "z", leaf: "d"),
    orderClaim("other-root-second", root: "a", leaf: "j"),
    orderClaim("last-winner", root: "z", leaf: "f"),
  ]

  var rules: [KeyboardTriggers.Rule] = []
  let owners = file.legacyKeyboardRoutes(layout: layout, requireMarker: false) { rules.append($0) }
  #expect(owners.isEmpty)
  #expect(rules.map(\.workflowID) == ["first-winner", "last-winner", "other-root-first", "other-root-second"])
}

private func orderClaim(_ id: String, root: String, leaf: String) -> ConfigurationDocument.Workflow {
  .init(
    id: id, name: id, isEnabled: true, commands: [],
    keyboardBinding: .init(shortcuts: [.init(key: root, modifiers: [.leftControl]), .init(key: leaf)]),
  )
}
