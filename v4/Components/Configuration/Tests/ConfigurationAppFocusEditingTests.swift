import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "Scripts/Fixtures/LegacyAppFocusWorkflows.json")

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "fixture", groupID: "app-focus", workflowID: "focus-textedit",
)

@Test(arguments: ["*.*.current", "*.*.previous", "com.apple.TextEdit"])
func `App Focus creates the chosen target with supported window options`(bundleIdentifier: String) async throws {
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: imported.document)
  let added = try await ConfigurationWriter.prepareEdit(in: approved.document) {
    try $0.setAppFocus(
      at: address, commandID: nil, bundleIdentifier: bundleIdentifier,
      tiling: .arrangeDynamicQuarters, createNewWindow: false, hideOtherApps: true,
    )
  }
  let file = try #require(added.document.file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.last)
  let command = try #require(row.editableAppFocus)
  #expect(workflow.commands.count == 2)
  #expect(row.id == command.meta.id)
  #expect(row.isEffectivelyEnabled)
  #expect(command.bundleIdentifier == bundleIdentifier)
  #expect(command.tiling == .arrangeDynamicQuarters)
  #expect(command.createNewWindow == (bundleIdentifier == "*.*.current" ? false : nil))
  #expect(command.hideOtherApps == true)
  #expect(!file.requiresActivationReview)

  await #expect(throws: ConfigurationWriter.SaveError.invalidAppFocusTarget) {
    try await ConfigurationWriter.prepareEdit(in: approved.document) {
      try $0.setAppFocus(
        at: address, commandID: nil, bundleIdentifier: "*.*.future",
        tiling: nil, createNewWindow: true, hideOtherApps: false,
      )
    }
  }
}

@Test func `App Focus edits keep imported identity and hidden options and require review only for changes`(
) async throws {
  let imported = try await importAppFocus(adding: #""createNewWindow": false, "#)
  let approved = try await ConfigurationWriter.prepareEdit(in: imported) { file in
    try file.editWorkflow(at: address) {
      $0.applicationActivationBundleID = "com.example.fixture"
    }
    try file.setCommandEnabled(false, commandID: "focus-step", at: address)
    file.requiresActivationReview = false
  }
  let approvedFile = try #require(approved.document.file)
  let before = try #require(approvedFile.workflow(at: address).commands.first)
  let original = try #require(before.editableAppFocus)
  let noChange = try await ConfigurationWriter.prepareEdit(in: approved.document) {
    try $0.setAppFocus(
      at: address, commandID: before.id, bundleIdentifier: original.bundleIdentifier,
      tiling: original.tiling, createNewWindow: true, hideOtherApps: false,
    )
  }
  #expect(noChange.document.source == approved.document.source)

  let edited = try await ConfigurationWriter.prepareEdit(in: approved.document) {
    try $0.setAppFocus(
      at: address, commandID: before.id, bundleIdentifier: "*.*.previous",
      tiling: .fill, createNewWindow: true, hideOtherApps: true,
    )
  }
  let file = try #require(edited.document.file)
  let after = try #require(file.workflow(at: address).commands.first)
  let command = try #require(after.editableAppFocus)
  #expect(file.requiresActivationReview)
  #expect(after.id == before.id)
  #expect(after.name == before.name)
  #expect(after.kind == before.kind)
  #expect(!after.isEffectivelyEnabled)
  #expect(after.legacyPayload?.source == before.legacyPayload?.source)
  #expect(command.meta == original.meta)
  #expect(command.bundleIdentifier == "*.*.previous")
  #expect(command.tiling == .fill)
  #expect(command.createNewWindow == false)
  #expect(command.hideOtherApps == true)
}

@Test func `App Focus with an unknown legacy option stays read-only`() async throws {
  let imported = try await importAppFocus(adding: #""futureWindowOption": true, "#)
  let file = try #require(imported.file)
  let row = try #require(file.workflow(at: address).commands.first)
  guard case .appFocus = row.content else {
    Issue.record("Expected App Focus with a legacy option the decoder does not recognize")
    return
  }

  #expect(row.editableAppFocus == nil)
  await #expect(throws: ConfigurationWriter.SaveError.unsupportedAppFocus) {
    try await ConfigurationWriter.prepareEdit(in: imported) {
      try $0.setAppFocus(
        at: address, commandID: row.id, bundleIdentifier: "*.*.current",
        tiling: nil, createNewWindow: true, hideOtherApps: false,
      )
    }
  }
}

private func importAppFocus(adding fields: String) async throws -> ConfigurationDocument {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""id": "focus-target""#, with: #"\#(fields)"id": "focus-target""#)
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try Data(source.utf8).write(to: url)
  return try await ConfigurationWriter.prepareLegacyImport(from: url).document
}
