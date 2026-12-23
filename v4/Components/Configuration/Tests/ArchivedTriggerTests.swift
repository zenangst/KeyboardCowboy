@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor @Test func `layout inspection is broader than inactive mode fallback ownership`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
  var workflow = ConfigurationDocument.Workflow(id: "w", name: "W", isEnabled: true, commands: [])
  let valid = #"""
  {"keyboardShortcuts":{"allowRepeat":false,"passthrough":true,"shortcuts":[{"key":"a","modifiers":["r~"]}]}}
  """#
  let expected = try #require(compiler.signature(for: .init(key: "a", modifiers: [.rightOption])))
  let shortcut = try #require(LegacyJSON(valid).singleShortcut(for: .inactiveModeFallback))
  #expect(compiler.signature(for: shortcut) == expected)
  for (old, replacement, inspect) in [
    ("false", "0", true), ("true", "null", true), ("allowRepeat", "future", true),
    (#""keyboardShortcuts""#, #""extra":0,"keyboardShortcuts""#, true),
    (#""modifiers""#, #""extra":0,"modifiers""#, true),
    (#""modifiers""#, #""key":"a","modifiers""#, false),
    ("r~", "unknown", false), (#""a""#, #""a"},{"key":"a""#, false),
  ] {
    let source = valid.replacingOccurrences(of: old, with: replacement)
    #expect(LegacyJSON(source).singleShortcut(for: .inactiveModeFallback) == nil)
    workflow.trigger = .init(source.replacingOccurrences(of: #""a""#, with: #""ø""#))
    #expect(workflow.needsLayoutReview(on: layout) == inspect)
  }
}
