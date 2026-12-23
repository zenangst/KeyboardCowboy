import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test(arguments: [true, false])
func `legacy keyboard import preserves the fixed key and remains manual`(_ identified: Bool) async throws {
  let enabled = legacyKeyboardCommand(
    keys: identified ? #"[{"id":"inner","key":"↩"}]"# : #"[{"key":"↩","modifiers":null}]"#,
    meta: #"{"id":"return","name":"Send Return","enabled":true,"delay":42.5,"notification":"bezel"}"#,
  )
  let disabled = legacyKeyboardCommand(
    keys: #"[{"id":"key","key":"⇥","modifiers":[]}]"#,
    meta: #"{"id":"tab","name":"Send Tab","enabled":false}"#,
  )
  let opaque = legacyKeyboardCommand(
    keys: #"[{"key":"A","modifiers":["@"],"future":123456789012345678901234567890}]"#,
    meta: #"{"id":"opaque","name":"Other key","enabled":false}"#,
  )
  let data = legacyKeyboardDocument(commands: [enabled, disabled, opaque])
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let pending = try #require(preview.file)
  #expect(pending.requiresActivationReview)
  #expect(pending.keyboardActivations().isEmpty)
  #expect(pending.applicationActivation() == nil)

  let approval = try await ConfigurationWriter.prepareActivationApproval(in: preview)
  var file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  #expect(!file.requiresActivationReview)
  let workflow = file.configurations[0].groups[0].workflows[0]
  #expect(workflow.trigger?.source == legacyKeyboardTrigger)
  #expect(workflow.keyboardActivation == nil && workflow.keyboardSequenceActivation == nil)
  #expect(workflow.keyboardModeActivation == nil && workflow.applicationActivationBundleID == nil)
  #expect(workflow.commands.map(\.kind) == ["keyboardSequence", "keyboardSequence", "keyboardCommand"])
  #expect(workflow.commands.map(\.isEnabled) == [true, false, false])
  #expect(workflow.commands.compactMap { $0.legacyPayload?.source } == [opaque])
  #expect(workflow.commands.compactMap(\.editableKeyboardSequence).count == 2)
  #expect(try Data(contentsOf: url) == data)

  checkFixedKey(&file, workflow: workflow, identified: identified)
}

private func checkFixedKey(
  _ file: inout ConfigurationFile, workflow: ConfigurationDocument.Workflow, identified: Bool,
) {
  guard case let .steps(steps) = file.executionSupport(for: workflow),
        case let .keyboardSequence(sequence) = steps.first,
        case let .keyboardSequence(disabledSequence) = workflow.commands[1].content,
        case .unsupported = workflow.commands[2].content
  else {
    Issue.record("Expected one runnable fixed key, one disabled fixed key, and one opaque row")
    return
  }

  #expect(steps.count == 1)
  #expect(sequence.keys == [.init(keyCode: UInt16(kVK_Return), modifiers: nil, shortcutID: identified ? "inner" : nil)])
  #expect(sequence.meta.id == "return" && sequence.meta.name == "Send Return")
  #expect(sequence.meta.isEnabled && sequence.meta.delay == 42.5)
  #expect(sequence.meta.notification?.displayValue == "Notification")
  #expect(disabledSequence.keys == [.init(keyCode: UInt16(kVK_Tab), shortcutID: "key")])
  #expect(!disabledSequence.meta.isEnabled)
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["keys"])
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 0, modifiers: [.control])
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}

