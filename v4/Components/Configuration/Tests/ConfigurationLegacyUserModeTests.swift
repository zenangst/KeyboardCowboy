import Configuration
import Foundation
import Testing

private let legacyUserModesFixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "../../../Scripts/Fixtures/LegacyUserModes.json")
  .standardizedFileURL

let archivedEnableMode = #"""
{"builtInCommand":{"kind":{"userMode":{"action":"enable","mode":{"id":"shared","name":"Old Mode Name",\#
"isEnabled":false}}},"meta":{"id":"enable-mode","name":"Enable Shared","enabled":true,"delay":0,\#
"variableName":"modeStatus"}}}
"""#

@Test func `fresh User Mode import creates native rows and only plans approved manual runs`() async throws {
  let pending = try await ConfigurationWriter.prepareLegacyImport(from: legacyUserModesFixture).document
  let pendingFile = try #require(pending.file)
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try pendingFile.workflowForRun("enable") }
  #expect(pendingFile.activationReview().runnableWorkflows.map(\.id) == [
    "enable",
    "disable",
    "toggle",
    "enable-second",
  ])
  #expect(pendingFile.activationReview().legacyTriggerWorkflows.map(\.id) == ["enable"])

  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  var file = try #require(approved.file)
  #expect(file.legacyUserModeIDs == ["first": ["shared", "other"], "second": ["shared"]])
  let workflow = try file.workflowForRun("enable")
  let row = try #require(workflow.commands.first)
  #expect(row.editableUserMode?.action == .enable && row.editableUserMode?.modeID == "shared")
  #expect(file.userModeOptions(configurationID: "first").map(\.id) == ["shared", "other"])
  #expect(workflow.commands.allSatisfy { $0.legacyPayload == nil && $0.editableUserMode != nil })
  #expect(workflow.commands.last?.isEffectivelyEnabled == false)

  let support = file.executionSupport(for: workflow)
  guard case let .steps(steps) = support, steps.count == 1,
        case let .legacyUserMode(action, owner, modeID, metadata) = steps[0]
  else {
    Issue.record("Expected one enabled User Mode step")
    return
  }

  #expect(action == .enable && owner == "first" && modeID == "shared")
  #expect(metadata.id == "enable-mode" && metadata.name == "Enable Shared" && metadata.isEnabled)
  #expect(metadata.delay == 0 && metadata.variableName == "modeStatus")
  #expect(!support.supportsKeyboardActivation)
  #expect(!workflow.hasOnlyRepeatableCommands)
  #expect(support.editorRunBlocker == nil)
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  #expect(file.applicationActivation() == nil)
  #expect(file.keyboardActivations().isEmpty)
  file.configurations[0].groups[0].workflows[0].keyboardActivation = nil
  file.configurations[0].groups[0].workflows[0].keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 1, modifiers: []),
  ])
  #expect(file.keyboardSequenceActivations().isEmpty)

  try checkOpaqueMode(file, raw: archivedEnableMode)
}

private func checkOpaqueMode(_ original: ConfigurationFile, raw: String) throws {
  var file = original
  let opaqueJSON = try #"""
  {"id":"enable-mode","name":"Enable Shared","kind":"builtInCommand","content":{"unsupported":{}},\#
  "legacyPayload":\#(#require(String(data: JSONEncoder().encode(raw), encoding: .utf8)))}
  """#
  file.configurations[0].groups[0].workflows[0].commands = try [
    JSONDecoder().decode(ConfigurationDocument.CommandRow.self, from: Data(opaqueJSON.utf8)),
  ]
  let reopened = try ConfigurationReader.parse(JSONEncoder().encode(file))
  let reopenedFile = try #require(reopened.file)
  let reopenedWorkflow = try reopenedFile.workflowForRun("enable")
  #expect(reopenedWorkflow.commands.first?.legacyPayload?.source == raw)
  #expect(reopenedFile.executionSupport(for: reopenedWorkflow).editorRunBlocker == .unsupported)
}

@Test(arguments: [
  (#""id":"shared","name":"Shared Mode","isEnabled":true"#, #""id":"renamed","name":"Shared Mode","isEnabled":true"#),
  (#""id":"other","name":"Other Mode","isEnabled":false"#, #""id":"shared","name":"Other Mode","isEnabled":false"#),
  (#""id":"shared","name":"Shared Mode","isEnabled":true"#, #""id":"shared","name":"Shared Mode","isEnabled":1"#),
  (#""action":"enable","mode":{"id":"shared""#, #""action":"turnOn","mode":{"id":"shared""#),
  (#""action":"enable","mode":{"id":"shared""#, #""action":"enable","mode":{"id":"shared","id":"shared""#),
  (#""delay":0"#, #""delay":-1"#),
  (#""delay":0"#, #""notification":"unknown""#),
  (#""id": "second", "name": "Second Configuration""#, #""id": "first", "name": "Second Configuration""#),
])
func `invalid User Mode definitions, targets and metadata stay unrunnable`(
  original: String,
  replacement: String,
) async throws {
  let source = try String(contentsOf: legacyUserModesFixture, encoding: .utf8)
  try #require(source.contains(original))
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try Data(source.replacingOccurrences(of: original, with: replacement).utf8).write(
    to: url,
    options: .withoutOverwriting,
  )
  defer { try? FileManager.default.removeItem(at: url) }

  let pending = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  let file = try #require(pending.file)
  #expect(!file.activationReview().runnableWorkflows.contains { $0.id == "enable" })
  let row = try #require(pending.configurations.first?.groups.first?.workflows.first?.commands.first)
  if replacement.contains(#""id":"renamed""#) {
    guard case let .unresolvedUserMode(.enable, id, name, flag, meta) = row.content
    else { Issue.record("Lost missing reference"); return }

    #expect(id == "shared" && name == "Old Mode Name" && !flag)
    #expect(meta.delay == 0 && meta.variableName == "modeStatus" && row.legacyPayload != nil)
    return
  }
  guard case .unsupported = row.content else {
    Issue.record("Expected the invalid User Mode row to stay opaque")
    return
  }

  #expect(row.legacyPayload != nil)
}
