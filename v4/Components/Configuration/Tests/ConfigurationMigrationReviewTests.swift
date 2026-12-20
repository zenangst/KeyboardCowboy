import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationMigrationReviewTests {
  private let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "w")

  @Test(arguments: [false, true], [false, true])
  func `migration requires the exact registered destination at review and acceptance`(
    openURL: Bool,
    enabled: Bool
  ) throws {
    let app = Command.Application(
      id: "app",
      application: .init(bundleIdentifier: "example.fixture", bundleName: "Fixture", path: "/Applications/Fixture.app")
    )
    let row = ConfigurationDocument.CommandRow(
      id: "app", name: "App", isEnabled: enabled, kind: openURL ? "openCommand" : "applicationCommand",
      content: openURL ? .open(.init(application: app.application, path: "https://example.invalid", meta: app.meta)) :
        .application(app),
      legacyPayload: LegacyJSON("{}"),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow]
    )
    var file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    func registration(_ path: String) -> GuardedApplicationLaunch.Registration {
      let url = URL(filePath: path, directoryHint: .isDirectory)
      return .init(
        url: url,
        info: ["CFBundleIdentifier": "example.fixture"],
        executable: url.appendingPathComponent("Contents/MacOS/Fixture")
      )
    }
    let exact = registration(app.application.path)
    #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
      try file.setMigrationReview(at: address, commandID: "app", status: .verified)
    }
    try file.setMigrationReview(at: address, commandID: "app", status: .verified, registrations: { _ in [exact] })
    let draft = try ConfigurationWriter.LegacyImport(
      document: ConfigurationReader.parse(file.encoded()),
      sourceName: "fixture"
    )
    for matches in [[], [exact, exact], [registration("/Applications/Moved.app")]] {
      #expect(!file.canReviewMigrationCommand(at: address, commandID: "app", registrations: { _ in matches }))
      #expect(try file.migrationReview(at: address, commandID: "app", registrations: { _ in matches }) == nil)
      #expect(throws: ConfigurationFile.MigrationReviewError.commandNotReviewable) {
        try ConfigurationWriter.updatingMigrationReview(
          draft,
          at: address,
          commandID: "app",
          status: .verified,
          accepted: true,
          registrations: { _ in matches }
        )
      }
    }
    #expect(try file.migrationReview(at: address, commandID: "app", registrations: { _ in
      [exact] })?.status == .verified)
    #expect(try file.encoded() == draft.document.source)
  }

  @Test func `reimport reports native-only configurations without changing workflows or settings`() throws {
    let shared = ConfigurationDocument.Configuration(id: "shared", name: "Shared", groups: [])
    let workflow = ConfigurationDocument.Workflow(
      id: "w", name: "Native workflow", isEnabled: false, commands: [], execution: "serial",
      keyboardActivation: .init(keyCode: 12, modifiers: [.command]),
    )
    let group = ConfigurationDocument.Group(
      id: "g", name: "Scoped", symbol: "folder", color: "#000", isEnabled: true, workflows: [workflow],
      rule: LegacyJSON(#"{"allowedBundleIdentifiers":["example.fixture"]}"#),
    )
    let local = ConfigurationDocument.Configuration(
      id: "local", name: "Local", groups: [group], preferredImportedKeyboardGroupIDs: ["g"],
      userModes: LegacyJSON("[]"),
    )
    let bytes = try ConfigurationFile(configurations: [shared, local]).encoded()
    let native = try ConfigurationReader.parse(bytes)
    let incoming = try ConfigurationReader.parse(ConfigurationFile(configurations: [shared]).encoded())

    let changes = ConfigurationWriter.migrationConflicts(native: native, incoming: incoming)
    #expect(changes.map(\.location) == ["Local"])
    #expect(changes.first?.change == "Configuration absent from incoming file; keep native by default.")
    #expect(try native.file?.encoded() == bytes)
    #expect(incoming.configurations.map(\.id) == ["shared"])
  }

  @Test func `reimport preserves ownership and execution order as separate differences`() throws {
    func document(reversed: Bool) throws -> ConfigurationDocument {
      let ids = reversed ? ["two", "one"] : ["one", "two"]
      let commands = ids.map { ConfigurationDocument.CommandRow(
        id: $0,
        name: $0,
        isEnabled: true,
        kind: nil,
        content: .unsupported
      ) }
      let workflows = ids.map { ConfigurationDocument.Workflow(id: $0, name: $0, isEnabled: true, commands: commands) }
      let groups = ids.map { ConfigurationDocument.Group(
        id: $0,
        name: $0,
        symbol: "folder",
        color: "#000",
        isEnabled: true,
        workflows: workflows
      ) }
      let file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: groups)])
      return try ConfigurationReader.parse(file.encoded())
    }
    let changes = try ConfigurationWriter.migrationConflicts(
      native: document(reversed: false),
      incoming: document(reversed: true)
    )
    let fields = changes.flatMap(\.differences).map(\.field)
    #expect(fields.count == 7)
    #expect(Set(fields) == ["groupOrder", "workflowOrder", "commandOrder"])
  }

  @Test func `reimport reports scope activation timing and enabled changes without command edits`() throws {
    func document(enabled: Bool) throws -> ConfigurationDocument {
      var workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: enabled, commands: [])
      workflow.trigger = LegacyJSON(enabled ? #"{"key":"a"}"# : #"{"key":"b"}"#)
      workflow.keyboardActivation = .init(keyCode: enabled ? 1 : 2, modifiers: [.command])
      workflow.execution = enabled ? "serial" : "concurrent"
      var group = ConfigurationDocument.Group(
        id: "g",
        name: "Group",
        symbol: "folder",
        color: "#000",
        isEnabled: enabled,
        workflows: [workflow]
      )
      group.rule = LegacyJSON(enabled ? #"{"allowedBundleIdentifiers":["example.fixture"]}"# : "{}")
      group.userModes = enabled ? LegacyJSON(#"[{"id":"mode"}]"#) : nil
      let file = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
      return try ConfigurationReader.parse(file.encoded())
    }
    let native = try document(enabled: true)
    let incoming = try document(enabled: false)
    let changes = ConfigurationWriter.migrationConflicts(native: native, incoming: incoming)
    #expect(changes.map(\.location) == ["Config › Group", "Config › Group › Workflow"])
    #expect(changes.first?.differences.map(\.field) == ["isEnabled", "rule", "userModes"])
    #expect(changes.last?.differences.map(\.field) == [
      "execution",
      "isEnabled",
      "keyboardActivation.keyCode",
      "trigger"
    ])
    #expect(changes.first?.differences.first?.native == "true")
    #expect(changes.first?.differences.first?.incoming == "false")
    #expect(ConfigurationWriter.migrationConflicts(native: native, incoming: native).isEmpty)
  }

  @Test func `accepting one imported command preserves an inactive unresolved sibling and the source file`(
  ) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let source = home.appending(path: "legacy.json")
    let bytes = Data(#"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","workflows":[{"id":"w","name":"Workflow","commands":[
      {"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"focus","name":"Focus","enabled":true}}},
      {"futureCommand":{"meta":{"id":"future","name":"Unknown","enabled":true}}}
    ]}]}]}]
    """#.utf8)
    try bytes.write(to: source)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: source)
    #expect(throws: ConfigurationFile.MigrationReviewError.acceptanceRequiresVerification) {
      try ConfigurationWriter.updatingMigrationReview(
        draft,
        at: address,
        commandID: "focus",
        status: .unresolved,
        accepted: true
      )
    }
    #expect(throws: ConfigurationFile.MigrationReviewError.acceptanceRequiresVerification) {
      try ConfigurationWriter.updatingMigrationReview(
        draft,
        at: address,
        commandID: "focus",
        status: .verified,
        accepted: true
      )
    }
    let verified = try ConfigurationWriter.updatingMigrationReview(
      draft,
      at: address,
      commandID: "focus",
      status: .verified
    )
    #expect(try verified.document.file?.migrationReview(at: address, commandID: "focus")?.accepted == false)
    let accepted = try ConfigurationWriter.updatingMigrationReview(
      verified,
      at: address,
      commandID: "focus",
      status: .verified,
      accepted: true
    )
    let saved = try ConfigurationWriter.saveImport(accepted, at: location)
    let file = try #require(saved.file)
    #expect(try file.migrationReview(at: address, commandID: "focus")?.accepted == true)
    let workflow = try file.workflow(at: address)
    #expect(workflow.commands.count == 2 && workflow.commands.last?.migrationReview == nil)
    #expect(workflow.commands.last?.legacyPayload?.source.contains("futureCommand") == true)
    #expect(!workflow.executionSupport.isRunnable && file.requiresActivationReview)
    #expect(file.keyboardActivations().isEmpty && file.applicationActivation() == nil)
    #expect(try Data(contentsOf: source) == bytes)
  }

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
      workflows: [workflow]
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
    #expect(!String(decoding: encoded, as: UTF8.self).contains(#""source":"#))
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
      commands: [row, duplicate]
    )
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow]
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
      workflows: [workflow]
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
      workflows: [workflow]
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
      workflows: [workflow]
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
      at: 0
    ) }
    try checkChange { $0.workflows[0].isEnabled = false }
    try checkChange { $0 = .init(
      id: $0.id,
      name: $0.name,
      symbol: $0.symbol,
      color: $0.color,
      isEnabled: false,
      workflows: $0.workflows
    ) }
    try checkChange {
      let original = $0.workflows[0].commands[0]
      $0.workflows[0].commands[0] = .init(
        id: original.id, name: original.name, isEnabled: false, kind: original.kind, content: original.content,
        legacyPayload: original.legacyPayload, migrationReview: original.migrationReview,
      )
    }
    var moved = file
    let original = moved.configurations[0].groups[0].workflows[0]
    moved.configurations[0].groups[0].workflows.append(.init(
      id: "other", name: original.name, isEnabled: original.isEnabled, commands: original.commands,
    ))
    let movedAddress = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "other")
    #expect(try moved.migrationReview(at: movedAddress, commandID: "command") == nil)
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

  @Test func `Old command rows omit optional review bytes`() throws {
    let row = ConfigurationDocument.CommandRow(
      id: "command", name: "Text", isEnabled: true, kind: "textCommand",
      content: .text(.init(kind: .insertText(.init(input: "old", meta: .init(id: "command", name: "Text"))))),
      legacyPayload: LegacyJSON(
        #"{"textCommand":{"meta":{"id":"command","name":"Text","enabled":true},"value":"old"}}"#
      ),
    )
    let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
    let group = ConfigurationDocument.Group(
      id: "g",
      name: "Group",
      symbol: "folder",
      color: "#000",
      isEnabled: true,
      workflows: [workflow]
    )
    let original = ConfigurationFile(configurations: [.init(id: "c", name: "Config", groups: [group])])
    let document = try ConfigurationReader.parse(original.encoded())
    let encoded = try #require(document.file).encoded()
    #expect(!String(decoding: encoded, as: UTF8.self).contains("migrationReview"))
  }

  @Test func `Reimport conflicts are previews and preserve native values`() throws {
    func document(_ text: String) throws -> ConfigurationDocument {
      let row = ConfigurationDocument.CommandRow(
        id: "command", name: "Text", isEnabled: true, kind: "textCommand",
        content: .text(.init(kind: .insertText(.init(input: text, meta: .init(id: "command"))))),
        legacyPayload: LegacyJSON(
          text == "native" ? #"{"textCommand":{"value":"native"}}"# :
            #"{"textCommand":{"value":"incoming"}}"#
        ),
      )
      let workflow = ConfigurationDocument.Workflow(id: "w", name: "Workflow", isEnabled: true, commands: [row])
      let group = ConfigurationDocument.Group(
        id: "g",
        name: "Group",
        symbol: "folder",
        color: "#000",
        isEnabled: true,
        workflows: [workflow]
      )
      return try ConfigurationReader.parse(ConfigurationFile(configurations: [.init(
        id: "c",
        name: "Config",
        groups: [group]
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
      .workflow(at: address).commands[0].legacyPayload?.source)
  }
}