@Test(arguments: [
  ("Empty", #"[]"#, 1, ""),
  ("Expanded sequence exceeds the event budget", #"[{"key":"↩"},{"key":"⇥"}]"#, 17, ""),
  ("Very large iteration count", #"[{"key":"a"}]"#, Int.max, ""),
  ("Unknown function key", #"[{"key":"F21"}]"#, 1, ""),
  ("Unrecognized arrow alias", #"[{"key":"UpArrow"}]"#, 1, ""),
  ("Modifier-only keys are invalid", #"[{"key":"Caps Lock"}]"#, 1, ""),
  ("Unrecognized modifier alias", #"[{"key":"a","modifiers":["Fn"]}]"#, 1, ""),
  ("Duplicate modifiers", #"[{"key":"a","modifiers":["@","@"]}]"#, 1, ""),
  ("Null shortcut identity", #"[{"id":null,"key":"a"}]"#, 1, ""),
  ("Null identified fixed modifiers", #"[{"id":"k","key":"↩","modifiers":null}]"#, 1, ""),
  ("Null identified layout modifiers", #"[{"id":"k","key":"a","modifiers":null}]"#, 1, ""),
  ("Unknown key fields may change timing", #"[{"key":"↩","duration":150}]"#, 1, ""),
  ("Playback requires a valid delay", #"[{"key":"↩"}]"#, 1, #","delay":-1"#),
  ("Playback does not produce legacy variable output", #"[{"key":"↩"}]"#, 1, #","variableName":"value""#),
  ("Unknown playback notification", #"[{"key":"↩"}]"#, 1, #","notification":"unknown""#),
])
func `legacy keyboard import leaves incompatible commands unsupported`(
  _ reason: String, keys: String, iterations: Int, extraMetadata: String,
) throws {
  let meta = #"{"id":"step","name":"Key","enabled":true\#(extraMetadata)}"#
  let command = legacyKeyboardCommand(keys: keys, iterations: iterations, meta: meta)
  let document = try ConfigurationReader.parse(legacyKeyboardDocument(commands: [command]))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .unsupported = workflow.commands[0].content, case .unsupported = workflow.executionSupport else {
    Issue.record("Expected an unsupported command: \(reason)")
    return
  }
}

@Test(arguments: [
  (#"[{"key":"a","modifiers":["r@","r^","r~","r$","fn","⇪"]}]"#, "a", ["r@", "r^", "r~", "r$", "fn", "⇪"]),
  (#"[{"key":"↑"}]"#, "↑", []),
  (#"[{"key":"F1"}]"#, "F1", []),
  (#"[{"key":"f20"}]"#, "f20", []),
])
func `legacy keyboard import keeps special flags on the guarded playback path`(
  keys: String, label: String, modifiers: [String],
) throws {
  let command = legacyKeyboardCommand(keys: keys, meta: #"{"id":"step","name":"Keys","enabled":true}"#)
  let document = try ConfigurationReader.parse(legacyKeyboardDocument(commands: [command]))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case let .steps(steps) = workflow.executionSupport, case let .keyboardSequence(sequence) = steps.first else {
    Issue.record("Expected a manual keyboard sequence")
    return
  }

  let key = try #require(sequence.layoutPlayback?.keys.first)
  #expect(sequence.keys.isEmpty)
  #expect(key.label == label)
  #expect(key.modifiers.map(\.rawValue) == modifiers)
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
}

@Test func `legacy keyboard import saves bounded printable playback without promoting old opaque rows`() async throws {
  let command = legacyKeyboardCommand(
    keys: #"[{"key":"a","modifiers":["@","~","^","$"]},{"key":"↩"}]"#, iterations: 16,
    meta: #"{"id":"keys","name":"Example keys","enabled":true,"delay":3.5}"#,
  )
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try legacyKeyboardDocument(commands: [command]).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let pending = try #require(preview.file)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pending.workflowForRun("keys") }
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: preview)
  var file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  let workflow = try file.workflowForRun("keys")
  guard case let .steps(steps) = file.executionSupport(for: workflow),
        case let .keyboardSequence(sequence) = steps.first
  else {
    Issue.record("Expected a manual keyboard sequence")
    return
  }

  let legacy = try #require(sequence.layoutPlayback)
  #expect(sequence.keys.isEmpty)
  #expect(sequence.meta.name == "Example keys" && sequence.meta.delay == 3.5 && sequence.meta.isEnabled)
  #expect(legacy.iterations == 16)
  #expect(legacy.keys.map(\.label) == ["a", "↩"])
  #expect(legacy.keys[0].modifiers == [.command, .option, .control, .shift])
  #expect(workflow.commands[0].legacyPayload == nil)
  #expect(workflow.commands[0].editableKeyboardSequence == sequence)
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)

  try await checkPlaybackUpgrade(file)
  try await checkNativeEdit(preview)

  file.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: "keys", name: "Example keys", isEnabled: true, kind: "keyboardCommand",
    content: .unsupported, legacyPayload: .init(command),
  )
  let oldImport = try ConfigurationReader.parse(file.encoded())
  let oldRow = oldImport.configurations[0].groups[0].workflows[0].commands[0]
  if case .unsupported = oldRow.content {
    #expect(oldRow.legacyPayload?.source == command)
  } else {
    Issue.record("An old opaque row was unexpectedly promoted")
  }
}

private func checkNativeEdit(_ preview: ConfigurationDocument) async throws {
  let address = ConfigurationWriter.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "keys")
  let edit = try await ConfigurationWriter.prepareEdit(in: preview) {
    try $0.setLayoutPlayback(
      at: address, commandID: "keys",
      playback: .init(keys: [.init(label: "é", modifiers: [.rightOption])], iterations: 2),
    )
    try $0.duplicateCommand("keys", at: address)
  }
  let saved = try #require(try ConfigurationReader.parse(edit.document.source).file)
  #expect(saved.requiresActivationReview)
  let rows = try saved.workflow(at: address).commands
  #expect(Set(rows.map(\.id)).count == 2)
  #expect(rows.allSatisfy { $0.legacyPayload == nil && $0.editableKeyboardSequence?.layoutPlayback?.iterations == 2 })
  #expect(rows.first?.editableKeyboardSequence?.meta.delay == 3.5)
}

private func checkPlaybackUpgrade(_ file: ConfigurationFile) async throws {
  let native = try file.encoded()
  let old = try Data(#require(String(data: native, encoding: .utf8)?
      .replacingOccurrences(
        of: #""layoutPlayback""#,
        with: #""legacy""#,
      )
      .utf8))
  let upgraded = try ConfigurationReader.parse(old)
  #expect(upgraded.source == old && upgraded.upgradedSource == native)
  let edit = try await ConfigurationWriter.prepareEdit(in: upgraded) { _ in }
  #expect(edit.document.source == native)
}

@Test func `legacy keyboard import rejects malformed enabled flags`() throws {
  let command = legacyKeyboardCommand(
    keys: #"[{"key":"↩"}]"#,
    meta: #"{"id":"step","name":"Key","enabled":1}"#,
  )
  let document = try ConfigurationReader.parse(legacyKeyboardDocument(commands: [command]))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .invalid = workflow.commands[0].content, case .unsupported = workflow.executionSupport else {
    Issue.record("Expected malformed command metadata to prevent execution")
    return
  }
}

@Test func `legacy input source import preserves labels and selects before the next enabled key`() async throws {
  let enabled = legacyInputSourceCommand(
    source: #"{"id":"inner","inputSourceId":"com.example.Layout:en-US","name":"English"}"#,
    meta: #"{"id":"source","name":"Switch to English","enabled":true,"delay":42.5}"#,
  )
  let key = legacyKeyboardCommand(keys: #"[{"key":"↩"}]"#, meta: #"{"id":"key","name":"Return","enabled":true}"#)
  let disabled = legacyInputSourceCommand(
    source: #"{"id":"inner-2","inputSourceId":"com.example.French","name":"French"}"#,
    meta: #"{"id":"french","name":"","enabled":false}"#,
  )
  let unnamed = legacyInputSourceCommand(
    source: #"{"id":"inner-3","inputSourceId":"com.example.Unnamed"}"#,
    meta: #"{"id":"unnamed","name":"","enabled":false}"#,
  )
  let opaque = legacyInputSourceCommand(
    source: #"{"id":"inner-4","inputSourceId":"com.example.Other","future":123456789012345678901234567890}"#,
    meta: #"{"id":"opaque","name":"Other","enabled":false}"#,
  )
  let data = legacyKeyboardDocument(commands: [enabled, key, disabled, unnamed, opaque])
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let pending = try #require(preview.file)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pending.workflowForRun("keys") }
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: preview)
  let file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  let workflow = try file.workflowForRun("keys")
  #expect(!file.requiresActivationReview && file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
  #expect(workflow.trigger?.source == legacyKeyboardTrigger)
  #expect(workflow.commands.map(\.id) == ["source", "key", "french", "unnamed", "opaque"])
  #expect(workflow.commands.map(\.name) == ["Switch to English", "Return", "French", "com.example.Unnamed", "Other"])
  #expect(workflow.commands.map(\.isEnabled) == [true, true, false, false, false])
  #expect(workflow.commands.compactMap { $0.legacyPayload?.source } == [opaque])
  #expect(workflow.commands.first?.kind == "inputSourceCommand")
  #expect(try Data(contentsOf: url) == data)

  guard case let .steps(steps) = file.executionSupport(for: workflow), steps.count == 2,
        case let .inputSource(source) = steps[0], case .keyboardSequence = steps[1],
        case let .inputSource(disabledSource) = workflow.commands[2].content,
        case .unsupported = workflow.commands[4].content
  else {
    Issue.record("Expected only the enabled input source followed by the key")
    return
  }

  #expect(source.inputSourceID == "com.example.Layout:en-US")
  #expect(source.sourceCommandID == "inner" && source.sourceName == "English")
  #expect(disabledSource.sourceCommandID == "inner-2" && disabledSource.sourceName == "French")
  #expect(source.meta.id == "source" && source.meta.name == "Switch to English")
  #expect(source.meta.isEnabled && source.meta.delay == 42.5)
  #expect(disabledSource.inputSourceID == "com.example.French" && !disabledSource.meta.isEnabled)
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
}

@Test(arguments: [
  ("Empty source ID", #"{"id":"inner","inputSourceId":""}"#, ""),
  ("NUL in source ID", #"{"id":"inner","inputSourceId":"bad\u0000source"}"#, ""),
  ("Missing source ID", #"{"id":"inner"}"#, ""),
  ("Missing legacy identity", #"{"inputSourceId":"com.example.Layout"}"#, ""),
  ("Empty legacy identity", #"{"id":"","inputSourceId":"com.example.Layout"}"#, ""),
  ("Invalid display name", #"{"id":"inner","inputSourceId":"com.example.Layout","name":1}"#, ""),
  ("Unknown selection option", #"{"id":"inner","inputSourceId":"com.example.Layout","includeAllInstalled":true}"#, ""),
  ("Unknown notification", #"{"id":"inner","inputSourceId":"com.example.Layout"}"#, #","notification":"unknown""#),
  ("Variable output", #"{"id":"inner","inputSourceId":"com.example.Layout"}"#, #","variableName":"source""#),
])
func `legacy input source import rejects malformed or incompatible commands`(
  _ reason: String, source: String, extraMetadata: String,
) throws {
  let command = legacyInputSourceCommand(
    source: source,
    meta: #"{"id":"step","name":"","enabled":true\#(extraMetadata)}"#,
  )
  let document = try ConfigurationReader.parse(legacyKeyboardDocument(commands: [command]))
  let workflow = document.configurations[0].groups[0].workflows[0]
  #expect(workflow.commands[0].isEnabled == true)
  switch workflow.commands[0].content {
  case .unsupported, .invalid: break
  default: Issue.record("Unexpectedly imported: \(reason)")
  }
  guard case .unsupported = workflow.executionSupport else {
    Issue.record("Expected an incompatible input source to prevent execution: \(reason)")
    return
  }
}

private let legacyKeyboardTrigger = #"{"keyboardShortcuts":{"shortcuts":[{"key":"P","modifiers":["@"]}]}}"#

@Test @MainActor func `stored key and opaque identifier upgrade together in one pass`() async throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let key = legacyKeyboardCommand(
    keys: #"[{"key":"a","modifiers":["^"]}]"#, meta: #"{"id":"k","name":"Key","enabled":true,"delay":1000}"#,
  )
  let element = #"""
  {"uiElementCommand":{"meta":{"id":"ax","name":"","enabled":true},"predicates":[
  {"id":"p","kind":"*","compare":{"equals":{}},"properties":["identifier"],"value":" exact "}]}}
  """#
  let source = try ConfigurationReader.parse(legacyKeyboardDocument(commands: [key]))
  let content = source.configurations[0].groups[0].workflows[0].commands[0].content
  var file = try #require(EditorFixture.snapshot(commands: [
    .init(id: "k", name: "Key", isEnabled: true, kind: "keyboardCommand", content: content, legacyPayload: .init(key)),
    .init(id: "ax", name: "", isEnabled: true, kind: "uiElementCommand", content: .unsupported,
          legacyPayload: .init(element)),
  ])
  .file)
  try file.editWorkflow(at: EditorFixture.target) { $0.execution = "serial" }
  let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(file.encoded(), layout: layout)
  let saved = try #require(ConfigurationReader.parse(upgraded).file)
  let rows = try saved.workflow(at: EditorFixture.target).commands
  #expect(saved.requiresActivationReview && ConfigurationFile.isKeyElementChain(rows))
  #expect(rows[0].editableKeyboardSequence?.meta.delay == 1000)
  #expect(rows[1].editableUIElementButton?.predicateID == "p")
  #expect(try await ConfigurationWriter.prepareNativeUpgrade(upgraded, layout: layout) == upgraded)
}

@Test @MainActor func `Keyboard upgrade preserves v4 edits over archived keys and requires review`() throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let archive = legacyKeyboardCommand(
    keys: #"[{"id":"nested","key":"a"}]"#, meta: #"{"id":"k","enabled":true,"name":"Key"}"#,
  )
  let row = ConfigurationDocument.CommandRow(
    id: "k", name: "Edited", isEnabled: false, kind: "keyboardSequence",
    content: .keyboardSequence(.init(keys: [.init(keyCode: 83)], meta: .init(id: "k", name: "Key"))),
    legacyPayload: .init(archive),
  )
  var file = try #require(try EditorFixture.snapshot(commands: [row]).file)
  #expect(!file.requiresActivationReview)
  file.migrateNativeCommands(layout: layout)
  #expect(file.requiresActivationReview)
  let data = try file.encoded()
  let saved = try #require(try ConfigurationReader.parse(data).file)
  let edited = try #require(try saved.workflow(at: EditorFixture.target).commands.first)
  #expect(edited.id == "k" && edited.name == "Edited" && edited.isEnabled == false)
  #expect(edited.legacyPayload == nil)
  #expect(edited.editableKeyboardSequence?.keys == [.init(keyCode: 83, shortcutID: "nested")])
  file.migrateNativeCommands(layout: layout)
  #expect(try file.encoded() == data)
}

@Test(arguments: ["zero", "duplicate", "unknown", "identity"])
func `Ambiguous archives cannot acquire native rewrite eligibility`(_ scenario: String) throws {
  let archive = legacyKeyboardCommand(
    keys: #"[{"key":"↩"}]"#, iterations: scenario == "zero" ? 0 : 1,
    meta: #"{"id":"k","name":"Key","enabled":true}"#,
  )
  let source = switch scenario {
  case "duplicate": archive.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false,"enabled":true"#)
  case "unknown": archive.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":true,"other":1"#)
  default: archive
  }
  let row = ConfigurationDocument.CommandRow(
    id: scenario == "identity" ? "different" : "k", name: "Key", isEnabled: true, kind: "keyboardCommand",
    content: .keyboardSequence(.init(keys: [.init(keyCode: UInt16(kVK_Return))], meta: .init(id: "k", name: "Key"))),
    legacyPayload: .init(source),
  )
  #expect(row.migratedKeyboardOutput == nil)
}

private func legacyKeyboardDocument(commands: [String]) -> Data {
  Data("""
  [{"id":"config","name":"Example","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"keys","name":"Keys","enabled":true,"trigger":\(legacyKeyboardTrigger),\
  "commands":[\(commands.joined(separator: ","))]}
  ]}]}]
  """.utf8)
}

private func legacyKeyboardCommand(keys: String, iterations: Int = 1, meta: String) -> String {
  """
  {"keyboardCommand":{"kind":{"key":{"command":{"keyboardShortcuts":\(keys),"iterations":\(iterations)}}},\
  "meta":\(meta)}}
  """
}

private func legacyInputSourceCommand(source: String, meta: String) -> String {
  """
  {"keyboardCommand":{"kind":{"inputSource":{"command":\(source)}},"meta":\(meta)}}
  """
}
