import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor @Test func `limited text owner leaves scoped prefixes alone and does not import playback`() async throws {
  let path = #"{"shortcuts":[{"key":"⎋","modifiers":["fn"]},{"key":"n","modifiers":["fn"]}]}"#
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Global","workflows":[
    {"id":"leaf","name":"Playback","execution":"concurrent","trigger":{"keyboardShortcuts":\#(path)},
     "commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"⎋",\#
  "modifiers":["fn"]},{"key":"n","modifiers":["fn"]}]}}},"meta":{"id":"keys","name":"","enabled":true}}}]},
    {"id":"owner","name":"Text","execution":"concurrent","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
  "shortcuts":[{"key":"⎋","modifiers":["fn"]},{"key":"i","modifiers":["fn"]}]}},
     "commands":[{"textCommand":{"kind":{"insertText":{"_0":{"input":"sample","mode":"Instant","actions":[],\#
  "meta":{"id":"text","name":"","enabled":true}}}}}}]}
  ]},{"id":"s","name":"Scoped","rule":{"allowedBundleIdentifiers":["example.app"]},"workflows":[
    {"id":"local","name":"Local","execution":"serial","trigger":{"keyboardShortcuts":\#(path)},
     "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"fixture"}},\#
  "meta":{"id":"script","name":"","enabled":true}}}]}
  ]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let owner = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "owner")
  let leaf = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "leaf")
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) { try file.previewOriginalKeyboardTrigger(
    at: leaf,
    layout: layout
  ) }
  var staged = try file.previewUnreservedTextOwner(at: owner, layout: layout)
  #expect(staged.requiresActivationReview)
  #expect(try staged.workflow(at: leaf).importedKeyboardRoute == nil)
  try staged.importOriginalKeyboardTrigger(at: leaf, layout: layout)
  staged.requiresActivationReview = false
  var reserved = false
  let routes = staged.approvedImportedKeyboardRoutes(layout: layout) { rule in
    if rule.workflowID == "owner", rule.allowedBundleIdentifiers == ["example.app"],
       !rule.isAvailable { reserved = true }
  }
  #expect(reserved)
  #expect(routes["owner"]?.excludedBundleIdentifiers == ["example.app"])
  #expect(routes["leaf"]?.excludedBundleIdentifiers == ["example.app"])
  #expect(routes["local"] == nil)
}

@MainActor @Test(arguments: [false, true])
func `individual imports require a runnable prefix and preserve unrelated shell proposals`(pending: Bool) async throws {
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[
    {"id":"owners","name":"Owners","workflows":[
      {"id":"owner","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
  {"key":"f"},{"key":"a"}]}},
       "commands":[{"openCommand":{"path":"/","meta":{"id":"folder","name":"Folder","enabled":true}}}]}]},
    {"id":"leaves","name":"Leaves","workflows":[
      {"id":"leaf","name":"Dismiss","execution":"serial","trigger":{"keyboardShortcuts":{"allowRepeat":false,\#
  "shortcuts":[{"key":"Space","modifiers":["fn"]},{"key":"n","modifiers":["fn"]},{"key":"d","modifiers":["fn"]}]}},
       "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"#!/bin/zsh\nexec \#
  \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run system.notifications.dismiss"}},\#
  "meta":{"id":"bridge","name":"Dismiss","enabled":true}}}]}]}
  ]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  var file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let leaf = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "leaves", workflowID: "leaf")
  let owner = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "owners", workflowID: "owner")
  file.requiresActivationReview = pending
  let before = try file.encoded()
  let proposals = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
  #expect(Set(proposals.keys) == ["owner", "leaf"])
  for address in [leaf, owner] {
    var attempt = file
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try attempt.importOriginalKeyboardTrigger(at: address, layout: layout)
    }
    #expect(try attempt.encoded() == before)
  }
  #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
    try file.previewOriginalKeyboardTrigger(at: leaf, layout: layout)
  }
  let hint = try #require(file.keyboardPrefixReviewHint(at: leaf, layout: layout))
  #expect(hint.contains("Folder") && hint.contains("Owners"))
  #expect(try file.encoded() == before)
  let preview = try file.previewOriginalKeyboardTrigger(at: owner, layout: layout)
  #expect(try file.encoded() == before)
  #expect(preview.newShellProposals.map(\.workflowID) == ["leaf"])
  #expect(preview.newShellProposals.first?.group == "Leaves")
  #expect(preview.newShellProposals.first?.name == "Dismiss")
  #expect(preview.file.requiresActivationReview)
  #expect(try preview.file.workflow(at: leaf).importedKeyboardRoute == nil)
  #expect(preview.file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  file = preview.file
  file.requiresActivationReview = false
  #expect(file.keyboardPrefixReviewHint(at: leaf, layout: layout) == nil)
  #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["owner"])
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)["leaf"] == preview
    .newShellProposals.first?.route)
  #expect(Set(file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true).keys) == ["leaf"])
  file.requiresActivationReview = pending
  try file.importOriginalKeyboardTrigger(at: leaf, layout: layout)
  #expect(file.requiresActivationReview && file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
  let active = try #require(approved.document.file)
  #expect(active.approvedImportedKeyboardRoutes(layout: layout) == proposals)
  #expect(active.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true).isEmpty)
  #expect(active.activationReview().workflowsRequiringInlineShellApproval.map(\.id).contains("leaf"))
}

