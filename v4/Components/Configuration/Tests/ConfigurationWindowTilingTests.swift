import Commands
@testable import Configuration
import Foundation
import Testing

private let address = ConfigurationWriter.WorkflowAddress(
  configurationID: "config",
  groupID: "group",
  workflowID: "workflow",
)
private let metadata = Command.Metadata(
  delay: 0.5, id: "row", name: "Custom Tiling", isEnabled: false, notification: .capsule, variableName: "window",
)

@Test(arguments: Command.WindowTiling.Kind.allCases)
func `window tiling append creates an enabled runnable step`(kind: Command.WindowTiling.Kind) async throws {
  let original = try snapshot([], assigned: true)
  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTiling(at: address, commandID: nil, kind: kind)
  }
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  let row = try #require(workflow.commands.first)
  let command = try #require(row.editableWindowTiling)
  #expect(workflow.commands.count == 1)
  #expect(!row.id.isEmpty && row.id == command.meta.id && row.name == command.meta.name)
  #expect(row.isEnabled == true && command.meta.isEnabled && row.legacyPayload == nil)
  #expect(command.kind == kind)
  #expect(file.requiresActivationReview)
  guard case let .steps(steps) = workflow.executionSupport, steps.count == 1,
        case let .windowTiling(step) = steps[0]
  else {
    Issue.record("Expected one runnable Window Tiling step")
    return
  }

  #expect(step.kind == kind && step.meta == command.meta)
}

@Test(arguments: [false, true])
func `window tiling edit preserves metadata and safe legacy payload`(assigned: Bool) async throws {
  let originalCommand = Command.WindowTiling(kind: .fill, meta: metadata)
  let data = try JSONEncoder().encode(["windowTilingCommand": originalCommand])
  let row = try tilingRow(legacyPayload: LegacyJSON(#require(String(data: data, encoding: .utf8))))
  let original = try snapshot([row], assigned: assigned)
  let noOp = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTiling(at: address, commandID: row.id, kind: .fill)
  }
  #expect(noOp.document.source == original.source)

  let edit = try await ConfigurationWriter.prepareEdit(in: original) {
    try $0.setWindowTiling(at: address, commandID: row.id, kind: .arrangeDynamicQuarters)
  }
  let file = try #require(edit.document.file)
  let edited = try #require(file.workflow(at: address).commands.first)
  let command = try #require(edited.editableWindowTiling)
  #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == row.isEnabled && edited.kind == row
    .kind)
  #expect(edited.legacyPayload?.source == row.legacyPayload?.source)
  #expect(command.kind == .arrangeDynamicQuarters && command.meta == metadata)
  #expect(file.requiresActivationReview == assigned)
}

@Test func `window tiling edit rejects lossy legacy rows and ambiguous IDs`() async throws {
  let lossy = tilingRow(legacyPayload: LegacyJSON(
    #"""
    {"windowTilingCommand":{"kind":"fill","meta":{"id":"row","name":"Custom Tiling","enabled":false},"future":true}}
    """#,
  ))
  let future = ConfigurationDocument.CommandRow(
    id: "row", name: "Future", isEnabled: true, kind: "windowTilingCommand", content: .unsupported,
  )
  let management = ConfigurationDocument.CommandRow(
    id: "row", name: "Window Management", isEnabled: true, kind: "windowManagementCommand",
    content: .windowManagement(.init(kind: .center)),
  )
  #expect(lossy.editableWindowTiling == nil)
  #expect(future.editableWindowTiling == nil)
  #expect(management.editableWindowTiling == nil)
  for rows in [[lossy], [future], [management], [tilingRow(), tilingRow()]] {
    let original = try snapshot(rows)
    await #expect(throws: ConfigurationWriter.SaveError.unsupportedWindowTiling) {
      try await ConfigurationWriter.prepareEdit(in: original) {
        try $0.setWindowTiling(at: address, commandID: "row", kind: .right)
      }
    }
  }
}

private func tilingRow(legacyPayload: LegacyJSON? = nil) -> ConfigurationDocument.CommandRow {
  .init(
    id: "row", name: "Saved Label", isEnabled: nil, kind: "windowTilingCommand",
    content: .windowTiling(.init(kind: .fill, meta: metadata)), legacyPayload: legacyPayload,
  )
}

private func snapshot(
  _ rows: [ConfigurationDocument.CommandRow],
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
