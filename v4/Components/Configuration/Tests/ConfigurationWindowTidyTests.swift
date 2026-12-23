import Commands
@testable import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "workflow",
)
private let savedRules = [
  Command.WindowTidy.Rule(bundleIdentifier: "com.example.one", tiling: .left),
  Command.WindowTidy.Rule(bundleIdentifier: "com.example.two", tiling: .bottomRight),
]

@Test(arguments: [false, true])
func `tidy windows appends an enabled runnable command`(withRules: Bool) async throws {
  let original = try snapshot(assigned: true)
  let newRules = withRules ? savedRules : []
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTidy(at: address, commandID: nil, rules: newRules)
  }
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  let command = try #require(row.editableWindowTidy)
  #expect(workflow.commands.count == 1)
  #expect(row.id == command.meta.id && row.name == "Tidy Windows" && row.isEnabled == true)
  #expect(command.meta.isEnabled && command.rules == newRules)
  #expect(command.planID?.isEmpty == false && row.legacyPayload == nil)
  #expect(file.requiresActivationReview)
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .windowTidy(step) = steps[0]
  else {
    Issue.record("Expected one runnable Tidy Windows step")
    return
  }

  #expect(step.rules == newRules && step.meta == command.meta)
}

@Test(arguments: [false, true])
func `tidy windows edits preserve row metadata and opaque import data`(assigned: Bool) async throws {
  let legacy = legacyPayload()
  let row = tidyRow(legacyPayload: legacy)
  let opaque = ConfigurationDocument.CommandRow(
    id: "other", name: "Other", isEnabled: false, kind: "futureCommand", content: .unsupported,
    legacyPayload: LegacyJSON(#"{"futureCommand":{"data":[1,2,3]}}"#),
  )
  let original = try snapshot([row, opaque], assigned: assigned)
  let noOp = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTidy(at: address, commandID: row.id, rules: savedRules)
  }
  #expect(noOp.document.source == original.source)

  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTidy(at: address, commandID: row.id, rules: [])
  }
  let file = try #require(edit.document.file)
  let edited = try file.workflow(at: address).commands
  #expect(edited.map(\.id) == [row.id, opaque.id])
  let savedRow = try #require(edited.first)
  let saved = try #require(savedRow.editableWindowTidy)
  #expect(savedRow.name == row.name && savedRow.isEnabled == row.isEnabled && savedRow.kind == row.kind)
  #expect(savedRow.legacyPayload?.source == legacy.source)
  #expect(edited.last?.legacyPayload?.source == opaque.legacyPayload?.source)
  #expect(saved.meta == tidyMetadata && saved.rules.isEmpty)
  #expect(file.requiresActivationReview == assigned)
}

@Test(arguments: ["", ",\"future\":true", ",\"rules\":[]"])
func `tidy windows refuses ambiguous IDs and lossy legacy data`(extraField: String) async throws {
  let row = tidyRow(legacyPayload: legacyPayload(extraField: extraField))
  let rows = extraField.isEmpty ? [row, row] : [row]
  if !extraField.isEmpty {
    #expect(row.editableWindowTidy == nil)
  }
  let original = try snapshot(rows)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedWindowTidy) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setWindowTidy(at: address, commandID: row.id, rules: [])
    }
  }
}

@Test(arguments: [
  Command.WindowTidy.Rule(bundleIdentifier: "", tiling: .left),
  Command.WindowTidy.Rule(bundleIdentifier: "com.example.one", tiling: .arrangeQuarters),
])
func `tidy windows rejects unsupported rules`(rule: Command.WindowTidy.Rule) async throws {
  let original = try snapshot()
  await #expect(throws: ConfigurationWriter.SaveError.invalidWindowTidyRules) {
    try await ConfigurationWriter.prepareEdit(in: original) {
      try $0.setWindowTidy(at: address, commandID: nil, rules: [rule])
    }
  }
  #expect(tidyRow(rules: [rule]).editableWindowTidy == nil)
}

@Test func `tidy upgrade retains disabled v4 rule edits and nested identity through reload`() throws {
  let source = legacyPayload().source.replacingOccurrences(of: "\"id\":\"command\"", with: "\"id\":\"row\"")
  let row = ConfigurationDocument.CommandRow(
    id: "row", name: "Edited", isEnabled: false, kind: "bundledCommand",
    content: .windowTidy(.init(planID: nil, rules: savedRules.reversed(), meta: tidyMetadata)),
    legacyPayload: .init(source),
  )
  let native = try #require(row.migratedNativeCommand())
  #expect(native.legacyPayload == nil && native.editableWindowTidy?.planID == "inner")
  #expect(native.editableWindowTidy?.rules == Array(savedRules.reversed()))
  var file = try #require(try snapshot([native]).file)
  try file.setWindowTidy(at: address, commandID: row.id, rules: savedRules)
  let reloaded = try #require(try ConfigurationReader.parse(file.encoded()).file)
  let edited = try reloaded.workflow(at: address).commands[0]
  #expect(edited.editableWindowTidy?.planID == "inner" && edited.editableWindowTidy?.rules == savedRules)
  #expect(!edited.isEffectivelyEnabled && edited.editableWindowTidy?.meta == tidyMetadata)
}

private let tidyMetadata = Command.Metadata(
  delay: 0.5, id: "row", name: "Custom Tidy", isEnabled: false, notification: .capsule, variableName: "window",
)

private func tidyRow(
  rules: [Command.WindowTidy.Rule] = savedRules, legacyPayload: LegacyJSON? = nil,
) -> ConfigurationDocument.CommandRow {
  .init(
    id: "row", name: "Saved Label", isEnabled: nil, kind: "bundledCommand",
    content: .windowTidy(.init(rules: rules, meta: tidyMetadata)), legacyPayload: legacyPayload,
  )
}

private func legacyPayload(extraField: String = "") -> LegacyJSON {
  LegacyJSON("""
  {"bundledCommand":{"kind":{"tidy":{"command":{"id":"inner","rules":[
    {"bundleIdentifier":"com.example.one","tiling":"left"},{"bundleIdentifier":"com.example.two","tiling":"bottomRight"}
  ]\(extraField)}}},"meta":{"id":"command","name":"Custom Tidy","enabled":false}}}
  """)
}

private func snapshot(
  _ rows: [ConfigurationDocument.CommandRow] = [],
  assigned: Bool = false,
) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(id: "workflow", name: "Workflow", isEnabled: true, commands: rows)
  if assigned {
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  }
  let group = ConfigurationDocument.Group(
    id: "group", name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: "config", name: "Config", groups: [group])], requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
