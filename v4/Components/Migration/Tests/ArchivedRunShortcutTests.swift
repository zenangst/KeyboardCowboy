import Migration
import Testing

@Test func `reading archived shortcut metadata does not authorize lossy conversion`() throws {
  let archive = #"""
  {"runShortcut":{"shortcutIdentifier":"target","meta":{"id":"row","enabled":true,"name":"Run"},"future":true}}
  """#
  let fields: [String: Any] = [
    "shortcutIdentifier": "target", "meta": ["id": "row", "enabled": true, "name": "Run"], "future": true,
  ]
  #expect(try V3ShortcutCommand.archivedShortcut(archive)?.meta.id == "row")
  #expect(try V3ShortcutCommand.convert(fields) == nil)
}

@Test func `Archived run shortcut decodes typed command from envelope`() throws {
  let command = try #require(try V3ShortcutCommand.archivedShortcut("""
  {"runShortcut":{"shortcutIdentifier":"target","meta":{"id":"row","enabled":false,
  "name":"Run","variableName":"result"}}}
  """))

  #expect(command.shortcutIdentifier == "target")
  #expect(command.meta == .init(id: "row", name: "Run", isEnabled: false, variableName: "result"))
}

@Test func `Archived run shortcut returns nil when envelope has no run shortcut`() throws {
  #expect(try V3ShortcutCommand.archivedShortcut("{}") == nil)
}

@Test func `Archived run shortcut throws for malformed typed command`() {
  #expect(throws: (any Error).self) {
    try V3ShortcutCommand.archivedShortcut(#"{"runShortcut":{"shortcutIdentifier":42}}"#)
  }
}
