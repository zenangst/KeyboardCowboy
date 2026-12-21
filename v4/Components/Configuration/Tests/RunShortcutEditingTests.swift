import Commands
@testable import Configuration
import Foundation
import Testing

struct RunShortcutEditingTests {
  private typealias Writer = ConfigurationWriter
  private typealias Row = ConfigurationDocument.CommandRow

  private static let address = Writer.WorkflowAddress(
    configurationID: "config",
    groupID: "group",
    workflowID: "workflow",
  )
  private static let selection = "51BB4E48-3F92-420E-87EE-B458FDF3231C"
  private static let legacyName = "Legacy Shortcut (name)"
  private static let metadata = Command.Metadata(
    delay: 20, id: "shortcut", name: "Custom Shortcut", notification: .capsule, variableName: "result",
  )

  @Test func `legacy import pins only unique shortcut names and retains the original command`() async throws {
    let first = try #require(UUID(uuidString: Self.selection))
    let second = UUID()
    let rows = [Self.legacyName, "Duplicate", "Missing", second.uuidString].map { identifier in
      #"""
      {"runShortcut":{"shortcutIdentifier":"\#(identifier)","meta":{"id":"\#(identifier)","name":"Run","enabled":true,\#
      "variableName":"result"}}}
      """#
    }
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Workflow",\#
    "commands":[\#(rows.joined(separator: ","))]}]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }

    let preview = try await Writer.prepareLegacyImport(from: url) {
      [(Self.legacyName, first), ("Duplicate", first), ("Duplicate", second), (second.uuidString, first)]
    }
    let commands = preview.document.configurations[0].groups[0].workflows[0].commands
    #expect(commands.compactMap(\.editableRunShortcut).map(\.shortcutIdentifier) == [
      first.uuidString,
      "Duplicate",
      "Missing",
      second.uuidString,
    ])
    #expect(commands.first?.editableRunShortcut?.variableName == "result")
    #expect(commands.first?.legacyPayload?.source.contains(Self.legacyName) == true)
    #expect(try Data(contentsOf: url) == Data(source.utf8))
  }

  @Test(arguments: [false, true])
  func `adding a shortcut appends a runnable command with an optional output variable`(assigned: Bool) async throws {
    let neighbor = Row(
      id: "opaque",
      name: "Opaque",
      isEnabled: false,
      kind: "future",
      content: .unsupported,
      legacyPayload: LegacyJSON(#"{"future":[123456789012345678901234567890]}"#),
    )
    let original = try Self.snapshot([neighbor], assigned: assigned)
    let variable = assigned ? "result" : ""
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setRunShortcut(
        at: Self.address,
        commandID: nil,
        shortcutIdentifier: Self.selection,
        variableName: variable,
      )
    }
    let file = try #require(edit.document.file)
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.commands.map(\.kind) == ["future", "runShortcut"])
    #expect(workflow.commands.first?.legacyPayload?.source == neighbor.legacyPayload?.source)
    let row = try #require(workflow.commands.last)
    let command = try #require(row.editableRunShortcut)
    #expect(row.id == command.id && !row.id.isEmpty && row.name == "Run Shortcut" && row.isEnabled == true)
    #expect(command.shortcutIdentifier == Self.selection)
    #expect(command.variableName == (assigned ? variable : nil))
    #expect(file.requiresActivationReview == assigned)
    #expect(file.activationReview().runnableWorkflows.map(\.id) == [Self.address.workflowID])
    #expect(file.activationReview().keyboardActivations.isEmpty)
  }

  @Test(arguments: [legacyName, selection.lowercased()])
  func `saving an unresolved target without changes preserves bytes and checks the saved revision`(
    identifier: String,
  ) async throws {
    let row = Self.shortcutRow(identifier: identifier)
    let original = try Self.snapshot([row], assigned: true)
    let noOp = try await Writer.prepareEdit(in: original) {
      try $0.setRunShortcut(at: Self.address, commandID: row.id, shortcutIdentifier: identifier, variableName: "result")
    }
    #expect(noOp.document.source == original.source)

    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setRunShortcut(
        at: Self.address,
        commandID: row.id,
        shortcutIdentifier: Self.selection,
        variableName: "result",
      )
    }
    let file = try #require(edit.document.file)
    let updated = try #require(file.workflow(at: Self.address).commands.first)
    let command = try #require(updated.editableRunShortcut)
    #expect(command.shortcutIdentifier == Self.selection && command.meta == Self.metadata)
    #expect(updated.id == row.id && updated.name == row.name && updated.isEnabled == row.isEnabled && updated
      .kind == row.kind)
    #expect(file.requiresActivationReview)

    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    try original.source.write(to: location.url)
    try Writer.save(edit, at: location)
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(noOp, at: location) }
    #expect(try ConfigurationReader.load(from: location.url).source == edit.document.source)
  }

  @Test func `editing the output variable keeps the saved shortcut and legacy payload`() async throws {
    let previous = Command.Shortcut(shortcutIdentifier: Self.legacyName, meta: Self.metadata)
    let envelope = try JSONEncoder().encode(["runShortcut": previous])
    var row = Self.shortcutRow()
    row.legacyPayload = try LegacyJSON(#require(String(data: envelope, encoding: .utf8)))
    let original = try Self.snapshot([row])
    let commandID = row.id
    let edit = try await Writer.prepareEdit(in: original) {
      try $0.setRunShortcut(
        at: Self.address,
        commandID: commandID,
        shortcutIdentifier: Self.legacyName,
        variableName: "",
      )
    }
    let file = try #require(edit.document.file)
    let updated = try #require(file.workflow(at: Self.address).commands.first)
    let command = try #require(updated.editableRunShortcut)
    #expect(command.shortcutIdentifier == Self.legacyName)
    #expect(command.variableName == nil)
    #expect(updated.legacyPayload?.source == row.legacyPayload?.source)
    #expect(!file.requiresActivationReview)
  }

  @Test(arguments: ["", "arbitrary shortcut name", "not-a-uuid"])
  func `new and changed targets must be UUIDs`(identifier: String) async throws {
    let row = Self.shortcutRow()
    let original = try Self.snapshot([row])
    for commandID in [nil, row.id] {
      await #expect(throws: Writer.SaveError.invalidShortcutIdentifier) {
        try await Writer.prepareEdit(in: original) {
          try $0.setRunShortcut(
            at: Self.address,
            commandID: commandID,
            shortcutIdentifier: identifier,
            variableName: "",
          )
        }
      }
    }
  }

  @Test func `lossy legacy and ambiguous rows cannot be edited`() async throws {
    let row = Self.shortcutRow()
    var lossy = row
    lossy.legacyPayload = LegacyJSON(
      #"""
      {"runShortcut":{"shortcutIdentifier":"Old","meta":{"id":"shortcut","name":"Old","enabled":true},"future":true}}
      """#,
    )
    #expect(lossy.editableRunShortcut == nil)
    for commands in [[lossy], [row, row]] {
      let original = try Self.snapshot(commands)
      await #expect(throws: Writer.SaveError.unsupportedRunShortcut) {
        try await Writer.prepareEdit(in: original) {
          try $0.setRunShortcut(
            at: Self.address,
            commandID: row.id,
            shortcutIdentifier: Self.selection,
            variableName: "",
          )
        }
      }
    }
  }

  private static func shortcutRow(identifier: String = legacyName) -> Row {
    .init(
      id: "shortcut",
      name: "Shortcut Row",
      isEnabled: nil,
      kind: "runShortcut",
      content: .shortcut(.init(shortcutIdentifier: identifier, meta: metadata)),
    )
  }

  private static func snapshot(_ commands: [Row], assigned: Bool = false) throws -> ConfigurationDocument {
    let workflow = ConfigurationDocument.Workflow(
      id: address.workflowID, name: "Workflow", isEnabled: true, commands: commands,
      keyboardActivation: assigned ? .init(keyCode: 12, modifiers: [.control]) : nil,
    )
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
