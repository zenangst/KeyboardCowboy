import Commands
@testable import Configuration
import Foundation
import Testing

private typealias Kind = Command.WindowManagement.Kind
private typealias Row = ConfigurationDocument.CommandRow
private typealias Writer = ConfigurationWriter

private let address = Writer.WorkflowAddress(configurationID: "config", groupID: "group", workflowID: "workflow")
private let metadata = Command.Metadata(
  delay: 125, id: "window", name: "Custom Window Action", notification: .capsule, variableName: "result",
)
private let supportedKinds: [Kind] = [
  .center,
  .moveToNextDisplay(mode: .center),
  .moveToNextDisplay(mode: .relative),
  .move(by: 19, direction: .topLeading, padding: 9, constrainedToScreen: false),
  .increaseSize(by: 11, direction: .bottomTrailing, padding: 7, constrainedToScreen: true),
  .decreaseSize(by: 0, direction: .leading, constrainedToScreen: true),
  .anchor(position: .top, padding: 5),
  .fullscreen(padding: 12),
]

private let invalidKinds: [Kind] = [
  .move(by: -1, direction: .leading, padding: 0, constrainedToScreen: true),
  .increaseSize(by: 1, direction: .leading, padding: -1, constrainedToScreen: false),
  .decreaseSize(by: -1, direction: .leading, constrainedToScreen: false),
  .anchor(position: .leading, padding: -1),
  .fullscreen(padding: -1),
]

@Test(arguments: supportedKinds, [false, true])
private func `window management adds runnable commands`(kind: Kind, hasActivation: Bool) async throws {
  let neighbor = windowManagementRow(.fullscreen(padding: 10))
  let original = try windowManagementSnapshot([neighbor], hasActivation: hasActivation)
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setWindowManagement(at: address, commandID: nil, kind: kind)
  }
  let file = try #require(edit.document.file)
  let workflow = try file.workflow(at: address)
  #expect(workflow.commands.count == 2)
  #expect(workflow.commands.first?.id == neighbor.id)
  let row = try #require(workflow.commands.last)
  #expect(row.kind == "windowManagementCommand")
  #expect(row.isEnabled == true)
  guard case let .steps(steps) = workflow.executionSupport, case let .windowManagement(command) = steps.last else {
    Issue.record("Expected a runnable Window Management command")
    return
  }

  #expect(command.kind == kind)
  #expect(command.meta.id == row.id)
  #expect(command.meta.name == row.name)
  #expect(file.requiresActivationReview == hasActivation)
}

@Test(arguments: supportedKinds)
private func `window management opens and edits round-trippable legacy commands`(kind: Kind) async throws {
  let payload = try JSONEncoder().encode(["windowManagementCommand": Command.WindowManagement(
    kind: kind,
    meta: metadata,
  )])
  var imported = windowManagementRow(kind)
  imported.legacyPayload = try LegacyJSON(#require(String(data: payload, encoding: .utf8)))
  let original = try windowManagementSnapshot([imported])
  let file = try #require(original.file)
  let row = try #require(file.workflow(at: address).commands.first)
  #expect(row.editableWindowManagement?.kind == kind)

  let replacement: Kind = kind == .center ? .fullscreen(padding: 5) : .center
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setWindowManagement(at: address, commandID: row.id, kind: replacement)
  }
  let editedFile = try #require(edit.document.file)
  let updated = try #require(editedFile.workflow(at: address).commands.first)
  #expect(updated.editableWindowManagement?.kind == replacement)
  #expect(updated.editableWindowManagement?.meta == metadata)
  #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
}