@MainActor @Test(arguments: ["match", "differentMenu", "differentVariable", "literal", "shadowed", "disabled"])
func `legacy script output can suggest but never activate a separate selection search`(
  _ scenario: String
) async throws {
  let menu = scenario == "differentMenu" ? "Replace" : "Find"
  let output = scenario == "differentVariable" ? "$OTHER" : "$RESULT"
  let input = scenario == "literal" ? "literal" : "$SELECTED_TEXT"
  let key = scenario == "shadowed" ? "p" : "f"
  let source = #"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Scoped","rule":{"allowedBundleIdentifiers":["example.app"]},\#
  "workflows":[
    {"id":"native","name":"Native Find","execution":"concurrent","enabled":\#(scenario != "disabled"),
     "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"\#(key)","modifiers":["^"]}]}},
     "commands":[{"menuBarCommand":{"meta":{"id":"find","name":"","enabled":true},\#
  "tokens":[{"menuItem":{"name":"Edit"}},{"menuItem":{"name":"\#(menu)"}}]}},
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(input)","mode":"Instant","actions":[],\#
  "meta":{"id":"selection","name":"","enabled":true}}}}}}]},
    {"id":"script","name":"Script","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p",\#
  "modifiers":["^"]}]}},
     "commands":[{"scriptCommand":{"kind":{"shellScript":{}},"meta":{"id":"source","enabled":true,"name":"",\#
  "variableName":"RESULT"},"source":{"inline":{"_0":"fixture $SELECTED_TEXT"}}}},
      {"menuBarCommand":{"meta":{"id":"menu","name":"","enabled":true},"tokens":[{"menuItem":{"name":"Edit"}},\#
  {"menuItem":{"name":"Find"}}]}},
      {"textCommand":{"kind":{"insertText":{"_0":{"input":"\#(output)","mode":"Instant","actions":[],\#
  "meta":{"id":"text","name":"","enabled":true}}}}}}]}
  ]}]}]
  """#
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  defer { try? FileManager.default.removeItem(at: url) }
  let file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let before = try file.encoded()
  let hint = file.selectionSearchAlternative(
    at: .init(configurationID: "c", groupID: "g", workflowID: "script"),
    layout: layout
  )
  #expect((hint?.contains("Native Find") == true) == (scenario == "match"))
  #expect(try file.encoded() == before)
  #expect(file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["script"] == nil)
}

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
        case let .keyboardSequence(sequence) = steps.first else {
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

  let native = try file.encoded()
  let old = Data(String(decoding: native, as: UTF8.self).replacingOccurrences(
    of: #""layoutPlayback""#,
    with: #""legacy""#
  ).utf8)
  let upgraded = try ConfigurationReader.parse(old)
  #expect(upgraded.source == old && upgraded.upgradedSource == native)
  let edit = try await ConfigurationWriter.prepareEdit(in: upgraded) { _ in }
  #expect(edit.document.source == native)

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
    meta: #"{"id":"step","name":"","enabled":true\#(extraMetadata)}"#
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
