import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test func `legacy keyboard import preserves the fixed key and remains manual`() async throws {
  let enabled = legacyKeyboardCommand(
    keys: #"[{"key":"↩","modifiers":null}]"#,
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
  #expect(workflow.commands.map(\.kind) == ["keyboardCommand", "keyboardCommand", "keyboardCommand"])
  #expect(workflow.commands.map(\.isEnabled) == [true, false, false])
  #expect(workflow.commands.map { $0.legacyPayload?.source } == [enabled, disabled, opaque])
  #expect(try Data(contentsOf: url) == data)

  checkFixedKey(&file, workflow: workflow)
}

private func checkFixedKey(_ file: inout ConfigurationFile, workflow: ConfigurationDocument.Workflow) {
  guard case let .steps(steps) = file.executionSupport(for: workflow),
        case let .keyboardSequence(sequence) = steps.first,
        case let .keyboardSequence(disabledSequence) = workflow.commands[1].content,
        case .unsupported = workflow.commands[2].content
  else {
    Issue.record("Expected one runnable fixed key, one disabled fixed key, and one opaque row")
    return
  }

  #expect(steps.count == 1)
  #expect(sequence.keys == [.init(keyCode: UInt16(kVK_Return))])
  #expect(sequence.meta.id == "return" && sequence.meta.name == "Send Return")
  #expect(sequence.meta.isEnabled && sequence.meta.delay == 42.5)
  #expect(sequence.meta.notification?.displayValue == "Notification")
  #expect(disabledSequence.keys == [.init(keyCode: UInt16(kVK_Tab))])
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
  #expect(workflow.commands[0].legacyPayload?.source == command)
  #expect(workflow.commands[0].editableKeyboardSequence == nil)
  #expect(!workflow.executionSupport.supportsKeyboardActivation)
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)

  try await checkPlaybackUpgrade(file)
  var archiveFree = file
  archiveFree.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = nil
  let archiveFreeWorkflow = try ConfigurationReader.parse(archiveFree.encoded()).file?.workflowForRun("keys")
  if case let .keyboardSequence(restored)? = archiveFreeWorkflow?.commands.first?.content {
    #expect(restored == sequence)
  } else { Issue.record("Missing native playback after dropping the archive") }

  file.configurations[0].groups[0].workflows[0].commands[0] = .init(
    id: "keys", name: "Example keys", isEnabled: true, kind: "keyboardCommand",
    content: .unsupported, legacyPayload: workflow.commands[0].legacyPayload,
  )
  let oldImport = try ConfigurationReader.parse(file.encoded())
  let oldRow = oldImport.configurations[0].groups[0].workflows[0].commands[0]
  if case .unsupported = oldRow.content {
    #expect(oldRow.legacyPayload?.source == command)
  } else {
    Issue.record("An old opaque row was unexpectedly promoted")
  }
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

@Test func `legacy input source import preserves labels and plans selection before the next enabled key step`(
) async throws {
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
  let commands = [enabled, key, disabled, unnamed, opaque]
  let data = legacyKeyboardDocument(commands: commands)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try data.write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }

  let preview = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let pending = try #require(preview.file)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pending.workflowForRun("keys") }
  let approval = try await ConfigurationWriter.prepareActivationApproval(in: preview)
  let file = try #require(try ConfigurationReader.parse(approval.document.source).file)
  let workflow = try file.workflowForRun("keys")
  #expect(!file.requiresActivationReview)
  #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
  #expect(workflow.trigger?.source == legacyKeyboardTrigger)
  #expect(workflow.commands.map(\.id) == ["source", "key", "french", "unnamed", "opaque"])
  #expect(workflow.commands.map(\.name) == ["Switch to English", "Return", "French", "com.example.Unnamed", "Other"])
  #expect(workflow.commands.map(\.isEnabled) == [true, true, false, false, false])
  #expect(workflow.commands.map { $0.legacyPayload?.source } == commands)
  #expect(try Data(contentsOf: url) == data)

  guard case let .steps(steps) = file.executionSupport(for: workflow), steps.count == 2,
        case let .inputSource(source) = steps[0], case .keyboardSequence = steps[1],
        case let .inputSource(disabledSource) = workflow.commands[2].content,
        case .unsupported = workflow.commands[4].content
  else {
    Issue
      .record("Expected the enabled input source to run before the next key, and the disabled source to stay disabled")
    return
  }

  #expect(source.inputSourceID == "com.example.Layout:en-US")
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
