import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test @MainActor func `archived replacements require the saved label metadata and delay policy`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let source = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"↩"}]}}},
  "meta":{"id":"step","name":"Key","enabled":true,"delay":15}}}
  """#
  let sequence = Command.KeyboardSequence(
    keys: [.init(keyCode: 36)], meta: .init(delay: 15, id: "step", name: "Key"),
  )
  func replacement(
    _ json: String, fixed: Bool = true, tap: Bool = false, delay: Bool = true, enabled: Bool = true,
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    let row = ConfigurationDocument.CommandRow(
      id: "step", name: "Key", isEnabled: enabled, kind: "keyboardCommand",
      content: .keyboardSequence(sequence), legacyPayload: .init(json),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "W", isEnabled: true, commands: [row])
    return workflow.originalReplacement(layout: layout, allowFixed: fixed, tap: tap, allowDelay: delay)
  }
  let key = try #require(replacement(source))
  #expect(key.display == "↩" && key.code == 36)
  #expect(replacement(source, fixed: false) == nil)
  #expect(replacement(source, delay: false) == nil)
  #expect(replacement(source, tap: true, delay: false) == key)
  #expect(replacement(source, enabled: false) == nil)
  for (old, new) in [("step", "other"), ("↩", "⌅"), ("15", "16"), ("15", #"15,"delay":15"#)] {
    #expect(replacement(source.replacingOccurrences(of: old, with: new)) == nil)
  }
}

@Test @MainActor func `archived notified playback requires matching identity content and permission`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let source = #"""
  {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"},{"key":"b"}]}}},
  "meta":{"id":"step","name":"Keys","enabled":true,"notification":"capsule"}}}
  """#
  func playback(
    _ json: String, id: String = "step", enabled: Bool = true, allowed: Bool = true,
    content: ConfigurationDocument.CommandRow.Content = .unsupported,
  ) -> Command.KeyboardSequence? {
    let row = ConfigurationDocument.CommandRow(
      id: id, name: "Keys", isEnabled: enabled, kind: "keyboardCommand", content: content, legacyPayload: .init(json),
    )
    return ConfigurationDocument.Workflow.originalGeneratedKeyboardSequence(
      row, layout: layout, allowNotification: allowed,
    )
  }
  let saved = try #require(playback(source))
  #expect(saved.meta.notification == .capsule && saved.layoutPlayback?.keys.map(\.label) == ["a", "b"])
  #expect(playback(source, content: .keyboardSequence(saved)) == saved)
  let identified = source.replacingOccurrences(of: #""key":"a""#, with: #""id":"inner","key":"a""#)
  #expect(playback(identified) == saved)
  #expect(playback(identified, content: .keyboardSequence(saved)) == saved)
  let native = Command.KeyboardSequence(layoutPlayback: .init(
    keys: [.init(label: "a", shortcutID: "inner"), .init(label: "b")], iterations: 1,
  ), meta: saved.meta)
  let row = ConfigurationDocument.CommandRow(
    id: "step", name: "Keys", isEnabled: true, kind: "keyboardSequence", content: .keyboardSequence(native),
  )
  #expect(row.editableKeyboardSequence == native)
  #expect(ConfigurationDocument.Workflow.originalGeneratedKeyboardSequence(
    row, layout: layout, allowNotification: true,
  ) == saved)
  #expect(playback(source, allowed: false) == nil)
  #expect(playback(source, enabled: false) == nil)
  #expect(playback(source, id: "other") == nil)
  let changed = source.replacingOccurrences(of: #""b""#, with: #""c""#)
  #expect(playback(changed, content: .keyboardSequence(saved)) == nil)
  for count in ["0", "2", "true", #"1,"iterations":1"#] {
    #expect(playback(source.replacingOccurrences(of: #""iterations":1"#, with: #""iterations":\#(count)"#)) == nil)
  }
}

@Test(arguments: [false, true])
@MainActor func `Keyboard upgrades stage only matching old pair reviews`(stale: Bool) async throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let rows: [ConfigurationDocument.CommandRow] = ["first", "second"].map { id in
    let source = #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"a"}]}}},\#
    "meta":{"id":"\#(id)","name":"Key","enabled":true}}}
    """#
    let sequence = Command.KeyboardSequence(
      layoutPlayback: .init(keys: [.init(label: "a")], iterations: 1), meta: .init(id: id, name: "Key"),
    )
    return .init(
      id: id, name: "Key", isEnabled: true, kind: "keyboardCommand",
      content: .keyboardSequence(sequence), legacyPayload: .init(source),
    )
  }
  var file = try #require(try EditorFixture.snapshot(commands: rows).file)
  let address = EditorFixture.target
  try file.editWorkflow(at: address) {
    $0.execution = "serial"
    $0.trigger = .init(#"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"g","modifiers":["@"]}]}}"#)
  }
  try file.importOriginalKeyboardTriggers(in: address.groupID, layout: layout)
  file.requiresActivationReview = false
  var original = try #require(file.approvedImportedKeyboardRoutes(layout: layout)[address.workflowID])
  let digest = try #require(original.keyboardPairDigest)
  if stale {
    try file.editWorkflow(at: address) { $0.importedKeyboardRoute?.keyboardPairDigest = Data([0]) }
  }
  let bytes = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
  var candidate = try #require(try ConfigurationReader.parse(bytes).file)
  #expect(candidate.requiresActivationReview)
  #expect(candidate.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  #expect(try candidate.workflow(at: address).commands.allSatisfy { $0.legacyPayload == nil })
  candidate.requiresActivationReview = false
  let projected = candidate.approvedImportedKeyboardRoutes(layout: layout)[address.workflowID]
  if stale {
    #expect(projected == nil)
  } else {
    original.keyboardPairDigest = try #require(projected?.keyboardPairDigest)
    #expect(original.keyboardPairDigest != digest)
    #expect(original == projected)
  }
}

@Test @MainActor func `native generated keyboard sequence requires typed identity and matching kind`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let sequence = Command.KeyboardSequence(
    layoutPlayback: .init(keys: [.init(label: "a")], iterations: 1),
    meta: .init(id: "native", name: "Native"),
  )
  let row = ConfigurationDocument.CommandRow(
    id: "native", name: "Native", isEnabled: true, kind: "keyboardSequence",
    content: .keyboardSequence(sequence),
  )

  #expect(ConfigurationDocument.Workflow.originalGeneratedKeyboardSequence(row, layout: layout) == sequence)

  let mismatched = ConfigurationDocument.CommandRow(
    id: "other", name: "Native", isEnabled: true, kind: "keyboardSequence",
    content: .keyboardSequence(sequence),
  )
  #expect(ConfigurationDocument.Workflow.originalGeneratedKeyboardSequence(mismatched, layout: layout) == nil)

  let spoofedLegacyKind = ConfigurationDocument.CommandRow(
    id: "native", name: "Native", isEnabled: true, kind: "keyboardCommand",
    content: .keyboardSequence(sequence),
  )
  #expect(ConfigurationDocument.Workflow.originalGeneratedKeyboardSequence(spoofedLegacyKind, layout: layout) == nil)
}