@Test(arguments: [false, true])
private func `window management edits preserve metadata and revision`(hasActivation: Bool) async throws {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let payload = try encoder.encode(["windowManagementCommand": Command.WindowManagement(kind: .center, meta: metadata)])
  var imported = windowManagementRow(.center)
  imported.legacyPayload = try LegacyJSON(#require(String(data: payload, encoding: .utf8)))
  let row = imported
  let original = try windowManagementSnapshot([row], hasActivation: hasActivation)
  let noOp = try await Writer.prepareEdit(in: original) {
    try $0.setWindowManagement(at: address, commandID: row.id, kind: .center)
  }
  #expect(noOp.document.source == original.source)

  let kind = Kind.move(by: 14, direction: .topTrailing, padding: 4, constrainedToScreen: false)
  let edit = try await Writer.prepareEdit(in: original) {
    try $0.setWindowManagement(at: address, commandID: row.id, kind: kind)
  }
  let file = try #require(edit.document.file)
  let updated = try #require(file.workflow(at: address).commands.first)
  #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled && updated.kind == row
    .kind)
  #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
  #expect(updated.editableWindowManagement?.kind == kind)
  #expect(updated.editableWindowManagement?.meta == metadata)
  #expect(file.requiresActivationReview == hasActivation)

  let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: home) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
  try location.prepareForObservation()
  try original.source.write(to: location.url)
  try Writer.save(edit, at: location)
  #expect(throws: Writer.SaveError.conflict) { try Writer.save(noOp, at: location) }
  #expect(try ConfigurationReader.load(from: location.url).source == edit.document.source)
}

@Test private func `window management rejects unsupported and lossy edits`() async throws {
  let editable = windowManagementRow(.center)
  var lossy = windowManagementRow(.anchor(position: .leading, padding: 0))
  lossy.legacyPayload = LegacyJSON(#"""
  {
    "windowManagementCommand": {
      "animationDuration": 0.2,
      "kind": {"anchor": {"position": "leading", "padding": 0}},
      "meta": {"id": "window", "name": "Custom Window Action", "enabled": true}
    }
  }
  """#)
  var missingPadding = windowManagementRow(.move(by: 8, direction: .trailing, padding: 0, constrainedToScreen: false))
  missingPadding.legacyPayload = LegacyJSON(#"""
  {
    "windowManagementCommand": {
      "kind": {"move": {"by": 8, "direction": "trailing", "constrainedToScreen": false}},
      "meta": {"id": "inner", "name": "Custom Window Action", "enabled": true}
    }
  }
  """#)
  let unknown = Row(id: editable.id, name: "Future", isEnabled: nil, kind: editable.kind, content: .unsupported)
  #expect(lossy.editableWindowManagement == nil)
  #expect(missingPadding.editableWindowManagement == nil)
  #expect(unknown.editableWindowManagement == nil)
  #expect(windowManagementRow(.center, envelope: nil).editableWindowManagement?.kind == .center)

  for rows in [[lossy], [missingPadding], [unknown], [editable, editable], []] {
    let original = try windowManagementSnapshot(rows)
    await #expect(throws: Writer.SaveError.unsupportedWindowManagement) {
      try await Writer.prepareEdit(in: original) {
        try $0.setWindowManagement(at: address, commandID: editable.id, kind: .center)
      }
    }
  }
}

@Test(arguments: invalidKinds)
private func `window management rejects invalid values`(kind: Kind) async throws {
  let editable = windowManagementRow(.center)
  #expect(windowManagementRow(kind).editableWindowManagement == nil)
  let original = try windowManagementSnapshot([editable])
  for id in [nil, editable.id] {
    await #expect(throws: Writer.SaveError.unsupportedWindowManagement) {
      try await Writer.prepareEdit(in: original) {
        try $0.setWindowManagement(at: address, commandID: id, kind: kind)
      }
    }
  }
}

private func windowManagementRow(_ kind: Kind, envelope: String? = "windowManagementCommand") -> Row {
  .init(
    id: "window",
    name: "Window",
    isEnabled: false,
    kind: envelope,
    content: .windowManagement(.init(kind: kind, meta: metadata)),
  )
}

private func windowManagementSnapshot(_ rows: [Row], hasActivation: Bool = false) throws -> ConfigurationDocument {
  var workflow = ConfigurationDocument.Workflow(
    id: address.workflowID,
    name: "Workflow",
    isEnabled: true,
    commands: rows,
  )
  if hasActivation {
    workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  }
  let group = ConfigurationDocument.Group(
    id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
  )
  let file = ConfigurationFile(
    configurations: [.init(id: address.configurationID, name: "Configuration", groups: [group])],
    requiresActivationReview: false,
  )
  return try ConfigurationReader.parse(file.encoded())
}
