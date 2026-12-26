@testable import Configuration
import Testing
@testable import WorkflowEditor

@MainActor @Test(arguments: [
  (#"{"systemCommand":{"kind":"hideAllApps"}}"#, "HideAll"),
  (#"{"builtInCommand":{"kind":{"windowSwitcher":{}}}}"#, "WindowSwitcher"),
  (#"{"builtInCommand":{"kind":{"commandLine":{"action":"show"}}}}"#, "CommandLine"),
  (#"{"builtInCommand":{"kind":{"userMode":null}}}"#, "UserMode"),
  (#"{"builtInCommand":{"kind":{"macro":{"action":{"kind":{"record":{}}}}}}}"#, "MacroRecord"),
  (#"{"builtInCommand":{"kind":{"macro":{"action":{"kind":{"remove":{}}}}}}}"#, "MacroRemove"),
  (#"{"builtInCommand":{"kind":{"macro":{"action":"record"}}}}"#, "Warning"),
  (#"{"systemCommand":{"kind":"unknown"}}"#, "Warning"),
  ("{", "Warning"),
  ("", "Warning"),
])
func `unsupported command artwork preserves archived hints and warning fallback`(
  source: String, expected: String,
) {
  let row = ConfigurationDocument.CommandRow(
    id: "step", name: "", isEnabled: false, kind: nil, content: .unsupported,
    legacyPayload: source.isEmpty ? nil : .init(source),
  )
  #expect(CommandIconResolver(command: row).unsupportedArtwork == expected)
}

@MainActor
@Test func `group application icon uses the first available allowed app only`() {
  let finder = "com.apple.finder"
  #expect(CommandIconResolver.groupApplicationIcon(for: .allow(["missing.application", finder])) != nil)
  #expect(CommandIconResolver.groupApplicationIcon(for: .allow(["missing.application"])) == nil)
  #expect(CommandIconResolver.groupApplicationIcon(for: .disallow([finder])) == nil)
  #expect(CommandIconResolver.groupApplicationIcon(for: .all) == nil)
  #expect(CommandIconResolver.groupApplicationIcon(for: nil) == nil)
}

@Test func `archived hints never override typed or invalid command content`() {
  for content in [ConfigurationDocument.CommandRow.Content.invalid("Error"), .repeatLastWorkflow(.init())] {
    let row = ConfigurationDocument.CommandRow(
      id: "step", name: "", isEnabled: true, kind: nil, content: content,
      legacyPayload: .init(#"{"systemCommand":{"kind":"hideAllApps"}}"#),
    )
    #expect(row.unsupportedCommandHint == nil)
  }
}
