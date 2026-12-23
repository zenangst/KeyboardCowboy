import Foundation
import Migration
import Testing

@Test func `Shortcut resolution uses one distinct UUID and never remaps UUID text`() throws {
  let first = UUID(), second = UUID()
  let saved = second.uuidString.lowercased()
  let shortcuts = V3ShortcutCommand(catalog: [
    ("Unique", first), ("Unique", first), ("Ambiguous", first), ("Ambiguous", second), (saved, first),
  ])
  for (source, expected) in [
    ("Unique", first.uuidString), ("Ambiguous", "Ambiguous"), ("Missing", "Missing"), (saved, saved),
  ] {
    var fields: [String: Any] = [
      "shortcutIdentifier": source,
      "meta": ["id": "item", "enabled": false, "name": "Run", "variableName": "result"],
    ]
    let command = try #require(try V3ShortcutCommand.convert(fields))
    let resolved = shortcuts.resolve(command)
    #expect(resolved.shortcutIdentifier == expected)
    #expect(resolved.meta == command.meta && !resolved.meta.isEnabled && resolved.meta.variableName == "result")
    fields["future"] = true
    #expect(try V3ShortcutCommand.convert(fields) == nil)
  }
}
