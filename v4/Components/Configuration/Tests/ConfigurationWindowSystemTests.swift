import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationWindowSystemTests {
  private typealias Writer = ConfigurationWriter
  private typealias Kind = Command.WindowSystem.Kind
  private static let address = Writer.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "workflow",
  )

  @Test(arguments: Kind.allCases, [false, true])
  private func `Window System saves every action and requests review for assigned workflows`(
    kind: Kind, assigned: Bool,
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let neighbor = ConfigurationDocument.CommandRow(
      id: "existing", name: "Dismiss Notification", isEnabled: true, kind: "systemCommand",
      content: .dismissNotification(.init(id: "existing", name: "Dismiss Notification")),
    )
    let original = try Self.snapshot([neighbor], assigned: assigned)
    try original.source.write(to: location.url)

    let addition = try await Writer.prepareEdit(in: original) {
      try $0.setWindowSystem(at: Self.address, commandID: nil, kind: kind)
    }
    try Writer.save(addition, at: location)
    let saved = try ConfigurationReader.load(from: location.url)
    let file = try #require(saved.file)
    let workflow = try file.workflow(at: Self.address)
    let row = try #require(workflow.commands.last)
    let command = try #require(row.editableWindowSystem)
    #expect(workflow.commands.count == 2)
    #expect(workflow.commands.first?.id == neighbor.id)
    #expect(row.kind == "systemCommand" && row.isEnabled == true)
    #expect(row.name == "Window System" && command.meta.name == row.name)
    #expect(row.id == command.meta.id && UUID(uuidString: row.id) != nil)
    #expect(file.requiresActivationReview == assigned)
    guard case let .steps(steps) = workflow.executionSupport, case let .windowSystem(step) = steps.last else {
      Issue.record("Expected a saved Window System step")
      return
    }

    #expect(step.kind == kind)
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(addition, at: location) }
    #expect(try ConfigurationReader.read(from: location.url) == saved.source)
  }

  @Test(arguments: [false, true])
  func `Window System preserves imported identity, status, metadata and payload when edited`(
    assigned: Bool,
  ) async throws {
    let metadata = Command.Metadata(
      delay: 125,
      id: "window-system",
      name: "Custom Window Action",
      variableName: "result",
    )
    let payload = try JSONEncoder().encode([
      "systemCommand": Command.WindowSystem(kind: .fillAllOpenWindows, meta: metadata),
    ])
    let row = try ConfigurationDocument.CommandRow(
      id: "window-system", name: "Custom Label", isEnabled: false, kind: "systemCommand",
      content: .windowSystem(.init(kind: .fillAllOpenWindows, meta: metadata)),
      legacyPayload: LegacyJSON(#require(String(data: payload, encoding: .utf8))),
    )
    let original = try Self.snapshot([row], assigned: assigned)

    let noOp = try await Writer.prepareEdit(in: original) {
      try $0.setWindowSystem(at: Self.address, commandID: row.id, kind: .fillAllOpenWindows)
    }
    #expect(noOp.document.source == original.source)

    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setWindowSystem(at: Self.address, commandID: row.id, kind: .minimizeAllOpenWindows)
    }
    let file = try #require(edit.document.file)
    let updated = try #require(file.workflow(at: Self.address).commands.first)
    #expect(updated.id == row.id && updated.name == row.name && updated.kind == row.kind)
    #expect(updated.isEnabled == false)
    #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
    #expect(updated.editableWindowSystem?.meta == metadata)
    #expect(updated.editableWindowSystem?.kind == .minimizeAllOpenWindows)
    #expect(file.requiresActivationReview == assigned)
  }

  @Test func `Window System refuses edits to lossy imports, other actions and ambiguous IDs`() async throws {
    let lossy = ConfigurationDocument.CommandRow(
      id: "lossy", name: "Legacy Fill", isEnabled: true, kind: "systemCommand",
      content: .windowSystem(.init(kind: .fillAllOpenWindows, meta: .init(id: "lossy", name: "Legacy Fill"))),
      legacyPayload: LegacyJSON(#"""
      {"systemCommand":{"kind":"fillAllOpenWindows","meta":{"id":"lossy","name":"Legacy Fill","enabled":true},\#
      "future":42}}
      """#),
    )
    let other = ConfigurationDocument.CommandRow(
      id: "other", name: "Dismiss Notification", isEnabled: true, kind: "systemCommand",
      content: .dismissNotification(.init(id: "other", name: "Dismiss Notification")),
    )
    let duplicate = ConfigurationDocument.CommandRow(
      id: "duplicate", name: "Fill", isEnabled: true, kind: "systemCommand",
      content: .windowSystem(.init(kind: .fillAllOpenWindows, meta: .init(id: "duplicate", name: "Fill"))),
    )
    #expect(lossy.editableWindowSystem == nil)
    #expect(other.editableWindowSystem == nil)
    let original = try Self.snapshot([lossy, other, duplicate, duplicate])
    for id in [lossy.id, other.id, duplicate.id, "missing"] {
      await #expect(throws: Writer.SaveError.unsupportedWindowSystem) {
        try await Writer.prepareEdit(in: original) {
          try $0.setWindowSystem(at: Self.address, commandID: id, kind: .minimizeAllOpenWindows)
        }
      }
    }
  }

  private static func snapshot(
    _ rows: [ConfigurationDocument.CommandRow], assigned: Bool = false,
  ) throws -> ConfigurationDocument {
    var workflow = ConfigurationDocument.Workflow(
      id: address.workflowID,
      name: "Workflow",
      isEnabled: true,
      commands: rows,
    )
    if assigned { workflow.keyboardActivation = .init(keyCode: 12, modifiers: [.control]) }
    let group = ConfigurationDocument.Group(
      id: address.groupID, name: "Group", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
    )
    let file = ConfigurationFile(
      configurations: [.init(id: address.configurationID, name: "Configuration", groups: [group])],
      requiresActivationReview: false,
    )
    return try ConfigurationReader.parse(file.encoded())
  }
}
