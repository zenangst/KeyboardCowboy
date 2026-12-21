import Commands
@testable import Configuration
import Foundation
import Testing

extension ConfigurationMigrationReviewTests {
  @Test func `Review state is source-bound and does not grant execution or activation`() throws {
    let source = #"{"textCommand":{"meta":{"id":"command","name":"Text","enabled":true},"value":"old"}}"#
    let row = ConfigurationDocument.CommandRow(
      id: "command", name: "Text", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "old", meta: .init(id: "command", name: "Text"))))),
      legacyPayload: LegacyJSON(source),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    let beforeActivation = file.requiresActivationReview

    try file.setMigrationReview(at: address, commandID: "command", status: .unresolved)
    let unresolved = try file.encoded()
    #expect(throws: ConfigurationFile.MigrationReviewError.acceptanceRequiresVerification) {
      try file.setMigrationReview(at: address, commandID: "command", status: .verified, accepted: true)
    }
    #expect(try file.encoded() == unresolved)
    try file.setMigrationReview(at: address, commandID: "command", status: .verified)
    try file.setMigrationReview(
      at: address, commandID: "command", status: .verified, accepted: true, evidence: ["Compared text value"],
    )
    let review = try #require(try file.migrationReview(at: address, commandID: "command"))
    #expect(review.sourceDigest.count == 32 && review.accepted && review.status == .verified)
    #expect(file.requiresActivationReview == beforeActivation)
    #expect(try file.workflow(at: address).commands[0].legacyPayload?.source == source)

    let encoded = try file.encoded()
    let decoded = try ConfigurationReader.parse(encoded)
    #expect(try decoded.file?.migrationReview(at: address, commandID: "command")?.accepted == true)
    let savedCommand = try #require(try decoded.file?.workflow(at: address).commands.first)
    #expect(savedCommand.legacyPayload?.source == source)
    #expect(try !#require(String(data: encoded, encoding: .utf8)?.contains(#""source":"#)))
  }

  @Test func `Unsupported and duplicate command IDs cannot be verified`() {
    let row = ConfigurationDocument.CommandRow(
      id: "unknown", name: "Unknown", isEnabled: true, kind: "futureCommand", content: .unsupported,
      legacyPayload: LegacyJSON(#"{"futureCommand":{"secret":"never reviewed"}}"#),
    )
    let duplicate = ConfigurationDocument.CommandRow(
      id: "unknown", name: "Another", isEnabled: true, kind: "textCommand", content: .unsupported,
      legacyPayload: LegacyJSON(#"{"textCommand":{}}"#),
    )
    let workflow = ConfigurationDocument.Workflow(
      id: "w",
      name: "Workflow",
      isEnabled: true,
      commands: [row, duplicate],
    )
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    #expect(throws: ConfigurationFile.MigrationReviewError.ambiguousIdentity) {
      try file.setMigrationReview(at: address, commandID: "unknown", status: .verified)
    }
    #expect(!file.canReviewMigrationCommand(at: address, commandID: "unknown"))
  }

  @Test func `A unique unknown command cannot be verified`() {
    let row = ConfigurationDocument.CommandRow(
      id: "unknown", name: "Unknown", isEnabled: true, kind: "futureCommand", content: .unsupported,
      legacyPayload: LegacyJSON(#"{"futureCommand":{"secret":"retained"}}"#),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
      try file.setMigrationReview(at: address, commandID: "unknown", status: .verified, accepted: true)
    }
  }

  @Test func `Mismatched command metadata identity cannot be verified`() {
    let row = ConfigurationDocument.CommandRow(
      id: "command", name: "Text", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "old", meta: .init(id: "other", name: "Text"))))),
      legacyPayload: LegacyJSON(#"{"textCommand":{"meta":{"id":"other","name":"Text","enabled":true},"value":"old"}}"#),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
      try file.setMigrationReview(at: address, commandID: "command", status: .verified)
    }
  }

  @Test func `Review becomes stale when typed intent or retained source changes`() throws {
    let source = #"{"textCommand":{"meta":{"id":"command","name":"Text","enabled":true},"value":"old"}}"#
    let row = ConfigurationDocument.CommandRow(
      id: "command", name: "Text", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "old", meta: .init(id: "command", name: "Text"))))),
      legacyPayload: LegacyJSON(source),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    try file.setMigrationReview(at: address, commandID: "command", status: .verified)
    var stale = file
    stale.configurations[0].groups[0].workflows[0].trigger = LegacyJSON(#"{"key":"new"}"#)
    let beforeAcceptance = try stale.encoded()
    #expect(throws: ConfigurationFile.MigrationReviewError.sourceChanged) {
      try stale.setMigrationReview(at: address, commandID: "command", status: .verified, accepted: true)
    }
    #expect(try stale.encoded() == beforeAcceptance)
    try file.setMigrationReview(at: address, commandID: "command", status: .verified, accepted: true)
    let projection = try file.migrationProjection(at: address, commandID: "command")
    #expect(projection.contains(#""input" : "old""#))
    #expect(!projection.contains("migrationReview") && !projection.contains("legacyPayload"))
    #expect(try file.migrationReview(at: address, commandID: "command")?.accepted == true)
    try checkGroupChanges(file)
    try checkMovedWorkflow(file)
    var changedIntent = file
    try changedIntent.editWorkflow(at: address) { workflow in
      let stale = workflow.commands[0].migrationReview
      workflow.commands[0] = .init(
        id: "command", name: "Text", isEnabled: true, kind: "textCommand",
        content: .text(.init(kind: .insertText(.init(input: "changed", meta: .init(id: "command", name: "Text"))))),
        legacyPayload: LegacyJSON(source), migrationReview: stale,
      )
    }
    #expect(try changedIntent.migrationReview(at: address, commandID: "command") == nil)
    try file.editWorkflow(at: address) { workflow in
      workflow.commands[0].legacyPayload = LegacyJSON(#"{"textCommand":{"value":"new"}}"#)
    }
    #expect(try file.migrationReview(at: address, commandID: "command") == nil)
  }

  private func checkMovedWorkflow(_ file: ConfigurationFile) throws {
    var moved = file
    let original = moved.configurations[0].groups[0].workflows[0]
    moved.configurations[0].groups[0].workflows.append(.init(
      id: "other", name: original.name, isEnabled: original.isEnabled, commands: original.commands,
    ))
    let movedAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "other")
    #expect(try moved.migrationReview(at: movedAddress, commandID: "command") == nil)
  }

  private func checkGroupChanges(_ file: ConfigurationFile) throws {
    func checkChange(_ edit: (inout ConfigurationDocument.Group) -> Void) throws {
      var changed = file
      edit(&changed.configurations[0].groups[0])
      #expect(try changed.migrationReview(at: address, commandID: "command") == nil)
      #expect(throws: ConfigurationFile.MigrationReviewError.sourceChanged) {
        try changed.setMigrationReview(at: address, commandID: "command", status: .verified, accepted: true)
      }
      #expect(changed.keyboardActivations().isEmpty && changed.applicationActivation() == nil)
      #expect(changed.requiresActivationReview == file.requiresActivationReview)
    }
    try checkChange { $0.rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.fixture"]}"#) }
    try checkChange { $0.userModes = LegacyJSON(#"["mode"]"#) }
    try checkChange { $0.workflows[0].trigger = LegacyJSON(#"{"key":"b"}"#) }
    try checkChange { $0.workflows[0].execution = "concurrent" }
    try checkChange { $0.workflows[0].commands.insert(
      .init(id: "other", name: "Other", isEnabled: false, kind: nil, content: .unsupported),
      at: 0,
    ) }
    try checkChange { $0.workflows[0].isEnabled = false }
    try checkChange { $0 = .init(
      id: $0.id,
      name: $0.name,
      symbol: $0.symbol,
      color: $0.color,
      isEnabled: false,
      workflows: $0.workflows,
    ) }
    try checkChange {
      let original = $0.workflows[0].commands[0]
      $0.workflows[0].commands[0] = .init(
        id: original.id, name: original.name, isEnabled: false, kind: original.kind, content: original.content,
        legacyPayload: original.legacyPayload, migrationReview: original.migrationReview,
      )
    }
  }

  @Test func `Old command rows omit optional review bytes`() throws {
    let row = ConfigurationDocument.CommandRow(
      id: "command", name: "Text", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "old", meta: .init(id: "command", name: "Text"))))),
      legacyPayload: LegacyJSON(
        #"{"textCommand":{"meta":{"id":"command","name":"Text","enabled":true},"value":"old"}}"#,
      ),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow],
    )
    let original = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    let document = try ConfigurationReader.parse(original.encoded())
    let encoded = try #require(document.file).encoded()
    #expect(try !#require(String(data: encoded, encoding: .utf8)?.contains("migrationReview")))
  }

  @Test func `Reimport conflicts are previews and preserve native values`() throws {
    func document(_ text: String) throws -> ConfigurationDocument {
      let row = ConfigurationDocument.CommandRow(
        id: "command", name: "Text", isEnabled: true, kind: "textCommand",
        content: .text(.init(kind: .insertText(.init(input: text, meta: .init(id: "command"))))),
        legacyPayload: LegacyJSON(
          text == "native" ? #"{"textCommand":{"value":"native"}}"# :
            #"{"textCommand":{"value":"incoming"}}"#,
        ),
      )
      let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
      let group = ConfigurationDocument.Group(
        id: "g",
        name: "Group",
        symbol: "folder",
        color: "#000",
        isEnabled: true,
        workflows: [workflow],
      )
      return try ConfigurationReader.parse(ConfigurationFile(configurations: [.init(
        id: "c",
        name: "Config",
        groups: [group],
      )]).encoded())
    }

    let native = try document("native")
    let incoming = try document("incoming")
    #expect(ConfigurationWriter.migrationConflicts(native: native, incoming: native).isEmpty)
    let conflicts = ConfigurationWriter.migrationConflicts(native: native, incoming: incoming)
    #expect(conflicts.count == 1)
    #expect(conflicts[0].differences.contains { $0.field == "legacyPayload" })
    let input = try #require(conflicts[0].differences.first { $0.field.hasSuffix(".input") })
    #expect(input.native == #""native""# && input.incoming == #""incoming""#)
    #expect(try native.file?.workflow(at: address).commands[0].legacyPayload?.source != incoming.file?
      .workflow(at: address)
      .commands[0]
      .legacyPayload?
      .source)
  }
}
